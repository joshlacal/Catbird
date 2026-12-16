import Foundation
import Petrel

/// Resolves one AppView page without regrouping it by subject or time. The
/// related views belong to this page, including its blocked/deleted markers.
struct GroupedNotificationPage {
  typealias API = AppBskyNotificationGetGroupedNotifications
  typealias Item = AppBskyNotificationListNotifications.Notification
  typealias Profile = AppBskyActorDefs.ProfileViewBasic
  typealias Post = AppBskyFeedDefs.PostView
  typealias Labels = [String: [ComAtprotoLabelDefs.Label]]

  private let viewer: String
  private let groups: [API.Group]
  private var actors: [DID: Profile] = [:]
  private var posts: [ATProtocolURI: Post] = [:]
  private var unavailable = Set<ATProtocolURI>()
  private var generators = Set<ATProtocolURI>()
  private var packs: [ATProtocolURI: AppBskyGraphDefs.StarterPackViewBasic] = [:]

  init(_ output: API.Output, viewer: String) {
    self.viewer = viewer
    groups = output.groups
    for view in output.relatedViews ?? [] {
      switch view {
      case .appBskyActorDefsProfileViewBasic(let actor): actors[actor.did] = actor
      case .appBskyFeedDefsPostView(let post):
        posts[post.uri] = post
        if actors[post.author.did] == nil { actors[post.author.did] = post.author }
      case .appBskyFeedDefsBlockedPost(let marker): unavailable.insert(marker.uri)
      case .appBskyFeedDefsNotFoundPost(let marker): unavailable.insert(marker.uri)
      case .appBskyFeedDefsGeneratorView(let generator): generators.insert(generator.uri)
      case .appBskyGraphDefsStarterPackViewBasic(let pack): packs[pack.uri] = pack
      case .unexpected: break
      }
    }
  }

  var authorDIDs: [String] { actors.keys.map { $0.didString() } }

  func resolve(page: Int, labels: Labels, seenAt: Date? = nil) -> [GroupedNotification] {
    var seen = Set<String>()
    return groups.compactMap { group in
      guard !group.id.isEmpty, seen.insert(group.id).inserted else { return nil }
      return Resolver(source: self, group: group, page: page, labels: labels, seenAt: seenAt).resolve()
    }
  }

  private func post(_ uri: ATProtocolURI) -> Post? {
    guard !unavailable.contains(uri), uri.spaceRef == nil else { return nil }
    return posts[uri]
  }

  private struct Resolver {
    let source: GroupedNotificationPage
    let group: API.Group
    let page: Int
    let labels: Labels
    let seenAt: Date?

    private func member(
      _ actor: Profile, reason: String, subject: ATProtocolURI? = nil,
      content: Post? = nil, pack: ATProtocolURI? = nil
    ) -> Item? {
      let did = actor.did.didString()
      guard did != source.viewer, actor.viewer?.blockedBy != true, actor.viewer?.blocking == nil,
        actor.viewer?.blockingByList == nil,
        let profileURI = try? ATProtocolURI(uriString: "at://\(did)/app.bsky.actor.profile/self")
      else { return nil }
      let profile = AppBskyActorDefs.ProfileView(
        did: actor.did, handle: actor.handle, displayName: actor.displayName, pronouns: actor.pronouns,
        avatar: actor.avatar, associated: actor.associated, createdAt: actor.createdAt,
        viewer: actor.viewer, labels: actor.labels, verification: actor.verification, status: actor.status)
      // Actor-only groups carry no individual like/follow records. The old
      // card uses CID as a local row key, never as a write target. Preserve
      // real post IDs and records for every post-backed row.
      return Item(
        uri: content?.uri ?? profileURI,
        cid: content?.cid ?? CIDString(CID.fromBlob(Data("\(group.id)/\(did)".utf8))),
        author: profile, reason: reason, reasonSubject: subject,
        record: content?.record ?? .data(.object([:])), starterPack: pack.flatMap { source.packs[$0] },
        isRead: seenAt.map { group.indexedAt.date <= $0 } ?? group.isRead, indexedAt: group.indexedAt,
        labels: content?.labels)
    }

    private func row(
      _ type: NotificationType, _ members: [Item], subject: Post? = nil, parent: Post? = nil,
      related: [ATProtocolURI] = [], total: Int? = nil
    ) -> GroupedNotification? {
      guard !members.isEmpty else { return nil }
      func hydrated(_ value: Post?) -> Post? {
        guard let value, !labels.isEmpty else { return value }
        return CatbirdSpamLabelHydrator.hydratePost(value, labelsByDID: labels)
      }
      return GroupedNotification(
        id: "grouped:\(group.id)", type: type,
        notifications: labels.isEmpty
          ? members : CatbirdSpamLabelHydrator.hydrateNotifications(members, labelsByDID: labels),
        subjectPost: hydrated(subject), parentPost: hydrated(parent), pageNumber: page,
        relatedPostURIs: related, reportedCount: total)
    }

    private func people(
      _ type: NotificationType, _ reason: String, _ dids: [DID],
      postURI: ATProtocolURI? = nil, subject: ATProtocolURI? = nil, pack: ATProtocolURI? = nil
    ) -> GroupedNotification? {
      let target = postURI.flatMap(source.post)
      if postURI != nil && target == nil { return nil }
      var seen = Set<DID>()
      var unresolved = 0
      let members = dids.compactMap { did -> Item? in
        guard seen.insert(did).inserted, did.didString() != source.viewer else { return nil }
        guard let actor = source.actors[did] else {
          unresolved += 1
          return nil
        }
        return member(actor, reason: reason, subject: subject ?? postURI, pack: pack)
      }
      // A limited sample or missing profiles need not lower the server total.
      // Drop it for duplicates, self, and blocked actors. Later moderation splits
      // also discard it. A count of two requires two names on the card.
      let intact = members.count + unresolved == dids.count
      let total = intact && group.count > max(2, members.count) ? group.count : nil
      return row(type, members, subject: target, total: total)
    }

    private func multiple(
      _ type: NotificationType, _ reason: String, _ did: DID, _ uris: [ATProtocolURI]
    ) -> GroupedNotification? {
      var seen = Set<ATProtocolURI>()
      let available = uris.filter {
        $0.spaceRef == nil && !source.unavailable.contains($0) && seen.insert($0).inserted
      }
      guard let first = available.lazy.compactMap({ self.source.post($0) }).first,
        let actor = source.actors[did], let item = member(actor, reason: reason, subject: first.uri)
      else { return nil }
      return row(type, [item], subject: first, related: available)
    }

    private func conversation(
      _ type: NotificationType, _ uri: ATProtocolURI, _ parent: ATProtocolURI?
    ) -> GroupedNotification? {
      guard let value = source.post(uri),
        let item = member(value.author, reason: type.rawValue, subject: parent, content: value)
      else { return nil }
      return row(type, [item], subject: value, parent: parent.flatMap(source.post))
    }

    func resolve() -> GroupedNotification? {
      switch group.kind {
      case .appBskyNotificationGetGroupedNotificationsLikeGroup(let activity):
        return people(.like, "like", activity.items.map(\.actor), postURI: activity.post)
      case .appBskyNotificationGetGroupedNotificationsRepostGroup(let activity):
        return people(.repost, "repost", activity.items.map(\.actor), postURI: activity.post)
      case .appBskyNotificationGetGroupedNotificationsLikeViaRepostGroup(let activity):
        return people(
          .likeViaRepost, "like-via-repost", activity.items.map(\.actor), postURI: activity.post,
          subject: activity.viaRepost)
      case .appBskyNotificationGetGroupedNotificationsRepostViaRepostGroup(let activity):
        return people(
          .repostViaRepost, "repost-via-repost", activity.items.map(\.actor), postURI: activity.post,
          subject: activity.viaRepost)
      case .appBskyNotificationGetGroupedNotificationsMultiPostLikeGroup(let activity):
        return multiple(.like, "like", activity.actor, activity.items.map(\.post))
      case .appBskyNotificationGetGroupedNotificationsMultiPostRepostGroup(let activity):
        return multiple(.repost, "repost", activity.actor, activity.items.map(\.post))
      case .appBskyNotificationGetGroupedNotificationsMultiPostLikeViaRepostGroup(let activity):
        return multiple(.likeViaRepost, "like-via-repost", activity.actor, activity.items.map(\.post))
      case .appBskyNotificationGetGroupedNotificationsMultiPostRepostViaRepostGroup(let activity):
        return multiple(.repostViaRepost, "repost-via-repost", activity.actor, activity.items.map(\.post))
      default: return socialActivity()
      }
    }

    private func socialActivity() -> GroupedNotification? {
      switch group.kind {
      case .appBskyNotificationGetGroupedNotificationsFollowGroup(let activity):
        let pack = activity.items.first?.starterPack
        return people(
          .follow, "follow", activity.items.map(\.actor),
          pack: activity.items.allSatisfy { $0.starterPack == pack } ? pack : nil)
      case .appBskyNotificationGetGroupedNotificationsFollowBackNotification(let activity):
        return people(.followBack, "follow", [activity.actor], pack: activity.starterPack)
      case .appBskyNotificationGetGroupedNotificationsGeneratorLikeGroup(let activity):
        guard source.generators.contains(activity.generator) else { return nil }
        return people(.feedgenLike, "like", activity.items.map(\.actor), subject: activity.generator)
      case .appBskyNotificationGetGroupedNotificationsVerifiedNotification(let activity):
        return people(.verified, "verified", [activity.actor])
      case .appBskyNotificationGetGroupedNotificationsUnverifiedNotification(let activity):
        return people(.unverified, "unverified", [activity.actor])
      case .appBskyNotificationGetGroupedNotificationsStarterPackJoinedNotification(let activity):
        guard source.packs[activity.starterPack] != nil else { return nil }
        return people(.starterpackJoined, "starterpack-joined", [activity.actor], subject: activity.starterPack)
      default: return postActivity()
      }
    }

    private func postActivity() -> GroupedNotification? {
      switch group.kind {
      case .appBskyNotificationGetGroupedNotificationsSubscribedPostGroup(let activity):
        let members = activity.items.compactMap { item -> Item? in
          guard let actor = source.actors[item.actor], let value = source.post(item.post),
            value.author.did == item.actor
          else { return nil }
          return member(actor, reason: "subscribed-post", content: value)
        }
        return row(.activitySubscription, members, subject: members.first.flatMap { source.post($0.uri) })
      case .appBskyNotificationGetGroupedNotificationsReplyNotification(let activity):
        return conversation(.reply, activity.post, activity.parent)
      case .appBskyNotificationGetGroupedNotificationsQuoteNotification(let activity):
        return conversation(.quote, activity.post, activity.parent)
      case .appBskyNotificationGetGroupedNotificationsMentionNotification(let activity):
        return conversation(.mention, activity.post, activity.parent)
      default: return nil
      }
    }
  }
}
