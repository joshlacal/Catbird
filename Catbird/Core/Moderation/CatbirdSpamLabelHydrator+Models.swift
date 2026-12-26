import CatbirdShared
import Foundation
import Petrel

extension CatbirdSpamLabelHydrator {
  private struct LabelDedupKey: Hashable {
    let src: String
    let uri: String
    let val: String
    let cid: String
    let neg: Bool
  }

  // MARK: - Pure Normalization & Deduplication Helpers

  nonisolated static func canonicalActorDID(_ raw: String?) -> String? {
    guard let canonical = NotificationSpamShield.canonicalDID(raw), canonical.hasPrefix("did:") else {
      return nil
    }
    return canonical
  }

  nonisolated static func normalizedUniqueDIDs(_ dids: [String]) -> [String] {
    var seen = Set<String>()
    var ordered: [String] = []
    ordered.reserveCapacity(dids.count)
    for raw in dids {
      guard let canonical = canonicalActorDID(raw), seen.insert(canonical).inserted else { continue }
      ordered.append(canonical)
    }
    return ordered
  }

  nonisolated static func chunk(_ dids: [String], size: Int) -> [[String]] {
    let chunkSize = max(1, size)
    return stride(from: 0, to: dids.count, by: chunkSize).map {
      Array(dids[$0..<min($0 + chunkSize, dids.count)])
    }
  }

  nonisolated static func subjectDID(for label: ComAtprotoLabelDefs.Label) -> String? {
    let rawURI = label.uri.uriString()
    if let direct = canonicalActorDID(rawURI) {
      return direct
    }
    if let authority = NotificationSpamShield.atURIAuthority(rawURI) {
      return canonicalActorDID(authority)
    }
    return nil
  }

  nonisolated static func groupLabelsByActorDID(
    _ labels: [ComAtprotoLabelDefs.Label]
  ) -> [String: [ComAtprotoLabelDefs.Label]] {
    var grouped: [String: [ComAtprotoLabelDefs.Label]] = [:]
    for label in labels {
      guard let did = subjectDID(for: label) else { continue }
      grouped[did, default: []].append(label)
    }
    return grouped
  }

  /// Merges `additional` labels onto `existing`, deduplicating by `(src, uri, val, cid, neg)`.
  nonisolated static func mergeLabels(
    _ existing: [ComAtprotoLabelDefs.Label]?,
    additional: [ComAtprotoLabelDefs.Label]
  ) -> [ComAtprotoLabelDefs.Label]? {
    guard !additional.isEmpty else { return existing }
    var merged = existing ?? []
    var seen = Set(merged.map(dedupKey(for:)))
    var added = false
    for label in additional where seen.insert(dedupKey(for: label)).inserted {
      merged.append(label)
      added = true
    }
    return added ? merged : existing
  }

  private nonisolated static func dedupKey(for label: ComAtprotoLabelDefs.Label) -> LabelDedupKey {
    LabelDedupKey(
      src: label.src.didString().lowercased(),
      uri: label.uri.uriString(),
      val: label.val.lowercased(),
      cid: label.cid?.description ?? "",
      neg: label.neg == true
    )
  }

  // MARK: - Lossless Petrel Model Hydrators

  nonisolated static func hydrateProfile(
    _ profile: AppBskyActorDefs.ProfileViewDetailed,
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> AppBskyActorDefs.ProfileViewDetailed {
    guard let did = canonicalActorDID(profile.did.didString()),
      let extra = labelsByDID[did], !extra.isEmpty,
      let merged = mergeLabels(profile.labels, additional: extra),
      merged.count != (profile.labels?.count ?? 0)
    else {
      return profile
    }
    return AppBskyActorDefs.ProfileViewDetailed(
      did: profile.did,
      handle: profile.handle,
      displayName: profile.displayName,
      description: profile.description,
      pronouns: profile.pronouns,
      website: profile.website,
      avatar: profile.avatar,
      banner: profile.banner,
      followersCount: profile.followersCount,
      followsCount: profile.followsCount,
      postsCount: profile.postsCount,
      associated: profile.associated,
      joinedViaStarterPack: profile.joinedViaStarterPack,
      indexedAt: profile.indexedAt,
      createdAt: profile.createdAt,
      viewer: profile.viewer,
      labels: merged,
      pinnedPost: profile.pinnedPost,
      links: profile.links,
      verification: profile.verification,
      status: profile.status,
      debug: profile.debug,
      extraFields: profile.extraFields
    )
  }

  nonisolated static func hydrateProfileView(
    _ profile: AppBskyActorDefs.ProfileView,
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> AppBskyActorDefs.ProfileView {
    guard let did = canonicalActorDID(profile.did.didString()),
      let extra = labelsByDID[did], !extra.isEmpty,
      let merged = mergeLabels(profile.labels, additional: extra),
      merged.count != (profile.labels?.count ?? 0)
    else {
      return profile
    }
    return AppBskyActorDefs.ProfileView(
      did: profile.did,
      handle: profile.handle,
      displayName: profile.displayName,
      pronouns: profile.pronouns,
      description: profile.description,
      avatar: profile.avatar,
      associated: profile.associated,
      indexedAt: profile.indexedAt,
      createdAt: profile.createdAt,
      viewer: profile.viewer,
      labels: merged,
      verification: profile.verification,
      status: profile.status,
      debug: profile.debug,
      extraFields: profile.extraFields
    )
  }

  nonisolated static func hydrateProfileViewBasic(
    _ profile: AppBskyActorDefs.ProfileViewBasic,
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> AppBskyActorDefs.ProfileViewBasic {
    guard let did = canonicalActorDID(profile.did.didString()),
      let extra = labelsByDID[did], !extra.isEmpty,
      let merged = mergeLabels(profile.labels, additional: extra),
      merged.count != (profile.labels?.count ?? 0)
    else {
      return profile
    }
    return AppBskyActorDefs.ProfileViewBasic(
      did: profile.did,
      handle: profile.handle,
      displayName: profile.displayName,
      pronouns: profile.pronouns,
      avatar: profile.avatar,
      associated: profile.associated,
      viewer: profile.viewer,
      labels: merged,
      createdAt: profile.createdAt,
      verification: profile.verification,
      status: profile.status,
      debug: profile.debug,
      extraFields: profile.extraFields
    )
  }

  nonisolated static func hydratePost(
    _ post: AppBskyFeedDefs.PostView,
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> AppBskyFeedDefs.PostView {
    let hydratedAuthor = hydrateProfileViewBasic(post.author, labelsByDID: labelsByDID)
    guard hydratedAuthor.labels?.count != post.author.labels?.count else { return post }
    return AppBskyFeedDefs.PostView(
      uri: post.uri,
      cid: post.cid,
      author: hydratedAuthor,
      record: post.record,
      embed: post.embed,
      bookmarkCount: post.bookmarkCount,
      replyCount: post.replyCount,
      repostCount: post.repostCount,
      likeCount: post.likeCount,
      quoteCount: post.quoteCount,
      viewCount: post.viewCount,
      indexedAt: post.indexedAt,
      editedAt: post.editedAt,
      viewer: post.viewer,
      labels: post.labels,
      threadgate: post.threadgate,
      debug: post.debug,
      extraFields: post.extraFields
    )
  }

  nonisolated static func hydrateNotifications(
    _ notifications: [AppBskyNotificationListNotifications.Notification],
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [AppBskyNotificationListNotifications.Notification] {
    guard !labelsByDID.isEmpty else { return notifications }
    return notifications.map { notification in
      let hydratedAuthor = hydrateProfileView(notification.author, labelsByDID: labelsByDID)
      guard hydratedAuthor.labels?.count != notification.author.labels?.count else { return notification }
      return AppBskyNotificationListNotifications.Notification(
        uri: notification.uri,
        cid: notification.cid,
        author: hydratedAuthor,
        reason: notification.reason,
        reasonSubject: notification.reasonSubject,
        record: notification.record,
        starterPack: notification.starterPack,
        isRead: notification.isRead,
        indexedAt: notification.indexedAt,
        labels: notification.labels,
        extraFields: notification.extraFields
      )
    }
  }

  nonisolated static func hydrateThreadItems(
    _ items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem],
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [AppBskyUnspeccedGetPostThreadV2.ThreadItem] {
    patchThreadItems(items, labelsByDID: labelsByDID) ?? items
  }

  /// Returns a hydrated copy of `items` only when at least one post author gained labels;
  /// returns `nil` when no item changed so callers can skip redundant UI updates.
  nonisolated static func patchThreadItems(
    _ items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem],
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [AppBskyUnspeccedGetPostThreadV2.ThreadItem]? {
    guard !labelsByDID.isEmpty else { return nil }
    var didChange = false
    let patched = items.map { item -> AppBskyUnspeccedGetPostThreadV2.ThreadItem in
      guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else {
        return item
      }
      let hydratedPost = hydratePost(itemPost.post, labelsByDID: labelsByDID)
      guard hydratedPost.author.labels?.count != itemPost.post.author.labels?.count else {
        return item
      }
      didChange = true
      let hydratedItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
        post: hydratedPost,
        moreParents: itemPost.moreParents,
        moreReplies: itemPost.moreReplies,
        opThread: itemPost.opThread,
        opThreadPostIndex: itemPost.opThreadPostIndex,
        opThreadPostCount: itemPost.opThreadPostCount,
        hiddenByThreadgate: itemPost.hiddenByThreadgate,
        mutedByViewer: itemPost.mutedByViewer,
        extraFields: itemPost.extraFields
      )
      return AppBskyUnspeccedGetPostThreadV2.ThreadItem(
        uri: item.uri,
        depth: item.depth,
        value: .appBskyUnspeccedDefsThreadItemPost(hydratedItemPost)
      )
    }
    return didChange ? patched : nil
  }

  nonisolated static func hydrateOtherThreadItems(
    _ items: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem],
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem] {
    patchOtherThreadItems(items, labelsByDID: labelsByDID) ?? items
  }

  /// Returns a hydrated copy of hidden/other `items` only when at least one post author gained labels;
  /// returns `nil` when no item changed so callers can skip redundant UI updates.
  nonisolated static func patchOtherThreadItems(
    _ items: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem],
    labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem]? {
    guard !labelsByDID.isEmpty else { return nil }
    var didChange = false
    let patched = items.map { item -> AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem in
      guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else {
        return item
      }
      let hydratedPost = hydratePost(itemPost.post, labelsByDID: labelsByDID)
      guard hydratedPost.author.labels?.count != itemPost.post.author.labels?.count else {
        return item
      }
      didChange = true
      let hydratedItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
        post: hydratedPost,
        moreParents: itemPost.moreParents,
        moreReplies: itemPost.moreReplies,
        opThread: itemPost.opThread,
        opThreadPostIndex: itemPost.opThreadPostIndex,
        opThreadPostCount: itemPost.opThreadPostCount,
        hiddenByThreadgate: itemPost.hiddenByThreadgate,
        mutedByViewer: itemPost.mutedByViewer,
        extraFields: itemPost.extraFields
      )
      return AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem(
        uri: item.uri,
        depth: item.depth,
        value: .appBskyUnspeccedDefsThreadItemPost(hydratedItemPost)
      )
    }
    return didChange ? patched : nil
  }
}
