//
//  FeedWidgetDataProvider.swift
//  Catbird
//
//  Created on 6/7/25.
//

import CatbirdShared
import Foundation
import OSLog
import Petrel
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class FeedWidgetDataProvider {
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedWidgetDataProvider")
  private let sharedDefaults = AppGroupConstants.sharedDefaults

  static let shared = FeedWidgetDataProvider()

  /// The DID of the currently active account, used to scope widget data keys
  private var accountDID: String = ""

  /// The posts each widget feed was last built from, for the active account, keyed by
  /// configuration key. A moderation policy change rebuilds the stored widget posts from these
  /// without a network load.
  private var widgetSources: [String: WidgetFeedSource] = [:]
  /// In-memory uri+cid post IDs from the last write, keyed by configKey.
  private var lastSignatures: [String: [String]] = [:]
  private var hasConfiguredFeedWidgets: Bool? = nil
  private var configuredFeedKeys: Set<String>? = nil
  private var isQueryingConfigurations = false
  private var moderationPolicyObserver: NSObjectProtocol?
  private var ageAccessObserver: NSObjectProtocol?
  private var activeObserver: NSObjectProtocol?
  #if os(iOS)
    private let trendingWidget = TrendingWidgetExporter()
  #endif
  private init() {
    moderationPolicyObserver = NotificationCenter.default.addObserver(
      forName: .moderationPolicyDidChange, object: nil, queue: .main
    ) { [weak self] notification in
      let originDID = notification.userInfo?["accountDID"] as? String
      MainActor.assumeIsolated { self?.rebuildAfterModerationPolicyChange(originDID: originDID) }
    }
    ageAccessObserver = NotificationCenter.default.addObserver(
      forName: .platformAgeAccessDidChange, object: nil, queue: .main
    ) { [weak self] notification in
      let originDID = notification.userInfo?["accountDID"] as? String
      MainActor.assumeIsolated { self?.handleAgeAccessChange(originDID: originDID) }
    }
    refreshWidgetConfigurations()
    #if canImport(UIKit)
    activeObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshWidgetConfigurations() }
    }
    #endif
  }

  /// Configure the provider with the active account DID for key scoping
  func configure(accountDID: String) {
    if accountDID != self.accountDID {
      widgetSources.removeAll()
      lastSignatures.removeAll()
      refreshWidgetConfigurations()
    }
    self.accountDID = accountDID
    // Write active DID so widget knows which account is current
    sharedDefaults?.set(accountDID, forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
    clearExportedPostsIfRequired()
    #if os(iOS)
      trendingWidget.activate(accountDID: accountDID)
    #endif
  }

  /// Updates widget data from a feed's posts
  func updateWidgetData(from posts: [CachedFeedViewPost], feedType: FetchType) {
    // Use the enhanced version by default for better functionality
    updateWidgetDataEnhanced(from: posts, feedType: feedType)
  }

  /// Maps internal FetchType to the feed type label stored with widget data
  private func mapFeedType(_ fetchType: FetchType) -> String {
    switch fetchType {
    case .feed:
      return "feed"
    default:
      return "timeline"
    }
  }

  /// Updates user's pinned and saved feeds for widget access
  func updateSharedFeedPreferences(
    pinnedFeeds: [String], savedFeeds: [String], feedGenerators: [String: String] = [:]
  ) {
    guard let sharedDefaults = sharedDefaults else {
      logger.error("Failed to access shared defaults for feed preferences")
      return
    }

    do {
      let encoder = SharedIPCSerialization.makeEncoder()

      let didSuffix = accountDID.isEmpty ? "" : ".\(accountDID)"

      // Store pinned feeds (DID-scoped)
      let pinnedData = try encoder.encode(pinnedFeeds)
      sharedDefaults.set(pinnedData, forKey: "\(AppGroupConstants.UserDefaultsKeys.pinnedFeedsPrefix)\(didSuffix)")

      // Store saved feeds (DID-scoped)
      let savedData = try encoder.encode(savedFeeds)
      sharedDefaults.set(savedData, forKey: "\(AppGroupConstants.UserDefaultsKeys.savedFeedsPrefix)\(didSuffix)")

      // Store feed generator info (URI -> display name mapping, DID-scoped)
      let generatorData = try encoder.encode(feedGenerators)
      sharedDefaults.set(generatorData, forKey: "\(AppGroupConstants.UserDefaultsKeys.feedGeneratorsPrefix)\(didSuffix)")

      logger.info(
        "Updated shared feed preferences: \(pinnedFeeds.count) pinned, \(savedFeeds.count) saved")
    } catch {
      logger.error("Failed to encode feed preferences: \(error.localizedDescription)")
    }
  }

  /// Loads available pinned/saved feeds from shared preferences
  func getAvailableFeeds() -> (pinned: [String], saved: [String], generators: [String: String]) {
    guard let sharedDefaults = sharedDefaults else {
      logger.error("Failed to access shared defaults")
      return ([], [], [:])
    }

    let didSuffix = accountDID.isEmpty ? "" : ".\(accountDID)"

    // Load pinned feeds (DID-scoped)
    let pinnedFeeds: [String] = {
      guard let data = sharedDefaults.data(forKey: "\(AppGroupConstants.UserDefaultsKeys.pinnedFeedsPrefix)\(didSuffix)") else { return [] }
      return SharedIPCSerialization.decode([String].self, from: data, context: "FeedWidgetDataProvider.pinnedFeeds") ?? []
    }()

    // Load saved feeds (DID-scoped)
    let savedFeeds: [String] = {
      guard let data = sharedDefaults.data(forKey: "\(AppGroupConstants.UserDefaultsKeys.savedFeedsPrefix)\(didSuffix)") else { return [] }
      return SharedIPCSerialization.decode([String].self, from: data, context: "FeedWidgetDataProvider.savedFeeds") ?? []
    }()

    // Load feed generators (DID-scoped)
    let feedGenerators: [String: String] = {
      guard let data = sharedDefaults.data(forKey: "\(AppGroupConstants.UserDefaultsKeys.feedGeneratorsPrefix)\(didSuffix)") else { return [:] }
      return SharedIPCSerialization.decode([String: String].self, from: data, context: "FeedWidgetDataProvider.feedGenerators") ?? [:]
    }()

    return (pinnedFeeds, savedFeeds, feedGenerators)
  }

  /// Updates widget data with enhanced metadata and configuration support.
  /// Only the Following timeline and feed generators have widget configurations;
  /// lists, profiles and likes are ignored so they never overwrite a widget's posts.
  func updateWidgetDataEnhanced(from posts: [CachedFeedViewPost], feedType: FetchType) {
    guard let configKey = createConfigurationKey(feedType: feedType) else { return }
    guard !accountDID.isEmpty else { return }
    guard allowsContentExport() else {
      clearExportedPostsIfRequired()
      return
    }

    // Skip export entirely when no widget is configured on this device or for this feed (P233)
    if hasConfiguredFeedWidgets == false { return }
    if let configured = configuredFeedKeys, !configured.contains(configKey) { return }

    // Skip moderation, write, and reload when the uri+cid signature of the top posts is unchanged
    let prefixPosts = Array(posts.prefix(FeedWidgetPosts.sourceLimit))
    let currentSignature = prefixPosts.map(\.id)
    if let last = lastSignatures[configKey], last == currentSignature {
      return
    }

    let source = WidgetFeedSource(
      posts: prefixPosts.compactMap { try? $0.feedViewPostBox },
      feedType: mapFeedType(feedType),
      totalPostCount: posts.count,
      loadedAt: Date())
    widgetSources[configKey] = source
    if writeWidgetData(source, configKey: configKey) {
      lastSignatures[configKey] = currentSignature
      reloadFeedTimelines(for: configKey)
    }
  }
  /// Rewrites every widget feed built this session when the active account's moderation policy
  /// changes, then requests that WidgetKit refresh the displayed entries.
  private func rebuildAfterModerationPolicyChange(originDID: String?) {
    guard !accountDID.isEmpty, originDID == accountDID else { return }
    #if os(iOS)
      trendingWidget.refresh()
    #endif
    guard allowsContentExport() else {
      clearExportedPostsIfRequired()
      return
    }
    guard !widgetSources.isEmpty else { return }
    lastSignatures.removeAll()
    for (configKey, source) in widgetSources where writeWidgetData(source, configKey: configKey) {
      reloadFeedTimelines(for: configKey)
    }
  }

  private func handleAgeAccessChange(originDID: String?) {
    guard originDID == accountDID, !accountDID.isEmpty else { return }
    guard allowsContentExport() else {
      #if os(iOS)
        trendingWidget.refresh(allowRequest: false)
      #endif
      clearExportedPostsIfRequired()
      return
    }
    rebuildAfterModerationPolicyChange(originDID: originDID)
  }

  private func allowsContentExport() -> Bool {
    guard !Self.isAppLockBlockingExport(),
      let appState = AppStateManager.shared.lifecycle.appState,
      appState.userDID == accountDID
    else { return false }
    return appState.ageAccess.allows(.generalContent)
  }

  private func clearExportedPostsIfRequired() {
    if Self.isAppLockBlockingExport() {
      clearExportedPosts()
      return
    }
    guard let appState = AppStateManager.shared.lifecycle.appState,
      appState.userDID == accountDID,
      appState.ageAccess.signal.requirement == .ageCheckRequired,
      !appState.ageAccess.allows(.generalContent)
    else { return }
    clearExportedPosts()
  }

  /// An OS restriction also covers widgets explicitly configured for another signed-in account.
  /// Remove only regenerable post payloads, including feeds not loaded in this process. Keep
  /// account and feed preferences; no age response or verification state enters the App Group.
  func clearExportedPosts() {
    widgetSources.removeAll()
    lastSignatures.removeAll()
    if let sharedDefaults {
      for key in sharedDefaults.dictionaryRepresentation().keys
      where key.hasPrefix("widgetData_") || key.hasPrefix(FeedWidgetConstants.feedDataKey) {
        sharedDefaults.removeObject(forKey: key)
      }
    }
    reloadFeedTimelines()
  }

  private func reloadFeedTimelines(for configKey: String? = nil) {
    WidgetCenter.shared.reloadTimelines(ofKind: "CatbirdFeedWidget")
    // CatbirdFeedRectangular only ever displays the Following timeline (P233)
    if configKey == nil || configKey == FeedWidgetConstants.timelineConfigKey {
      WidgetCenter.shared.reloadTimelines(ofKind: "CatbirdFeedRectangular")
    }
  }

  /// Writes the moderated widget posts for one configuration and reports whether it did.
  /// Nothing is written until the widget's account has a server-confirmed moderation policy.
  private func writeWidgetData(_ source: WidgetFeedSource, configKey: String) -> Bool {
    guard let policy = activeModerationPolicy() else {
      logger.info("Skipped widget update until the account's moderation policy is confirmed")
      return false
    }
    guard let sharedDefaults = sharedDefaults else {
      logger.error("Failed to access shared defaults")
      return false
    }

    let signpostState = PerformanceSignposts.beginInterval("WidgetExport")
    defer { PerformanceSignposts.endInterval("WidgetExport", signpostState) }

    let widgetPosts = FeedWidgetPosts.make(from: source.posts.map(\.value), policy: policy)
    let feedWidgetData = FeedWidgetDataEnhanced(
      posts: widgetPosts,
      feedType: source.feedType,
      lastUpdated: source.loadedAt,
      totalPostCount: source.totalPostCount
    )

    do {
      let encoder = SharedIPCSerialization.makeEncoder()
      let data = try encoder.encode(feedWidgetData)

      // Save to the configuration-specific key the widget reads (DID-scoped)
      sharedDefaults.set(data, forKey: "\(configKey).\(accountDID)")

      logger.info(
        "Updated enhanced widget data with \(widgetPosts.count) posts for feed type: \(source.feedType) (key: \(configKey))"
      )
      return true
    } catch {
      logger.error("Failed to encode enhanced widget data: \(error.localizedDescription)")
      return false
    }
  }

  /// The active account's moderation policy, when that account is the widget's account and its
  /// preferences have been confirmed with the server.
  private func activeModerationPolicy() -> ModerationPolicy? {
    guard let appState = AppStateManager.shared.lifecycle.appState,
      appState.userDID == accountDID,
      appState.ageAccess.allows(.generalContent)
    else { return nil }
    let policy = appState.moderationPolicy
    guard policy.isConfirmed, policy.accountDID == accountDID else { return nil }
    return policy
  }

  /// The storage key the widget reads for this feed (same rule as the widget's
  /// FeedWidgetProvider). Nil for feed types no widget configuration can show.
  private func createConfigurationKey(feedType: FetchType) -> String? {
    switch feedType {
    case .timeline:
      return FeedWidgetConstants.timelineConfigKey
    case .feed(let uri):
      return FeedWidgetConstants.configKey(forFeedURI: uri.uriString())
    default:
      return nil
    }
  }

  /// Removes everything the widgets know about `did` (saved posts and feed
  /// preferences) and reloads every widget, so a signed-out or removed account's
  /// posts stop appearing on the Home Screen.
  func clearWidgetData(for did: String) {
    guard !did.isEmpty else { return }
    #if os(iOS)
      trendingWidget.signedOut(did)
    #endif
    guard let sharedDefaults = sharedDefaults else {
      logger.error("Failed to access shared defaults")
      return
    }

    let accountPrefixes = [
      "widgetData_", FeedWidgetConstants.feedDataKey, "pinnedFeeds", "savedFeeds", "feedGenerators",
    ]
    let suffix = ".\(did)"
    for key in sharedDefaults.dictionaryRepresentation().keys
    where key.hasSuffix(suffix) && accountPrefixes.contains(where: { key.hasPrefix($0) }) {
      sharedDefaults.removeObject(forKey: key)
    }

    if accountDID == did {
      accountDID = ""
      widgetSources.removeAll()
      lastSignatures.removeAll()
    }
    WidgetCenter.shared.reloadAllTimelines()

    logger.info("Cleared widget data for a signed-out account")
  }

  /// Queries WidgetCenter for currently configured widgets once per session and on foreground.
  private func refreshWidgetConfigurations() {
    guard !isQueryingConfigurations else { return }
    isQueryingConfigurations = true
    #if os(iOS)
    Task { @MainActor [weak self] in
      defer { self?.isQueryingConfigurations = false }
      do {
        let widgets = try await WidgetCenter.shared.currentConfigurations()
        let feedWidgets = widgets.filter {
          $0.kind == "CatbirdFeedWidget" || $0.kind == "CatbirdFeedRectangular"
        }
        guard let self else { return }
          self.trendingWidget.configurationsChanged(
            installed: widgets.contains { $0.kind == TrendingWidgetSnapshot.kind })
        if feedWidgets.isEmpty {
          self.hasConfiguredFeedWidgets = false
          self.configuredFeedKeys = []
        } else {
          self.hasConfiguredFeedWidgets = true
          self.configuredFeedKeys = feedWidgets.allSatisfy { $0.kind == "CatbirdFeedRectangular" }
            ? [FeedWidgetConstants.timelineConfigKey] : nil
        }
      } catch {
        self?.hasConfiguredFeedWidgets = true
        self?.configuredFeedKeys = nil
      }
    }
    #else
    hasConfiguredFeedWidgets = true
    configuredFeedKeys = nil
    isQueryingConfigurations = false
    #endif
  }
}

// MARK: - Widget moderation

/// The posts one widget feed was built from.
private struct WidgetFeedSource {
  let posts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>]
  let feedType: String
  let totalPostCount: Int
  /// When the feed delivered these posts; a rebuild keeps it, since the posts are no newer.
  let loadedAt: Date
}

/// Builds the posts the feed widget stores in the shared App Group under the account's moderation
/// policy. The widget is a list surface with no warnings or reveal controls, so a post a list would
/// filter or put behind a warning is left out, and blurred media and avatars are omitted.
enum FeedWidgetPosts {
  /// How many of a feed's newest posts are kept to build widget posts from.
  static let sourceLimit = 30
  /// How many posts the widget data holds.
  static let postLimit = 15

  /// The widget posts for `posts`, in order, at most `postLimit`.
  static func make(from posts: [AppBskyFeedDefs.FeedViewPost], policy: ModerationPolicy) -> [WidgetPost] {
    var result: [WidgetPost] = []
    for post in posts {
      guard let widgetPost = widgetPost(from: post, policy: policy) else { continue }
      result.append(widgetPost)
      if result.count == postLimit { break }
    }
    return result
  }

  /// The widget post for `feedPost`, or `nil` when the widget must not show it: the list context
  /// filters or blurs it. Image and video thumbnails are omitted when the media is blurred, and
  /// the author avatar when the avatar is blurred.
  static func widgetPost(from feedPost: AppBskyFeedDefs.FeedViewPost, policy: ModerationPolicy) -> WidgetPost? {
    let post = feedPost.post
    guard let postRecord = post.record.decoded(AppBskyFeedPost.self) else {
      return nil
    }

    let decision = policy.decide(post: post)
    let list = decision.ui(.contentList)
    guard !list.filter, !list.blur else { return nil }
    let showsMedia = !decision.ui(.contentMedia).blur
    let showsAvatar = !decision.ui(.avatar).blur

    return WidgetPost(
      id: post.cid.string,
      authorName: post.author.displayName ?? post.author.handle.description,
      authorHandle: "@\(post.author.handle)",
      authorAvatarURL: showsAvatar ? post.author.avatar?.uriString() : nil,
      text: postRecord.text.trimmingCharacters(in: .whitespacesAndNewlines),
      timestamp: post.indexedAt.date,
      likeCount: post.likeCount ?? 0,
      repostCount: post.repostCount ?? 0,
      replyCount: post.replyCount ?? 0,
      imageURLs: showsMedia ? mediaURLs(in: post.embed) : [],
      isRepost: feedPost.reason != nil,
      repostAuthorName: repostAuthorName(from: feedPost.reason)
    )
  }

  /// Full-size image URLs, or the video thumbnail, of the post's own media.
  private static func mediaURLs(in embed: AppBskyFeedDefs.PostViewEmbedUnion?) -> [String] {
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      return imagesView.images.map { $0.fullsize.uriString() }
    case .appBskyEmbedGalleryView(let galleryView):
      return galleryImageURLs(galleryView)
    case .appBskyEmbedRecordWithMediaView(let recordWithMediaView):
      if case .appBskyEmbedImagesView(let imagesView) = recordWithMediaView.media {
        return imagesView.images.map { $0.fullsize.uriString() }
      }
      if case .appBskyEmbedGalleryView(let galleryView) = recordWithMediaView.media {
        return galleryImageURLs(galleryView)
      }
      return []
    case .appBskyEmbedVideoView(let videoView):
      return [videoView.thumbnail?.uriString()].compactMap { $0 }
    default:
      return []
    }
  }

  private static func galleryImageURLs(_ galleryView: AppBskyEmbedGallery.View) -> [String] {
    galleryView.items.compactMap { item in
      guard case .appBskyEmbedGalleryViewImage(let image) = item else { return nil }
      return image.fullsize.uriString()
    }
  }

  private static func repostAuthorName(from reason: AppBskyFeedDefs.FeedViewPostReasonUnion?) -> String? {
    guard case .appBskyFeedDefsReasonRepost(let repostReason) = reason else { return nil }
    return repostReason.by.displayName ?? repostReason.by.handle.description
  }
}
