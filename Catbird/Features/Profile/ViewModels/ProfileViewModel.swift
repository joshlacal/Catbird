import Foundation
import OSLog
import Observation
import Petrel
import SwiftUI
import SwiftData
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
@Observable final class ProfileViewModel: StateInvalidationSubscriber, Hashable, Equatable {
  // MARK: - Properties

  // CRITICAL: Reduced observable properties to prevent Swift metadata cache corruption
  // Only the most essential properties are observable
  private(set) var profile: AppBskyActorDefs.ProfileViewDetailed?
  // The post tabs render straight from these rows, each boxed once when its page arrives and
  // kept only here. A row id appears at most once per tab (see `appendingUnique`).
  private(set) var boxedPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] = [] {
    didSet { rebuildDisplayPosts() }
  }
  private(set) var boxedReplies: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] = []
  private(set) var boxedPostsWithMedia: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] = []
  private(set) var isLoading = false
  private(set) var error: Error?
  var selectedProfileTab: ProfileTab = .posts
  /// Boxed once per first page, so the list compares the pinned row by pointer.
  private(set) var pinnedPost: EquatableBox<AppBskyFeedDefs.FeedViewPost>? {
    didSet { rebuildDisplayPosts() }
  }

  /// Precomputed `pinnedPost + boxedPosts` so `UnifiedProfileContentView` reads it in O(1)
  /// without copying and shifting the array on every `body` pass.
  @ObservationIgnored private var _displayPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] = []

  var displayPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] {
    _ = boxedPosts.count
    _ = pinnedPost != nil
    return _displayPosts
  }

  private func rebuildDisplayPosts() {
    guard let pinned = pinnedPost else {
      _displayPosts = boxedPosts
      return
    }
    var combined: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] = []
    combined.reserveCapacity(boxedPosts.count + 1)
    combined.append(pinned)
    combined.append(contentsOf: boxedPosts)
    _displayPosts = combined
  }

  // Non-observable properties to reduce metadata cache pressure
  private var _likes: [AppBskyFeedDefs.FeedViewPost] = []
  private var _otherUserLikes: [AppBskyFeedDefs.PostView] = []
  private var _lists: [AppBskyGraphDefs.ListView] = []
  private var _starterPacks: [AppBskyGraphDefs.StarterPackViewBasic] = []
  private var _feeds: [AppBskyFeedDefs.GeneratorView] = []
  private var _knownFollowers: [AppBskyActorDefs.ProfileView] = []
  private var _inFlightFeedTypes: Set<FeedType> = []
  private var _isLoadingLikes = false
  // One flag per More section: the sections share the profile screen's view model, and a
  // page still loading in one (the next page of Lists after the reader went back) must not
  // turn away another section's first load.
  private var _isLoadingLists = false
  private var _isLoadingStarterPacks = false
  private var _isLoadingFeeds = false
  /// Each More section's load in flight, run by `loadSection(_:reset:)` and mirrored by the
  /// section's flag above. Two copies of one section share this view model too, so a copy's
  /// first load can find the other copy's load here and wait for it.
  @ObservationIgnored private var sectionLoads: [MoreSection: SectionLoad] = [:]
  /// How many first loads wait for each section's load in flight. Tests read it to know that
  /// a copy is waiting before they let that load end.
  @ObservationIgnored private(set) var sectionLoadWaiters: [MoreSection: Int] = [:]
  private var _isLoadingKnownFollowers = false
  
  // Labeler-specific properties
  private(set) var labelerDetails: AppBskyLabelerDefs.LabelerViewDetailed?
  private(set) var isSubscribedToLabeler = false
  private(set) var isLabelerLiked = false
  private(set) var labelerLikeCount = 0
  private var labelerLikeURI: ATProtocolURI?
  
  // Computed properties for non-observable data
  var likes: [AppBskyFeedDefs.FeedViewPost] { _likes }
  var otherUserLikes: [AppBskyFeedDefs.PostView] { _otherUserLikes }
  var lists: [AppBskyGraphDefs.ListView] { _lists }

  /// The profile aggregate can include lists that getLists never returns. Only show a
  /// positive count after reaching the last page of the lists the reader can open.
  var visibleListCount: Int? {
    if !hasMoreLists { return lists.count }
    return lists.isEmpty && profile?.associated?.lists == 0 ? 0 : nil
  }

  var starterPacks: [AppBskyGraphDefs.StarterPackViewBasic] { _starterPacks }
  var feeds: [AppBskyFeedDefs.GeneratorView] { _feeds }
  var knownFollowers: [AppBskyActorDefs.ProfileView] { _knownFollowers }
  func isLoadingMore(for tab: ProfileTab) -> Bool {
    switch tab {
    case .posts: _inFlightFeedTypes.contains(.posts)
    case .replies: _inFlightFeedTypes.contains(.replies)
    case .media: _inFlightFeedTypes.contains(.media)
    default: false
    }
  }
  var isLoadingLikes: Bool { _isLoadingLikes }
  var isLoadingLists: Bool { _isLoadingLists }
  var isLoadingStarterPacks: Bool { _isLoadingStarterPacks }
  var isLoadingFeeds: Bool { _isLoadingFeeds }
  var isLoadingKnownFollowers: Bool { _isLoadingKnownFollowers }
  
  /// Check if this profile is a labeler
  var isLabeler: Bool {
    // A profile is a labeler if it has loaded labeler details OR
    // if the associated labeler field is set to true
    if labelerDetails != nil {
      return true
    }
    if userDID == ModerationPrefs.blueskyModerationDID {
      return true
    }
    // Check if associated.labeler is explicitly true (not just present)
    if let labeler = profile?.associated?.labeler, labeler == true {
      return true
    }
    return false
  }

  /// The Follow button's write state, kept here because the header's own state resets when
  /// its list cell is reused. See ProfileFollowWrites.
  let followWrites = ProfileFollowWrites()

  // Pagination tracking. Each flag turns false once the server stops returning a cursor.
  private(set) var hasMoreStarterPacks = false
  private(set) var hasMorePosts = true
  private(set) var hasMoreReplies = true
  private(set) var hasMoreMedia = true
  /// Post tabs whose first page has come back, even empty. A return to the screen loads again
  /// only the others (a first page that failed or was cancelled): an account whose latest 150
  /// items hold no reply to others ends with no replies and a cursor, and must not page five
  /// times on every return.
  @ObservationIgnored private var tabsWithFirstPage: Set<ProfileTab> = []
  /// Whether getKnownFollowers has answered for this profile, even with nobody.
  @ObservationIgnored private(set) var hasLoadedKnownFollowers = false
  private(set) var hasMoreLikes = true
  /// Whether the last request for the next page of likes failed. The list stops asking for
  /// more until the reader taps Try Again or refreshes, instead of retrying the same page.
  private(set) var likesNextPageFailed = false
  private(set) var hasMoreLists = true
  private(set) var hasMoreFeeds = true

  // Pagination cursors
  private var postsCursor: String?
  private var repliesCursor: String?
  private var mediaPostsCursor: String?
  private var likesCursor: String?
  private var listsCursor: String?
  private var starterPacksCursor: String?
  private var feedsCursor: String?

  // Dependencies
  private let client: ATProtoClient?
  let userDID: String  // This is the DID of the profile we're viewing (made public for stable view ID)
  let currentUserDID: String?  // This is the logged-in user's DID
  private let logger = Logger(subsystem: "blue.catbird", category: "ProfileViewModel")
  private weak var stateInvalidationBus: StateInvalidationBus?
  
  // Task management to prevent crashes
  private var activeLoadTasks: Set<Task<Void, Never>> = []
  
  // Unique instance identifier to prevent metadata cache conflicts
  private let instanceId = UUID().uuidString
  
  /// The ProfileOpen interval, open from the first load until the first post row appears or
  /// the screen shows that none will. Only the first load of a view model is measured.
  @ObservationIgnored private var openSignpost: OSSignpostID?
  @ObservationIgnored private var hasBegunOpenSignpost = false
  @ObservationIgnored private var hasMarkedOpenHeaderReady = false

  /// Whether a successful header load has already chosen the opening tab. Only the first one
  /// does: later loads (pull to refresh, the reload after a follow, the refresh of a stale header
  /// on return, a mute or block) must not move a reader who chose Posts back to Labels.
  @ObservationIgnored private var hasAppliedDefaultTab = false

  // Check if this is the current user's profile - comparing correctly
  var isCurrentUser: Bool {
    if let profile = profile {
      return profile.did.didString() == currentUserDID
    }
    if let currentUserDID = currentUserDID, !currentUserDID.isEmpty {
      return userDID == currentUserDID
    }
    return false
  }

  // MARK: - Initialization

  init(client: ATProtoClient?, userDID: String, currentUserDID: String?, stateInvalidationBus: StateInvalidationBus? = nil) {
    self.client = client
    self.userDID = userDID
    self.currentUserDID = currentUserDID
    self.stateInvalidationBus = stateInvalidationBus
    if userDID == ModerationPrefs.blueskyModerationDID {
      self.selectedProfileTab = .labelerInfo
    }
    
      logger.debug("ProfileViewModel[\(self.instanceId)]: Initializing for userDID: \(userDID)")
    
    // Subscribe immediately on the main actor so confirmed edits and other invalidation
    // events are never missed during a deferred window.
    stateInvalidationBus?.subscribe(self)
  }
  
  isolated deinit {
    logger.debug("ProfileViewModel[\(self.instanceId)]: Deinitializing")
    endOpenSignpost(.left)
    
    // Cancel all active tasks to prevent crashes
    for task in activeLoadTasks {
      task.cancel()
    }
    activeLoadTasks.removeAll()
    
    // Unsubscribe from state invalidation events
    stateInvalidationBus?.unsubscribe(self)
  }

  // MARK: - Open Signpost

  /// Starts the ProfileOpen interval. Only the first load of this view model is measured.
  func beginOpenSignpost() {
    guard !hasBegunOpenSignpost else { return }
    hasBegunOpenSignpost = true
    openSignpost = PerformanceSignposts.beginProfileOpen()
  }

  /// Whether a ProfileOpen interval is still open.
  var isOpenSignpostActive: Bool { openSignpost != nil }

  /// Ends ProfileOpen when the first post row, or the pinned post, appears. Every row calls
  /// this as it appears; only the first call does anything.
  func markFirstPostVisible() {
    endOpenSignpost(.firstRow)
  }

  /// Called when the first load finishes. Ends ProfileOpen if the screen will show no post row;
  /// a tab with rows waits for its first row to appear (it may be below a long header).
  func endOpenSignpostIfNothingToShow() {
    guard isOpenSignpostActive else { return }
    let outcome = Self.openOutcomeWithoutRows(
      hasProfile: profile != nil, tab: selectedProfileTab, tabIsEmpty: selectedTabIsEmpty
    )
    if let outcome { endOpenSignpost(outcome) }
  }

  /// Ends ProfileOpen when the user leaves before any row appeared.
  func abandonOpenSignpost() {
    endOpenSignpost(.left)
  }

  /// How ProfileOpen ends when its first load finishes, or nil while a row is still to appear.
  nonisolated static func openOutcomeWithoutRows(
    hasProfile: Bool, tab: ProfileTab, tabIsEmpty: Bool
  ) -> ProfileOpenOutcome? {
    // The error screen replaces the tabs, even when the first page did load.
    guard hasProfile else { return .failed }
    switch tab {
    case .posts, .replies, .media:
      return tabIsEmpty ? .noRows : nil
    default:
      return .nonPostTab
    }
  }

  private var selectedTabIsEmpty: Bool {
    switch selectedProfileTab {
    case .posts: boxedPosts.isEmpty && pinnedPost == nil
    case .replies: boxedReplies.isEmpty
    case .media: boxedPostsWithMedia.isEmpty
    default: true
    }
  }

  private func endOpenSignpost(_ outcome: ProfileOpenOutcome) {
    guard let openSignpost else { return }
    self.openSignpost = nil
    PerformanceSignposts.endProfileOpen(id: openSignpost, outcome: outcome)
  }

  // MARK: - Rows

  /// `existing` followed by the rows of `page` whose id it does not already hold, in API order.
  /// An author feed can return a post again on a later page, and the same post twice in one page.
  /// A repost has its own id (Petrel `FeedViewPost.id`), so it stays next to its original. The
  /// pinned post is not part of `existing`: on another account's profile the AppView also returns
  /// it in time order, and that copy is kept.
  nonisolated static func appendingUnique(
    _ page: [EquatableBox<AppBskyFeedDefs.FeedViewPost>],
    to existing: [EquatableBox<AppBskyFeedDefs.FeedViewPost>]
  ) -> [EquatableBox<AppBskyFeedDefs.FeedViewPost>] {
    var seen = Set(existing.map { $0.value.id })
    var combined = existing
    combined.reserveCapacity(existing.count + page.count)
    for box in page where seen.insert(box.value.id).inserted {
      combined.append(box)
    }
    return combined
  }

  /// Whether an author-feed item belongs on the Replies tab: a reply, not a repost, whose
  /// parent is by someone else (or can't be shown). Without reposts every item is by the
  /// profile, so the item's own author stands in for the profile's DID. That holds even when
  /// the screen was opened by handle and the profile has not loaded yet.
  nonisolated static func isReplyToOthers(_ post: AppBskyFeedDefs.FeedViewPost) -> Bool {
    guard post.reason == nil, let reply = post.reply else { return false }
    switch reply.parent {
    case .appBskyFeedDefsPostView(let parentPost):
      return parentPost.author.did != post.post.author.did
    case .appBskyFeedDefsNotFoundPost, .appBskyFeedDefsBlockedPost, .unexpected:
      return true
    }
  }

  // MARK: - Public Methods

  /// Loads the user profile with enhanced crash protection
  func loadProfile() async {
    guard let client = client else {
      await MainActor.run {
        self.error = ProfileError.clientNotAvailable
        self.isLoading = false
      }
      return
    }
    
    // Validate userDID to prevent AT Protocol errors
    guard !userDID.isEmpty && userDID != "fallback" && userDID != "unknown" else {
      await MainActor.run {
        self.error = ProfileError.invalidUserDID
        self.isLoading = false
      }
      return
    }

    await MainActor.run {
      self.isLoading = true
      self.error = nil
    }

    do {
      let (responseCode, profileData) = try await client.app.bsky.actor.getProfile(
        input: .init(actor: try ATIdentifier(string: userDID))
      )
      let cachedSpamLabels = await fetchCachedSpamLabelsIfLoaded(
        responseCode: responseCode,
        profileData: profileData
      )

      await MainActor.run {
        // A cancelled load keeps the profile already shown, but must not leave the screen
        // loading: empty tabs would show a spinner until some later load finished.
        guard !Task.isCancelled else {
          self.isLoading = false
          logger.debug("ProfileViewModel[\(self.instanceId)]: Task cancelled during profile load")
          return
        }

        if responseCode == 200, let profile = profileData {
          self.applyLoadedProfile(profile, cachedSpamLabels: cachedSpamLabels, client: client)
        } else {
          // Petrel drops the XRPC error body, so map by status: getProfile answers 400 for
          // deactivated, suspended and unknown accounts.
          let profileError: ProfileError = (responseCode == 400 || responseCode == 404)
            ? .unavailable
            : .httpError(responseCode)
          self.error = profileError
          logger.error("ProfileViewModel[\(self.instanceId)]: Failed to load profile - HTTP \(responseCode)")
        }
        self.isLoading = false
      }

      // Donate after the header has its data, never ahead of it. Not awaited.
      if responseCode == 200, let profile = profileData {
        Task(priority: .utility) {
          await SpotlightEntityDonator.shared.donate(profiles: [profile])
        }
      }

      // Load labeler details if this is a labeler profile
      if isLabeler {
        await loadLabelerDetails()
      }
    } catch {
      await MainActor.run {
        guard !Task.isCancelled else {
          self.isLoading = false
          logger.debug("ProfileViewModel[\(self.instanceId)]: Task cancelled during error handling")
          return
        }
        
        self.error = error
        self.isLoading = false
        logger.error("ProfileViewModel[\(self.instanceId)]: Error loading profile: \(error.localizedDescription)")
      }
    }
  }

  /// Opens a labeler on Labels instead of Posts, on the first successful header load only.
  func applyDefaultTabForLoadedProfile() {
    guard !hasAppliedDefaultTab else { return }
    hasAppliedDefaultTab = true
    if isLabeler && selectedProfileTab == .posts {
      selectedProfileTab = .labelerInfo
    }
  }

  private func fetchCachedSpamLabelsIfLoaded(
    responseCode: Int,
    profileData: AppBskyActorDefs.ProfileViewDetailed?
  ) async -> [ComAtprotoLabelDefs.Label]? {
    guard responseCode == 200, let loaded = profileData else { return nil }
    return await CatbirdSpamLabelHydrator.shared.cachedLabels(for: loaded.did.didString())
  }

  private func applyLoadedProfile(
    _ profile: AppBskyActorDefs.ProfileViewDetailed,
    cachedSpamLabels: [ComAtprotoLabelDefs.Label]?,
    client: ATProtoClient
  ) {
    let resolvedDID = profile.did.didString()
    let initialProfile: AppBskyActorDefs.ProfileViewDetailed
    if let cachedSpamLabels, !cachedSpamLabels.isEmpty {
      let key = CatbirdSpamLabelHydrator.canonicalActorDID(resolvedDID) ?? resolvedDID.lowercased()
      initialProfile = CatbirdSpamLabelHydrator.hydrateProfile(profile, labelsByDID: [key: cachedSpamLabels])
    } else {
      initialProfile = profile
    }
    self.profile = initialProfile
    self.error = nil
    if !self.hasMarkedOpenHeaderReady, let openSignpost = self.openSignpost {
      self.hasMarkedOpenHeaderReady = true
      PerformanceSignposts.profileOpenHeaderReady(id: openSignpost)
    }
    logger.debug("ProfileViewModel[\(self.instanceId)]: Successfully loaded profile for \(profile.handle)")
    self.applyDefaultTabForLoadedProfile()
    if cachedSpamLabels == nil {
      self.hydrateSpamLabelsInBackground(for: profile, client: client)
    }
  }

  /// Hydrates Catbird anti-spam labels for the loaded profile without delaying header rendering.
  private func hydrateSpamLabelsInBackground(
    for loadedProfile: AppBskyActorDefs.ProfileViewDetailed,
    client: ATProtoClient
  ) {
    let targetDID = loadedProfile.did.didString()
    let task = Task { @MainActor [weak self] in
      let labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(
        dids: [targetDID],
        client: client
      )
      guard let self, !Task.isCancelled, !labelsByDID.isEmpty else { return }
      guard let current = self.profile, current.did == loadedProfile.did else { return }
      let hydrated = CatbirdSpamLabelHydrator.hydrateProfile(current, labelsByDID: labelsByDID)
      if hydrated.labels?.count != current.labels?.count {
        self.profile = hydrated
      }
    }
    activeLoadTasks.insert(task)
  }

  /// Reloads the header once the AppView has had a moment to index a follow or unfollow, so
  /// the counts and `viewer.following` catch up. A newer write replaces a reload still waiting.
  func refreshHeaderAfterFollowWrite() {
    followWrites.scheduleRefresh { [weak self] in
      await self?.loadProfile()
    }
  }

  /// Loads the first page of the user's posts, replacing anything already loaded.
  func loadPosts() async {
    await loadFeed(type: .posts, resetCursor: true)
  }

  /// Appends the next page of posts, if there is one.
  func loadMorePosts() async {
    guard hasMorePosts, postsCursor != nil else { return }
    await loadFeed(type: .posts, resetCursor: false)
  }

  /// Loads the first page of the user's replies, replacing anything already loaded.
  func loadReplies() async {
    await loadFeed(type: .replies, resetCursor: true)
  }

  /// Appends the next page of replies, if there is one.
  func loadMoreReplies() async {
    guard hasMoreReplies, repliesCursor != nil else { return }
    await loadFeed(type: .replies, resetCursor: false)
  }

  /// Loads the first page of the user's media posts, replacing anything already loaded.
  func loadMediaPosts() async {
    await loadFeed(type: .media, resetCursor: true)
  }

  /// Appends the next page of media posts, if there is one.
  func loadMoreMediaPosts() async {
    guard hasMoreMedia, mediaPostsCursor != nil else { return }
    await loadFeed(type: .media, resetCursor: false)
  }

  /// Loads the first page of liked posts, replacing anything already loaded.
  func refreshLikes() async throws {
    likesNextPageFailed = false
    try await loadSection(.likes, reset: true)
  }

  /// Appends the next page of liked posts, if there is one.
  func loadMoreLikes() async {
    guard hasMoreLikes, likesCursor != nil else { return }
    likesNextPageFailed = false
    do {
      try await loadSection(.likes, reset: false)
    } catch {
      // A load cancelled by leaving the screen isn't a failure; it reruns on return.
      guard !(error is CancellationError), !Task.isCancelled else { return }
      likesNextPageFailed = true
      logger.error("Error loading more likes: \(error.localizedDescription)")
    }
  }

  private func fetchLikes(reset: Bool) async throws {
    guard let client = client, let profile = profile else { return }
    let cursor = reset ? nil : likesCursor

    if isCurrentUser {
      let params = AppBskyFeedGetActorLikes.Parameters(
        actor: try ATIdentifier(string: profile.did.didString()),
        limit: 20,
        cursor: cursor
      )

      let (responseCode, output) = try await client.app.bsky.feed.getActorLikes(input: params)
      try Task.checkCancellation()

      guard responseCode == 200, let feed = output?.feed else {
        logger.warning("getActorLikes returned HTTP \(responseCode)")
        throw ProfileError.httpError(responseCode)
      }
      await MainActor.run {
        if reset {
          self._likes = feed
        } else {
          self._likes.append(contentsOf: feed)
        }
        self.likesCursor = output?.cursor
        self.hasMoreLikes = output?.cursor != nil
      }
    } else {
      let result = try await ActorLikesRecordFetcher.fetchLikedPosts(
        client: client,
        actorDID: profile.did.didString(),
        cursor: cursor,
        limit: 25
      )
      try Task.checkCancellation()

      await MainActor.run {
        if reset {
          self._otherUserLikes = result.posts
        } else {
          self._otherUserLikes.append(contentsOf: result.posts)
        }
        self.likesCursor = result.cursor
        self.hasMoreLikes = result.cursor != nil
      }
    }
  }

  /// Loads known followers: people who follow this profile and whom the current user follows.
  /// The header shows only the first page, so a load replaces it. Without `reset`, a profile
  /// that already has them keeps them.
  func loadKnownFollowers(reset: Bool = false) async {
    let actor = profile?.did.didString() ?? userDID
    guard let client = client, !actor.isEmpty, actor != "fallback", actor != "unknown", actor != currentUserDID, !self.isCurrentUser, !isLoadingKnownFollowers else { return }

    if !reset && !_knownFollowers.isEmpty {
      return
    }

    // Cleared on every exit, cancellation included: a flag left set would refuse every later
    // load of this screen, pull to refresh too.
    _isLoadingKnownFollowers = true
    defer { _isLoadingKnownFollowers = false }

    do {
      let params = AppBskyGraphGetKnownFollowers.Parameters(
        actor: try ATIdentifier(string: actor),
        limit: 20
      )

      let (responseCode, output) = try await client.app.bsky.graph.getKnownFollowers(input: params)

      guard responseCode == 200, let followers = output?.followers else {
        logger.warning("Failed to load known followers: HTTP \(responseCode)")
        return
      }
      guard !Task.isCancelled else { return }
      _knownFollowers = followers
      hasLoadedKnownFollowers = true
    } catch {
      logger.error("Error loading known followers: \(error.localizedDescription)")
    }
  }

  /// Loads the first page of starter packs, replacing anything already loaded.
  func refreshStarterPacks() async throws {
    try await loadSection(.starterPacks, reset: true)
  }

  /// Appends the next page of starter packs, if there is one.
  func loadStarterPacks() async {
    guard hasMoreStarterPacks, starterPacksCursor != nil else { return }
    do {
      try await loadSection(.starterPacks, reset: false)
    } catch {
      logger.error("Error loading more starter packs: \(error.localizedDescription)")
    }
  }

  private func fetchStarterPacks(reset: Bool) async throws {
    guard let client = client, let profile = profile else { return }

    let params = AppBskyGraphGetActorStarterPacks.Parameters(
      actor: try ATIdentifier(string: profile.did.didString()),
      limit: 20,
      cursor: reset ? nil : starterPacksCursor
    )

    let (responseCode, output) = try await client.app.bsky.graph.getActorStarterPacks(
      input: params)
    try Task.checkCancellation()

    guard responseCode == 200, let packs = output?.starterPacks else {
      logger.warning("Failed to load starter packs: HTTP \(responseCode)")
      throw ProfileError.httpError(responseCode)
    }
    await MainActor.run {
      if reset {
        self._starterPacks = packs
      } else {
        self._starterPacks.append(contentsOf: packs)
      }
      self.starterPacksCursor = output?.cursor
      self.hasMoreStarterPacks = output?.cursor != nil
    }
  }

  /// Loads the first page of lists, replacing anything already loaded.
  func refreshLists() async throws {
    try await loadSection(.lists, reset: true)
  }

  /// Appends the next page of lists, if there is one.
  func loadMoreLists() async {
    guard hasMoreLists, listsCursor != nil else { return }
    do {
      try await loadSection(.lists, reset: false)
    } catch {
      logger.error("Error loading more lists: \(error.localizedDescription)")
    }
  }

  private func fetchLists(reset: Bool) async throws {
    guard let client = client, let profile = profile else { return }

    let params = AppBskyGraphGetLists.Parameters(
      actor: try ATIdentifier(string: profile.did.didString()),
      limit: 20,
      cursor: reset ? nil : listsCursor
    )

    let (responseCode, output) = try await client.app.bsky.graph.getLists(input: params)
    try Task.checkCancellation()

    guard responseCode == 200, let lists = output?.lists else {
      logger.warning("Failed to load lists: HTTP \(responseCode)")
      throw ProfileError.httpError(responseCode)
    }
    await MainActor.run {
      if reset {
        self._lists = lists
      } else {
        self._lists.append(contentsOf: lists)
      }
      self.listsCursor = output?.cursor
      self.hasMoreLists = output?.cursor != nil
    }
  }

  // MARK: - Private Methods

  /// Load different types of feeds
  private func loadFeed(type: FeedType, resetCursor: Bool) async {
    let actor = profile?.did.didString() ?? userDID
    guard let client = client, !actor.isEmpty, actor != "fallback", actor != "unknown", !_inFlightFeedTypes.contains(type) else { return }

    _inFlightFeedTypes.insert(type)

    // ProfilePage measures one "load more" request until its rows are applied, and only a
    // request that really starts (past the per-tab in-flight guard above).
    let pageSignpost = resetCursor ? nil : PerformanceSignposts.beginProfilePage()
    let rowsBefore = rowCount(for: type)
    var pageApplied = false
    defer {
      _inFlightFeedTypes.remove(type)
      if let pageSignpost {
        PerformanceSignposts.endProfilePage(
          id: pageSignpost, tab: type.rawValue, added: rowCount(for: type) - rowsBefore,
          success: pageApplied
        )
      }
    }

    do {
      let actorIdentifier = try ATIdentifier(string: actor)
      switch type {
      case .posts:
        let params = AppBskyFeedGetAuthorFeed.Parameters(
          actor: actorIdentifier,
          limit: 50,
          cursor: resetCursor ? nil : postsCursor,
          filter: "posts_and_author_threads",
          includePins: true
        )

        let (responseCode, output) = try await client.app.bsky.feed.getAuthorFeed(input: params)

        if responseCode == 200, let feed = output?.feed {
          // Extract pinned post if present (will have reason = .appBskyFeedDefsReasonPin)
          let pinned = feed.first { post in
            if case .appBskyFeedDefsReasonPin = post.reason {
              return true
            }
            return post.post.viewer?.pinned == true
          }
          
          // Remove pinned post from regular feed to avoid duplication
          let regularPosts = feed.filter { post in
            if case .appBskyFeedDefsReasonPin = post.reason {
              return false
            }
            return post.post.viewer?.pinned != true
          }
          
          if let pinned = pinned {
            logger.debug("ProfileViewModel[\(self.instanceId)]: Found pinned post: \(pinned.post.uri.uriString())")
          }
          
          let boxedPage = regularPosts.map { EquatableBox($0) }
          let boxedPinned = pinned.map { EquatableBox($0) }
          await MainActor.run {
            if resetCursor {
              self.pinnedPost = boxedPinned
              self.boxedPosts = Self.appendingUnique(boxedPage, to: [])
            } else {
              // When paginating, don't update pinned post
              self.boxedPosts = Self.appendingUnique(boxedPage, to: self.boxedPosts)
            }
            self.postsCursor = output?.cursor
            self.hasMorePosts = output?.cursor != nil
          }
          pageApplied = true
        }

      case .replies:
        // Most of an author feed is often top-level posts, so keep paging (within a small
        // budget) until enough replies to other people turn up to fill the screen.
        var cursor = resetCursor ? nil : repliesCursor
        var repliesToOthers: [AppBskyFeedDefs.FeedViewPost] = []
        var requestCount = 0
        var didReceivePage = false

        repeat {
          let params = AppBskyFeedGetAuthorFeed.Parameters(
            actor: actorIdentifier,
            limit: 30,
            cursor: cursor,
            filter: "posts_with_replies"
          )

          let (responseCode, output) = try await client.app.bsky.feed.getAuthorFeed(input: params)
          requestCount += 1

          guard responseCode == 200, let feed = output?.feed else { break }
          didReceivePage = true
          cursor = output?.cursor

          repliesToOthers.append(contentsOf: feed.filter(Self.isReplyToOthers))
        } while repliesToOthers.count < 10 && cursor != nil && requestCount < 5

        if didReceivePage {
          let nextCursor = cursor
          let boxedPage = repliesToOthers.map { EquatableBox($0) }
          await MainActor.run {
            if resetCursor {
              self.boxedReplies = Self.appendingUnique(boxedPage, to: [])
            } else {
              self.boxedReplies = Self.appendingUnique(boxedPage, to: self.boxedReplies)
            }
            self.repliesCursor = nextCursor
            self.hasMoreReplies = nextCursor != nil
          }
          pageApplied = true
        }
      case .media:
        let params = AppBskyFeedGetAuthorFeed.Parameters(
          actor: actorIdentifier,
          limit: 30,
          cursor: resetCursor ? nil : mediaPostsCursor,
          filter: "posts_with_media"
        )

        let (responseCode, output) = try await client.app.bsky.feed.getAuthorFeed(input: params)

        if responseCode == 200, let feed = output?.feed {
          // Filter to only include posts with media
          let postsWithMedia = feed.filter { post in
            if let embed = post.post.embed {
              switch embed {
              case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
                return true
              case .appBskyEmbedRecordWithMediaView:
                return true
              default:
                return false
              }
            }
            return false
          }

          let boxedPage = postsWithMedia.map { EquatableBox($0) }
          await MainActor.run {
            if resetCursor {
              self.boxedPostsWithMedia = Self.appendingUnique(boxedPage, to: [])
            } else {
              self.boxedPostsWithMedia = Self.appendingUnique(boxedPage, to: self.boxedPostsWithMedia)
            }
            self.mediaPostsCursor = output?.cursor
            self.hasMoreMedia = output?.cursor != nil
          }
          pageApplied = true
        }
      }

      if resetCursor, pageApplied {
        tabsWithFirstPage.insert(type.tab)
      }

    } catch {
      logger.error(
        "Error loading feed (\(String(describing: type))): \(error.localizedDescription)")
    }
  }

  // MARK: - Helper Types

  /// The raw value names the tab in ProfilePage signposts.
  private enum FeedType: String {
    case posts, replies, media

    var tab: ProfileTab {
      switch self {
      case .posts: .posts
      case .replies: .replies
      case .media: .media
      }
    }
  }

  /// Whether a return to the screen should load `tab`'s first page again: it shows nothing and
  /// its first page never came back (it failed, or a push cancelled it).
  func needsFirstPageRetry(for tab: ProfileTab) -> Bool {
    guard !tabsWithFirstPage.contains(tab) else { return false }
    switch tab {
    case .posts: return boxedPosts.isEmpty && pinnedPost == nil
    case .replies: return boxedReplies.isEmpty
    case .media: return boxedPostsWithMedia.isEmpty
    default: return false
    }
  }

  private func rowCount(for type: FeedType) -> Int {
    switch type {
    case .posts: boxedPosts.count
    case .replies: boxedReplies.count
    case .media: boxedPostsWithMedia.count
    }
  }


  /// Loads the first page of feeds, replacing anything already loaded.
  func refreshFeeds() async throws {
    try await loadSection(.feeds, reset: true)
  }

  /// Appends the next page of feeds, if there is one.
  func loadMoreFeeds() async {
    guard hasMoreFeeds, feedsCursor != nil else { return }
    do {
      try await loadSection(.feeds, reset: false)
    } catch {
      logger.error("Error loading more feeds: \(error.localizedDescription)")
    }
  }

  private func fetchFeeds(reset: Bool) async throws {
    guard let client = client, let profile = profile else { return }

    let params = AppBskyFeedGetActorFeeds.Parameters(
      actor: try ATIdentifier(string: profile.did.didString()),
      limit: 20,
      cursor: reset ? nil : feedsCursor
    )

    let (responseCode, output) = try await client.app.bsky.feed.getActorFeeds(input: params)
    try Task.checkCancellation()

    guard responseCode == 200, let fetchedFeeds = output?.feeds else {
      logger.warning("Failed to load feeds: HTTP \(responseCode)")
      throw ProfileError.httpError(responseCode)
    }
    await MainActor.run {
      if reset {
        self._feeds = fetchedFeeds
      } else {
        self._feeds.append(contentsOf: fetchedFeeds)
      }
      self.feedsCursor = output?.cursor
      self.hasMoreFeeds = output?.cursor != nil
    }
  }

  // MARK: - More Section Loads

  /// A More section whose pages load through `loadSection(_:reset:)`.
  enum MoreSection { case likes, lists, starterPacks, feeds }

  /// A section's load in flight, and whether it loads the first page or the next.
  private struct SectionLoad {
    let task: Task<Void, Error>
    let isFirstPage: Bool
  }

  /// Loads a page of `section`, its first when `reset` and otherwise its next, one load at a
  /// time per section.
  ///
  /// The More sections share the profile screen's view model, and so do two copies of one
  /// section. When `section` already has a load in flight:
  /// - A next page returns at once, as before: its trigger comes back when that load ends.
  /// - A first page that finds a next page stops it, since the first page replaces whatever it
  ///   would add, waits for it to end, and loads the first page.
  /// - A first page that finds a first page waits for it, and loads the first page itself only
  ///   if that load failed or was cancelled. So a copy opened while another copy was loading
  ///   ends with the content, or with the error or empty state of its own attempt.
  ///
  /// Each caller starts at most one load: a waiter that finds, once the load it waited for has
  /// failed, another waiter's load in flight waits for that one instead. A failure that persists
  /// therefore costs at most one more request per waiting caller, one after another.
  ///
  /// Cancelling a caller cancels the load it started (the request of a section the reader
  /// left), not one it waits for. A caller cancelled while it waits does not load, and throws
  /// `CancellationError` once that load ends, whether it succeeded or failed.
  ///
  /// A request can still finish after its load was cancelled, so each fetch checks for
  /// cancellation once its request returns and before it changes any state. A cancelled load
  /// therefore ends in `CancellationError`, never in a page written after an account switch or
  /// taken by a waiting first load as its own.
  private func loadSection(_ section: MoreSection, reset: Bool) async throws {
    guard client != nil, profile != nil else { return }
    while let inFlight = sectionLoads[section] {
      guard reset else { return }
      try Task.checkCancellation()
      if !inFlight.isFirstPage { inFlight.task.cancel() }
      sectionLoadWaiters[section, default: 0] += 1
      let result = await inFlight.task.result
      sectionLoadWaiters[section, default: 0] -= 1
      try Task.checkCancellation()
      if inFlight.isFirstPage, case .success = result { return }
    }
    try Task.checkCancellation()

    let load = Task { @MainActor [self] in
      // Cleared inside the task, so a caller resumed by its end never finds it in flight.
      defer {
        sectionLoads[section] = nil
        setLoadingFlag(of: section, to: false)
      }
      try await fetchPage(of: section, reset: reset)
    }
    sectionLoads[section] = SectionLoad(task: load, isFirstPage: reset)
    setLoadingFlag(of: section, to: true)
    try await withTaskCancellationHandler {
      try await load.value
    } onCancel: {
      load.cancel()
    }
  }

  private func fetchPage(of section: MoreSection, reset: Bool) async throws {
    switch section {
    case .likes: try await fetchLikes(reset: reset)
    case .lists: try await fetchLists(reset: reset)
    case .starterPacks: try await fetchStarterPacks(reset: reset)
    case .feeds: try await fetchFeeds(reset: reset)
    }
  }

  private func setLoadingFlag(of section: MoreSection, to isLoading: Bool) {
    switch section {
    case .likes: _isLoadingLikes = isLoading
    case .lists: _isLoadingLists = isLoading
    case .starterPacks: _isLoadingStarterPacks = isLoading
    case .feeds: _isLoadingFeeds = isLoading
    }
  }

  // MARK: - Image Upload Methods
  
  /// Uploads an image and returns a Blob for use in profile
  func uploadImageBlob(_ imageData: Data) async throws -> Blob {
    guard let client = client else {
      throw NSError(
        domain: "ProfileImageUpload", code: 0,
        userInfo: [NSLocalizedDescriptionKey: "Client not available"])
    }

    let mimeType = ImageMetadataStripper.detectMIMEType(from: imageData)

    let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
      data: imageData,
      mimeType: mimeType,
      stripMetadata: true
    )

    guard responseCode == 200, let blob = blobOutput?.blob else {
      throw NSError(
        domain: "ProfileImageUpload", code: responseCode,
        userInfo: [NSLocalizedDescriptionKey: "Failed to upload image: HTTP \(responseCode)"])
    }

    return blob
  }

  // MARK: Update Profile

  enum ProfileUpdateError: LocalizedError, Equatable, Sendable {
    case invalidWebsiteURL

    var errorDescription: String? {
      switch self {
      case .invalidWebsiteURL:
        return String(
          localized: "Enter a valid website URL (for example, https://example.com).",
          comment: "Validation error when the profile website URL is malformed."
        )
      }
    }
  }

  /// Normalizes a website string by trimming whitespace and prepending `"https://"` when no scheme
  /// is present. Returns `nil` for empty or whitespace-only input.
  nonisolated static func normalizedWebsite(_ raw: String) -> String? {
    guard let trimmed = nilIfBlank(raw) else { return nil }
    if trimmed.contains("://") || hasSchemePrefixWithoutSlashes(trimmed) {
      return trimmed
    }
    return "https://\(trimmed)"
  }

  /// Parses and validates a website URL string into a `URI`.
  /// Returns `nil` when `raw` is empty or whitespace-only; throws
  /// `ProfileUpdateError.invalidWebsiteURL` when `raw` is non-blank and not a valid `http` or
  /// `https` URL with a valid host.
  nonisolated static func validatedWebsiteURI(from raw: String) throws -> URI? {
    guard let trimmed = nilIfBlank(raw) else { return nil }
    guard !trimmed.contains(where: \.isWhitespace) else {
      throw ProfileUpdateError.invalidWebsiteURL
    }
    guard let components = URLComponents(string: trimmed),
          let scheme = components.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = components.host,
          isValidWebsiteHost(host) else {
      throw ProfileUpdateError.invalidWebsiteURL
    }
    do {
      return try URI(validating: trimmed)
    } catch {
      throw ProfileUpdateError.invalidWebsiteURL
    }
  }

  func loadProfileLinks() async throws -> ProfileLinkChanges {
    guard let client, let owner = currentUserDID, isCurrentUser,
      try await client.getDid() == owner
    else { throw ProfileLinkError.changed }
    let (status, output) = try await client.com.atproto.repo.getRecord(
      input: .init(repo: try ATIdentifier(string: owner), collection: AppBskyActorProfile.typeNSID, rkey: .selfKey)
    )
    guard status == 200, let record = output?.value.decoded(AppBskyActorProfile.self),
      record.extraFields["links"] == nil
    else {
      throw ProfileLinkError.changed
    }
    let links = try await ProfileLinkChanges.read(record.links ?? [], owner: owner, client: client)
    return ProfileLinkChanges(owner: owner, original: links)
  }

  /// Updates the signed-in user's profile record.
  ///
  /// For the text fields, `nil` keeps the existing value and an empty (or whitespace-only)
  /// string clears it. Non-blank `website` strings must be valid `http` or `https` URIs or this
  /// method throws `ProfileUpdateError.invalidWebsiteURL`. `avatar` and `banner` keep the
  /// existing images when `nil` unless `removeAvatar` or `removeBanner` is `true`.
  func updateProfile(
    displayName: String? = nil,
    description: String? = nil,
    pronouns: String? = nil,
    website: String? = nil,
    avatar: Blob? = nil,
    banner: Blob? = nil,
    removeAvatar: Bool = false,
    removeBanner: Bool = false,
    linkChanges: ProfileLinkChanges? = nil
  ) async throws {
    let parsedWebsiteURI: URI? = if let website {
      try Self.validatedWebsiteURI(from: website)
    } else {
      nil
    }

    guard let client = client else {
      throw NSError(
        domain: "ProfileCreation", code: 0,
        userInfo: [NSLocalizedDescriptionKey: "Client not available"])
    }

    guard let currentUserDID = currentUserDID else {
      throw NSError(
        domain: "ProfileCreation", code: 0,
        userInfo: [NSLocalizedDescriptionKey: "Current user DID not available"])
    }

    let linkRevision = try await linkChanges?.revision(client: client, currentUser: currentUserDID)

    // Get the profile record
    let getRecordParams = ComAtprotoRepoGetRecord.Parameters(
      repo: try ATIdentifier(string: currentUserDID),
      collection: AppBskyActorProfile.typeNSID,
      rkey: RecordKey.selfKey
    )
    let getRecordCode: Int
    let getRecordOutput: ComAtprotoRepoGetRecord.Output?
    do {
      (getRecordCode, getRecordOutput) = try await client.com.atproto.repo.getRecord(
        input: getRecordParams)
    } catch let error as ATProtoError<ComAtprotoRepoGetRecord.Error>
      where error.error == .recordNotFound || error.statusCode == 400 {
      getRecordCode = 400
      getRecordOutput = nil
    } catch let error as ComAtprotoRepoGetRecord.Error where error == .recordNotFound {
      getRecordCode = 400
      getRecordOutput = nil
    } catch let error as ATProtoXRPCError where error.error == "RecordNotFound" {
      getRecordCode = 400
      getRecordOutput = nil
    }

    var updatedProfile: AppBskyActorProfile

    if getRecordCode == 200, let existingRecord = getRecordOutput {
      // Prepare the updated profile
      guard let existingProfile = existingRecord.value.decoded(AppBskyActorProfile.self)
      else {
        throw NSError(
          domain: "ProfileDecoding", code: 0,
          userInfo: [
            NSLocalizedDescriptionKey: "Expected AppBskyActorProfile but found different type"
          ])
      }

      let websiteURI: URI? = website != nil ? parsedWebsiteURI : existingProfile.website
      let resolvedAvatar: Blob? = avatar ?? (removeAvatar ? nil : existingProfile.avatar)
      let resolvedBanner: Blob? = banner ?? (removeBanner ? nil : existingProfile.banner)

      updatedProfile = AppBskyActorProfile(
        displayName: displayName.map(Self.nilIfBlank) ?? existingProfile.displayName,
        description: description.map(Self.nilIfBlank) ?? existingProfile.description,
        pronouns: pronouns.map(Self.nilIfBlank) ?? existingProfile.pronouns,
        website: websiteURI,
        avatar: resolvedAvatar,
        banner: resolvedBanner,
        labels: existingProfile.labels,
        joinedViaStarterPack: existingProfile.joinedViaStarterPack,
        pinnedPost: existingProfile.pinnedPost,
        links: existingProfile.links,
        createdAt: existingProfile.createdAt,
        extraFields: existingProfile.extraFields
      )

      if let linkChanges, let linkRevision {
        try await linkChanges.save(client: client, revision: linkRevision, profile: updatedProfile)
        await loadProfile()
        return
      }

      // Put the updated record
      let putRecordInput = ComAtprotoRepoPutRecord.Input(
        repo: try ATIdentifier(string: currentUserDID),
        collection: AppBskyActorProfile.typeNSID,
        rkey: RecordKey.selfKey,
        record: ATProtocolUnknown.record(updatedProfile),
        swapRecord: existingRecord.cid.map { .value($0) }
      )

      let (putRecordCode, _) = try await client.com.atproto.repo.putRecord(input: putRecordInput)
      if putRecordCode == 200 {
        await loadProfile()  // Refresh the profile
      } else {
        throw NSError(
          domain: "ProfileUpdate", code: putRecordCode,
          userInfo: [
            NSLocalizedDescriptionKey:
              "Error updating profile: Unexpected response code \(putRecordCode)"
          ])
      }
    } else if getRecordCode == 400 {
      guard linkChanges == nil else { throw ProfileLinkError.changed }
      // Create a new profile record
      updatedProfile = AppBskyActorProfile(
        displayName: displayName.flatMap(Self.nilIfBlank),
        description: description.flatMap(Self.nilIfBlank),
        pronouns: pronouns.flatMap(Self.nilIfBlank),
        website: parsedWebsiteURI,
        avatar: avatar,
        banner: banner,
        labels: nil,
        joinedViaStarterPack: nil,
        pinnedPost: nil,
        createdAt: ATProtocolDate(date: Date())
      )

      let createRecordInput = ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: currentUserDID),
        collection: AppBskyActorProfile.typeNSID,
        rkey: RecordKey.selfKey,
        record: ATProtocolUnknown.record(updatedProfile)
      )

      let (createRecordCode, _) = try await client.com.atproto.repo.createRecord(
        input: createRecordInput)
      if createRecordCode == 200 {
        await loadProfile()  // Refresh the profile
      } else {
        throw NSError(
          domain: "ProfileCreation", code: createRecordCode,
          userInfo: [
            NSLocalizedDescriptionKey:
              "Error creating profile: Unexpected response code \(createRecordCode)"
          ])
      }
    } else {
      throw NSError(
        domain: "ProfileUpdate", code: getRecordCode,
        userInfo: [NSLocalizedDescriptionKey: "Failed to get existing profile record"])
    }
  }
  
  nonisolated private static func nilIfBlank(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  nonisolated private static func hasSchemePrefixWithoutSlashes(_ value: String) -> Bool {
    guard let colonIndex = value.firstIndex(of: ":") else { return false }
    let beforeColon = value[..<colonIndex]
    guard !beforeColon.isEmpty,
          let first = beforeColon.first, first.isASCII, first.isLetter,
          beforeColon.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".")
          }),
          !beforeColon.contains(".") else {
      return false
    }
    let afterColon = value[value.index(after: colonIndex)...]
    if let firstAfter = afterColon.first, firstAfter.isASCII, firstAfter.isNumber {
      return false
    }
    return true
  }

  nonisolated private static func isValidWebsiteHost(_ host: String) -> Bool {
    guard !host.isEmpty,
          !host.contains(where: \.isWhitespace),
          !host.hasPrefix("."),
          !host.hasSuffix("."),
          !host.contains(".."),
          host.contains(".") else {
      return false
    }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    return labels.allSatisfy { label in
      guard !label.isEmpty, !label.hasPrefix("-"), !label.hasSuffix("-") else {
        return false
      }
      return label.allSatisfy { ch in
        ch == "-" || ch.isLetter || ch.isNumber
      }
    }
  }

  // MARK: - StateInvalidationSubscriber
  
  /// Check if this subscriber is interested in a specific event
  nonisolated func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
    switch event {
    case .postCreated(let post):
      // Only interested if:
      // 1. We're viewing our own profile (userDID matches currentUserDID)
      // 2. The post was created by us (matches currentUserDID)
      // Note: Don't rely on isCurrentUser since profile might not be loaded yet
      guard let currentUserDID = currentUserDID else { return false }
      return userDID == currentUserDID && post.author.did.didString() == currentUserDID

    case .postEdited(let post):
      guard let currentUserDID, !currentUserDID.isEmpty else { return false }
      return post.author.did.didString() == currentUserDID
      
    case .profileUpdated(let did):
      // Interested if it's the profile we're viewing
      return did == userDID
      
    case .accountSwitched:
      // Always interested in account switches
      return true
      
    default:
      // Not interested in other events
      return false
    }
  }
  
  /// Handle state invalidation events
  @MainActor
  func handleStateInvalidation(_ event: StateInvalidationEvent) async {
    logger.debug("ProfileViewModel: Handling state invalidation event: \(String(describing: event))")
    
    switch event {
    case .postCreated(let post):
      await handlePostCreated(post)

    case .postEdited(let updated):
      applyPostEdit(updated)
      
    case .profileUpdated(let did):
      // If this profile was updated, refresh it
      if did == userDID {
        logger.debug("ProfileViewModel: Profile updated, refreshing...")
        await loadProfile()
      }
      
    case .accountSwitched:
      // Clear all data when account is switched
      logger.debug("ProfileViewModel: Account switched, clearing profile data...")
      profile = nil
      boxedPosts = []
      boxedReplies = []
      boxedPostsWithMedia = []
      pinnedPost = nil
      _likes = []
      _otherUserLikes = []
      _lists = []
      hasMoreLists = true
      _starterPacks = []
      _feeds = []
      _knownFollowers = []
      hasLoadedKnownFollowers = false
      tabsWithFirstPage = []
      error = nil
      // A More section's load from before the switch must not end in the cleared view model,
      // or be taken by a later first load as its own; each clears its own slot as it ends.
      // The cursors go with the content, so no next page loads before a first page.
      sectionLoads.values.forEach { $0.task.cancel() }
      likesCursor = nil
      likesNextPageFailed = false
      listsCursor = nil
      starterPacksCursor = nil
      feedsCursor = nil
      
    default:
      break
    }
  }

  @MainActor
  private func handlePostCreated(_ post: AppBskyFeedDefs.PostView) async {
    guard post.author.did.didString() == userDID else { return }
    logger.debug("ProfileViewModel: New post created by profile, refreshing...")
    await loadProfile()

    switch selectedProfileTab {
    case .posts:
      await loadPosts()
    case .replies:
      await loadReplies()
    case .media:
      await loadMediaPosts()
    default:
      break
    }
  }

  /// Patch all cached profile post collections in place without triggering a network reload.
  @MainActor
  @discardableResult
  func applyPostEdit(_ updated: AppBskyFeedDefs.PostView) -> Bool {
    guard let currentUserDID, !currentUserDID.isEmpty,
      updated.author.did.didString() == currentUserDID
    else { return false }

    var anyChanged = false

    let patchedPosts = PostEditPatcher.patch(boxedPosts, with: updated)
    if patchedPosts.changed {
      boxedPosts = patchedPosts.items
      anyChanged = true
    }

    let patchedReplies = PostEditPatcher.patch(boxedReplies, with: updated)
    if patchedReplies.changed {
      boxedReplies = patchedReplies.items
      anyChanged = true
    }

    let patchedMedia = PostEditPatcher.patch(boxedPostsWithMedia, with: updated)
    if patchedMedia.changed {
      boxedPostsWithMedia = patchedMedia.items
      anyChanged = true
    }

    if let currentPinned = pinnedPost {
      let patchedPinned = PostEditPatcher.patch(currentPinned.value, with: updated)
      if patchedPinned.changed {
        pinnedPost = EquatableBox(patchedPinned.value)
        anyChanged = true
      }
    }

    let patchedLikes = PostEditPatcher.patch(_likes, with: updated)
    if patchedLikes.changed {
      _likes = patchedLikes.items
      anyChanged = true
    }

    let patchedOtherLikes = PostEditPatcher.patch(_otherUserLikes, with: updated)
    if patchedOtherLikes.changed {
      _otherUserLikes = patchedOtherLikes.items
      anyChanged = true
    }

    return anyChanged
  }
  #if DEBUG
    // periphery:ignore - PostEditPropagationTests and SurfacesPerformanceTests seed private profile collections.
    struct TestingPostSeed {
      var profile: AppBskyActorDefs.ProfileViewDetailed?
      var posts: [AppBskyFeedDefs.FeedViewPost] = []
      var replies: [AppBskyFeedDefs.FeedViewPost] = []
      var media: [AppBskyFeedDefs.FeedViewPost] = []
      var pinned: AppBskyFeedDefs.FeedViewPost?
      var likes: [AppBskyFeedDefs.FeedViewPost] = []
      var otherUserLikes: [AppBskyFeedDefs.PostView] = []
    }
    // periphery:ignore - PostEditPropagationTests.profileViewModelPatchesAllCollectionsInPlace seeds the model.
    @MainActor
    func seedPostsForTesting(_ seed: TestingPostSeed) {
      if let profile = seed.profile {
        self.profile = profile
      }
      boxedPosts = seed.posts.map(EquatableBox.init)
      boxedReplies = seed.replies.map(EquatableBox.init)
      boxedPostsWithMedia = seed.media.map(EquatableBox.init)
      pinnedPost = seed.pinned.map(EquatableBox.init)
      _likes = seed.likes
      _otherUserLikes = seed.otherUserLikes
    }
  #endif
  
  // MARK: - Labeler Methods
  
  /// Load detailed labeler information if this profile is a labeler
  func loadLabelerDetails() async {
    guard isLabeler, let client = client, let profile = profile else { return }
    
    do {
      let did = profile.did
      let params = AppBskyLabelerGetServices.Parameters(dids: [did], detailed: true)
      let (_, response) = try await client.app.bsky.labeler.getServices(input: params)
      
      if let views = response?.views, let firstView = views.first {
        if case let .appBskyLabelerDefsLabelerViewDetailed(detailed) = firstView {
          await MainActor.run {
            self.labelerDetails = detailed
            self.isLabelerLiked = detailed.viewer?.like != nil
            self.labelerLikeURI = detailed.viewer?.like
            self.labelerLikeCount = detailed.likeCount ?? 0
          }
        }
      }
      
      // Check if subscribed
      await checkLabelerSubscription()
    } catch {
      logger.error("Failed to load labeler details: \(error.localizedDescription)")
    }
  }
  
  /// Check if user is subscribed to this labeler
  private func checkLabelerSubscription() async {
    guard let client = client, let profile = profile else { return }
    
    do {
      let (_, response) = try await client.app.bsky.actor.getPreferences(
        input: AppBskyActorGetPreferences.Parameters()
      )
      
      if let prefs = response?.preferences.items {
        for pref in prefs {
          if case let .labelersPref(labelerPref) = pref {
            let isSubscribed = labelerPref.labelers.contains { labeler in
              labeler.did == profile.did
            }
            await MainActor.run {
              self.isSubscribedToLabeler = isSubscribed
            }
            return
          }
        }
      }
      
      await MainActor.run {
        self.isSubscribedToLabeler = false
      }
    } catch {
      logger.error("Failed to check labeler subscription: \(error.localizedDescription)")
    }
  }
  
  /// Subscribe to this labeler
  func subscribeToLabeler() async throws {
    guard let client = client, let profile = profile else { return }
    
    // Get current preferences
    let (_, currentPrefs) = try await client.app.bsky.actor.getPreferences(
      input: AppBskyActorGetPreferences.Parameters()
    )
    
    guard let preferences = currentPrefs?.preferences.items else { return }
    
    var updatedPreferences = preferences
    var foundLabelersPref = false
    
    // Find and update labelers pref
    for (index, pref) in updatedPreferences.enumerated() {
      if case let .labelersPref(labelerPref) = pref {
        foundLabelersPref = true
        var labelers = labelerPref.labelers
        
        // Add this labeler if not already present
        if !labelers.contains(where: { $0.did == profile.did }) {
          labelers.append(AppBskyActorDefs.LabelerPrefItem(did: profile.did))
          updatedPreferences[index] = .labelersPref(
            AppBskyActorDefs.LabelersPref(labelers: labelers)
          )
        }
        break
      }
    }
    
    // If no labelers pref exists, create one
    if !foundLabelersPref {
      updatedPreferences.append(
        .labelersPref(
          AppBskyActorDefs.LabelersPref(labelers: [
            AppBskyActorDefs.LabelerPrefItem(did: profile.did)
          ])
        )
      )
    }
    
    // Save preferences
    let apiPreferences = AppBskyActorDefs.Preferences(items: updatedPreferences)
    _ = try await client.app.bsky.actor.putPreferences(
      input: AppBskyActorPutPreferences.Input(preferences: apiPreferences)
    )
    
    await MainActor.run {
      self.isSubscribedToLabeler = true
    }
  }
  
  /// Unsubscribe from this labeler
  func unsubscribeFromLabeler() async throws {
    guard let client = client, let profile = profile else { return }
    
    // Get current preferences
    let (_, currentPrefs) = try await client.app.bsky.actor.getPreferences(
      input: AppBskyActorGetPreferences.Parameters()
    )
    
    guard let preferences = currentPrefs?.preferences.items else { return }
    
    var updatedPreferences = preferences
    
    // Find and update labelers pref
    for (index, pref) in updatedPreferences.enumerated() {
      if case let .labelersPref(labelerPref) = pref {
        let labelers = labelerPref.labelers.filter { $0.did != profile.did }
        updatedPreferences[index] = .labelersPref(
          AppBskyActorDefs.LabelersPref(labelers: labelers)
        )
        break
      }
    }
    
    // Save preferences
    let apiPreferences = AppBskyActorDefs.Preferences(items: updatedPreferences)
    _ = try await client.app.bsky.actor.putPreferences(
      input: AppBskyActorPutPreferences.Input(preferences: apiPreferences)
    )
    
    await MainActor.run {
      self.isSubscribedToLabeler = false
    }
  }
  
  /// Like this labeler
  func likeLabeler() async throws {
    guard let client = client, let labelerDetails = labelerDetails else { return }
    guard let currentUserDID = currentUserDID else { return }
    
    let postRef = ComAtprotoRepoStrongRef(
      uri: labelerDetails.uri,
      cid: labelerDetails.cid
    )
    
    let like = AppBskyFeedLike(
      subject: postRef,
      createdAt: ATProtocolDate(date: Date()),
      via: nil
    )
    
    let (_, response) = try await client.com.atproto.repo.createRecord(
      input: ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: currentUserDID),
        collection: AppBskyFeedLike.typeNSID,
        record: .record(like)
      )
    )
    
    if let likeURI = response?.uri {
      await MainActor.run {
        self.labelerLikeURI = likeURI
        self.isLabelerLiked = true
        self.labelerLikeCount += 1
      }
    }
  }
  
  /// Unlike this labeler
  func unlikeLabeler() async throws {
    guard let client = client, labelerDetails != nil else { return }
    guard let currentUserDID = currentUserDID else { return }
    guard let likeUri = labelerLikeURI else { return }
    
    // Extract rkey from the like URI
    guard let rkey = likeUri.recordKey else { return }
    
    _ = try await client.com.atproto.repo.deleteRecord(
      input: ComAtprotoRepoDeleteRecord.Input(
        repo: try ATIdentifier(string: currentUserDID),
        collection: AppBskyFeedLike.typeNSID,
        rkey: RecordKey(keyString: rkey)
      )
    )
    
    await MainActor.run {
      self.labelerLikeURI = nil
      self.isLabelerLiked = false
      self.labelerLikeCount = max(0, self.labelerLikeCount - 1)
    }
  }
  
  // MARK: - Hashable & Equatable conformance to prevent Swift metadata cache conflicts
  
  nonisolated func hash(into hasher: inout Hasher) {
    hasher.combine(instanceId)
    hasher.combine(userDID)
  }
  
  nonisolated static func == (lhs: ProfileViewModel, rhs: ProfileViewModel) -> Bool {
    return lhs.instanceId == rhs.instanceId && lhs.userDID == rhs.userDID
  }

}

// MARK: - Profile Error Types
enum ProfileError: LocalizedError {
  case clientNotAvailable
  case invalidUserDID
  case httpError(Int)
  /// The account is deactivated, suspended, deleted or otherwise not viewable.
  case unavailable
  
  var errorDescription: String? {
    switch self {
    case .clientNotAvailable:
      return String(
        localized: "You’re signed out. Sign in and try again.",
        comment: "Error message shown when loading a profile while signed out."
      )
    case .invalidUserDID:
      return String(
        localized: "This profile link isn’t valid.",
        comment: "Error message shown when a profile identifier or DID is malformed."
      )
    case .httpError:
      return String(
        localized: "Couldn’t load this profile. Try again.",
        comment: "Error message shown when a profile request fails."
      )
    case .unavailable:
      return String(
        localized: "This account may have been deactivated, suspended or deleted.",
        comment: "Error message shown when a user account is unavailable."
      )
    }
  }
}
