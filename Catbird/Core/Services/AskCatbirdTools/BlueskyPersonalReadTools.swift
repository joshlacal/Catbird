import Foundation
import Petrel

/// Errors specific to personal read tools that should not expand `BlueskyAgentError`'s exhaustive switch surface.
enum AskCatbirdPersonalToolError: LocalizedError, Equatable, Sendable {
  case rateLimited

  var errorDescription: String? {
    switch self {
    case .rateLimited:
      String(localized: "Bluesky rate limit reached. Try again shortly.", comment: "Error when Ask Catbird hits a Bluesky HTTP 429 rate limit.")
    }
  }
}

/// Strictly allowlisted, read-only projection of local account filter and feed preferences
/// for `get_my_filters_and_feeds`. Intentionally omits sensitive PII (`birthDate`, `email`,
/// `adultContentEnabled`, `nuxStates`) and never holds a reference to `AppState`.
struct AskCatbirdAccountFiltersSnapshot: Sendable, Equatable {
  struct MutedWordEntry: Sendable, Equatable {
    let value: String
    let targets: [String]
    let actorTarget: String?
    let expiresAt: Date?

    init(value: String, targets: [String], actorTarget: String? = nil, expiresAt: Date? = nil) {
      self.value = value
      self.targets = targets
      self.actorTarget = actorTarget
      self.expiresAt = expiresAt
    }
  }

  struct SmartFilterEntry: Sendable, Equatable {
    let name: String
    let rawText: String
    let isEnabled: Bool
    let featureEnabled: Bool

    init(name: String, rawText: String, isEnabled: Bool, featureEnabled: Bool) {
      self.name = name
      self.rawText = rawText
      self.isEnabled = isEnabled
      self.featureEnabled = featureEnabled
    }
  }

  let mutedWords: [MutedWordEntry]
  let pinnedFeeds: [String]
  let savedFeeds: [String]
  let hiddenPostCount: Int
  let contentLanguages: [String]
  let smartFilters: [SmartFilterEntry]

  init(
    mutedWords: [MutedWordEntry] = [],
    pinnedFeeds: [String] = [],
    savedFeeds: [String] = [],
    hiddenPostCount: Int = 0,
    contentLanguages: [String] = [],
    smartFilters: [SmartFilterEntry] = []
  ) {
    self.mutedWords = mutedWords
    self.pinnedFeeds = pinnedFeeds
    self.savedFeeds = savedFeeds
    self.hiddenPostCount = hiddenPostCount
    self.contentLanguages = contentLanguages
    self.smartFilters = smartFilters
  }

  /// Projects Catbird's local `Preferences` and `FeedFilterRule` values into the allowlisted snapshot.
  static func from(
    preferences: Preferences?,
    smartFilters: [FeedFilterRule],
    smartFiltersEnabled: Bool = IntelligenceFeatureFlags.smartFilterStructuralRulesEnabled
  ) -> Self {
    let words = (preferences?.mutedWords ?? []).map { word in
      MutedWordEntry(
        value: word.value,
        targets: word.targets,
        actorTarget: word.actorTarget,
        expiresAt: word.expiresAt
      )
    }
    let mappedFilters = smartFilters.map { rule in
      let displayName = rule.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
      return SmartFilterEntry(
        name: displayName.count <= 60 ? displayName : String(displayName.prefix(60)) + "…",
        rawText: rule.rawText,
        isEnabled: rule.isEnabled,
        featureEnabled: smartFiltersEnabled
      )
    }
    return Self(
      mutedWords: words,
      pinnedFeeds: preferences?.pinnedFeeds ?? [],
      savedFeeds: preferences?.savedFeeds ?? [],
      hiddenPostCount: preferences?.hiddenPosts.count ?? 0,
      contentLanguages: preferences?.contentLanguages ?? [],
      smartFilters: mappedFilters
    )
  }
}

#if canImport(FoundationModels)
import FoundationModels

// MARK: - List & Starter Pack Identifier Parsing

extension AskCatbirdIdentifiers {
  /// An `at://` list URI or `https://bsky.app/profile/<actor>/lists/<rkey>` link.
  static func list(_ input: String) throws -> ATProtocolURI {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    var candidate = trimmed
    if let link = URLComponents(string: trimmed),
       link.scheme?.lowercased() == "https",
       link.host?.lowercased() == "bsky.app",
       link.user == nil, link.password == nil, link.port == nil {
      let parts = link.path.split(separator: "/", omittingEmptySubsequences: true)
      guard parts.count == 4, parts[0] == "profile", parts[2] == "lists" else {
        throw BlueskyAgentError.invalidThreadURI(input)
      }
      candidate = "at://\(parts[1])/app.bsky.graph.list/\(parts[3])"
    }
    guard candidate.range(
      of: #"^at://[^/\s?#]+/app\.bsky\.graph\.list/[^/\s?#]+$"#,
      options: .regularExpression
    ) != nil,
    let uri = try? ATProtocolURI(uriString: candidate) else {
      throw BlueskyAgentError.invalidThreadURI(input)
    }
    return uri
  }

  /// An `at://` starter pack URI or canonical `https://bsky.app/starter-pack/<actor>/<rkey>` link.
  static func starterPack(_ input: String) throws -> ATProtocolURI {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    var candidate = trimmed
    if let link = URLComponents(string: trimmed),
       link.scheme?.lowercased() == "https",
       link.host?.lowercased() == "bsky.app",
       link.user == nil, link.password == nil, link.port == nil {
      let parts = link.path.split(separator: "/", omittingEmptySubsequences: true)
      guard parts.count == 3, parts[0] == "starter-pack" else {
        throw BlueskyAgentError.invalidThreadURI(input)
      }
      candidate = "at://\(parts[1])/app.bsky.graph.starterpack/\(parts[2])"
    }
    guard candidate.range(
      of: #"^at://[^/\s?#]+/app\.bsky\.graph\.starterpack/[^/\s?#]+$"#,
      options: .regularExpression
    ) != nil,
    let uri = try? ATProtocolURI(uriString: candidate) else {
      throw BlueskyAgentError.invalidThreadURI(input)
    }
    return uri
  }
}

// MARK: - Pure Filtering & Formatting Helpers

@available(iOS 26.0, macOS 26.0, *)
enum AskCatbirdPersonalToolSupport {
  static func isMutedOrBlocked(_ author: AppBskyActorDefs.ProfileViewBasic) -> Bool {
    guard let viewer = author.viewer else { return false }
    return viewer.muted == true || viewer.blocking != nil || viewer.blockedBy == true
  }

  static func isMutedOrBlocked(_ author: AppBskyActorDefs.ProfileView) -> Bool {
    guard let viewer = author.viewer else { return false }
    return viewer.muted == true || viewer.blocking != nil || viewer.blockedBy == true
  }

  static func isCuratedList(_ list: AppBskyGraphDefs.ListView) -> Bool {
    list.purpose == .appbskygraphdefscuratelist
  }

  static func filterCuratedLists(_ lists: [AppBskyGraphDefs.ListView]) -> [AppBskyGraphDefs.ListView] {
    lists.filter(isCuratedList)
  }

  static func filterVisiblePosts(_ posts: [AppBskyFeedDefs.PostView]) -> [AppBskyFeedDefs.PostView] {
    posts.filter { !isMutedOrBlocked($0.author) }
  }

  static func filterTimelineItems(
    _ items: [AppBskyFeedDefs.FeedViewPost],
    filter: String?
  ) -> [AppBskyFeedDefs.FeedViewPost] {
    let visible = items.filter { item in
      guard !isMutedOrBlocked(item.post.author) else { return false }
      if case .appBskyFeedDefsReasonRepost(let repost) = item.reason,
         isMutedOrBlocked(repost.by) {
        return false
      }
      return true
    }
    switch filter {
    case "original_only":
      return visible.filter { item in
        if item.reply != nil { return false }
        if case .appBskyFeedDefsReasonRepost = item.reason { return false }
        return true
      }
    case "replies_only":
      return visible.filter { $0.reply != nil }
    default:
      return visible
    }
  }

  static func notificationReasons(for category: String?) -> [String]? {
    switch category {
    case "mentions_and_replies":
      return ["mention", "reply"]
    case "quotes":
      return ["quote"]
    case "follows":
      return ["follow"]
    case "likes_and_reposts":
      return ["like", "repost", "like-via-repost", "repost-via-repost"]
    default:
      return nil
    }
  }

  static func sourceJSONObject(_ object: [String: Any]) -> String {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys, .withoutEscapingSlashes]
          ) else {
      return #"{"status":"unavailable"}"#
    }
    return String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: "<", with: #"\u003C"#)
      .replacingOccurrences(of: ">", with: #"\u003E"#)
  }

  static func formatNotifications(
    _ notifications: [AppBskyNotificationListNotifications.Notification],
    unreadOnly: Bool,
    limit: Int,
    refs: AskCatbirdPostRefs?,
    entityRegistry: AskCatbirdEntityRegistry? = nil
  ) -> (text: String, count: Int, sources: [CopilotSource]) {
    let visible = notifications.filter { item in
      !isMutedOrBlocked(item.author) && (!unreadOnly || !item.isRead)
    }
    let slice = Array(visible.prefix(max(1, limit)))
    let unreadCount = visible.filter { !$0.isRead }.count

    var rows: [[String: Any]] = []
    var sources: [CopilotSource] = []
    for item in slice {
      let handle = item.author.handle.description
      let authorEntity = entityRegistry?.register(profile: item.author)
      var row: [String: Any] = [
        "reason": item.reason,
        "isRead": item.isRead,
        "age": ToolFormatter.formatTimestamp(item.indexedAt.date),
        "authorHandle": "@\(handle)",
        "authorDID": item.author.did.didString()
      ]
      if let authorRef = authorEntity?.ref { row["authorRef"] = authorRef }
      if let displayName = item.author.displayName, !displayName.isEmpty {
        row["authorName"] = ToolFormatter.sanitize(displayName, limit: 80)
      }
      if case .knownType(let record) = item.record, let post = record as? AppBskyFeedPost {
        let snippet = ToolFormatter.sanitize(post.text, limit: 240)
        if !snippet.isEmpty { row["text"] = snippet }
        let postURI = item.uri.uriString()
        row["postId"] = refs?.ref(for: postURI) ?? postURI
        sources.append(CopilotSource(label: "@\(handle): \(ToolFormatter.sanitize(post.text, limit: 80))", uri: postURI))
      } else {
        sources.append(CopilotSource(label: "Profile: @\(handle)", uri: item.author.did.didString()))
      }
      if let subject = item.reasonSubject?.uriString() {
        row["subjectId"] = refs?.ref(for: subject) ?? subject
      }
      rows.append(row)
    }

    let payload: [String: Any] = [
      "notifications": rows,
      "unreadCount": unreadCount,
      "totalReturned": rows.count,
      "coverage": "Read-only notification snapshot; read cursors were not modified. Muted and blocked accounts are omitted."
    ]
    return (sourceJSONObject(payload), rows.count, deduplicatedSources(sources))
  }

  static func filterBookmarks(
    _ bookmarks: [AppBskyBookmarkDefs.BookmarkView],
    query: String?,
    limit: Int
  ) -> (posts: [AppBskyFeedDefs.PostView], unavailableCount: Int) {
    var available: [AppBskyFeedDefs.PostView] = []
    var unavailableCount = 0
    for bookmark in bookmarks {
      switch bookmark.item {
      case .appBskyFeedDefsPostView(let post):
        if isMutedOrBlocked(post.author) {
          unavailableCount += 1
        } else {
          available.append(post)
        }
      case .appBskyFeedDefsBlockedPost, .appBskyFeedDefsNotFoundPost, .unexpected:
        unavailableCount += 1
      }
    }

    let filtered: [AppBskyFeedDefs.PostView]
    if let needle = foldedQuery(query) {
      filtered = available.filter { matchesQuery($0, foldedNeedle: needle) }
    } else {
      filtered = available
    }
    return (Array(filtered.prefix(max(1, limit))), unavailableCount)
  }

  static func filterLikedPosts(
    _ items: [AppBskyFeedDefs.FeedViewPost],
    query: String?,
    limit: Int
  ) -> [AppBskyFeedDefs.PostView] {
    let visible = filterVisiblePosts(items.map(\.post))
    let filtered: [AppBskyFeedDefs.PostView]
    if let needle = foldedQuery(query) {
      filtered = visible.filter { matchesQuery($0, foldedNeedle: needle) }
    } else {
      filtered = visible
    }
    return Array(filtered.prefix(max(1, limit)))
  }

  static func formatCuratedLists(
    _ lists: [AppBskyGraphDefs.ListView],
    accountDID: String,
    limit: Int,
    entityRegistry: AskCatbirdEntityRegistry? = nil
  ) throws -> (text: String, count: Int, sources: [CopilotSource]) {
    let curated = filterCuratedLists(lists)
    let excludedCount = lists.count - curated.count
    let slice = Array(curated.prefix(max(1, limit)))
    var rows: [[String: Any]] = []
    var sources: [CopilotSource] = []

    for list in slice {
      let uri = list.uri.uriString()
      let creatorHandle = list.creator.handle.description
      let entity = entityRegistry?.register(list: list)
      var row: [String: Any] = [
        "id": uri,
        "name": ToolFormatter.sanitize(list.name, limit: 80),
        "creator": "@\(creatorHandle)",
        "isOwnedByViewer": list.creator.did.didString() == accountDID
      ]
      if let ref = entity?.ref { row["ref"] = ref }
      if let count = list.listItemCount { row["memberCount"] = count }
      if let desc = list.description, !desc.isEmpty {
        row["description"] = ToolFormatter.sanitize(desc, limit: 160)
      }
      rows.append(row)
      sources.append(CopilotSource(label: "List: \(ToolFormatter.sanitize(list.name, limit: 80))", uri: uri))
    }

    let payload: [String: Any] = [
      "lists": rows,
      "excludedNonCuratedCount": excludedCount,
      "coverage": "Curated lists only (moderation and reference lists are excluded)."
    ]
    return (sourceJSONObject(payload), rows.count, deduplicatedSources(sources))
  }

  static func formatListMembers(
    _ output: AppBskyGraphGetList.Output,
    limit: Int,
    entityRegistry: AskCatbirdEntityRegistry? = nil
  ) throws -> (text: String, count: Int, sources: [CopilotSource]) {
    guard isCuratedList(output.list) else {
      throw BlueskyAgentError.emptyResult("list (moderation and reference lists are excluded from Ask Catbird)")
    }
    let listEntity = entityRegistry?.register(list: output.list)
    let listURI = output.list.uri.uriString()
    let visibleItems = output.items.filter { !isMutedOrBlocked($0.subject) }
    let slice = Array(visibleItems.prefix(max(1, limit)))
    var sources: [CopilotSource] = [
      CopilotSource(label: "List: \(ToolFormatter.sanitize(output.list.name, limit: 80))", uri: listURI)
    ]

    var members: [[String: Any]] = []
    for item in slice {
      let profile = item.subject
      let handle = profile.handle.description
      let memberEntity = entityRegistry?.register(profile: profile)
      var entry: [String: Any] = [
        "did": profile.did.didString(),
        "handle": "@\(handle)"
      ]
      if let ref = memberEntity?.ref { entry["ref"] = ref }
      if let name = profile.displayName, !name.isEmpty {
        entry["displayName"] = ToolFormatter.sanitize(name, limit: 80)
      }
      if let bio = profile.description, !bio.isEmpty {
        entry["bio"] = ToolFormatter.sanitize(bio, limit: 120)
      }
      if let viewer = profile.viewer {
        entry["following"] = viewer.following != nil
        entry["followedBy"] = viewer.followedBy != nil
      }
      members.append(entry)
      sources.append(CopilotSource(label: "Profile: @\(handle)", uri: profile.did.didString()))
    }

    var listHeader: [String: Any] = [
      "uri": listURI,
      "name": ToolFormatter.sanitize(output.list.name, limit: 80),
      "creator": "@\(output.list.creator.handle.description)"
    ]
    if let ref = listEntity?.ref { listHeader["ref"] = ref }
    if let count = output.list.listItemCount { listHeader["memberCount"] = count }
    if let desc = output.list.description, !desc.isEmpty {
      listHeader["description"] = ToolFormatter.sanitize(desc, limit: 200)
    }

    let payload: [String: Any] = [
      "list": listHeader,
      "members": members,
      "coverage": "Curated list members snapshot; muted and blocked accounts are omitted."
    ]
    return (sourceJSONObject(payload), members.count, deduplicatedSources(sources))
  }

  static func formatStarterPack(
    _ pack: AppBskyGraphDefs.StarterPackView,
    entityRegistry: AskCatbirdEntityRegistry? = nil
  ) -> (text: String, count: Int, sources: [CopilotSource]) {
    let packEntity = entityRegistry?.register(starterPack: pack)
    let uri = pack.uri.uriString()
    let creatorHandle = pack.creator.handle.description
    var name = "Starter Pack"
    var description: String?
    var listURI: String?

    if case .knownType(let record) = pack.record,
       let starterRecord = record as? AppBskyGraphStarterpack {
      name = ToolFormatter.sanitize(starterRecord.name, limit: 80)
      if let desc = starterRecord.description, !desc.isEmpty {
        description = ToolFormatter.sanitize(desc, limit: 240)
      }
      listURI = starterRecord.list.uriString()
    }

    var sources: [CopilotSource] = [
      CopilotSource(label: "Starter Pack: \(name)", uri: uri)
    ]

    let sampleMembers: [[String: Any]] = (pack.listItemsSample ?? [])
      .filter { !isMutedOrBlocked($0.subject) }
      .prefix(12)
      .map { item in
        let profile = item.subject
        let handle = profile.handle.description
        let memberEntity = entityRegistry?.register(profile: profile)
        sources.append(CopilotSource(label: "Profile: @\(handle)", uri: profile.did.didString()))
        var entry: [String: Any] = [
          "did": profile.did.didString(),
          "handle": "@\(handle)"
        ]
        if let ref = memberEntity?.ref { entry["ref"] = ref }
        if let displayName = profile.displayName, !displayName.isEmpty {
          entry["displayName"] = ToolFormatter.sanitize(displayName, limit: 80)
        }
        if let bio = profile.description, !bio.isEmpty {
          entry["bio"] = ToolFormatter.sanitize(bio, limit: 120)
        }
        return entry
      }

    let feedEntries: [[String: Any]] = (pack.feeds ?? []).prefix(8).map { feed in
      let feedURI = feed.uri.uriString()
      let feedEntity = entityRegistry?.register(feed: feed)
      sources.append(CopilotSource(label: "Feed: \(feed.displayName)", uri: feedURI))
      var entry: [String: Any] = [
        "uri": feedURI,
        "name": ToolFormatter.sanitize(feed.displayName, limit: 80),
        "creator": "@\(feed.creator.handle.description)"
      ]
      if let ref = feedEntity?.ref { entry["ref"] = ref }
      if let likes = feed.likeCount { entry["likeCount"] = likes }
      return entry
    }

    var payload: [String: Any] = [
      "uri": uri,
      "name": name,
      "creator": "@\(creatorHandle)",
      "sampleMembers": sampleMembers,
      "feeds": feedEntries
    ]
    if let ref = packEntity?.ref { payload["ref"] = ref }
    if let description { payload["description"] = description }
    if let listURI { payload["listURI"] = listURI }
    if let weekCount = pack.joinedWeekCount { payload["joinedWeekCount"] = weekCount }
    if let allTime = pack.joinedAllTimeCount { payload["joinedAllTimeCount"] = allTime }

    return (sourceJSONObject(payload), sampleMembers.count, deduplicatedSources(sources))
  }

  static func formatStarterPackList(
    _ packs: [AppBskyGraphDefs.StarterPackViewBasic],
    limit: Int,
    entityRegistry: AskCatbirdEntityRegistry? = nil
  ) -> (text: String, count: Int, sources: [CopilotSource]) {
    let slice = Array(packs.prefix(max(1, limit)))
    var rows: [[String: Any]] = []
    var sources: [CopilotSource] = []

    for pack in slice {
      let packEntity = entityRegistry?.register(starterPack: pack)
      let uri = pack.uri.uriString()
      var name = "Starter Pack"
      var description: String?
      if case .knownType(let record) = pack.record,
         let starterRecord = record as? AppBskyGraphStarterpack {
        name = ToolFormatter.sanitize(starterRecord.name, limit: 80)
        if let desc = starterRecord.description, !desc.isEmpty {
          description = ToolFormatter.sanitize(desc, limit: 160)
        }
      }
      var row: [String: Any] = [
        "uri": uri,
        "name": name,
        "creator": "@\(pack.creator.handle.description)"
      ]
      if let ref = packEntity?.ref { row["ref"] = ref }
      if let description { row["description"] = description }
      if let itemCount = pack.listItemCount { row["memberCount"] = itemCount }
      if let allTime = pack.joinedAllTimeCount { row["joinedAllTimeCount"] = allTime }
      rows.append(row)
      sources.append(CopilotSource(label: "Starter Pack: \(name)", uri: uri))
    }

    let payload: [String: Any] = ["starterPacks": rows]
    return (sourceJSONObject(payload), rows.count, deduplicatedSources(sources))
  }

  static func formatSocialGraph(
    subject: AppBskyActorDefs.ProfileView,
    profiles: [AppBskyActorDefs.ProfileView],
    mode: String,
    limit: Int,
    entityRegistry: AskCatbirdEntityRegistry? = nil
  ) -> (text: String, count: Int, sources: [CopilotSource]) {
    _ = entityRegistry?.register(profile: subject)
    let visible = profiles.filter { !isMutedOrBlocked($0) }
    let slice = Array(visible.prefix(max(1, limit)))
    var sources: [CopilotSource] = []
    var rows: [[String: Any]] = []

    for profile in slice {
      let handle = profile.handle.description
      let entity = entityRegistry?.register(profile: profile)
      var row: [String: Any] = [
        "did": profile.did.didString(),
        "handle": "@\(handle)"
      ]
      if let ref = entity?.ref { row["ref"] = ref }
      if let name = profile.displayName, !name.isEmpty {
        row["displayName"] = ToolFormatter.sanitize(name, limit: 80)
      }
      if let bio = profile.description, !bio.isEmpty {
        row["bio"] = ToolFormatter.sanitize(bio, limit: 120)
      }
      if let viewer = profile.viewer {
        row["following"] = viewer.following != nil
        row["followedBy"] = viewer.followedBy != nil
      }
      rows.append(row)
      sources.append(CopilotSource(label: "Profile: @\(handle)", uri: profile.did.didString()))
    }

    let payload: [String: Any] = [
      "mode": mode,
      "subject": [
        "did": subject.did.didString(),
        "handle": "@\(subject.handle.description)"
      ],
      "profiles": rows
    ]
    return (sourceJSONObject(payload), rows.count, deduplicatedSources(sources))
  }

  static func formatFiltersSnapshot(
    _ snapshot: AskCatbirdAccountFiltersSnapshot,
    section: String?
  ) -> String {
    let normalized = section ?? "all"
    let iso = ISO8601DateFormatter()
    var payload: [String: Any] = [
      "section": normalized,
      "coverage": "Allowlisted local preferences snapshot only."
    ]

    if normalized == "all" || normalized == "muted_words" {
      payload["mutedWords"] = snapshot.mutedWords.map { entry -> [String: Any] in
        var dict: [String: Any] = [
          "value": entry.value,
          "targets": entry.targets
        ]
        if let actorTarget = entry.actorTarget { dict["actorTarget"] = actorTarget }
        if let expiresAt = entry.expiresAt { dict["expiresAt"] = iso.string(from: expiresAt) }
        return dict
      }
      payload["hiddenPostCount"] = snapshot.hiddenPostCount
      payload["contentLanguages"] = snapshot.contentLanguages
    }

    if normalized == "all" || normalized == "feeds" {
      payload["pinnedFeeds"] = snapshot.pinnedFeeds
      payload["savedFeeds"] = snapshot.savedFeeds
    }

    if normalized == "all" || normalized == "smart_filters" {
      payload["smartFilters"] = snapshot.smartFilters.map { filter -> [String: Any] in
        [
          "name": filter.name,
          "rawText": filter.rawText,
          "isEnabled": filter.isEnabled,
          "featureEnabled": filter.featureEnabled
        ]
      }
    }

    return sourceJSONObject(payload)
  }

  // MARK: - Private Search Matching Helpers

  private static func foldedQuery(_ query: String?) -> String? {
    guard let raw = query?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    return raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }

  private static func matchesQuery(_ post: AppBskyFeedDefs.PostView, foldedNeedle: String) -> Bool {
    var parts: [String] = [post.author.handle.description]
    if let name = post.author.displayName { parts.append(name) }
    let snapshot = CopilotPostEvidenceBuilder.build(post)
    if let text = snapshot.selectedPost.text { parts.append(text) }
    for media in snapshot.selectedPost.media {
      if let alt = media.altText { parts.append(alt) }
      if let title = media.title { parts.append(title) }
      if let desc = media.description { parts.append(desc) }
      if let uri = media.uri { parts.append(uri) }
    }
    for quoted in snapshot.quotedPosts {
      if let handle = quoted.authorHandle { parts.append(handle) }
      if let text = quoted.text { parts.append(text) }
    }
    let haystack = parts.joined(separator: " ")
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    return haystack.contains(foldedNeedle)
  }

  private static func deduplicatedSources(_ sources: [CopilotSource]) -> [CopilotSource] {
    var seen = Set<String>()
    return sources.filter { source in
      guard let uri = source.uri else { return true }
      return seen.insert(uri).inserted
    }
  }
}

// MARK: - ToolContext Helpers for Personal Tools

@available(iOS 26.0, macOS 26.0, *)
private extension ToolContext {
  func tieredItemLimit(_ requested: Int?, compact: Int, medium: Int, extended: Int) -> Int {
    let ceiling: Int
    if maximumResultTokens >= 1_024 {
      ceiling = extended
    } else if maximumResultTokens >= 600 {
      ceiling = medium
    } else {
      ceiling = compact
    }
    return min(max(requested ?? ceiling, 1), ceiling)
  }

  func checkHTTPStatus(_ code: Int, resource: String) throws {
    if code == 429 {
      throw AskCatbirdPersonalToolError.rateLimited
    }
    guard (200...299).contains(code) else {
      throw BlueskyAgentError.emptyResult("\(resource) (status \(code))")
    }
  }

  func recordSources(_ sources: [CopilotSource]) async {
    for source in sources {
      await recordSource(label: source.label, uri: source.uri)
    }
  }

  func personalPostResult(_ posts: [AppBskyFeedDefs.PostView], header: String? = nil) async -> String {
    for post in posts {
      _ = entityRegistry?.register(post: post)
      await recordSource(label: ToolFormatter.sourceLabel(post: post), uri: post.uri.uriString())
    }
    let body = AskCatbirdToolPostFormatter.list(posts, refs: postRefs)
    return header.map { "\($0)\n\(body)" } ?? body
  }
}

// MARK: - 1. Following Timeline

@available(iOS 26.0, macOS 26.0, *)
struct FollowingTimelineTool: Tool {
  typealias Output = String

  let name = "get_following_timeline"
  let description = "Reads recent posts from the signed-in account's Following timeline."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Maximum posts to return.", .range(1...20))
    let limit: Int?

    @Guide(description: "Filter timeline items.", .anyOf(["all", "original_only", "replies_only"]))
    let filter: String?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Reading your timeline…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let limit = context.tieredItemLimit(arguments.limit, compact: 8, medium: 12, extended: 20)
    let params = AppBskyFeedGetTimeline.Parameters(algorithm: nil, limit: limit, cursor: nil, since: nil)
    let (code, output) = try await context.client.app.bsky.feed.getTimeline(input: params)
    try context.checkHTTPStatus(code, resource: "following timeline")
    guard let feed = output?.feed else {
      throw BlueskyAgentError.emptyResult("following timeline")
    }
    let filtered = AskCatbirdPersonalToolSupport.filterTimelineItems(feed, filter: arguments.filter)
    let slice = Array(filtered.prefix(limit))
    guard !slice.isEmpty else {
      return ToolContext.ToolReadOutcome(
        AskCatbirdPersonalToolSupport.sourceJSONObject(["posts": [], "coverage": "No visible posts matched this timeline request."]),
        completedLabel: "Checked your timeline",
        itemCount: 0
      )
    }
    let reposts = slice.filter {
      if case .appBskyFeedDefsReasonRepost = $0.reason { return true }
      return false
    }.count
    let header = reposts > 0 ? "\(reposts) of these are reposts." : nil
    let count = slice.count
    return ToolContext.ToolReadOutcome(
      await context.personalPostResult(slice.map(\.post), header: header),
      completedLabel: "Read \(count) timeline \(count == 1 ? "post" : "posts")",
      itemCount: count
    )
  }
}

// MARK: - 2. Notifications (Strictly Read-Only; Never Calls updateSeen)

@available(iOS 26.0, macOS 26.0, *)
struct NotificationsTool: Tool {
  typealias Output = String

  let name = "get_notifications"
  let description = "Reads recent Bluesky notifications and mentions for the signed-in account without marking them read."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Notification category filter.", .anyOf(["all", "mentions_and_replies", "quotes", "follows", "likes_and_reposts"]))
    let category: String?

    @Guide(description: "If true, include only unread notifications.")
    let unreadOnly: Bool?

    @Guide(description: "Maximum notifications to return.", .range(1...25))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Checking your notifications…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let limit = context.tieredItemLimit(arguments.limit, compact: 10, medium: 15, extended: 25)
    let reasons = AskCatbirdPersonalToolSupport.notificationReasons(for: arguments.category)
    let params = AppBskyNotificationListNotifications.Parameters(
      reasons: reasons,
      limit: limit,
      priority: nil,
      cursor: nil,
      seenAt: nil
    )
    let (code, output) = try await context.client.app.bsky.notification.listNotifications(input: params)
    try context.checkHTTPStatus(code, resource: "notifications")
    let notifications = output?.notifications ?? []
    let formatted = AskCatbirdPersonalToolSupport.formatNotifications(
      notifications,
      unreadOnly: arguments.unreadOnly ?? false,
      limit: limit,
      refs: context.postRefs,
      entityRegistry: context.entityRegistry
    )
    await context.recordSources(formatted.sources)
    let count = formatted.count
    return ToolContext.ToolReadOutcome(
      formatted.text,
      completedLabel: count == 0
        ? "Checked notifications"
        : "Checked \(count) \(count == 1 ? "notification" : "notifications")",
      itemCount: count
    )
  }
}

// MARK: - 3. Bookmarks

@available(iOS 26.0, macOS 26.0, *)
struct BookmarksTool: Tool {
  typealias Output = String

  let name = "get_bookmarks"
  let description = "Reads the signed-in account's bookmarked posts, optionally filtering by keyword."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Optional keyword to filter bookmarked posts by author, text, alt text, link, or quoted post.")
    let query: String?

    @Guide(description: "Maximum bookmarked posts to return.", .range(1...20))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Searching your bookmarks…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let limit = context.tieredItemLimit(arguments.limit, compact: 8, medium: 12, extended: 20)
    let hasQuery = arguments.query?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    let fetchLimit = hasQuery ? 50 : limit
    let params = AppBskyBookmarkGetBookmarks.Parameters(limit: fetchLimit, cursor: nil)
    let (code, output) = try await context.client.app.bsky.bookmark.getBookmarks(input: params)
    try context.checkHTTPStatus(code, resource: "bookmarks")
    let bookmarks = output?.bookmarks ?? []
    let filtered = AskCatbirdPersonalToolSupport.filterBookmarks(
      bookmarks,
      query: arguments.query,
      limit: limit
    )
    if filtered.posts.isEmpty {
      let payload: [String: Any] = [
        "posts": [],
        "unavailableCount": filtered.unavailableCount,
        "coverage": hasQuery
          ? "Searched the most recent \(bookmarks.count) bookmarks; none matched."
          : "No available bookmarked posts found."
      ]
      return ToolContext.ToolReadOutcome(
        AskCatbirdPersonalToolSupport.sourceJSONObject(payload),
        completedLabel: "Checked your bookmarks",
        itemCount: 0
      )
    }
    let header: String? = filtered.unavailableCount > 0
      ? "\(filtered.unavailableCount) bookmarked post(s) are blocked, muted, or deleted and omitted."
      : nil
    let count = filtered.posts.count
    return ToolContext.ToolReadOutcome(
      await context.personalPostResult(filtered.posts, header: header),
      completedLabel: "Found \(count) bookmarked \(count == 1 ? "post" : "posts")",
      itemCount: count
    )
  }
}

// MARK: - 4. My Likes (Pinned Strictly to accountDID)

@available(iOS 26.0, macOS 26.0, *)
struct MyLikesTool: Tool {
  typealias Output = String

  let name = "get_my_likes"
  let description = "Reads posts liked by the signed-in account, optionally filtering by keyword."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Optional keyword to filter liked posts locally.")
    let query: String?

    @Guide(description: "Maximum liked posts to return.", .range(1...20))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Checking your liked posts…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  static func viewerActor(for accountDID: String) throws -> ATIdentifier {
    guard !accountDID.isEmpty, let actor = try? ATIdentifier(string: accountDID) else {
      throw BlueskyAgentError.missingClient
    }
    return actor
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let actor = try Self.viewerActor(for: context.accountDID)
    let limit = context.tieredItemLimit(arguments.limit, compact: 8, medium: 12, extended: 15)
    let hasQuery = arguments.query?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    let fetchLimit = hasQuery ? 50 : limit
    let params = AppBskyFeedGetActorLikes.Parameters(actor: actor, limit: fetchLimit, cursor: nil)
    let (code, output) = try await context.client.app.bsky.feed.getActorLikes(input: params)
    try context.checkHTTPStatus(code, resource: "liked posts")
    let feed = output?.feed ?? []
    let posts = AskCatbirdPersonalToolSupport.filterLikedPosts(feed, query: arguments.query, limit: limit)
    guard !posts.isEmpty else {
      return ToolContext.ToolReadOutcome(
        AskCatbirdPersonalToolSupport.sourceJSONObject(["posts": [], "coverage": "No matching liked posts found."]),
        completedLabel: "Checked your liked posts",
        itemCount: 0
      )
    }
    let count = posts.count
    return ToolContext.ToolReadOutcome(
      await context.personalPostResult(posts),
      completedLabel: "Found \(count) liked \(count == 1 ? "post" : "posts")",
      itemCount: count
    )
  }
}

// MARK: - 5. Curated Lists Only

@available(iOS 26.0, macOS 26.0, *)
struct ListsTool: Tool {
  typealias Output = String

  let name = "get_lists"
  let description = "Lists curated Bluesky lists for the signed-in account or another profile (excludes moderation lists)."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Optional handle or DID. Omit to list the signed-in account's own curated lists.")
    let actor: String?

    @Guide(description: "Maximum lists to return.", .range(1...15))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Loading curated lists…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let actor: ATIdentifier
    if let raw = arguments.actor?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      let resolved = context.entityRegistry?.uri(forRef: raw) ?? raw
      actor = try AskCatbirdIdentifiers.actor(resolved)
    } else {
      actor = try MyLikesTool.viewerActor(for: context.accountDID)
    }
    let limit = context.tieredItemLimit(arguments.limit, compact: 6, medium: 10, extended: 15)
    let params = AppBskyGraphGetLists.Parameters(
      actor: actor,
      limit: limit,
      cursor: nil,
      purposes: ["curatelist"]
    )
    let (code, output) = try await context.client.app.bsky.graph.getLists(input: params)
    try context.checkHTTPStatus(code, resource: "lists")
    let lists = output?.lists ?? []
    let formatted = try AskCatbirdPersonalToolSupport.formatCuratedLists(
      lists,
      accountDID: context.accountDID,
      limit: limit,
      entityRegistry: context.entityRegistry
    )
    await context.recordSources(formatted.sources)
    let count = formatted.count
    return ToolContext.ToolReadOutcome(
      formatted.text,
      completedLabel: "Loaded \(count) curated \(count == 1 ? "list" : "lists")",
      itemCount: count
    )
  }
}

// MARK: - 6. Curated List Contents (Posts or Members — Rejects Moderation Lists)

@available(iOS 26.0, macOS 26.0, *)
struct ListContentsTool: Tool {
  typealias Output = String

  let name = "get_list_contents"
  let description = "Reads recent posts or members of a curated Bluesky list (moderation and reference lists are rejected)."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Curated list at:// URI or bsky.app list link from context or results.")
    let list: String

    @Guide(description: "Whether to read recent posts or list members.", .anyOf(["posts", "members"]))
    let mode: String?

    @Guide(description: "Maximum items to return.", .range(1...15))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Loading curated list…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let resolvedList = context.entityRegistry?.uri(forRef: arguments.list) ?? arguments.list
    let uri = try AskCatbirdIdentifiers.list(resolvedList)
    let limit = context.tieredItemLimit(arguments.limit, compact: 8, medium: 12, extended: 15)
    let mode = arguments.mode == "members" ? "members" : "posts"

    // Always inspect list metadata first to enforce curated-only fence in both modes.
    let metadataLimit = mode == "members" ? limit : 1
    let (metaCode, metaOutput) = try await context.client.app.bsky.graph.getList(
      input: .init(list: uri, limit: metadataLimit, cursor: nil)
    )
    try context.checkHTTPStatus(metaCode, resource: "list")
    guard let listOutput = metaOutput else {
      throw BlueskyAgentError.emptyResult("list")
    }
    guard AskCatbirdPersonalToolSupport.isCuratedList(listOutput.list) else {
      throw BlueskyAgentError.emptyResult("list (moderation and reference lists are excluded from Ask Catbird)")
    }
    _ = context.entityRegistry?.register(list: listOutput.list)

    if mode == "members" {
      let formatted = try AskCatbirdPersonalToolSupport.formatListMembers(
        listOutput,
        limit: limit,
        entityRegistry: context.entityRegistry
      )
      await context.recordSources(formatted.sources)
      let count = formatted.count
      return ToolContext.ToolReadOutcome(
        formatted.text,
        completedLabel: "Loaded \(count) list \(count == 1 ? "member" : "members")",
        itemCount: count
      )
    }

    let (feedCode, feedOutput) = try await context.client.app.bsky.feed.getListFeed(
      input: .init(list: uri, limit: limit, cursor: nil, since: nil)
    )
    try context.checkHTTPStatus(feedCode, resource: "list posts")
    let visible = AskCatbirdPersonalToolSupport.filterVisiblePosts((feedOutput?.feed ?? []).map(\.post))
    let slice = Array(visible.prefix(limit))
    await context.recordSource(
      label: "List: \(ToolFormatter.sanitize(listOutput.list.name, limit: 80))",
      uri: listOutput.list.uri.uriString()
    )
    guard !slice.isEmpty else {
      return ToolContext.ToolReadOutcome(
        AskCatbirdPersonalToolSupport.sourceJSONObject(["list": listOutput.list.name, "posts": []]),
        completedLabel: "Checked list posts",
        itemCount: 0
      )
    }
    let count = slice.count
    return ToolContext.ToolReadOutcome(
      await context.personalPostResult(slice, header: "Curated list: \(ToolFormatter.sanitize(listOutput.list.name, limit: 80))"),
      completedLabel: "Loaded \(count) list \(count == 1 ? "post" : "posts")",
      itemCount: count
    )
  }
}

// MARK: - 7. Starter Packs

@available(iOS 26.0, macOS 26.0, *)
struct StarterPacksTool: Tool {
  typealias Output = String

  let name = "get_starter_packs"
  let description = "Loads a specific Bluesky starter pack by URI or lists starter packs created by an account."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Optional starter pack at:// URI or bsky.app/starter-pack link.")
    let uri: String?

    @Guide(description: "Optional handle or DID whose starter packs to list. Omit to check the signed-in account.")
    let actor: String?

    @Guide(description: "Maximum starter packs to return.", .range(1...12))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Loading starter pack…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    if let rawURI = arguments.uri?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURI.isEmpty {
      let resolvedURI = context.entityRegistry?.uri(forRef: rawURI) ?? rawURI
      let uri = try AskCatbirdIdentifiers.starterPack(resolvedURI)
      let (code, output) = try await context.client.app.bsky.graph.getStarterPack(
        input: .init(starterPack: uri)
      )
      try context.checkHTTPStatus(code, resource: "starter pack")
      guard let pack = output?.starterPack else {
        throw BlueskyAgentError.emptyResult("starter pack")
      }
      let formatted = AskCatbirdPersonalToolSupport.formatStarterPack(
        pack,
        entityRegistry: context.entityRegistry
      )
      await context.recordSources(formatted.sources)
      return ToolContext.ToolReadOutcome(
        formatted.text,
        completedLabel: "Loaded starter pack",
        itemCount: formatted.count
      )
    }

    let actor: ATIdentifier
    if let rawActor = arguments.actor?.trimmingCharacters(in: .whitespacesAndNewlines), !rawActor.isEmpty {
      let resolvedActor = context.entityRegistry?.uri(forRef: rawActor) ?? rawActor
      actor = try AskCatbirdIdentifiers.actor(resolvedActor)
    } else {
      actor = try MyLikesTool.viewerActor(for: context.accountDID)
    }
    let limit = context.tieredItemLimit(arguments.limit, compact: 6, medium: 8, extended: 12)
    let (code, output) = try await context.client.app.bsky.graph.getActorStarterPacks(
      input: .init(actor: actor, limit: limit, cursor: nil)
    )
    try context.checkHTTPStatus(code, resource: "starter packs")
    let packs = output?.starterPacks ?? []
    let formatted = AskCatbirdPersonalToolSupport.formatStarterPackList(
      packs,
      limit: limit,
      entityRegistry: context.entityRegistry
    )
    await context.recordSources(formatted.sources)
    let count = formatted.count
    return ToolContext.ToolReadOutcome(
      formatted.text,
      completedLabel: "Loaded \(count) starter \(count == 1 ? "pack" : "packs")",
      itemCount: count
    )
  }
}

// MARK: - 8. Social Graph (Following & Known Followers)

@available(iOS 26.0, macOS 26.0, *)
struct SocialGraphTool: Tool {
  typealias Output = String

  let name = "get_social_graph"
  let description = "Loads who an account follows or which of your follows also follow that account (known followers)."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Whether to read accounts followed or mutual known followers.", .anyOf(["following", "known_followers"]))
    let mode: String

    @Guide(description: "Target handle or DID. Omit in 'following' mode to inspect the signed-in account.")
    let actor: String?

    @Guide(description: "Maximum profiles to return.", .range(1...15))
    let limit: Int?
  }

  func call(arguments: Arguments) async throws -> String {
    let startLabel = arguments.mode == "known_followers"
      ? "Checking mutual followers…"
      : "Checking followed accounts…"
    return try await context.read(name, startLabel: startLabel) {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    let limit = context.tieredItemLimit(arguments.limit, compact: 8, medium: 12, extended: 15)
    let actor: ATIdentifier
    if let raw = arguments.actor?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      let resolved = context.entityRegistry?.uri(forRef: raw) ?? raw
      actor = try AskCatbirdIdentifiers.actor(resolved)
    } else {
      actor = try MyLikesTool.viewerActor(for: context.accountDID)
    }

    if arguments.mode == "known_followers" {
      let (code, output) = try await context.client.app.bsky.graph.getKnownFollowers(
        input: .init(actor: actor, limit: limit, cursor: nil)
      )
      try context.checkHTTPStatus(code, resource: "known followers")
      guard let result = output else {
        throw BlueskyAgentError.emptyResult("known followers")
      }
      let formatted = AskCatbirdPersonalToolSupport.formatSocialGraph(
        subject: result.subject,
        profiles: result.followers,
        mode: "known_followers",
        limit: limit,
        entityRegistry: context.entityRegistry
      )
      await context.recordSources(formatted.sources)
      let count = formatted.count
      return ToolContext.ToolReadOutcome(
        formatted.text,
        completedLabel: "Found \(count) known \(count == 1 ? "follower" : "followers")",
        itemCount: count
      )
    }

    let (code, output) = try await context.client.app.bsky.graph.getFollows(
      input: .init(actor: actor, limit: limit, cursor: nil)
    )
    try context.checkHTTPStatus(code, resource: "followed accounts")
    guard let result = output else {
      throw BlueskyAgentError.emptyResult("followed accounts")
    }
    let formatted = AskCatbirdPersonalToolSupport.formatSocialGraph(
      subject: result.subject,
      profiles: result.follows,
      mode: "following",
      limit: limit,
      entityRegistry: context.entityRegistry
    )
    await context.recordSources(formatted.sources)
    let count = formatted.count
    return ToolContext.ToolReadOutcome(
      formatted.text,
      completedLabel: "Loaded \(count) followed \(count == 1 ? "account" : "accounts")",
      itemCount: count
    )
  }
}

// MARK: - 9. My Filters & Feeds (Local Allowlisted Snapshot)

@available(iOS 26.0, macOS 26.0, *)
struct MyFiltersAndFeedsTool: Tool {
  typealias Output = String

  let name = "get_my_filters_and_feeds"
  let description = "Reads the signed-in account's muted words, pinned/saved feeds, content languages, and smart filters."
  private let context: ToolContext

  init(context: ToolContext) { self.context = context }

  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct Arguments {
    @Guide(description: "Which section of filters and feeds to inspect.", .anyOf(["all", "muted_words", "feeds", "smart_filters"]))
    let section: String?
  }

  func call(arguments: Arguments) async throws -> String {
    try await context.read(name, startLabel: "Checking your filters and feeds…") {
      try await self.fetchOutcome(arguments: arguments)
    }
  }

  func fetch(arguments: Arguments) async throws -> String {
    try await fetchOutcome(arguments: arguments).text
  }

  private func fetchOutcome(arguments: Arguments) async throws -> ToolContext.ToolReadOutcome {
    guard let snapshot = await context.filtersSnapshot?() else {
      throw BlueskyAgentError.emptyResult("account filters and feeds")
    }
    let json = AskCatbirdPersonalToolSupport.formatFiltersSnapshot(snapshot, section: arguments.section)
    let count = snapshot.mutedWords.count + snapshot.pinnedFeeds.count + snapshot.savedFeeds.count
    return ToolContext.ToolReadOutcome(
      json,
      completedLabel: "Checked your filters and feeds",
      itemCount: count
    )
  }
}
#endif
