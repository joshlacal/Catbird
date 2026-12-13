import CatbirdShared
import Foundation
import Observation
import Petrel
import SwiftUI

// MARK: - Feed Filter Types

/// Defines a filter operation on feed posts
struct FeedFilter: Identifiable, Hashable {
  var id: String { name }
  let name: String
  let description: String
  let isEnabled: Bool
  let filterBlock: (AppBskyFeedDefs.FeedViewPost) -> Bool

  var displayName: String {
    Self.localizedName(for: name)
  }

  static func localizedName(for id: String) -> String {
    switch id {
    case "Hide Reposts":
      return String(localized: "Hide Reposts", comment: "Feed filter toggle title to hide reposted posts")
    case "Hide Replies":
      return String(localized: "Hide Replies", comment: "Feed filter toggle title to hide reply posts")
    case "Hide Quote Posts":
      return String(localized: "Hide Quote Posts", comment: "Feed filter toggle title to hide quote posts")
    case "Hide Duplicate Posts":
      return String(localized: "Hide Duplicate Posts", comment: "Feed filter toggle title to hide duplicate parent posts")
    case "Only Text Posts":
      return String(localized: "Only Text Posts", comment: "Feed filter toggle title to show text-only posts")
    case "Only Media Posts":
      return String(localized: "Only Media Posts", comment: "Feed filter toggle title to show media-only posts")
    case "Hide Link Posts":
      return String(localized: "Hide Link Posts", comment: "Feed filter toggle title to hide posts containing external links")
    case "Filter by Language":
      return String(localized: "Filter by Language", comment: "Feed filter toggle title to restrict posts to preferred content languages")
    case "Content Filter":
      return String(localized: "Content Filter", comment: "Generic label for an active feed content processor filter")
    default:
      return id
    }
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }

  static func == (lhs: FeedFilter, rhs: FeedFilter) -> Bool {
    return lhs.id == rhs.id
  }
}

/// Manages filter settings and persists user preferences
@Observable final class FeedFilterSettings {
  var filters: [FeedFilter] = []

  // Feed sorting mode (Latest by default). When set to .relevant,
  // callers may re-rank using on-device embeddings.
  enum FeedSortMode: String, CaseIterable, Identifiable {
    case latest
    case relevant
    var id: String { rawValue }

    var displayName: String {
      switch self {
      case .latest:
        return String(localized: "Latest", comment: "Feed sort mode showing chronological posts")
      case .relevant:
        return String(localized: "Relevant", comment: "Feed sort mode ranking posts by relevance")
      }
    }
  }

  var sortMode: FeedSortMode = .latest {
    didSet { if !isLoadingStoredSettings { saveSettings() } }
  }

  // Tracking of active filters
  private(set) var activeFilterIds: Set<String> = []

  // Per-author "Originals Only" repost tamer (hides reposts by specific high-repost accounts while keeping their originals)
  private(set) var mutedRepostAuthorDIDs: Set<String> = []

  /// Accounts kept out of Following, feeds and lists. Their posts still show in threads,
  /// notifications, search and on their profile. Saved on this device only.
  private(set) var timelineHiddenAuthorDIDs: Set<String> = []

  /// Accounts slowed down to a few posts a day in Following, feeds and lists (DID → daily limit).
  /// Saved on this device only.
  private(set) var timelineSlowedAuthors: [String: Int] = [:]

  /// Remembers which posts from slowed-down accounts were shown today.
  let timelinePacingLedger: TimelinePacingLedger

  /// Hide feed posts (except the signed-in user's own) that quote or embed a blocked account.
  /// Stored under its own scoped key so existing accounts receive the `true` default without
  /// rewriting legacy `FeedFilterActiveFilters`.
  private(set) var hideBlockedEmbeds: Bool = true

  /// Hide feed posts (except the signed-in user's own) where `viewer.replyDisabled == true`.
  private(set) var hideReplyGatedPosts: Bool = false

  // Content processors
  private var contentProcessors: [PostContentProcessor] = []
  private var muteWordProcessor: MuteWordProcessor?
  private var languageProcessor: LanguageFilterProcessor?
  private var mutedRepostProcessor: MutedRepostAuthorProcessor?
  private var hasLanguageObserver = false

  let accountDID: String
  private let defaults: UserDefaults
  private var isLoadingStoredSettings = true

  private func key(_ base: String) -> String {
    AppSettingsModel.scopedKey(base, accountDID: accountDID)
  }

  private func legacyString(for base: String) -> String? {
    defaults.string(forKey: base)
  }

  private func legacyStringArray(for base: String) -> [String]? {
    defaults.stringArray(forKey: base)
  }

  private func migrateStringIfNeeded(for base: String) -> String? {
    if let scopedValue = defaults.string(forKey: key(base)) {
      return scopedValue
    }
    guard let legacyValue = legacyString(for: base) else { return nil }
    return legacyValue
  }

  private func migrateStringArrayIfNeeded(for base: String) -> [String]? {
    if let scopedValue = defaults.stringArray(forKey: key(base)) {
      return scopedValue
    }
    guard let legacyValue = legacyStringArray(for: base) else { return nil }
    return legacyValue
  }

  private func migrateBoolIfNeeded(for base: String) -> Bool? {
    if let scopedValue = defaults.object(forKey: key(base)) as? Bool {
      return scopedValue
    }
    if let legacyValue = defaults.object(forKey: base) as? Bool {
      return legacyValue
    }
    return nil
  }

  init(accountDID: String = "", defaults: UserDefaults = UserDefaults(suiteName: AppGroupConstants.suiteName) ?? .standard) {
    self.accountDID = accountDID
    self.defaults = defaults
    self.timelinePacingLedger = TimelinePacingLedger(
      storageKey: accountDID.isEmpty ? nil : AppSettingsModel.scopedKey("TimelinePacingLedger", accountDID: accountDID),
      defaults: accountDID.isEmpty ? nil : defaults
    )
    // Initialize with standard filters but disabled by default
    setupDefaultFilters()
    activeFilterIds = Set(filters.filter(\.isEnabled).map(\.id))
    loadSavedSettings()
    loadMuteWords()
    loadMutedRepostAuthors()
    loadTimelineAuthorChoices()
    loadLanguageFilter()
    isLoadingStoredSettings = false
  }

  private func setupDefaultFilters() {
    filters = [
      FeedFilter(
        name: "Hide Reposts",
        description: String(localized: "Hide reposts from your feed", comment: "Feed filter description for hiding reposts"),
        isEnabled: false,
        filterBlock: { post in
          // Return true to keep, false to filter out
          if case .appBskyFeedDefsReasonRepost = post.reason {
            return false
          }
          return true
        }
      ),
      FeedFilter(
        name: "Hide Replies",
        description: String(localized: "Hide reply posts except your own replies", comment: "Feed filter description for hiding replies"),
        isEnabled: false,
        filterBlock: { post in
          // Only filter out replies that aren't self-threads
          guard let reply = post.reply else { return true }

          // Check if it's a repost (we don't filter these)
          let isRepost = post.reason != nil

          if !isRepost {
            // Now check if it's a self-thread by comparing authors
            let author = post.post.author
            var isSelfThread = true

            // Check parent author if available
            switch reply.parent {
            case .appBskyFeedDefsPostView(let parentView):
              if parentView.author.did != author.did {
                isSelfThread = false
              }
            default:
              break
            }

            // Check root author if available
            switch reply.root {
            case .appBskyFeedDefsPostView(let rootView):
              if rootView.author.did != author.did {
                isSelfThread = false
              }
            default:
              break
            }

            return isSelfThread
          }

          return true
        }
      ),
      FeedFilter(
        name: "Hide Quote Posts",
        description: String(localized: "Hide posts that quote other posts", comment: "Feed filter description for hiding quote posts"),
        isEnabled: false,
        filterBlock: { post in
          if case .appBskyFeedDefsPostView(let parent) = post.reply?.parent {
            // Check if the post is a quote
            if let embed = parent.embed {
              switch embed {
              case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
                return false
              default:
                return true
              }
            }
            return true
          }

          if let embed = post.post.embed {
            switch embed {
            case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
              return false
            default:
              return true
            }
          }
          return true
        }
      ),
      FeedFilter(
        name: "Hide Duplicate Posts",
        description: String(localized: "Hide standalone posts that also appear as parent posts in replies", comment: "Feed filter description for hiding duplicate parent posts"),
        isEnabled: true,
        // The actual logic is handled in FeedModel, this block is a placeholder
        filterBlock: { _ in true }
      ),
      FeedFilter(
        name: "Only Text Posts",
        description: String(localized: "Show only posts with text (no images, videos, or links)", comment: "Feed filter description for text-only posts"),
        isEnabled: false,
        filterBlock: { post in
          return post.post.embed == nil
        }
      ),
      FeedFilter(
        name: "Only Media Posts",
        description: String(localized: "Show only posts with images or videos", comment: "Feed filter description for media-only posts"),
        isEnabled: false,
        filterBlock: { post in
          // Check the main post's embed
          if let embed = post.post.embed {
            switch embed {
            case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
              return true
            case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
              // Quote post with media - check the media part
              switch recordWithMedia.media {
              case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
                return true
              default:
                return false
              }
            default:
              return false
            }
          }
          return false
        }
      ),
      FeedFilter(
        name: "Hide Link Posts",
        description: String(localized: "Hide posts with external links", comment: "Feed filter description for hiding external link posts"),
        isEnabled: false,
        filterBlock: { post in
          // Check the main post for external links in embeds
          if let embed = post.post.embed {
            switch embed {
            case .appBskyEmbedExternalView:
              return false
            case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
              // Quote post with media - check if media is external
              switch recordWithMedia.media {
              case .appBskyEmbedExternalView:
                return false
              default:
                break
              }
            default:
              break
            }
          }

          // Also check for links in the post text via facets
          guard let feedPost = post.post.record.decoded(AppBskyFeedPost.self)
          else {
            return true
          }

          // Check facets for links
          if let facets = feedPost.facets {
            for facet in facets {
              for feature in facet.features {
                if case .appBskyRichtextFacetLink = feature {
                  return false
                }
              }
            }
          }

          return true
        }
      ),
      FeedFilter(
        name: "Filter by Language",
        description: String(localized: "Only show posts in your selected content languages", comment: "Feed filter description for filtering posts by language"),
        isEnabled: false,
        // The actual filtering is done by LanguageFilterProcessor
        filterBlock: { _ in true }
      ),
    ]
  }

  // Convenience methods for quick filter access — O(1) Set lookup via activeFilterIds
  func isFilterEnabled(name: String) -> Bool {
    activeFilterIds.contains(name)
  }

  func enableOnlyFilter(name: String) {
    let knownIDs = Set(filters.map(\.id))
    activeFilterIds.subtract(knownIDs)
    // Disable all filters first
    for index in filters.indices {
      let filter = filters[index]
      filters[index] = FeedFilter(
        name: filter.name,
        description: filter.description,
        isEnabled: false,
        filterBlock: filter.filterBlock
      )
    }
    // Enable the specified filter
    if let index = filters.firstIndex(where: { $0.name == name }) {
      let filter = filters[index]
      filters[index] = FeedFilter(
        name: filter.name,
        description: filter.description,
        isEnabled: true,
        filterBlock: filter.filterBlock
      )
      activeFilterIds.insert(name)
    }
    saveSettings()
  }

  func clearAllFilters() {
    for index in filters.indices {
      let filter = filters[index]
      // Skip "Hide Duplicate Posts" which should stay enabled
      if filter.name == "Hide Duplicate Posts" { continue }
      filters[index] = FeedFilter(
        name: filter.name,
        description: filter.description,
        isEnabled: false,
        filterBlock: filter.filterBlock
      )
    }
    let clearedIDs = Set(filters.filter { $0.id != "Hide Duplicate Posts" }.map(\.id))
    activeFilterIds.subtract(clearedIDs)
    if isFilterEnabled(name: "Hide Duplicate Posts") { activeFilterIds.insert("Hide Duplicate Posts") }
    else { activeFilterIds.remove("Hide Duplicate Posts") }
    saveSettings()
  }

  func toggleFilter(id: String) {
    setFilter(id: id, enabled: !isFilterEnabled(name: id))
  }

  func setFilter(id: String, enabled: Bool) {
    guard let index = filters.firstIndex(where: { $0.id == id }) else { return }

    // Create new filter with toggled state
    let filter = filters[index]
    let updatedFilter = FeedFilter(
      name: filter.name,
      description: filter.description,
      isEnabled: enabled,
      filterBlock: filter.filterBlock
    )

    // Update our filter list
    filters[index] = updatedFilter

    // Update tracking set
    if updatedFilter.isEnabled {
      activeFilterIds.insert(id)
    } else {
      activeFilterIds.remove(id)
    }

    // Persist settings
    saveSettings()

    // Handle language filter toggle
    if filter.name == "Filter by Language" {
      if updatedFilter.isEnabled {
        loadLanguageFilter()
      } else {
        // Remove language processor when disabled
        contentProcessors.removeAll { $0 is LanguageFilterProcessor }
        languageProcessor = nil
      }
    }
  }

  var contentType: FeedContentType {
    FeedContentType(textOnly: onlyTextPosts, mediaOnly: onlyMediaPosts)
  }

  /// The conflicting stored pair is retained until a concrete replacement is chosen.
  func setContentType(_ type: FeedContentType) {
    guard type != .conflicting else { return }
    for (id, enabled) in [("Only Text Posts", type == .text), ("Only Media Posts", type == .media)] {
      guard let index = filters.firstIndex(where: { $0.id == id }) else { continue }
      let filter = filters[index]
      filters[index] = FeedFilter(name: filter.name, description: filter.description,
        isEnabled: enabled, filterBlock: filter.filterBlock)
      if enabled { activeFilterIds.insert(id) } else { activeFilterIds.remove(id) }
    }
    saveSettings()
  }

  private func loadSavedSettings() {
    if let savedFilters = migrateStringArrayIfNeeded(for: "FeedFilterActiveFilters") {
      activeFilterIds = Set(savedFilters)

      // Update filters based on saved settings
      for i in 0..<filters.count {
        let filter = filters[i]
        let isEnabled = activeFilterIds.contains(filter.id)
        if filter.isEnabled != isEnabled {
          filters[i] = FeedFilter(
            name: filter.name,
            description: filter.description,
            isEnabled: isEnabled,
            filterBlock: filter.filterBlock
          )
        }
      }
    }
    // Load additional settings
    if let raw = migrateStringIfNeeded(for: "FeedSortMode"), let mode = FeedSortMode(rawValue: raw) {
      sortMode = mode
    }
    hideBlockedEmbeds = migrateBoolIfNeeded(for: "FeedFilterHideBlockedEmbeds") ?? true
    hideReplyGatedPosts = migrateBoolIfNeeded(for: "FeedFilterHideReplyGatedPosts") ?? false
  }

  func setHideBlockedEmbeds(_ enabled: Bool) {
    guard hideBlockedEmbeds != enabled else { return }
    hideBlockedEmbeds = enabled
    guard !isLoadingStoredSettings else { return }
    defaults.set(enabled, forKey: key("FeedFilterHideBlockedEmbeds"))
    NotificationCenter.default.post(
      name: NSNotification.Name("FeedFiltersChanged"),
      object: self,
      userInfo: ["accountDID": accountDID]
    )
  }

  func setHideReplyGatedPosts(_ enabled: Bool) {
    guard hideReplyGatedPosts != enabled else { return }
    hideReplyGatedPosts = enabled
    guard !isLoadingStoredSettings else { return }
    defaults.set(enabled, forKey: key("FeedFilterHideReplyGatedPosts"))
    NotificationCenter.default.post(
      name: NSNotification.Name("FeedFiltersChanged"),
      object: self,
      userInfo: ["accountDID": accountDID]
    )
  }

  private func loadMuteWords() {
    let muteWordsString = migrateStringIfNeeded(for: "muteWords") ?? ""
    let muteWords = muteWordsString.split(separator: ",").map {
      String($0).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    if !muteWords.isEmpty {
      let processor = MuteWordProcessor(muteWords: muteWords)
      updateMuteWordProcessor(processor)
    }
  }

  private func loadLanguageFilter() {
    let contentLanguages = migrateStringArrayIfNeeded(for: "contentLanguages") ?? ["en"]
    let isLanguageFilterEnabled =
      filters.first { $0.name == "Filter by Language" }?.isEnabled ?? false

    if isLanguageFilterEnabled && !contentLanguages.isEmpty {
      let processor = LanguageFilterProcessor(contentLanguages: contentLanguages)
      updateLanguageProcessor(processor)
    }

    // Listen for language preference changes
    if !hasLanguageObserver {
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(languagePreferencesChanged),
        name: NSNotification.Name("LanguagePreferencesChanged"),
        object: nil
      )
      hasLanguageObserver = true
    }
  }

  @objc private func languagePreferencesChanged() {
    loadLanguageFilter()
  }

  private func saveSettings() {
    guard !isLoadingStoredSettings else { return }
    // Keep unknown stored IDs while making known IDs match the actual visible switches.
    activeFilterIds.subtract(Set(filters.map(\.id)))
    activeFilterIds.formUnion(filters.filter(\.isEnabled).map(\.id))
    defaults.set(Array(activeFilterIds), forKey: key("FeedFilterActiveFilters"))
    defaults.set(sortMode.rawValue, forKey: key("FeedSortMode"))
    if !accountDID.isEmpty {
      defaults.set(Array(mutedRepostAuthorDIDs).sorted(), forKey: key("MutedRepostAuthorDIDs"))
      defaults.set(Array(timelineHiddenAuthorDIDs).sorted(), forKey: key("TimelineHiddenAuthorDIDs"))
      defaults.set(timelineSlowedAuthors, forKey: key("TimelineSlowedAuthors"))
    }
    NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: self,
      userInfo: ["accountDID": accountDID])
  }

  private func loadMutedRepostAuthors() {
    guard !accountDID.isEmpty else {
      mutedRepostAuthorDIDs = []
      rebuildMutedRepostProcessor()
      return
    }
    let saved = defaults.stringArray(forKey: key("MutedRepostAuthorDIDs")) ?? []
    mutedRepostAuthorDIDs = Set(saved.filter { !$0.isEmpty })
    rebuildMutedRepostProcessor()
  }

  private func rebuildMutedRepostProcessor() {
    contentProcessors.removeAll { $0 is MutedRepostAuthorProcessor }
    mutedRepostProcessor = nil
    guard !mutedRepostAuthorDIDs.isEmpty else { return }
    let processor = MutedRepostAuthorProcessor(mutedAuthorDIDs: mutedRepostAuthorDIDs)
    contentProcessors.append(processor)
    mutedRepostProcessor = processor
  }

  func isRepostMuted(for authorDID: String) -> Bool {
    mutedRepostAuthorDIDs.contains(authorDID)
  }

  func setRepostMuted(_ muted: Bool, for authorDID: String) {
    guard !accountDID.isEmpty, !authorDID.isEmpty else { return }
    if muted {
      mutedRepostAuthorDIDs.insert(authorDID)
    } else {
      mutedRepostAuthorDIDs.remove(authorDID)
    }
    rebuildMutedRepostProcessor()
    saveSettings()
  }

  func mergeMutedRepostAuthors(_ dids: Set<String>) {
    guard !accountDID.isEmpty else { return }
    let cleaned = Set(dids.filter { !$0.isEmpty })
    guard !cleaned.isEmpty else { return }
    mutedRepostAuthorDIDs.formUnion(cleaned)
    rebuildMutedRepostProcessor()
    saveSettings()
  }

  func clearMutedRepostAuthors() {
    guard !accountDID.isEmpty, !mutedRepostAuthorDIDs.isEmpty else { return }
    mutedRepostAuthorDIDs.removeAll()
    rebuildMutedRepostProcessor()
    saveSettings()
  }

  // MARK: - Hide From Timeline / Slow Down

  private func loadTimelineAuthorChoices() {
    guard !accountDID.isEmpty else { return }
    let hidden = defaults.stringArray(forKey: key("TimelineHiddenAuthorDIDs")) ?? []
    timelineHiddenAuthorDIDs = Set(hidden.filter { !$0.isEmpty })
    let stored = defaults.dictionary(forKey: key("TimelineSlowedAuthors")) as? [String: Int] ?? [:]
    timelineSlowedAuthors = stored.filter { !$0.key.isEmpty && !timelineHiddenAuthorDIDs.contains($0.key) }
      .mapValues { TimelinePace(storedLimit: $0).rawValue }
    timelinePacingLedger.setLimits(timelineSlowedAuthors)
    timelinePacingLedger.prune()
  }

  func isHiddenFromTimeline(_ authorDID: String) -> Bool {
    timelineHiddenAuthorDIDs.contains(authorDID)
  }

  /// The account's daily limit, or `nil` when it isn't slowed down.
  func timelinePace(for authorDID: String) -> TimelinePace? {
    timelineSlowedAuthors[authorDID].map(TimelinePace.init(storedLimit:))
  }

  /// Hiding replaces any slow-down for the same account.
  func setHiddenFromTimeline(_ hidden: Bool, for authorDID: String) {
    guard !accountDID.isEmpty, !authorDID.isEmpty else { return }
    if hidden {
      timelineHiddenAuthorDIDs.insert(authorDID)
      if timelineSlowedAuthors.removeValue(forKey: authorDID) != nil {
        timelinePacingLedger.setLimits(timelineSlowedAuthors)
        timelinePacingLedger.forget(did: authorDID)
      }
    } else {
      timelineHiddenAuthorDIDs.remove(authorDID)
    }
    saveSettings()
  }

  /// Passing `nil` stops slowing the account down. Slowing down replaces hiding.
  func setTimelinePace(_ pace: TimelinePace?, for authorDID: String) {
    guard !accountDID.isEmpty, !authorDID.isEmpty else { return }
    if let pace {
      timelineSlowedAuthors[authorDID] = pace.rawValue
      timelineHiddenAuthorDIDs.remove(authorDID)
    } else {
      timelineSlowedAuthors.removeValue(forKey: authorDID)
      timelinePacingLedger.forget(did: authorDID)
    }
    timelinePacingLedger.setLimits(timelineSlowedAuthors)
    saveSettings()
  }

  // Update the mute word processor
  func updateMuteWordProcessor(_ processor: MuteWordProcessor) {
    // Remove existing mute word processor if present
    contentProcessors.removeAll { $0 is MuteWordProcessor }

    // Add new processor
    contentProcessors.append(processor)
    muteWordProcessor = processor
  }

  // Update the language filter processor
  func updateLanguageProcessor(_ processor: LanguageFilterProcessor) {
    // Remove existing language processor if present
    contentProcessors.removeAll { $0 is LanguageFilterProcessor }

    // Add new processor
    contentProcessors.append(processor)
    languageProcessor = processor
  }

  /// Equal signatures filter identically: filter blocks are fixed per name and processors are replaced, never mutated.
  struct ActiveFilterSignature: Equatable {
    var filterIDs: [String] = []
    var processors: [ObjectIdentifier] = []
    var hideBlockedEmbeds: Bool = true
    var hideReplyGatedPosts: Bool = false
    var timelineHiddenAuthorDIDs: Set<String> = []
    var timelineSlowedAuthors: [String: Int] = [:]
  }

  var activeFilterSignature: ActiveFilterSignature {
    ActiveFilterSignature(
      filterIDs: filters.filter(\.isEnabled).map(\.id),
      processors: contentProcessors.map { ObjectIdentifier($0 as AnyObject) },
      hideBlockedEmbeds: hideBlockedEmbeds,
      hideReplyGatedPosts: hideReplyGatedPosts,
      timelineHiddenAuthorDIDs: timelineHiddenAuthorDIDs,
      timelineSlowedAuthors: timelineSlowedAuthors
    )
  }

  // Get active filters only
  var activeFilters: [FeedFilter] {
    // Combine standard filters with content processor filters
    var allFilters = filters.filter { $0.isEnabled }

    // Add content processor filters
    for processor in contentProcessors {
      allFilters.append(
        FeedFilter(
          name: "Content Filter",
          description: "Content filtering",
          isEnabled: true,
          filterBlock: processor.process
        ))
    }

    return allFilters
  }

  // Load persisted sort mode
  func loadSortMode() {
    if let raw = migrateStringIfNeeded(for: "FeedSortMode"),
      let mode = FeedSortMode(rawValue: raw)
    {
      sortMode = mode
    }
  }

  // MARK: - Convenience Properties

  /// Convenience property for checking if "Hide Link Posts" filter is enabled
  var hideLinks: Bool {
    isFilterEnabled(name: "Hide Link Posts")
  }

  /// Convenience property for checking if "Only Text Posts" filter is enabled
  var onlyTextPosts: Bool {
    isFilterEnabled(name: "Only Text Posts")
  }

  /// Convenience property for checking if "Only Media Posts" filter is enabled
  var onlyMediaPosts: Bool {
    isFilterEnabled(name: "Only Media Posts")
  }

  /// Convenience property for checking if "Hide Replies" filter is enabled
  var hideReplies: Bool {
    isFilterEnabled(name: "Hide Replies")
  }

  /// Convenience property for checking if "Hide Reposts" filter is enabled
  var hideReposts: Bool {
    isFilterEnabled(name: "Hide Reposts")
  }

  /// Convenience property for checking if "Hide Quote Posts" filter is enabled
  var hideQuotePosts: Bool {
    isFilterEnabled(name: "Hide Quote Posts")
  }

  /// Convenience property for "Hide Replies By Unfollowed"
  /// Note: This is controlled via FeedViewPreference server sync, not local filters
  var hideRepliesByUnfollowed: Bool {
    // This setting is managed through PreferencesManager.feedViewPref
    // Return false here as it's not part of the local filter system
    false
  }
}

// MARK: - Content Processing Capabilities

/// Protocol for text content processors
protocol PostContentProcessor {
  // Process post content and return true if it should be shown, false if it should be filtered
  func process(post: AppBskyFeedDefs.FeedViewPost) -> Bool

  // Optional metadata the processor might add to a post
  func metadataForPost(uri: String) -> [String: Any]?
}

final class MuteWordProcessor: PostContentProcessor {
  private let muteWords: [String]

  init(muteWords: [String]) {
    self.muteWords = muteWords.map { $0.lowercased() }
  }

  func process(post: AppBskyFeedDefs.FeedViewPost) -> Bool {
    // Extract text from post
    guard let feedPost = post.post.record.decoded(AppBskyFeedPost.self)
    else {
      return true
    }

    // if post has a parent reply, also check the parent post's text for mute words

    switch post.reply?.parent {
    case .appBskyFeedDefsPostView(let postView):
      if let parentFeedPost = postView.record.decoded(AppBskyFeedPost.self)
      {
        // Check the parent post's text for mute words
        let parentText = parentFeedPost.text.lowercased()
        for word in muteWords {
          if parentText.contains(word) {
            return false
          }
        }
      }
    default:
      break
    }

    let text = feedPost.text.lowercased()

    // Check for muted words
    for word in muteWords {
      if text.contains(word) {
        return false
      }
    }

    return true
  }

  func metadataForPost(uri: String) -> [String: Any]? {
    return nil
  }
}

// MARK: - Language Filter Processor

final class LanguageFilterProcessor: PostContentProcessor {
  private let contentLanguages: [String]
  private let detector = LanguageDetector.shared

  init(contentLanguages: [String]) {
    self.contentLanguages = contentLanguages
  }

  func process(post: AppBskyFeedDefs.FeedViewPost) -> Bool {
    // Extract text from post
    guard let feedPost = post.post.record.decoded(AppBskyFeedPost.self)
    else {
      return true
    }

    // Check if the post's language matches our content languages
    return detector.matchesContentLanguages(feedPost.text, contentLanguages: contentLanguages)
  }

  func metadataForPost(uri: String) -> [String: Any]? {
    return nil
  }
}

// MARK: - Per-Author Repost Tamer ("Originals Only")

final class MutedRepostAuthorProcessor: PostContentProcessor {
  private let mutedAuthorDIDs: Set<String>

  init(mutedAuthorDIDs: Set<String>) {
    self.mutedAuthorDIDs = mutedAuthorDIDs
  }

  func process(post: AppBskyFeedDefs.FeedViewPost) -> Bool {
    if case .appBskyFeedDefsReasonRepost(let reasonRepost) = post.reason {
      if mutedAuthorDIDs.contains(reasonRepost.by.did.didString()) {
        return false
      }
    }
    return true
  }

  func metadataForPost(uri: String) -> [String: Any]? {
    return nil
  }
}
