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
      return resolve(group, page: page, labels: labels, seenAt: seenAt)
    }
  }

  private func post(_ uri: ATProtocolURI) -> Post? {
    guard !unavailable.contains(uri), uri.spaceRef == nil else { return nil }
    return posts[uri]
  }

  private func resolve(_ group: API.Group, page: Int, labels: Labels, seenAt: Date?) -> GroupedNotification? {
    func member(
      _ actor: Profile, reason: String, subject: ATProtocolURI? = nil,
      content: Post? = nil, pack: ATProtocolURI? = nil
    ) -> Item? {
      let did = actor.did.didString()
      guard did != viewer, actor.viewer?.blockedBy != true, actor.viewer?.blocking == nil,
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
        record: content?.record ?? .data(.object([:])), starterPack: pack.flatMap { packs[$0] },
        isRead: seenAt.map { group.indexedAt.date <= $0 } ?? group.isRead, indexedAt: group.indexedAt, labels: content?.labels)
    }

    func row(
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
        notifications: labels.isEmpty ? members : CatbirdSpamLabelHydrator.hydrateNotifications(members, labelsByDID: labels),
        subjectPost: hydrated(subject), parentPost: hydrated(parent), pageNumber: page,
        relatedPostURIs: related, reportedCount: total)
    }

    func people(
      _ type: NotificationType, _ reason: String, _ dids: [DID],
      postURI: ATProtocolURI? = nil, subject: ATProtocolURI? = nil, pack: ATProtocolURI? = nil
    ) -> GroupedNotification? {
      let target = postURI.flatMap(post)
      if postURI != nil && target == nil { return nil }
      var seen = Set<DID>()
      let members = dids.compactMap { did -> Item? in
        guard seen.insert(did).inserted, let actor = actors[did] else { return nil }
        return member(actor, reason: reason, subject: subject ?? postURI, pack: pack)
      }
      // At most ten profiles may be supplied even on a much larger group.
      // A later moderation split discards this total to avoid counting hidden actors.
      let total = members.count >= 2 && group.count > members.count
        && dids.contains(where: { actors[$0] == nil }) ? group.count : nil
      return row(type, members, subject: target, total: total)
    }

    func multiple(
      _ type: NotificationType, _ reason: String, _ did: DID, _ uris: [ATProtocolURI]
    ) -> GroupedNotification? {
      var seen = Set<ATProtocolURI>()
      let available = uris.filter {
        $0.spaceRef == nil && !unavailable.contains($0) && seen.insert($0).inserted
      }
      guard let first = available.lazy.compactMap({ self.post($0) }).first,
        let actor = actors[did], let item = member(actor, reason: reason, subject: first.uri) else { return nil }
      return row(type, [item], subject: first, related: available)
    }

    func conversation(
      _ type: NotificationType, _ uri: ATProtocolURI, _ parent: ATProtocolURI?
    ) -> GroupedNotification? {
      guard let value = post(uri),
        let item = member(value.author, reason: type.rawValue, subject: parent, content: value) else { return nil }
      return row(type, [item], subject: value, parent: parent.flatMap(post))
    }

    switch group.kind {
    case .appBskyNotificationGetGroupedNotificationsLikeGroup(let v):
      return people(.like, "like", v.items.map(\.actor), postURI: v.post)
    case .appBskyNotificationGetGroupedNotificationsRepostGroup(let v):
      return people(.repost, "repost", v.items.map(\.actor), postURI: v.post)
    case .appBskyNotificationGetGroupedNotificationsLikeViaRepostGroup(let v):
      return people(.likeViaRepost, "like-via-repost", v.items.map(\.actor), postURI: v.post, subject: v.viaRepost)
    case .appBskyNotificationGetGroupedNotificationsRepostViaRepostGroup(let v):
      return people(.repostViaRepost, "repost-via-repost", v.items.map(\.actor), postURI: v.post, subject: v.viaRepost)
    case .appBskyNotificationGetGroupedNotificationsMultiPostLikeGroup(let v):
      return multiple(.like, "like", v.actor, v.items.map(\.post))
    case .appBskyNotificationGetGroupedNotificationsMultiPostRepostGroup(let v):
      return multiple(.repost, "repost", v.actor, v.items.map(\.post))
    case .appBskyNotificationGetGroupedNotificationsMultiPostLikeViaRepostGroup(let v):
      return multiple(.likeViaRepost, "like-via-repost", v.actor, v.items.map(\.post))
    case .appBskyNotificationGetGroupedNotificationsMultiPostRepostViaRepostGroup(let v):
      return multiple(.repostViaRepost, "repost-via-repost", v.actor, v.items.map(\.post))
    case .appBskyNotificationGetGroupedNotificationsFollowGroup(let v):
      let pack = v.items.first?.starterPack
      return people(.follow, "follow", v.items.map(\.actor), pack: v.items.allSatisfy { $0.starterPack == pack } ? pack : nil)
    case .appBskyNotificationGetGroupedNotificationsFollowBackNotification(let v):
      return people(.followBack, "follow", [v.actor], pack: v.starterPack)
    case .appBskyNotificationGetGroupedNotificationsGeneratorLikeGroup(let v):
      guard generators.contains(v.generator) else { return nil }
      return people(.feedgenLike, "like", v.items.map(\.actor), subject: v.generator)
    case .appBskyNotificationGetGroupedNotificationsSubscribedPostGroup(let v):
      let members = v.items.compactMap { item -> Item? in
        guard let actor = actors[item.actor], let value = post(item.post), value.author.did == item.actor else { return nil }
        return member(actor, reason: "subscribed-post", content: value)
      }
      return row(.activitySubscription, members, subject: members.first.flatMap { post($0.uri) })
    case .appBskyNotificationGetGroupedNotificationsReplyNotification(let v):
      return conversation(.reply, v.post, v.parent)
    case .appBskyNotificationGetGroupedNotificationsQuoteNotification(let v):
      return conversation(.quote, v.post, v.parent)
    case .appBskyNotificationGetGroupedNotificationsMentionNotification(let v):
      return conversation(.mention, v.post, v.parent)
    case .appBskyNotificationGetGroupedNotificationsVerifiedNotification(let v):
      return people(.verified, "verified", [v.actor])
    case .appBskyNotificationGetGroupedNotificationsUnverifiedNotification(let v):
      return people(.unverified, "unverified", [v.actor])
    case .appBskyNotificationGetGroupedNotificationsStarterPackJoinedNotification(let v):
      guard packs[v.starterPack] != nil else { return nil }
      return people(.starterpackJoined, "starterpack-joined", [v.actor], subject: v.starterPack)
    case .appBskyNotificationGetGroupedNotificationsContactMatchNotification, .unexpected:
      return nil
    }
  }
}
