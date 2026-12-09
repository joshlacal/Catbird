import Foundation
import os
import Petrel

/// Turn-scoped registry of Petrel-verified Bluesky entities (`pN`, `uN`, `fN`, `lN`, `spN`).
///
/// Security & provenance invariants:
/// - ONLY Petrel API responses inside read tools and attached `CopilotContext` / verified
///   persisted conversation entities may populate this registry. Model prose and
///   `WebPageFetchTool` NEVER write to it.
/// - Storage is unbounded so proposal provenance can validate item #4+ even when rendered
///   inline cards are capped at 3.
/// - Moderation lists (`modlist`) and reference lists (`referencelist`) are strictly rejected.
/// - Post `thumbnailURL` is omitted fail-closed whenever any non-negated moderation label,
///   self-label, or `ModerationPolicy.failClosed` blur/filter rule applies.
final class AskCatbirdEntityRegistry: Sendable {
  private struct State {
    var byID: [String: CopilotEntity] = [:]
    var byRef: [String: String] = [:]
    var order: [String] = []
    var profileCount = 0
    var feedCount = 0
    var listCount = 0
    var starterPackCount = 0
  }

  let postRefs: AskCatbirdPostRefs
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(postRefs: AskCatbirdPostRefs = AskCatbirdPostRefs()) {
    self.postRefs = postRefs
  }

  // MARK: - Registration (Petrel Models Only)

  @discardableResult
  func register(post: AppBskyFeedDefs.PostView) -> CopilotEntity {
    // Also register the post's author so follow/profile cards & proposals have verified provenance.
    _ = register(profile: post.author)

    let uri = post.uri.uriString()
    let ref = postRefs.ref(for: uri)
    let authorHandle = post.author.handle.description
    let authorName = sanitized(post.author.displayName, limit: 80) ?? "@\(authorHandle)"

    var text: String?
    var createdAt: Date?
    var selfLabels: [CopilotModerationLabel] = []
    if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
      text = sanitized(feedPost.text, limit: 240)
      createdAt = feedPost.createdAt.date
      if case .comAtprotoLabelDefsSelfLabels(let declared) = feedPost.labels {
        selfLabels = declared.values.map {
          CopilotModerationLabel(src: post.author.did.didString(), val: $0.val)
        }
      }
    }

    let allLabels = deduplicatedLabels(
      Self.extractModerationLabels(post.labels)
        + Self.extractModerationLabels(post.author.labels)
        + selfLabels
    )
    let decision = ModerationPolicy.failClosed.decide(post: post)
    let concealMedia = !allLabels.isEmpty
      || decision.ui(.contentMedia).blur
      || decision.ui(.contentMedia).filter
      || decision.ui(.contentView).blur
      || decision.ui(.contentView).filter
      || decision.ui(.contentList).filter

    let thumbnailURL = concealMedia ? nil : Self.firstThumbnailURL(from: post.embed)

    let entity = CopilotEntity(
      id: uri,
      kind: .post,
      ref: ref,
      cid: post.cid.string,
      title: authorName,
      subtitle: "@\(authorHandle)",
      summary: text,
      avatarURL: post.author.avatar.flatMap { URL(string: $0.uriString()) },
      thumbnailURL: thumbnailURL,
      authorDID: post.author.did.didString(),
      authorHandle: authorHandle,
      createdAt: createdAt ?? post.indexedAt.date,
      metrics: .init(
        likeCount: post.likeCount,
        replyCount: post.replyCount,
        repostCount: post.repostCount
      ),
      viewerState: .init(
        bookmarked: post.viewer?.bookmarked,
        liked: post.viewer?.like != nil
      ),
      moderationLabels: allLabels.isEmpty ? nil : allLabels
    )
    return store(entity, assignedRef: ref, forceThumbnailUpdate: true)
  }

  @discardableResult
  func register(profile: AppBskyActorDefs.ProfileViewDetailed) -> CopilotEntity {
    let did = profile.did.didString()
    let handle = profile.handle.description
    let labels = Self.extractModerationLabels(profile.labels)
    let entity = CopilotEntity(
      id: did,
      kind: .profile,
      title: sanitized(profile.displayName, limit: 80) ?? "@\(handle)",
      subtitle: "@\(handle)",
      summary: sanitized(profile.description, limit: 240),
      avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: did,
      authorHandle: handle,
      metrics: .init(followersCount: profile.followersCount),
      viewerState: .init(following: profile.viewer?.following != nil),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  @discardableResult
  func register(profile: AppBskyActorDefs.ProfileView) -> CopilotEntity {
    let did = profile.did.didString()
    let handle = profile.handle.description
    let labels = Self.extractModerationLabels(profile.labels)
    let entity = CopilotEntity(
      id: did,
      kind: .profile,
      title: sanitized(profile.displayName, limit: 80) ?? "@\(handle)",
      subtitle: "@\(handle)",
      summary: sanitized(profile.description, limit: 240),
      avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: did,
      authorHandle: handle,
      viewerState: .init(following: profile.viewer?.following != nil),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  @discardableResult
  func register(profile: AppBskyActorDefs.ProfileViewBasic) -> CopilotEntity {
    let did = profile.did.didString()
    let handle = profile.handle.description
    let labels = Self.extractModerationLabels(profile.labels)
    let entity = CopilotEntity(
      id: did,
      kind: .profile,
      title: sanitized(profile.displayName, limit: 80) ?? "@\(handle)",
      subtitle: "@\(handle)",
      avatarURL: profile.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: did,
      authorHandle: handle,
      viewerState: .init(following: profile.viewer?.following != nil),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  @discardableResult
  func register(feed: AppBskyFeedDefs.GeneratorView) -> CopilotEntity {
    let uri = feed.uri.uriString()
    let creatorHandle = feed.creator.handle.description
    let labels = deduplicatedLabels(
      Self.extractModerationLabels(feed.labels) + Self.extractModerationLabels(feed.creator.labels)
    )
    let entity = CopilotEntity(
      id: uri,
      kind: .feed,
      cid: feed.cid.string,
      title: sanitized(feed.displayName, limit: 80) ?? "Custom Feed",
      subtitle: "by @\(creatorHandle)",
      summary: sanitized(feed.description, limit: 240),
      avatarURL: feed.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: feed.creator.did.didString(),
      authorHandle: creatorHandle,
      metrics: .init(likeCount: feed.likeCount),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  /// Registers ONLY curated lists (`app.bsky.graph.defs#curatelist`). Moderation and
  /// reference lists are strictly rejected and return `nil`.
  @discardableResult
  func register(list: AppBskyGraphDefs.ListView) -> CopilotEntity? {
    guard list.purpose == .appbskygraphdefscuratelist else { return nil }
    let uri = list.uri.uriString()
    let creatorHandle = list.creator.handle.description
    let labels = deduplicatedLabels(
      Self.extractModerationLabels(list.labels) + Self.extractModerationLabels(list.creator.labels)
    )
    let entity = CopilotEntity(
      id: uri,
      kind: .list,
      cid: list.cid.string,
      title: sanitized(list.name, limit: 80) ?? "List",
      subtitle: "by @\(creatorHandle)",
      summary: sanitized(list.description, limit: 240),
      avatarURL: list.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: list.creator.did.didString(),
      authorHandle: creatorHandle,
      metrics: .init(memberCount: list.listItemCount),
      viewerState: .init(isCuratedList: true),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  @discardableResult
  func register(starterPack: AppBskyGraphDefs.StarterPackView) -> CopilotEntity {
    let uri = starterPack.uri.uriString()
    let creatorHandle = starterPack.creator.handle.description
    var name = "Starter Pack"
    var description: String?
    if let pack = starterPack.record.decoded(AppBskyGraphStarterpack.self) {
      name = sanitized(pack.name, limit: 80) ?? name
      description = sanitized(pack.description, limit: 240)
    }
    let labels = deduplicatedLabels(
      Self.extractModerationLabels(starterPack.labels) + Self.extractModerationLabels(starterPack.creator.labels)
    )
    let entity = CopilotEntity(
      id: uri,
      kind: .starterPack,
      cid: starterPack.cid.string,
      title: name,
      subtitle: "by @\(creatorHandle)",
      summary: description,
      avatarURL: starterPack.creator.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: starterPack.creator.did.didString(),
      authorHandle: creatorHandle,
      metrics: .init(memberCount: starterPack.list?.listItemCount ?? starterPack.listItemsSample?.count),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  @discardableResult
  func register(starterPack: AppBskyGraphDefs.StarterPackViewBasic) -> CopilotEntity {
    let uri = starterPack.uri.uriString()
    let creatorHandle = starterPack.creator.handle.description
    var name = "Starter Pack"
    var description: String?
    if let pack = starterPack.record.decoded(AppBskyGraphStarterpack.self) {
      name = sanitized(pack.name, limit: 80) ?? name
      description = sanitized(pack.description, limit: 240)
    }
    let labels = deduplicatedLabels(
      Self.extractModerationLabels(starterPack.labels) + Self.extractModerationLabels(starterPack.creator.labels)
    )
    let entity = CopilotEntity(
      id: uri,
      kind: .starterPack,
      cid: starterPack.cid.string,
      title: name,
      subtitle: "by @\(creatorHandle)",
      summary: description,
      avatarURL: starterPack.creator.avatar.flatMap { URL(string: $0.uriString()) },
      authorDID: starterPack.creator.did.didString(),
      authorHandle: creatorHandle,
      metrics: .init(memberCount: starterPack.listItemCount),
      moderationLabels: labels.isEmpty ? nil : labels
    )
    return store(entity)
  }

  /// Seeds verified entities from the attached `CopilotContext` before generation begins.
  func seed(from context: CopilotContext) {
    switch context {
    case .post(let uri, let cid, let authorDID, let text, let evidence):
      let ref = postRefs.ref(for: uri)
      let handle = evidence?.selectedPost.authorHandle
      let name = evidence?.selectedPost.authorName ?? handle.map { "@\($0)" } ?? "Post"
      _ = store(CopilotEntity(
        id: uri,
        kind: .post,
        ref: ref,
        cid: cid,
        title: name,
        subtitle: handle.map { "@\($0)" },
        summary: sanitized(text, limit: 240),
        avatarURL: evidence?.selectedPost.authorAvatarURL,
        authorDID: authorDID,
        authorHandle: handle
      ), assignedRef: ref)
      if let handle, !authorDID.isEmpty {
        _ = store(CopilotEntity(
          id: authorDID,
          kind: .profile,
          title: evidence?.selectedPost.authorName ?? "@\(handle)",
          subtitle: "@\(handle)",
          avatarURL: evidence?.selectedPost.authorAvatarURL,
          authorDID: authorDID,
          authorHandle: handle
        ))
      }
    case .profile(let did, let handle, let displayName):
      _ = store(CopilotEntity(
        id: did,
        kind: .profile,
        title: sanitized(displayName, limit: 80) ?? "@\(handle)",
        subtitle: "@\(handle)",
        authorDID: did,
        authorHandle: handle
      ))
    case .feed(let uri?, let name) where !uri.isEmpty:
      _ = store(CopilotEntity(id: uri, kind: .feed, title: sanitized(name, limit: 80) ?? "Feed"))
    case .list(let uri, let name, let description):
      _ = store(CopilotEntity(
        id: uri,
        kind: .list,
        title: sanitized(name, limit: 80) ?? "List",
        summary: sanitized(description, limit: 240),
        viewerState: .init(isCuratedList: true)
      ))
    case .starterPack(let uri, let name, let creatorHandle):
      _ = store(CopilotEntity(
        id: uri,
        kind: .starterPack,
        title: sanitized(name, limit: 80) ?? "Starter Pack",
        subtitle: creatorHandle.map { "by @\($0)" },
        authorHandle: creatorHandle
      ))
    default:
      break
    }
  }

  /// Seeds verified entities retained from earlier turns in the same conversation.
  func seed(fromHistory turns: [CopilotStoredTurn]) {
    for turn in turns {
      seed(entities: turn.entities ?? [])
    }
  }

  /// Seeds verified Petrel entities (e.g., from conversation history or a PCC safety-fallback handoff).
  func seed(entities: [CopilotEntity]) {
    for entity in entities {
      if entity.kind == .list, entity.viewerState?.isCuratedList != true { continue }
      var sanitized = entity
      if sanitized.moderationLabels?.isEmpty == false {
        sanitized.thumbnailURL = nil
      }
      let assignedRef: String? = sanitized.kind == .post ? postRefs.ref(for: sanitized.id) : nil
      _ = store(sanitized, assignedRef: assignedRef)
    }
  }

  // MARK: - Queries

  func entity(forRef ref: String) -> CopilotEntity? {
    let key = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return state.withLock { state in
      guard let id = state.byRef[key] else { return nil }
      return state.byID[id]
    }
  }

  func entity(forID id: String) -> CopilotEntity? {
    let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
    return state.withLock { $0.byID[trimmed] }
  }

  func uri(forRef ref: String) -> String? {
    let key = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let entity = entity(forRef: key) {
      return entity.id
    }
    return postRefs.uri(for: key)
  }

  func allEntities() -> [CopilotEntity] {
    state.withLock { state in
      state.order.compactMap { state.byID[$0] }
    }
  }

  /// 4K fallback collector: selects verified entities referenced in the final answer text
  /// (by canonical URI or `@handle`) that were not already emitted as inline cards.
  func referencedEntities(in text: String, excluding excludedIDs: Set<String>, limit: Int) -> [CopilotEntity] {
    guard limit > 0, !text.isEmpty else { return [] }
    let lowered = text.lowercased()
    let snapshot = allEntities()
    var result: [CopilotEntity] = []
    for entity in snapshot {
      guard result.count < limit else { break }
      guard !excludedIDs.contains(entity.id) else { continue }
      let matchesID = lowered.contains(entity.id.lowercased())
      let matchesHandle: Bool
      if entity.kind == .profile, let handle = entity.authorHandle, !handle.isEmpty {
        matchesHandle = lowered.contains("@\(handle.lowercased())")
      } else {
        matchesHandle = false
      }
      if matchesID || matchesHandle {
        result.append(entity)
      }
    }
    return result
  }

  /// Expands any turn-local short refs (`pN`, `uN`, `fN`, `lN`, `spN`) appearing as JSON string values.
  func expandJSON(_ text: String) -> String {
    var result = ""
    var string: String?
    var escaped = false
    for character in text {
      guard var value = string else {
        if character == "\"" { string = "" } else { result.append(character) }
        continue
      }
      if escaped {
        value.append(character)
        escaped = false
      } else if character == "\\" {
        value.append(character)
        escaped = true
      } else if character == "\"" {
        let expanded = Self.isEntityRefShaped(value) ? (uri(forRef: value) ?? value) : value
        result += "\"" + expanded + "\""
        string = nil
        continue
      } else {
        value.append(character)
      }
      string = value
    }
    if let value = string { result += "\"" + value }
    return result
  }

  static func isEntityRefShaped(_ value: String) -> Bool {
    let lowered = value.lowercased()
    if lowered.hasPrefix("sp") {
      let digits = lowered.dropFirst(2)
      return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }
    guard lowered.count >= 2, let first = lowered.first, "pufl".contains(first) else { return false }
    return lowered.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
  }

  static func extractModerationLabels(_ labels: [ComAtprotoLabelDefs.Label]?) -> [CopilotModerationLabel] {
    guard let labels, !labels.isEmpty else { return [] }
    return labels.compactMap { label in
      guard label.neg != true else { return nil }
      return CopilotModerationLabel(src: label.src.didString(), val: label.val)
    }
  }

  // MARK: - Private Storage & Helpers

  private func store(
    _ incoming: CopilotEntity,
    assignedRef: String? = nil,
    forceThumbnailUpdate: Bool = false
  ) -> CopilotEntity {
    state.withLock { state in
      if var existing = state.byID[incoming.id] {
        // Merge richer fields (e.g. ProfileViewDetailed over ProfileViewBasic) while keeping stable ref.
        if existing.cid == nil { existing.cid = incoming.cid }
        if existing.summary == nil { existing.summary = incoming.summary }
        if existing.avatarURL == nil { existing.avatarURL = incoming.avatarURL }
        if existing.metrics == nil { existing.metrics = incoming.metrics }
        if existing.viewerState == nil { existing.viewerState = incoming.viewerState }

        // Deduplicate-union moderation labels; never drop new labels on merge.
        let mergedLabels = deduplicatedLabels(
          (existing.moderationLabels ?? []) + (incoming.moderationLabels ?? [])
        )
        existing.moderationLabels = mergedLabels.isEmpty ? nil : mergedLabels

        // Fail closed on thumbnails: any non-empty moderation labels or a fresh PostView
        // evaluation that concealed media clears any previously stored thumbnailURL.
        if !mergedLabels.isEmpty {
          existing.thumbnailURL = nil
        } else if forceThumbnailUpdate {
          existing.thumbnailURL = incoming.thumbnailURL
        } else if existing.thumbnailURL == nil {
          existing.thumbnailURL = incoming.thumbnailURL
        }

        if let incomingTitle = sanitized(incoming.title, limit: 80),
           existing.title.hasPrefix("@") || existing.title == "Post" {
          existing.title = incomingTitle
        }
        state.byID[incoming.id] = existing
        return existing
      }

      let ref: String
      if let assignedRef {
        ref = assignedRef
      } else {
        switch incoming.kind {
        case .post:
          ref = postRefs.ref(for: incoming.id)
        case .profile:
          state.profileCount += 1
          ref = "u\(state.profileCount)"
        case .feed:
          state.feedCount += 1
          ref = "f\(state.feedCount)"
        case .list:
          state.listCount += 1
          ref = "l\(state.listCount)"
        case .starterPack:
          state.starterPackCount += 1
          ref = "sp\(state.starterPackCount)"
        }
      }

      var entity = incoming
      if entity.moderationLabels?.isEmpty == false {
        entity.thumbnailURL = nil
      }
      entity.ref = ref
      state.byID[entity.id] = entity
      state.byRef[ref.lowercased()] = entity.id
      state.order.append(entity.id)
      return entity
    }
  }

  private func sanitized(_ text: String?, limit: Int) -> String? {
    guard let raw = text else { return nil }
    let collapsed = raw
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !collapsed.isEmpty else { return nil }
    if collapsed.count <= limit { return collapsed }
    let idx = collapsed.index(collapsed.startIndex, offsetBy: limit)
    return collapsed[..<idx].trimmingCharacters(in: .whitespaces) + "…"
  }

  private func deduplicatedLabels(_ labels: [CopilotModerationLabel]) -> [CopilotModerationLabel] {
    var seen = Set<CopilotModerationLabel>()
    return labels.filter { seen.insert($0).inserted }
  }

  private static func firstThumbnailURL(from embed: AppBskyFeedDefs.PostViewEmbedUnion?) -> URL? {
    guard let embed else { return nil }
    switch embed {
    case .appBskyEmbedImagesView(let images):
      return images.images.first.flatMap { URL(string: $0.thumb.uriString()) }
    case .appBskyEmbedGalleryView(let gallery):
      for item in gallery.items {
        if case .appBskyEmbedGalleryViewImage(let image) = item {
          return URL(string: image.thumbnail.uriString())
        }
      }
      return nil
    case .appBskyEmbedVideoView(let video):
      return video.thumbnail.flatMap { URL(string: $0.uriString()) }
    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      switch recordWithMedia.media {
      case .appBskyEmbedImagesView(let images):
        return images.images.first.flatMap { URL(string: $0.thumb.uriString()) }
      case .appBskyEmbedGalleryView(let gallery):
        for item in gallery.items {
          if case .appBskyEmbedGalleryViewImage(let image) = item {
            return URL(string: image.thumbnail.uriString())
          }
        }
        return nil
      case .appBskyEmbedVideoView(let video):
        return video.thumbnail.flatMap { URL(string: $0.uriString()) }
      default:
        return nil
      }
    default:
      return nil
    }
  }
}
