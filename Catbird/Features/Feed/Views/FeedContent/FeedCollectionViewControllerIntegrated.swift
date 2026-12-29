//
//  FeedCollectionViewControllerIntegrated.swift
//  Catbird
//
//  High-performance UIKit feed controller with SwiftUI cell hosting
//

import AppIntents
import Petrel
import SwiftUI
import os

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

#if os(iOS)
  /// Row height cache keyed by post ID + width + font generation + content size category + content signature + reveal generation (P068 / feed-perf step 1)
  final class FeedRowHeightCache {
    struct Key: Hashable {
      let postID: String
      let width: Int
      let fontGeneration: Int
      let contentSizeCategory: UIContentSizeCategory
      let contentSignature: FeedPostContentSignature
      /// `ModerationRevealStore.generation` when the row was configured.
      let revealGeneration: Int
    }
    private let capacity = 2048
    private var cache: [Key: (height: CGFloat, slot: Int)] = [:]
    private var postIDsToKeys: [String: Set<Key>] = [:]
    // A bounded FIFO also bounds retention of old serialized post signatures after invalidation.
    private var slots: [Key?] = []
    private var nextSlot = 0

    func height(for postID: String, width: Int, fontGeneration: Int, contentSizeCategory: UIContentSizeCategory, contentSignature: FeedPostContentSignature, revealGeneration: Int) -> CGFloat? {
      let key = Key(postID: postID, width: width, fontGeneration: fontGeneration, contentSizeCategory: contentSizeCategory, contentSignature: contentSignature, revealGeneration: revealGeneration)
      return cache[key]?.height
    }

    func store(height: CGFloat, for postID: String, width: Int, fontGeneration: Int, contentSizeCategory: UIContentSizeCategory, contentSignature: FeedPostContentSignature, revealGeneration: Int) {
      guard height > 0 else { return }
      let key = Key(postID: postID, width: width, fontGeneration: fontGeneration, contentSizeCategory: contentSizeCategory, contentSignature: contentSignature, revealGeneration: revealGeneration)
      if let existing = cache[key] {
        cache[key] = (height, existing.slot)
        return
      }
      if nextSlot == slots.count {
        slots.append(key)
      } else {
        if let evicted = slots[nextSlot] {
          cache.removeValue(forKey: evicted)
          postIDsToKeys[evicted.postID]?.remove(evicted)
          if postIDsToKeys[evicted.postID]?.isEmpty == true {
            postIDsToKeys.removeValue(forKey: evicted.postID)
          }
        }
        slots[nextSlot] = key
      }
      cache[key] = (height, nextSlot)
      postIDsToKeys[postID, default: []].insert(key)
      nextSlot = (nextSlot + 1) % capacity
    }

    func invalidate(postID: String) {
      if let keys = postIDsToKeys.removeValue(forKey: postID) {
        for key in keys {
          if let entry = cache.removeValue(forKey: key) { slots[entry.slot] = nil }
        }
      }
    }

    func removeAll() {
      cache.removeAll(keepingCapacity: true)
      postIDsToKeys.removeAll(keepingCapacity: true)
      slots.removeAll(keepingCapacity: true)
      nextSlot = 0
    }
  }

  private struct HostedPostRowIdentity: Hashable {
    let accountID: String
    let feedID: String
    let postID: String
    let hasFeedback: Bool
  }

  /// Custom list cell that intercepts self-sizing to return cached heights directly (P068 / feed-perf step 1)
  final class FeedPostCollectionViewCell: UICollectionViewListCell {
    var postID: String?
    var fontGeneration: Int = 0
    var contentSizeCategory: UIContentSizeCategory = .unspecified
    var contentSignature: FeedPostContentSignature?
    /// `ModerationRevealStore.generation` when the row was configured. Moderation gates
    /// start from the reveals recorded there, so a reveal or Hide anywhere (another row
    /// showing the same post, another feed, the store clearing itself) can change this
    /// row's height without touching its content signature. Keying by the generation
    /// keeps a height measured before that change from sizing the row after it.
    var revealGeneration: Int = 0
    weak var heightCache: FeedRowHeightCache?
    var isFreshlyConfigured: Bool = false
    /// Set once the row toggles per-cell UI state (reveals, translation, gates). Most of that
    /// state resets on reuse, so heights measured with it must never be cached. A moderation
    /// gate's reveal is instead restored from `ModerationRevealStore` on the next
    /// configuration, and its Show or Hide moved the store's generation, so that
    /// configuration's height is measured and cached under the new generation.
    private var hasTransientLayoutState = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      configureCellChrome()
    }

    required init?(coder: NSCoder) {
      super.init(coder: coder)
      configureCellChrome()
    }

    private func configureCellChrome() {
      CollectionViewCellResizeAnchor.disableImplicitLayerAnimations(on: self)
      automaticallyUpdatesContentConfiguration = false
      automaticallyUpdatesBackgroundConfiguration = false
      layoutMargins = .zero
      directionalLayoutMargins = .zero
      backgroundConfiguration = UIBackgroundConfiguration.clear()
      selectedBackgroundView = nil
    }

    override func invalidateIntrinsicContentSize() {
      UIView.performWithoutAnimation {
        super.invalidateIntrinsicContentSize()
      }
    }

    func markConfigured() {
      isFreshlyConfigured = true
      hasTransientLayoutState = false
    }

    func markHeightNeedsRecalculation() {
      isFreshlyConfigured = false
      hasTransientLayoutState = true
      if let postID {
        heightCache?.invalidate(postID: postID)
      }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      postID = nil
      contentSignature = nil
      isFreshlyConfigured = false
      hasTransientLayoutState = false
    }

    override func preferredLayoutAttributesFitting(
      _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
      let width = Int(layoutAttributes.size.width)
      // Serve a cached height only for the first measurement after configuration. Every later
      // self-sizing pass is a real fit: the hosted SwiftUI content may have changed size since
      // (async text styling, reveals, link hydration), and masking that pass with a cached value
      // leaves the row at a stale height, which shows as blank gaps or rows drawing over each other.
      if isFreshlyConfigured, !hasTransientLayoutState,
         let postID, let contentSignature, width > 0,
         let cached = heightCache?.height(
           for: postID,
           width: width,
           fontGeneration: fontGeneration,
           contentSizeCategory: contentSizeCategory,
           contentSignature: contentSignature,
           revealGeneration: revealGeneration
         ) {
        isFreshlyConfigured = false
        let attrs = layoutAttributes
        attrs.size.height = cached
        return attrs
      }

      isFreshlyConfigured = false
      // The hosted SwiftUI row is laid out here: the measured cost of a hosted row scrolling in.
      let fitInterval = PerformanceSignposts.beginInterval("FeedRowFitHosted")
      let attrs = super.preferredLayoutAttributesFitting(layoutAttributes)
      PerformanceSignposts.endInterval("FeedRowFitHosted", fitInterval)
      if let postID {
        if hasTransientLayoutState {
          heightCache?.invalidate(postID: postID)
        } else if let contentSignature, width > 0 {
          heightCache?.store(
            height: attrs.size.height,
            for: postID,
            width: width,
            fontGeneration: fontGeneration,
            contentSizeCategory: contentSizeCategory,
            contentSignature: contentSignature,
            revealGeneration: revealGeneration
          )
        }
      }
      return attrs
    }
  }
  final class FeedCollectionViewControllerIntegrated: UIViewController {
    // MARK: - Types

    enum Section: Int, CaseIterable { case main }
    enum Item: Hashable {
      case header
      case liveEvent(id: String)
      case trendingInterstitial
      case post(account: String, feed: String, id: String)
      case footer
    }

    // MARK: - Properties

    var updateDiagnostics: FeedCollectionUpdateDiagnostics?

    func enableUpdateDiagnostics() {
      updateDiagnostics = FeedCollectionUpdateDiagnostics()
    }

    var collectionView: UICollectionView!
    var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    #if DEBUG
      var trendingIndexPathForBenchmark: IndexPath? { dataSource?.indexPath(for: .trendingInterstitial) }
    #endif

    #if !targetEnvironment(macCatalyst)
      private var refreshControl: UIRefreshControl!
    #endif

    /// State management
    var stateManager: FeedStateManager
    var sceneContext: SceneNavigationContext
    private(set) var viewportState: FeedViewportState
    private let viewportOwnerID = UUID()

    /// Navigation
    private let navigationPath: Binding<CatbirdNavigationPath>

    /// Load more coordination
    var loadMoreTask: Task<Void, Never>?
    private var isLoadMoreRequestInFlight = false
    /// Loads posts a background refresh left missing above the reader's rows.
    private var headGapFillTask: Task<Void, Never>?
    private var lastLoadMoreTriggerPostID: String?
    private var lastLoadMoreTriggerTimestamp: TimeInterval = .zero
    private var recentlySeenPostTimestamps: [String: TimeInterval] = [:]
    private let loadMorePrefetchThreshold = 5
    private let loadMoreTriggerDedupInterval: TimeInterval = 0.35
    private let seenTrackingDedupInterval: TimeInterval = 0.75

    /// Update serialization - prevents concurrent performUpdate calls
    let updateScheduler = FeedSnapshotUpdateScheduler()

    /// Initial load serialization - de-dupes overlapping loadInitialData calls
    /// (viewWillAppear, account-switch observer, updateStateManager can race)
    private var initialLoadTask: Task<Void, Never>?

    /// State observation with proper @Observable integration
    var stateObserver: UIKitStateObserver<FeedStateManager>?
    /// New posts pill observation
    var newPostsObserver: UIKitStateObserver<FeedStateManager>?

    /// Theme manager observation
    var themeObserver: UIKitStateObserver<ThemeManager>?
    /// Live event banner & 5-second service-owned undo observation
    var liveEventObserver: UIKitStateObserver<LiveEventService>?
    /// AppState observation for account switch boundaries
    var appStateObserver: UIKitStateObserver<AppState>?
    var feedbackObserver: UIKitStateObserver<FeedStateManager>?
    /// Observer for tab tap to scroll to top
    var tabTapObserver: UIKitStateObserver<SceneNavigationContext>?

    /// Callbacks
    private let onScrollOffsetChanged: ((CGFloat) -> Void)?

    private weak var navigationScrollOwner: UIViewController?

    /// Refresh state tracking
    private var isRefreshing = false

    /// App lifecycle tracking
    var isAppInBackground = false
    /// An update asked for in the background was skipped; it is applied on the return to the
    /// foreground, since nothing else needs to ask again then.
    private var hasSkippedBackgroundUpdate = false
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    /// Logging
    let controllerLogger = Logger(subsystem: "blue.catbird", category: "FeedCollectionIntegrated")

    /// Optional SwiftUI header that should scroll with the feed
    var headerView: AnyView?
    /// Track header presence to avoid rebuilding during scroll updates
    private var headerPresent: Bool = false
    /// Background hosting controller for loading/empty states
    private var backgroundHostingController: UIHostingController<AnyView>?
    /// Live scene phase bridged from SwiftUI so hosted rows, headers, and empty states (including 3D BirdSpinner) animate while active
    private var currentScenePhase: ScenePhase = .active

    /// Apply a full reload on the next snapshot (set when feed switches)
    var shouldReloadDataOnce = false
    var shouldReconfigureAllOnce = false
    /// O(1) post lookup used during cell configuration
    var postsByID: [String: CachedFeedViewPost] = [:]
    /// O(1) index lookup used during willDisplay / triggerLoadMore (P064)
    var postIndicesByID: [String: Int] = [:]
    /// The posts of `postIndicesByID` in feed order, for the native row preparation window.
    var postIDsInOrder: [String] = []
    /// Which native rows to prepare next as the feed scrolls.
    private var nativeRowPreparationWindow = NativeFeedRowPreparationWindow()
    /// Measured row height cache
    private let rowHeightCache = FeedRowHeightCache()
    private var lastLayoutWidth: CGFloat = 0
    private var lastHorizontalSafeAreaInset: CGFloat = 0
    private var isTransitioningSize = false
    /// FirstFeedContent signpost interval state
    var firstFeedContentSignpostState: OSSignpostIntervalState?
    /// Track fling velocity and throttle row building during fast flings (feed-perf step 3)
    var trendingContent = TrendingFeedContent()
    var appliedTrendingContent = TrendingFeedContent()
    var appliedFooterState: FeedPaginationFooterState?
    var appliedPostSignatures: [String: FeedPostContentSignature] = [:]
    private var prefetchTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var titleAnchor: FeedTitleCollapseAnchor?
    private var viewportInteractionGeneration = 0 {
      didSet { titleAnchor = nil }
    }
    var isUserScrolling = false
    private var hasDeferredChanges = false
    private var resumeTask: Task<Void, Never>?
    private var resumePagesRemaining = FeedHeadMerge.maxConnectingPages
    var feedGeneration = 0
    var appliedSnapshotGeneration: Int?
    var settledHeadID: String?
    let scrollRestoration: FeedViewportRestoration
    let velocity = FeedCollectionVelocityState()
    private let scrollToTopDriver = ScrollToTopDriver()
    /// True while UIKit runs the scroll a status-bar tap started.
    private var systemScrollToTopTimeout: Task<Void, Never>?
    private var isSystemScrollToTopInFlight: Bool { systemScrollToTopTimeout != nil }
    private var isScrollingToTop: Bool { scrollToTopDriver.isActive || isSystemScrollToTopInFlight }
    private let scrollReturnPill = ScrollReturnPillHost()
    private let newPostsPill = NewPostsPillHost()
    /// Native UIKit rows for the posts they support (`NativeFeedRowSupport`).
    let nativeRows: NativeFeedRowCoordinator
    private var firstUsePreparationTask: Task<Void, Never>?
    private var firstUsePreparationGeneration = 0
    private var firstContentVisibleSince: TimeInterval?
    private var lastScrollAt: TimeInterval = 0
    #if !targetEnvironment(macCatalyst)
    private var scrollUpdateLink: UIUpdateLink?
    #endif
    var nativeRowsForTesting: NativeFeedRowCoordinator { nativeRows }
    var scrollReturnOfferForTesting: ScrollReturnOffer { scrollReturnPill.offer }
    var newPostsPillStateForTesting: NewPostsPillState { newPostsPill.state }
    var isScrollingToTopForTesting: Bool { isScrollingToTop }
    #if DEBUG
    private var lastLayoutGeometry: FeedLayoutGeometry?
    #endif

    func setTrendingContent(_ content: TrendingFeedContent) {
      guard content != trendingContent else { return }
      trendingContent = content
      guard dataSource != nil else { return }
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.performUpdate()
        self.firstUsePreparationTask?.cancel()
        self.firstUsePreparationTask = nil
        self.scheduleFirstUsePreparation()
      }
    }

    /// Wait beyond the first visible content frames, then use a default-mode run-loop turn.
    /// Live visibility and scrolling are checked again there; a drag or deceleration defers work.
    /// Each kind of framework warmup is shared by all feed controllers, once per process.
    func scheduleFirstUsePreparation() {
      guard firstUsePreparationTask == nil, !isAppInBackground,
        let collectionView, collectionView.window != nil,
        appliedSnapshotGeneration != nil, !postIDsInOrder.isEmpty else { return }
      let warmup = FeedFirstUseWarmup.shared
      guard warmup.nativePreparationCount == 0
        || (warmup.trendingPreparationCount == 0 && !trendingContent.isEmpty) else { return }
      if firstContentVisibleSince == nil { firstContentVisibleSince = ProcessInfo.processInfo.systemUptime }
      firstUsePreparationGeneration &+= 1
      let generation = firstUsePreparationGeneration
      let isFixture = ProcessInfo.processInfo.arguments.contains("--feed-perf-fixture")
      let delayMs = isFixture ? 50 : 750
      firstUsePreparationTask = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
        guard !Task.isCancelled else { return }
        if isFixture {
          guard let self, self.firstUsePreparationGeneration == generation else { return }
          self.firstUsePreparationTask = nil
          self.prepareFirstUseIfIdle()
        } else {
          RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
              guard let self, self.firstUsePreparationGeneration == generation else { return }
              self.firstUsePreparationTask = nil
              self.prepareFirstUseIfIdle()
            }
          }
        }
      }
    }

    func prepareFirstUseIfIdleForTesting(_ warmup: FeedFirstUseWarmup, now: TimeInterval, visibleSince: TimeInterval) {
      prepareFirstUseIfIdle(warmup: warmup, now: now, visibleSince: visibleSince)
    }

    private func prepareFirstUseIfIdle(
      warmup: FeedFirstUseWarmup? = nil,
      now: TimeInterval = ProcessInfo.processInfo.systemUptime,
      visibleSince: TimeInterval? = nil
    ) {
      let warmup = warmup ?? .shared
      guard !isAppInBackground, let collectionView, collectionView.window != nil, collectionView.bounds.width > 0,
        appliedSnapshotGeneration != nil, !postIDsInOrder.isEmpty else { return }
      let post = postIDsInOrder.first.flatMap { postsByID[$0] }
      let activity = firstUseScrollActivity(in: collectionView)
      let isFixture = ProcessInfo.processInfo.arguments.contains("--feed-perf-fixture")
      let effectiveVisibleSince = isFixture ? min(visibleSince ?? firstContentVisibleSince ?? now, now - 1.0) : (visibleSince ?? firstContentVisibleSince)
      let effectiveLastScroll = isFixture ? min(lastScrollAt, now - 1.0) : max(lastScrollAt, activity.lastScrollAt)
      warmup.prepare(
        now: now, contentVisibleSince: effectiveVisibleSince,
        lastScrollAt: effectiveLastScroll, isVisible: true,
        isScrolling: activity.isScrolling,
        nativeAvailable: post != nil, trendingAvailable: !trendingContent.isEmpty,
        native: {
          // Time Profiler attributes the remaining native first-use scan to AppIntents' UIKit
          // annotation, rather than to row classification or layout. Use the same concrete type.
          self.annotateNativeCell(NativeFeedPostCell(frame: .zero), postURI: post?.postURIString)
        },
        trending: {
          TrendingInterstitialCell.prepareFirstDisplay(
            .init(content: self.trendingContent, appState: self.stateManager.appState,
                  sceneContext: self.sceneContext),
            width: collectionView.bounds.width, traits: collectionView.traitCollection)
        })
      scheduleFirstUsePreparation()
    }

    /// A horizontal carousel can still be decelerating when the outer feed is motionless.
    /// Its delegate timestamp also covers programmatic motion and the final idle settling turn.
    private func firstUseScrollActivity(in view: UIView) -> (isScrolling: Bool, lastScrollAt: TimeInterval) {
      var scrolling = false
      var lastScroll: TimeInterval = 0
      if let scrollView = view as? UIScrollView {
        scrolling = scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
      }
      if let trending = view as? TrendingInterstitialCell { lastScroll = trending.lastCarouselScrollAt }
      for child in view.subviews where !child.isHidden {
        let activity = firstUseScrollActivity(in: child)
        scrolling = scrolling || activity.isScrolling
        lastScroll = max(lastScroll, activity.lastScrollAt)
      }
      return (scrolling, lastScroll)
    }

    // MARK: - Initialization

    init(
      stateManager: FeedStateManager,
      viewportState: FeedViewportState,
      sceneContext: SceneNavigationContext,
      navigationPath: Binding<CatbirdNavigationPath>,
      onScrollOffsetChanged: ((CGFloat) -> Void)? = nil
    ) {
      self.stateManager = stateManager
      self.sceneContext = sceneContext
      self.viewportState = viewportState
      self.navigationPath = navigationPath
      self.onScrollOffsetChanged = onScrollOffsetChanged
      self.scrollRestoration = FeedViewportRestoration(anchor: viewportState.restorationAnchor)
      self.firstFeedContentSignpostState = PerformanceSignposts.beginInterval("FirstFeedContent")
      self.nativeRows = NativeFeedRowCoordinator(
        navigationPath: navigationPath, appState: stateManager.appState, sceneContext: sceneContext)

      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    /// Rebind hosted roots and observation if SwiftUI retains the controller.
    func updateSceneContext(_ context: SceneNavigationContext) {
      guard sceneContext !== context else { return }
      tabTapObserver?.stopObserving()
      sceneContext = context
      guard isViewLoaded else { return }
      bindFollowingBadge()
      setupTabTapObserver()
      reloadAllCells()
      updateBackgroundState()
    }

    // MARK: - Theme Support

    private func setupThemeObserver() {
      // Observe ThemeManager's @Observable properties directly (P218: drop duplicate notification observer)
      themeObserver = UIKitStateObserver(observing: stateManager.appState.themeManager) {
        [weak self] _ in
        self?.handleThemeChange()
      }
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(handleFontChangeNotification),
        name: NSNotification.Name("FontChanged"),
        object: nil
      )
    }

    @objc private func handleFontChangeNotification() {
      rowHeightCache.removeAll()
      nativeRows.invalidateLayouts()
      forceCellReconfiguration()
    }

    private func handleThemeChange() {
      updateThemeColors()
      forceCellReconfiguration()
      updateBackgroundState()
    }

    func updateThemeColors() {
      // Let SwiftUI's .themedPrimaryBackground() provide the background.
      // Keeping UIKit views transparent prevents stale colors when the system toggles appearance (e.g., sunrise schedule).
      collectionView?.backgroundColor = .clear
      view.backgroundColor = .clear

      // Avoid resetting the layout here to prevent supplementary assertions during transitions
    }

    /// The window size embeds size their media against. Supplying it through the environment
    /// spares every link card a `WindowViewportReader` and the re-render once it reports.
    private var embedViewportSize: CGSize? {
      guard let size = view.window?.bounds.size, size.width > 0, size.height > 0 else { return nil }
      return size
    }

    private func forceCellReconfiguration() {
      guard dataSource != nil else { return }
      shouldReconfigureAllOnce = true
      Task { @MainActor [weak self] in await self?.performUpdate() }
    }

    private func reloadAllCells() {
      guard dataSource != nil else { return }
      shouldReloadDataOnce = true
      Task { @MainActor [weak self] in await self?.performUpdate() }
    }

    private func setupFeedbackObserver() {
      var previousTarget = stateManager.feedInteractionTarget
      feedbackObserver = UIKitStateObserver(
        observing: stateManager,
        tracking: { _ = $0.feedInteractionTarget }
      ) { [weak self] manager in
        let currentTarget = manager.feedInteractionTarget
        guard currentTarget != previousTarget else { return }
        previousTarget = currentTarget
        self?.handleFeedFeedbackChange()
      }
    }

    private func handleFeedFeedbackChange() {
      // When this feed starts or stops accepting feedback, reconfigure rather than reloadData (P075)
      forceCellReconfiguration()
      updateBackgroundState()
    }

    // Observe account-switch transitions to invalidate cell configurations once
    private func setupAccountSwitchObserver() {
      var previous = stateManager.appState.isTransitioningAccounts
      appStateObserver = UIKitStateObserver(observing: stateManager.appState) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self = self else { return }
          let now = self.stateManager.appState.isTransitioningAccounts
          // Trigger a one-time hard reload when the transition completes
          if previous && !now {
            self.shouldReloadDataOnce = true
            // If posts are empty (likely because load was skipped during transition), load them now
            if self.stateManager.posts.isEmpty {
              self.controllerLogger.debug("🔄 Account transition complete, loading initial data")
              await self.loadInitialData()
            } else {
              await self.performUpdate()
            }
          }
          previous = now
        }
      }
    }
    
    // Observe tab tap to scroll to top and refresh
    private func setupTabTapObserver() {
      tabTapObserver = UIKitStateObserver(observing: sceneContext) { [weak self] _ in
        guard let self else { return }
        if self.sceneContext.tabTappedAgain == 0 {
          self.controllerLogger.debug("🏠 Home tab tapped again - scrolling to top and refreshing")
          self.sceneContext.tabTappedAgain = nil
          self.scrollToTopAndRefresh()
        }
      }
    }
    
    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()

      updateThemeColors()
      setupCollectionView()
      installScrollReturnPill()
      installNewPostsPill()
      setupNativeRows()
      setupDataSource()
      setupRefreshControl()
      // Apply header if it was set before the view loaded
      setHeaderView(self.headerView)
      setupObservers()
      setupScrollToTopCallback()
      setupAppLifecycleObservers()
      setupThemeObserver()
      setupFeedbackObserver()
      setupAccountSwitchObserver()
      setupTabTapObserver()
      updateBackgroundState()
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      connectNavigationScrolling()
      setupScrollToTopCallback()

      // Update theme colors when view appears to catch any missed theme changes
      updateThemeColors()
      sceneContext.urlHandler.registerTopViewController(self)

      Task { @MainActor in
        if stateManager.posts.isEmpty {
          controllerLogger.debug("📥 Loading initial data for empty feed")
          await loadInitialData()
        } else {
          controllerLogger.debug("📄 Feed already has \\(self.stateManager.posts.count) posts")
          await performUpdate()
        }
      }
    }

    override func viewWillDisappear(_ animated: Bool) {
      cancelScrollToTop()
      velocity.touchPrefetchController?.abort()
      viewportInteractionGeneration += 1
      isUserScrolling = false
      setScrollHighFrameRateActive(false)
      // Capture before navigation changes the outgoing view's effective insets.
      captureCurrentScrollPosition()
      viewportState.unregisterScrollToTopHandler(ownerID: viewportOwnerID)
      super.viewWillDisappear(animated)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      connectNavigationScrolling()
      restoreScrollPositionIfReady()
      scheduleFirstUsePreparation()
      if let collectionView {
        let appSettings = stateManager.appState.appSettings
        for case let nativeCell as NativeFeedPostCell in collectionView.visibleCells {
          nativeCell.didEnterViewport(appSettings: appSettings)
        }
      }
    }
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if let collectionView {
        for case let nativeCell as NativeFeedPostCell in collectionView.visibleCells {
          nativeCell.didLeaveViewport()
        }
      }
      disconnectNavigationScrolling()
    }

    private func connectNavigationScrolling() {
      guard let collectionView else { return }
      setContentScrollView(collectionView, for: .all)

      // SwiftUI embeds this controller below the controller that owns the navigation item.
      // Register the feed there so bars observe it even when other scroll views are present.
      var owner: UIViewController = self
      while let parent = owner.parent, !(parent is UINavigationController) {
        owner = parent
      }
      guard owner.parent is UINavigationController else { return }
      if navigationScrollOwner !== owner {
        disconnectNavigationScrolling()
        navigationScrollOwner = owner
      }
      owner.setContentScrollView(collectionView, for: .all)
    }

    private func disconnectNavigationScrolling() {
      guard let owner = navigationScrollOwner, let collectionView else { return }
      let topScrollView = owner.contentScrollView(for: .top)
      let bottomScrollView = owner.contentScrollView(for: .bottom)
      if topScrollView === collectionView || bottomScrollView === collectionView {
        // Remove our registration without disturbing an edge that another
        // component has already claimed.
        owner.setContentScrollView(nil, for: .all)
        // Another component may already own one edge; preserve its registration.
        if let topScrollView, topScrollView !== collectionView {
          owner.setContentScrollView(topScrollView, for: .top)
        }
        if let bottomScrollView, bottomScrollView !== collectionView {
          owner.setContentScrollView(bottomScrollView, for: .bottom)
        }
      }
      navigationScrollOwner = nil
    }

    override func viewSafeAreaInsetsDidChange() {
      super.viewSafeAreaInsetsDidChange()
      guard let collectionView, dataSource != nil else { return }
      let horizontalInset = max(0, view.safeAreaInsets.left) + max(0, view.safeAreaInsets.right)
      guard abs(horizontalInset - lastHorizontalSafeAreaInset) > 0.5 else { return }
      lastHorizontalSafeAreaInset = horizontalInset
      relayoutRows(boundsWidth: collectionView.bounds.width)
    }

    /// Fits the rows to a new width or new side insets. A size transition does this on its own.
    private func relayoutRows(boundsWidth: CGFloat) {
      rowHeightCache.removeAll()
      guard dataSource != nil, !isTransitioningSize, !postsByID.isEmpty else { return }
      nativeRows.invalidateLayouts(includingCellWidths: true)
      relayoutVisibleNativeRows(boundsWidth: boundsWidth, horizontalSafeArea: lastHorizontalSafeAreaInset)
      forceCellReconfiguration()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if let collectionView = collectionView {
        let currentWidth = collectionView.bounds.width
        if lastLayoutWidth > 0 && abs(lastLayoutWidth - currentWidth) > 0.5 {
          // A column that opens or closes beside the feed changes its width without a size transition.
          relayoutRows(boundsWidth: currentWidth)
        }
        lastLayoutWidth = currentWidth
        if postsByID.isEmpty {
          lastHorizontalSafeAreaInset =
            max(0, collectionView.safeAreaInsets.left) + max(0, collectionView.safeAreaInsets.right)
        }
        if let bgView = collectionView.backgroundView {
          bgView.frame = collectionView.bounds
        }
        if let anchor = titleAnchor, let adjusted = anchor.afterCollapse(in: collectionView) {
          titleAnchor = nil
          if !scrollOwnsViewport, !isTransitioningSize, !isRefreshing {
            anchor.restoreIfStillAtTop(adjusted, in: collectionView, postIDAt: postIDAt)
          }
        }
      }
      restoreScrollPositionIfReady()
      #if DEBUG
      if FeedLayoutGeometry.isTracingEnabled, let collectionView, dataSource != nil {
        let geometry = FeedLayoutGeometry.capture(in: collectionView, postIDAt: postIDAt)
        if geometry != lastLayoutGeometry {
          lastLayoutGeometry = geometry
          controllerLogger.debug("Feed layout geometry: \(String(describing: geometry), privacy: .public)")
        }
      }
      #endif
    }

    isolated deinit {
      cancelScrollToTop()
      velocity.touchPrefetchController?.abort()
      scrollReturnPill.offer.dismiss()
      viewportState.unregisterScrollToTopHandler(ownerID: viewportOwnerID)
      cancelPendingLoadMoreRequest()
      prefetchTasks.values.forEach { $0.task.cancel() }
      prefetchTasks.removeAll()
      updateScheduler.cancel()
      themeObserver?.stopObserving()
      liveEventObserver?.stopObserving()
      initialLoadTask?.cancel()
      firstUsePreparationTask?.cancel()

      if let backgroundObserver = backgroundObserver {
        NotificationCenter.default.removeObserver(backgroundObserver)
      }
      if let foregroundObserver = foregroundObserver {
        NotificationCenter.default.removeObserver(foregroundObserver)
      }

      NotificationCenter.default.removeObserver(self)
      controllerLogger.debug("🧹 FeedCollectionViewControllerIntegrated deinitialized")
    }

    override func didReceiveMemoryWarning() {
      super.didReceiveMemoryWarning()
      rowHeightCache.removeAll()
    }
    // MARK: - Collection View Setup

    private func setupCollectionView() {
      let layout = createLayout()

      collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
      collectionView.translatesAutoresizingMaskIntoConstraints = false
      // Keep transparent and defer background to SwiftUI themed wrapper
      collectionView.backgroundColor = .clear
      collectionView.delegate = self
      collectionView.prefetchDataSource = self
      collectionView.addGestureRecognizer(FeedTouchEndObserver { [weak self] in self?.resumeDeferredChanges() })
      installTouchPrefetchObserver()

      // Remove all margins and insets
      collectionView.layoutMargins = .zero
      collectionView.directionalLayoutMargins = NSDirectionalEdgeInsets.zero
      collectionView.contentInset = .zero

      // Configure behavior
      collectionView.contentInsetAdjustmentBehavior = .automatic
      collectionView.alwaysBounceVertical = true
      collectionView.keyboardDismissMode = .onDrag
      collectionView.showsVerticalScrollIndicator = true
      if #available(iOS 26.0, *) {
        collectionView.topEdgeEffect.style = .soft
        collectionView.bottomEdgeEffect.style = .soft
      }

      // Performance optimizations
      collectionView.isPrefetchingEnabled = true

      view.addSubview(collectionView)

      // Use Auto Layout constraints
      NSLayoutConstraint.activate([
        collectionView.topAnchor.constraint(equalTo: view.topAnchor),
        collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      ])
      
      // Fix 5: scrollsToTop
      // Ensure this is the primary scroll view for status bar tapping
      collectionView.scrollsToTop = true

      #if !targetEnvironment(macCatalyst)
      let link = UIUpdateLink(view: collectionView)
      link.isEnabled = false
      scrollUpdateLink = link
      #endif
    }

    private func setScrollHighFrameRateActive(_ active: Bool, velocity: CGFloat = 0) {
      #if !targetEnvironment(macCatalyst)
      guard let link = scrollUpdateLink else { return }
      if active, let screen = collectionView.window?.windowScene?.screen {
        link.preferredFrameRateRange = AdaptiveFrameRateManager.shared.getOptimalFrameRate(
          for: .liveScrolling,
          isProMotionDisplay: PlatformScreenInfo.supportsProMotion(screen),
          scrollVelocity: velocity,
          batteryLevel: PlatformDeviceInfo.batteryLevel
        )
      }
      link.isEnabled = active
      #endif
    }

    private func createLayout() -> UICollectionViewLayout {
      var configuration = UICollectionLayoutListConfiguration(appearance: .plain)

      // Keep list configuration transparent so SwiftUI can own the background
      configuration.backgroundColor = .clear
      configuration.showsSeparators = false  // Disable UIKit separators - let SwiftUI handle them

      // We render header as a first cell (not supplementary) to avoid provider assertions
      configuration.headerMode = .none
      configuration.footerMode = .none

      // Configure swipe actions for feed feedback
      configuration.leadingSwipeActionsConfigurationProvider = nil
      configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
        guard let self,
          case .post(let viewer, let feed, let postID) = self.dataSource?.itemIdentifier(for: indexPath),
          viewer == self.stateManager.appState.userDID, feed == self.stateManager.currentFeedType.identifier,
          let preference = self.preferenceForRow(postID), preference.isCurrent
        else { return nil }
        return preference.swipeActions(theme: self.stateManager.appState.themeManager, traits: self.traitCollection)
      }

      let layout = UICollectionViewCompositionalLayout.list(using: configuration)

      return layout
    }

    private func setupDataSource() {
      // Registration for post cells
      let postRegistration = UICollectionView.CellRegistration<FeedPostCollectionViewCell, String> {
        [weak self] cell, indexPath, postId in
        let signpostId = PerformanceSignposts.beginCellConfiguration(postId: postId)
        let hostedInterval = PerformanceSignposts.beginInterval("FeedRowConfigHosted")
        defer {
          PerformanceSignposts.endInterval("FeedRowConfigHosted", hostedInterval)
          PerformanceSignposts.endCellConfiguration(id: signpostId)
        }
        
        guard let self = self,
          let post = self.postsByID[postId]
        else {
          cell.postID = nil
          cell.isFreshlyConfigured = false
          cell.contentConfiguration = nil
          return
        }

        self.updateDiagnostics?.postConfigurations += 1

        // Set up cell properties for row height caching
        cell.heightCache = self.rowHeightCache
        let appState = self.stateManager.appState
        cell.fontGeneration = appState.fontManager.generation
        cell.contentSizeCategory = self.traitCollection.preferredContentSizeCategory

        // The view model's signature reflects the post being configured; appliedPostSignatures
        // still holds the previous snapshot's values while a reconfigure is being applied.
        let viewModel = self.stateManager.viewModel(for: post)
        cell.postID = postId
        cell.contentSignature = viewModel.contentSignature
        cell.revealGeneration = ModerationRevealStore.shared.generation
        cell.markConfigured()

        // Configure cell with UIHostingConfiguration and inject required environment.
        // The identity must include the post: a reused cell otherwise keeps the previous post's
        // SwiftUI state (reveals, blur, translation, measured sizes) for its first layout pass,
        // and that pass is the one that gets measured and cached. Placing `.id` directly on
        // `FeedPostRow` resets row state while keeping outer environment writers alive across reuse.
        let accountID = appState.userDID ?? "unknown-account"
        let feedID = self.stateManager.currentFeedType.identifier
        let interactionTarget = self.stateManager.feedInteractionTarget
        let preference = self.preferenceForRow(postId)
        let hostingIdentity = HostedPostRowIdentity(
          accountID: accountID, feedID: feedID, postID: postId,
          hasFeedback: interactionTarget != nil
        )
        let viewportSize = self.embedViewportSize
        let translationRequest = self.nativeRows.translationRequest(forPostID: postId)
        let externalMediaRequest = self.nativeRows.externalMediaRequest(forPostID: postId)
        cell.contentConfiguration = UIHostingConfiguration {
          FeedPostRow(
            viewModel: viewModel,
            navigationPath: self.navigationPath,
            feedTypeIdentifier: feedID,
            tracksVisibilityForFeedback: false,
            onHeightInvalidated: { [weak self, weak cell] in
              let duplicateVisibleCells = (self?.collectionView.visibleCells ?? [])
                .compactMap { $0 as? FeedPostCollectionViewCell }
                .filter { $0 !== cell && $0.postID == postId }
              CollectionViewCellResizeAnchor.performTopAnchoredResize(
                in: self?.collectionView,
                for: cell,
                additionalCells: duplicateVisibleCells
              ) {
                let currentGeneration = ModerationRevealStore.shared.generation
                self?.rowHeightCache.invalidate(postID: postId)
                cell?.revealGeneration = currentGeneration
                cell?.markHeightNeedsRecalculation()
                for duplicateCell in duplicateVisibleCells {
                  duplicateCell.revealGeneration = currentGeneration
                  duplicateCell.markHeightNeedsRecalculation()
                }
              }
            }
          )
          .id(hostingIdentity)
          .trackingModerationPolicy(of: appState)
          .applyAppStateEnvironment(appState)
          .environment(self.sceneContext)
          .environment(\.fontManager, appState.fontManager)
          .environment(\.feedInteractionTarget, interactionTarget)
          .environment(\.feedPreference, preference)
          .environment(\.containerViewportSize, viewportSize)
          .environment(\.scenePhase, self.currentScenePhase)
          .environment(\.requestedPostTranslation, translationRequest)
          .environment(\.requestedExternalMedia, externalMediaRequest)
        }
        .margins(.all, 0)
        cell.markConfigured()

        // Annotate the cell so Siri's 'View AppIntents Payload' walk can collect
        // onscreen PostEntity references. SwiftUI modifiers inside
        // UIHostingConfiguration are NOT collected; UIKit cell annotation is required.
        if #available(anyAppleOS 26.0, *) {
          if let entityURI = AppEntityAnnotationIdentifiers.postURI(for: post) {
            cell.appEntityIdentifier = EntityIdentifier(
              for: PostEntity.self, identifier: entityURI)
          } else {
            cell.appEntityIdentifier = nil
          }
        }

        // Remove cell state handler to reduce memory overhead
        cell.configurationUpdateHandler = nil
      }
      // Registration for live event cell (banner or 5-second service-owned undo card)
      let liveEventRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, String> {
        [weak self] cell, indexPath, eventId in
        guard let self = self else {
          cell.contentConfiguration = nil
          return
        }
        let appState = self.stateManager.appState
        cell.layoutMargins = .zero
        cell.directionalLayoutMargins = NSDirectionalEdgeInsets.zero
        cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
        cell.selectedBackgroundView = nil

        if eventId.hasPrefix("undo:"), let undo = appState.liveEventService.pendingUndo {
          cell.contentConfiguration = UIHostingConfiguration {
            LiveEventUndoBanner(undo: undo, style: .wide)
              .applyAppStateEnvironment(appState)
              .environment(self.sceneContext)
              .padding(.vertical, Space.xs)
          }
          .margins(.all, 0)
        } else if let event = appState.liveEventService.activeEvents.first(where: { $0.id == eventId }) {
          cell.contentConfiguration = UIHostingConfiguration {
            LiveEventBanner(event: event, style: .wide)
              .applyAppStateEnvironment(appState)
              .environment(self.sceneContext)
              .padding(.vertical, Space.xs)
          }
          .margins(.all, 0)
        } else {
          cell.contentConfiguration = nil
        }
      }

      // The header, native feed post, trending interstitial and pagination footer are registered by
      // reuse identifier: a `CellRegistration` bridges its item to Objective-C on every dequeue,
      // and bridging a `Row` or `Void` item adds avoidable per-dequeue overhead.
      collectionView.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: Self.headerReuseIdentifier)
      for archetype in NativeFeedCellArchetype.allCases {
        collectionView.register(
          NativeFeedPostCell.self, forCellWithReuseIdentifier: NativeFeedPostCell.reuseIdentifier(for: archetype))
      }
      // The trending interstitial is a native cell, since a hosted SwiftUI cell costs more than a
      // 120 Hz frame allows each time it scrolls in.
      collectionView.register(
        TrendingInterstitialCell.self, forCellWithReuseIdentifier: TrendingInterstitialCell.reuseIdentifier)
      // The pagination footer: a native cell, since a hosted SwiftUI footer costs more than a 120 Hz
      // frame the first time it scrolls in, at every pagination boundary.
      collectionView.register(
        FeedPaginationFooterCell.self, forCellWithReuseIdentifier: FeedPaginationFooterCell.reuseIdentifier)

      dataSource = UICollectionViewDiffableDataSource<Section, Item>(
        collectionView: collectionView
      ) { [weak self] collectionView, indexPath, item in
        switch item {
        case .header:
          let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: Self.headerReuseIdentifier, for: indexPath)
          if let header = cell as? UICollectionViewListCell {
            self?.configureHeaderCell(header)
          }
          return cell
        case .liveEvent(let id):
          return collectionView.dequeueConfiguredReusableCell(
            using: liveEventRegistration, for: indexPath, item: id)
        case .trendingInterstitial:
          let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: TrendingInterstitialCell.reuseIdentifier, for: indexPath)
          if let trending = cell as? TrendingInterstitialCell, let self {
            self.updateDiagnostics?.trendingConfigurations += 1
            trending.configure(TrendingInterstitialCell.Configuration(
              content: self.trendingContent, appState: self.stateManager.appState, sceneContext: self.sceneContext))
          }
          return cell
        case .post(_, _, let id):
          if let row = self?.nativeRows.nativeRow(forPostID: id) {
            let archetype = row.cellArchetype
            self?.nativeRows.recordDequeue(postID: id, archetype: archetype)
            let cell = collectionView.dequeueReusableCell(
              withReuseIdentifier: NativeFeedPostCell.reuseIdentifier(for: archetype), for: indexPath)
            if let nativeCell = cell as? NativeFeedPostCell {
              self?.configureNativeCell(nativeCell, row: row)
            }
            return cell
          }
          self?.nativeRows.recordDequeue(postID: id, native: false)
          return collectionView.dequeueConfiguredReusableCell(
            using: postRegistration, for: indexPath, item: id)
        case .footer:
          let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: FeedPaginationFooterCell.reuseIdentifier, for: indexPath)
          if let footer = cell as? FeedPaginationFooterCell {
            self?.configureFooterCell(footer)
          }
          return cell
        }
      }
      // Defensive: provide a no-op supplementary provider to satisfy any unexpected requests
      let emptyHeaderReg = UICollectionView.SupplementaryRegistration<UICollectionReusableView>(
        elementKind: UICollectionView.elementKindSectionHeader
      ) { _, _, _ in }
      let emptyFooterReg = UICollectionView.SupplementaryRegistration<UICollectionReusableView>(
        elementKind: UICollectionView.elementKindSectionFooter
      ) { _, _, _ in }
      dataSource.supplementaryViewProvider = { [weak collectionView] _, kind, indexPath in
        guard let collectionView = collectionView else { return nil }
        switch kind {
        case UICollectionView.elementKindSectionHeader:
          return collectionView.dequeueConfiguredReusableSupplementary(
            using: emptyHeaderReg, for: indexPath)
        case UICollectionView.elementKindSectionFooter:
          return collectionView.dequeueConfiguredReusableSupplementary(
            using: emptyFooterReg, for: indexPath)
        default:
          return nil
        }
      }
    }

    /// The reuse identifier of the cell that hosts `headerView`.
    static let headerReuseIdentifier = "FeedHeaderCell"

    /// Hosts the SwiftUI header full width, with no list margins or background.
    private func configureHeaderCell(_ cell: UICollectionViewListCell) {
      guard let header = headerView else {
        cell.contentConfiguration = nil
        return
      }
      cell.layoutMargins = .zero
      cell.directionalLayoutMargins = NSDirectionalEdgeInsets.zero
      cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
      cell.selectedBackgroundView = nil
      let appState = stateManager.appState
      let sceneContext = sceneContext
      cell.contentConfiguration = UIHostingConfiguration {
        header
          .trackingModerationPolicy(of: appState)
          .applyAppStateEnvironment(appState)
          .environment(\.fontManager, appState.fontManager)
          .environment(sceneContext)
          .environment(\.scenePhase, self.currentScenePhase)
      }
        .margins(.all, 0)
    }

    private func setupRefreshControl() {
      // UIRefreshControl is not supported on Mac Catalyst
      #if !targetEnvironment(macCatalyst)
        refreshControl = UIRefreshControl()
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        collectionView.refreshControl = refreshControl
      #endif
    }

    @objc private func handleRefresh() {
      guard !isRefreshing else { return }
      isRefreshing = true
      // The refresh control fires this the moment the pull arms, with its own haptic.
      FeedRefreshFeedback.pullArmed()
      let armedAt = ProcessInfo.processInfo.systemUptime
      // New posts land above the offered post, so the way back would no longer be where it was.
      scrollReturnPill.offer.dismiss()
      stateManager.clearNewPostsIndicator()
      newPostsPill.dismiss()
      let generation = feedGeneration
      let manager = stateManager
      let accountID = manager.appState.userDID
      let postIDsBeforeRefresh = manager.posts.map(\.id)
      let keepPlace = viewportState.keepsPlace && manager.currentFeedType.supportsReadingPosition
      let interaction = viewportInteractionGeneration
      let previousHead = keepPlace ? postIDsInOrder.first : nil
      Task { @MainActor in
        // Only the owning refresh may end the indicator, after its final snapshot.
        // Loading-state publications also call performUpdate while the fetch awaits.
        defer {
          if generation == feedGeneration, manager === stateManager {
            #if !targetEnvironment(macCatalyst)
              if refreshControl.isRefreshing { refreshControl.endRefreshing() }
            #endif
            isRefreshing = false
          }
        }
        guard !Task.isCancelled, generation == feedGeneration, manager === stateManager,
          manager.appState.userDID == accountID, !manager.appState.isAccountSwitchSuspended else { return }
        controllerLogger.debug("🔄 Fast refresh triggered")

        // User-initiated refresh should override background flag
        // This ensures pull-to-refresh works even if background flag is stuck
        await manager.refreshUserInitiated(displayScale: self.traitCollection.displayScale, keepPlace: keepPlace)
        guard !Task.isCancelled, generation == feedGeneration, manager === stateManager,
          manager.appState.userDID == accountID, !manager.appState.isAccountSwitchSuspended else { return }
        if case .error = manager.loadingState, !manager.posts.isEmpty {
          manager.appState.toastManager.show(
            ToastItem(
              message: String(localized: "Couldn’t refresh. Check your connection and try again.", comment: "Error toast when pull-to-refresh fails in a feed"),
              icon: "wifi.exclamationmark"
            )
          )
        }
        await performUpdate()
        guard !Task.isCancelled, generation == feedGeneration, manager === stateManager else { return }
        if let previousHead, interaction == viewportInteractionGeneration,
          manager.appState.userDID == accountID, !manager.appState.isAccountSwitchSuspended
        {
          finishAnchoredPull(previousHead: previousHead)
        }
        // The new posts are on screen and the list is about to settle back: the bird says so.
        FeedRefreshFeedback.refreshFinished(
          broughtNewPosts: FeedRefreshOutcome.broughtNewPosts(
            before: postIDsBeforeRefresh, after: manager.posts.map(\.id)),
          elapsed: ProcessInfo.processInfo.systemUptime - armedAt
        )
      }
    }

    private func finishAnchoredPull(previousHead: String) {
      guard viewportState.keepsPlace, !isAppInBackground, !isScrollingToTop,
        let collectionView, !collectionView.isDragging, !collectionView.isTracking,
        let count = postIndicesByID[previousHead], count > 0,
        let path = dataSource.indexPath(
          for: .post(
            account: stateManager.appState.userDID,
            feed: stateManager.currentFeedType.identifier, id: previousHead))
      else { return }

      // Remove the refresh control's temporary inset before measuring the row.
      UIView.performWithoutAnimation {
        #if !targetEnvironment(macCatalyst)
          refreshControl.endRefreshing()
        #endif
        FeedViewportAnchor(postID: previousHead, viewportY: 0, isAtTop: false)
          .restore(in: collectionView, indexPath: path)
      }
      captureCurrentScrollPosition()
      if stateManager.usesFollowingV2 {
        stateManager.offerFollowingPosts(above: previousHead)
      } else {
        stateManager.showInsertedPosts(count: count)
      }
      syncNewPostsPill()
    }
  }

  // MARK: - Feed snapshots

  extension FeedCollectionViewControllerIntegrated {
    @MainActor
    func performUpdate() async {
      updateDiagnostics?.updateRequests += 1
      await updateScheduler.perform { [weak self] in
        await self?.applyCurrentState()
      }
    }

    private var scrollOwnsViewport: Bool {
      isUserScrolling || collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
    }

    private func captureSnapshotContent() -> (FeedSnapshotPosts, TrendingFeedContent)? {
      let source = stateManager.posts
      let invalidated = stateManager.consumeSmartFilterChangedPostIDs()
      let keepOrder =
        scrollOwnsViewport && !shouldReloadDataOnce && !shouldReconfigureAllOnce && !isScrollingToTop
        && !stateManager.appState.isAccountSwitchSuspended
        && (!isRefreshing || ScrollToTopDriver.distanceFromTop(in: collectionView) > 1)
      let result = FeedSnapshotPosts(
        source, previous: appliedPostSignatures, invalidated: invalidated,
        preservingOrderOf: keepOrder ? postIDsInOrder : nil)
      for id in invalidated where result.byID[id] == nil {
        rowHeightCache.invalidate(postID: id)
      }
      // Trending can arrive independently and insert a whole card above the reader.
      let holdTrending =
        keepOrder && !trendingContent.isEmpty && result.posts.count >= 7
        && dataSource.indexPath(for: .trendingInterstitial) == nil
      hasDeferredChanges = result.deferredPosts != .none || holdTrending
      guard result.deferredPosts != .replacement else { return nil }
      return (result, holdTrending ? TrendingFeedContent() : trendingContent)
    }

    private func resumeDeferredChanges() {
      guard hasDeferredChanges, !isUserScrolling else { return }
      // Let UIKit finish dispatching touch-up before checking its tracking flags.
      Task { @MainActor [weak self] in
        guard let self, self.hasDeferredChanges, !self.scrollOwnsViewport else { return }
        await self.performUpdate()
      }
    }

    private func applyCurrentState() async {
      guard !isAppInBackground else {
        // A settings or moderation policy change can land in the background, for example a
        // preferences read that finishes after the app left the foreground. Its reconfigure stays
        // pending (`shouldReconfigureAllOnce`) until the foreground applies this update.
        hasSkippedBackgroundUpdate = true
        return
      }
      // Everything a feed change costs the main thread: signatures, row decisions, the snapshot
      // and the layout pass after it.
      let applyInterval = PerformanceSignposts.beginInterval("FeedApplyState")
      defer { PerformanceSignposts.endInterval("FeedApplyState", applyInterval) }
      guard let dataSource, let collectionView else { return }
      let generation = feedGeneration
      let manager = stateManager

      if case .error(let error) = manager.loadingState {
        controllerLogger.error("Feed update error: \(error.localizedDescription)")
        // A failed supplemental request can still have accepted cached rows to display.
      }

      guard let (captured, capturedTrendingContent) = captureSnapshotContent() else { return }
      let capturedPosts = captured.posts
      let changedSignatureIDs = captured.changedIDs
      nativeRows.update(
        appState: manager.appState, sceneContext: sceneContext, feedInteractionTarget: manager.feedInteractionTarget)
      nativeRows.beginSnapshot(
        posts: captured.byID, signatures: captured.signatures, traits: collectionView.traitCollection)
      let capturedFooterState = currentFooterState
      let capturedHeaderPresent = FeedDiscoveryHeaderVisibility.shouldShowHeader(
        headerIsPresent: headerView != nil, postCount: capturedPosts.count)
      let accountID = manager.appState.userDID ?? "unknown-account"
      let feedID = manager.currentFeedType.identifier

      var items: [Item] = []
      items.reserveCapacity(capturedPosts.count + 4)
      if capturedHeaderPresent {
        items.append(.header)
      }
      let isDiscoverFeed = feedID.contains("whats-hot") || feedID.contains("discover")
      if isDiscoverFeed {
        if let undo = manager.appState.liveEventService.pendingUndo {
          items.append(.liveEvent(id: "undo:\(undo.id.uuidString)"))
        } else if let liveEvent = manager.appState.liveEventService.activeEvents.first {
          items.append(.liveEvent(id: liveEvent.id))
        }
      }
      for (index, post) in capturedPosts.enumerated() {
        // Trending content is only loaded for the default feed (TrendingFeedEligibility).
        if !capturedTrendingContent.isEmpty && capturedPosts.count >= 7 && index == 6 {
          items.append(.trendingInterstitial)
        }
        items.append(.post(account: accountID, feed: feedID, id: post.id))
      }
      if !capturedPosts.isEmpty {
        items.append(.footer)
      }

      let currentItems = dataSource.snapshot().itemIdentifiers
      let itemsUnchanged = (currentItems == items)
      let hasAnyContentInvalidation = shouldReconfigureAllOnce
        || !changedSignatureIDs.isEmpty
        || nativeRows.hasPendingReconfigure
        || appliedTrendingContent != capturedTrendingContent
        || appliedFooterState != capturedFooterState

      let existingItems: Set<Item>? = itemsUnchanged ? nil : Set(currentItems)
      let reconfiguredItems: [Item] = hasAnyContentInvalidation ? items.filter { item in
        if let existingItems, !existingItems.contains(item) { return false }
        switch item {
        case .post(_, _, let id):
          let changed = changedSignatureIDs.contains(id)
          if changed {
            rowHeightCache.invalidate(postID: id)
          }
          let requestedByNativeRow = nativeRows.takeReconfigureRequest(postID: id)
          return shouldReconfigureAllOnce || changed || requestedByNativeRow
        case .trendingInterstitial:
          return shouldReconfigureAllOnce || appliedTrendingContent != capturedTrendingContent
        case .footer:
          return shouldReconfigureAllOnce || appliedFooterState != capturedFooterState
        case .header, .liveEvent:
          return shouldReconfigureAllOnce
        }
      } : []
      postsByID = captured.byID
      if !itemsUnchanged || postIDsInOrder.count != capturedPosts.count {
        postIndicesByID = Dictionary(
          capturedPosts.enumerated().map { ($1.id, $0) },
          uniquingKeysWith: { first, _ in first }
        )
        postIDsInOrder = capturedPosts.map(\.id)
      }
      guard shouldReloadDataOnce || !itemsUnchanged || !reconfiguredItems.isEmpty else {
        updateDiagnostics?.skippedSnapshots += 1
        restoreScrollPositionIfReady()
        updateBackgroundState()
        return
      }

      updateDiagnostics?.snapshotConstructions += 1
      // A reconfigure must dequeue the cell kind the item already has; items moving between the
      // native and the hosted row are reloaded.
      let reloadedItems = Set(reconfiguredItems.filter { item in
        guard case .post(_, _, let id) = item else { return false }
        return nativeRows.cellKindChanges(postID: id)
      })
      nativeRows.didApplySnapshot()
      prepareNativeRows(near: capturedPosts)
      var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
      snapshot.appendSections([.main])
      snapshot.appendItems(items, toSection: .main)

      let offsetBefore = collectionView.contentOffset.y
      let heightBefore = collectionView.contentSize.height
      let interactionGeneration = viewportInteractionGeneration
      let shouldPreserveReadingAnchor =
        !scrollRestoration.isPending && !isScrollingToTop
        && !scrollOwnsViewport
      var capturedAnchor = FeedViewportAnchor.capture(in: collectionView, postIDAt: postIDAt)
      var collapseAnchor: FeedTitleCollapseAnchor?
      if let anchor = capturedAnchor, anchor.isAtTop, viewportState.keepsPlace,
        manager.feedModel.retainedHeadID == anchor.postID, capturedPosts.first?.id != anchor.postID
      {
        capturedAnchor = anchor.pinnedToPost
        if shouldPreserveReadingAnchor, !shouldReloadDataOnce, !isRefreshing, !isTransitioningSize {
          collapseAnchor = FeedTitleCollapseAnchor(anchor.pinnedToPost, in: collectionView)
          titleAnchor = collapseAnchor
        }
      }
      var readingAnchor: FeedViewportAnchor? { collapseAnchor?.afterCollapse(in: collectionView) ?? capturedAnchor }
      let signpost = PerformanceSignposts.beginFeedSnapshot(
        itemCount: items.count, reconfiguredCount: reconfiguredItems.count)
      var anchorDeltaBeforeRestore: Double?
      var anchorDeltaAfterRestore: Double?
      defer {
        PerformanceSignposts.endFeedSnapshot(id: signpost,
          offsetDelta: Double(collectionView.contentOffset.y - offsetBefore),
          heightDelta: Double(collectionView.contentSize.height - heightBefore),
          anchorDeltaBeforeRestore: anchorDeltaBeforeRestore,
          anchorDeltaAfterRestore: anchorDeltaAfterRestore)
      }

      func restoreReadingAnchorIfNeeded() {
        guard let readingAnchor,
          let path = dataSource.indexPath(
            for: .post(account: accountID, feed: feedID, id: readingAnchor.postID)),
          let attributes = collectionView.layoutAttributesForItem(at: path)
        else { return }
        let delta =
          attributes.frame.minY - collectionView.contentOffset.y
          - collectionView.adjustedContentInset.top - readingAnchor.viewportY
        if anchorDeltaBeforeRestore == nil { anchorDeltaBeforeRestore = Double(delta) }
        guard shouldPreserveReadingAnchor, !readingAnchor.isAtTop, abs(delta) > 0.5,
          interactionGeneration == viewportInteractionGeneration, !isScrollingToTop,
          !scrollOwnsViewport
        else { return }
        readingAnchor.restore(in: collectionView, indexPath: path, titleAnchor: collapseAnchor)
      }

      updateDiagnostics?.snapshotApplications += 1
      shouldReconfigureAllOnce = false
      if shouldReloadDataOnce {
        shouldReloadDataOnce = false
        await applyReloadSnapshotWithFrame1Restore(
          snapshot,
          signatures: captured.signatures,
          trending: capturedTrendingContent,
          footer: capturedFooterState,
          generation: generation
        )
      } else {
        updateDiagnostics?.reconfiguredItems += reconfiguredItems.count
        snapshot.reconfigureItems(reconfiguredItems.filter { !reloadedItems.contains($0) })
        snapshot.reloadItems(Array(reloadedItems))
        if !itemsUnchanged, shouldPreserveReadingAnchor, readingAnchor?.isAtTop == false {
          // Awaiting apply first can display the new head for one frame before snapping back.
          // Restore in the same turn as the nonanimated diff, still serializing the next update
          // behind UIKit's completion.
          await withCheckedContinuation { continuation in
            UIView.performWithoutAnimation {
              dataSource.apply(snapshot, animatingDifferences: false) { continuation.resume() }
              collectionView.layoutIfNeeded()
              restoreReadingAnchorIfNeeded()
            }
          }
        } else {
          await dataSource.apply(snapshot, animatingDifferences: false)
        }
      }
      if let state = firstFeedContentSignpostState, !capturedPosts.isEmpty {
        PerformanceSignposts.endInterval("FirstFeedContent", state)
        firstFeedContentSignpostState = nil
      }
      guard !Task.isCancelled, generation == feedGeneration, manager === stateManager else { return }

      appliedPostSignatures = captured.signatures
      appliedTrendingContent = capturedTrendingContent
      appliedFooterState = capturedFooterState
      appliedSnapshotGeneration = generation
      collectionView.layoutIfNeeded()
      // Self-sizing rows can settle again at completion.
      restoreReadingAnchorIfNeeded()
      restoreScrollPositionIfReady()
      settledHeadID = capturedPosts.first?.id
      if let offered = scrollReturnPill.offer.anchor {
        scrollReturnPill.offer.dismissIfFeedChanged(anchorPostOrdinal: postOrdinal(of: offered.postID))
      }
      if let readingAnchor,
        let indexPath = dataSource.indexPath(for: .post(
          account: accountID, feed: feedID, id: readingAnchor.postID)),
        let attributes = collectionView.layoutAttributesForItem(at: indexPath) {
        anchorDeltaAfterRestore = Double(attributes.frame.minY - collectionView.contentOffset.y
          - collectionView.adjustedContentInset.top - readingAnchor.viewportY)
      }
      updateBackgroundState()
      scheduleFirstUsePreparation()
    }
  }

  extension FeedCollectionViewControllerIntegrated {
    @MainActor
    func loadInitialData() async {
      if let existing = initialLoadTask {
        controllerLogger.debug("⏭️ Initial load already in flight, awaiting existing task")
        await existing.value
        return
      }

      let generation = feedGeneration
      let manager = stateManager
      let task = Task { @MainActor [weak self] in
        guard let self else { return }
        defer {
          if self.feedGeneration == generation { self.initialLoadTask = nil }
        }
        self.controllerLogger.debug("📥 Loading initial data")
        await manager.loadInitialData()
        guard !Task.isCancelled, self.feedGeneration == generation, self.stateManager === manager else { return }
        await self.performUpdate()
      }
      initialLoadTask = task
      await task.value
    }

    // MARK: - Header API
    func setHeaderView(_ view: AnyView?) {
      let newPresent = (view != nil)
      // If presence didn't change, do nothing to avoid thrashing during scroll
      if newPresent == headerPresent {
        self.headerView = view
        return
      }
      self.headerView = view
      self.headerPresent = newPresent
      guard dataSource != nil else { return }
      Task { @MainActor in await performUpdate() }
    }

    // MARK: - Observers

    private func bindFollowingBadge() {
      guard stateManager.currentFeedType == .timeline,
        sceneContext.accountDID == stateManager.appState.userDID
      else { return }
      sceneContext.feedViewportStore.followingBadge.manager = stateManager
    }

    private func setupObservers() {
      bindFollowingBadge()
      stateObserver = UIKitStateObserver(observing: stateManager) { [weak self] _ in
        Task { @MainActor [weak self] in
          await self?.performUpdate()
        }
        self?.updateBackgroundState()
      }
      newPostsObserver = UIKitStateObserver(
        observing: stateManager,
        tracking: { manager in
          _ = manager.hasNewPosts
          _ = manager.newPostsCount
          _ = manager.newPostsAuthorAvatars
          _ = manager.isScrolledAwayFromTop
        },
        onChange: { [weak self] _ in
          self?.syncNewPostsPill()
        }
      )
      syncNewPostsPill()
      liveEventObserver = UIKitStateObserver(
        observing: stateManager.appState.liveEventService,
        tracking: { service in
          _ = service.activeEvents
          _ = service.pendingUndo
        },
        onChange: { [weak self] _ in
          Task { @MainActor [weak self] in
            await self?.performUpdate()
          }
        }
      )
    }

    private func setupScrollToTopCallback() {
      // Commands belong to this scene's viewport, even when feed data is shared.
      viewportState.registerScrollToTopHandler(ownerID: viewportOwnerID) { [weak self] in
        self?.scrollToTopAnimated()
      }
    }

    /// Scrolls to the real top of the feed and, from far down, offers the way back.
    private func scrollToTopAnimated() {
      guard let collectionView = collectionView else { return }

      scrollRestoration.cancel()
      viewportInteractionGeneration += 1
      offerReturnBeforeScrollingToTop(in: collectionView)
      // Taking over from a status-bar scroll suppresses UIKit's completion callback, so clear
      // the system flag before starting our own driver.
      clearSystemScrollToTop()
      if !revealDeferredPostsBeforeScrollingToTop() {
        scrollToTopDriver.start(in: collectionView)
      }
    }

    /// Home, the status bar and New Posts should reach the new first post even when a tap
    /// interrupts momentum. Let a subsequent drag or feed change supersede the tap.
    private func revealDeferredPostsBeforeScrollingToTop() -> Bool {
      guard hasDeferredChanges else { return false }
      isUserScrolling = false
      setScrollHighFrameRateActive(false)
      collectionView.stopScrollingAndZooming()
      let interaction = viewportInteractionGeneration
      let generation = feedGeneration
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.performUpdate()
        guard self.feedGeneration == generation, self.viewportInteractionGeneration == interaction,
          !self.isAppInBackground
        else { return }
        self.scrollToTopDriver.start(in: self.collectionView)
      }
      return true
    }

    private func installScrollReturnPill() {
      let appState = stateManager.appState
      scrollReturnPill.install(
        in: self,
        environment: { pill in
          AnyView(pill
            .applyAppStateEnvironment(appState)
            .environment(\.fontManager, appState.fontManager))
        },
        onReturn: { [weak self] in self?.returnToOfferedReadingPosition() })
    }

    private func installNewPostsPill() {
      let appState = stateManager.appState
      newPostsPill.install(
        in: self,
        environment: { content in
          AnyView(
            content
              .applyAppStateEnvironment(appState)
              .environment(\.fontManager, appState.fontManager)
          )
        },
        onActivate: { [weak self] in self?.activateNewPostsPill() },
        onDismiss: { [weak self] in self?.stateManager.dismissNewPostsIndicator() }
      )
    }

    private func syncNewPostsPill() {
      let shouldShow =
        stateManager.hasNewPosts &&
        stateManager.newPostsCount > 0 &&
        stateManager.isScrolledAwayFromTop
      newPostsPill.update(
        count: stateManager.newPostsCount,
        avatars: stateManager.newPostsAuthorAvatars,
        isVisible: shouldShow
      )
    }

    private func activateNewPostsPill() {
      let generation = feedGeneration
      let manager = stateManager
      let alreadyInserted = manager.insertedPostsAreVisible
      manager.clearNewPostsIndicator()
      newPostsPill.dismiss()
      scrollToTopAnimated()
      guard !alreadyInserted else { return }
      Task { @MainActor [weak self] in
        guard let self, self.feedGeneration == generation, self.stateManager === manager else { return }
        await manager.refreshUserInitiated(displayScale: self.traitCollection.displayScale)
        guard !Task.isCancelled, self.feedGeneration == generation, self.stateManager === manager else { return }
        await self.performUpdate()
      }
    }

    /// Remembers the post being read, so an accidental scroll-to-top can be undone.
    private func offerReturnBeforeScrollingToTop(in collectionView: UICollectionView) {
      // A second tap while the scroll is still running must not replace the original position.
      guard !isScrollingToTop,
        ScrollToTopDriver.distanceFromTop(in: collectionView)
          > collectionView.bounds.height * ScrollReturnOffer.minDistanceInViewports,
        let anchor = FeedViewportAnchor.capture(in: collectionView, postIDAt: postIDAt),
        !anchor.isAtTop,
        let ordinal = postOrdinal(of: anchor.postID) else { return }
      scrollReturnPill.bringToFront()
      scrollReturnPill.offer.present(returningTo: anchor, postOrdinal: ordinal)
    }

    /// The post's position among the feed's posts, or nil when it is not in the feed.
    private func postOrdinal(of postID: String) -> Int? {
      guard let dataSource else { return nil }
      var ordinal = 0
      for item in dataSource.snapshot().itemIdentifiers {
        guard case .post(_, _, let id) = item else { continue }
        if id == postID { return ordinal }
        ordinal += 1
      }
      return nil
    }

    private func returnToOfferedReadingPosition() {
      guard let anchor = scrollReturnPill.offer.take(), let collectionView, let dataSource,
        let item = dataSource.snapshot().itemIdentifiers.first(where: {
          if case .post(_, _, let id) = $0 { return id == anchor.postID }
          return false
        }),
        let indexPath = dataSource.indexPath(for: item) else { return }
      cancelScrollToTop()
      scrollRestoration.cancel()
      viewportInteractionGeneration += 1
      collectionView.setContentOffset(collectionView.contentOffset, animated: false)
      anchor.restore(in: collectionView, indexPath: indexPath)
      captureCurrentScrollPosition()
    }

    func scrollToTopAnimatedForTesting() {
      scrollToTopAnimated()
    }

    func returnToOfferedReadingPositionForTesting() {
      returnToOfferedReadingPosition()
    }

    private func cancelScrollToTop() {
      scrollToTopDriver.cancel()
      clearSystemScrollToTop()
    }

    private func clearSystemScrollToTop() {
      systemScrollToTopTimeout?.cancel()
      systemScrollToTopTimeout = nil
    }

    /// Once the person scrolls well away from the top again, the offer has served its purpose.
    private func dismissScrollReturnOfferIfScrolledAway(in scrollView: UIScrollView) {
      guard scrollReturnPill.offer.isVisible, !isScrollingToTop,
        scrollView.contentOffset.y + scrollView.adjustedContentInset.top
          > scrollView.bounds.height * ScrollReturnOffer.dismissDistanceInViewports else { return }
      scrollReturnPill.offer.dismiss()
    }

    /// A pull past the top of the feed fades the offer, since a refresh would move the posts under it.
    private func trackScrollReturnPull(in scrollView: UIScrollView) {
      guard scrollReturnPill.offer.isVisible, !isScrollingToTop else { return }
      let overscroll = -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
      scrollReturnPill.offer.trackPull(overscroll: overscroll, isTouching: scrollView.isTracking)
    }
    
    /// A second Home tap refreshes only once the newest row is visible.
    func scrollToTopAndRefresh() {
      guard let collectionView else { return }
      guard ScrollToTopDriver.distanceFromTop(in: collectionView) <= 1, !hasDeferredChanges else {
        scrollToTopAnimated()
        return
      }
      guard !isScrollingToTop else { return }
      scrollRestoration.cancel()
      // An explicit Home tap wins over any pull still waiting for the network.
      viewportInteractionGeneration += 1
      scrollReturnPill.offer.dismiss()
      Task { @MainActor in
        await stateManager.refreshUserInitiated(displayScale: self.traitCollection.displayScale)
      }
    }

    // MARK: - Scroll Position Management

    /// Captures this scene's position without mutating the shared feed manager.
    func captureCurrentScrollPosition() {
      guard !scrollRestoration.isPending, let collectionView else { return }
      viewportState.captureScrollAnchor(from: collectionView, postIDAt: postIDAt)
    }

    func postIDAt(_ indexPath: IndexPath) -> String? {
      guard case .post(_, _, let id) = dataSource?.itemIdentifier(for: indexPath) else { return nil }
      return id
    }

    func restoreScrollPositionIfReady() {
      guard scrollRestoration.isPending, let collectionView, let dataSource,
        let appliedSnapshotGeneration else { return }
      let snapshot = dataSource.snapshot()
      let postItems = snapshot.itemIdentifiers.compactMap { item -> (String, Item)? in
        if case .post(_, _, let id) = item { return (id, item) }
        return nil
      }
      if restorePendingSwapAnchorIfReady(
        in: collectionView,
        postItems: postItems,
        appliedGeneration: appliedSnapshotGeneration
      ) {
        return
      }
      if viewportState.keepsPlace, let id = scrollRestoration.pendingPostID,
        appliedSnapshotGeneration == feedGeneration, !postItems.isEmpty,
        !postItems.contains(where: { $0.0 == id }), collectionView.window != nil
      {
        if resumeTask != nil || stateManager.isLoading { return }
        if resumePagesRemaining > 0, !stateManager.hasReachedEnd, stateManager.paginationError == nil,
          stateManager.feedModel.hasMore, stateManager.feedModel.pageAction == nil
        {
          seekReadingPosition()
          return
        }
      }
      scrollRestoration.restoreIfReady(in: collectionView,
        postCount: postItems.count, isLoading: stateManager.isLoading,
        snapshotGeneration: appliedSnapshotGeneration) { id in
          postItems.first(where: { $0.0 == id }).flatMap { dataSource.indexPath(for: $0.1) }
        }
    }

    /// A saved row may be beyond the first page. Reuse normal filtered pagination,
    /// and stop looking when the reader moves, the feed changes, or a cursor stalls.
    private func seekReadingPosition() {
      let generation = feedGeneration
      let manager = stateManager
      resumePagesRemaining -= 1
      resumeTask = Task { @MainActor [weak self] in
        let cursor = manager.feedModel.cursor
        guard let self, !Task.isCancelled, self.scrollRestoration.isPending else {
          if self?.feedGeneration == generation { self?.resumeTask = nil }
          return
        }
        await manager.loadMore()
        guard !Task.isCancelled, self.feedGeneration == generation else { return }
        if cursor == manager.feedModel.cursor { self.resumePagesRemaining = 0 }
        self.resumeTask = nil
        await self.performUpdate()
      }
    }

    private func cancelPendingLoadMoreRequest() {
      loadMoreTask?.cancel()
      loadMoreTask = nil
      isLoadMoreRequestInFlight = false
      headGapFillTask?.cancel()
      headGapFillTask = nil
    }

    private func triggerHeadGapFillIfNeeded(at indexPath: IndexPath) {
      guard headGapFillTask == nil, !isAppInBackground,
        case .post(_, _, let postID) = dataSource.itemIdentifier(for: indexPath),
        stateManager.hasFeedGap(near: postID) else { return }
      let manager = stateManager
      headGapFillTask = Task { @MainActor [weak self] in
        await manager.fillFeedGap(near: postID)
        // A canceled fill was already released by whoever canceled it.
        guard !Task.isCancelled else { return }
        self?.headGapFillTask = nil
      }
    }
    
    private func resetTriggerDedupState() {
      lastLoadMoreTriggerPostID = nil
      lastLoadMoreTriggerTimestamp = .zero
      recentlySeenPostTimestamps.removeAll(keepingCapacity: true)
    }

    private func postIndexForRow(at indexPath: IndexPath) -> Int? {
      guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
      switch item {
      case .post(_, _, let id):
        return postIndicesByID[id]
      default:
        return nil
      }
    }
    
    private func trackPostSeenIfNeeded(at indexPath: IndexPath) {
      guard stateManager.feedInteractionTarget != nil else { return } // P209: Skip on feeds without feedback target
      guard let item = dataSource.itemIdentifier(for: indexPath),
            case .post(_, _, let id) = item,
            let post = postsByID[id] else { return }
      
      let now = Date().timeIntervalSinceReferenceDate
      if let lastSeenTimestamp = recentlySeenPostTimestamps[id],
         now - lastSeenTimestamp < seenTrackingDedupInterval
      {
        return
      }
      
      recentlySeenPostTimestamps[id] = now
      if recentlySeenPostTimestamps.count > 200 {
        let cutoff = now - seenTrackingDedupInterval * 2
        recentlySeenPostTimestamps = recentlySeenPostTimestamps.filter { $0.value >= cutoff }
      }
      
      if let item = try? post.feedViewPost {
        stateManager.appState.feedFeedbackManager.trackPostSeen(
          postURI: item.post.uri, target: stateManager.feedInteractionTarget,
          feedContext: item.feedContext, reqId: item.reqId)
      }
    }
    
    private func triggerLoadMoreIfNeeded(at indexPath: IndexPath) {
      guard !isLoadMoreRequestInFlight else { return }
      // A post near the bottom can reappear while the footer is waiting for
      // a tap. It must not bypass the same pause as the footer itself.
      if stateManager.feedModel.usesCommunityPagination && currentFooterState != .loading { return }
      if case .footer = dataSource.itemIdentifier(for: indexPath) {
        // The last page may have been too short to fill the screen.
        guard currentFooterState == .loading else { return }
      } else {
        // The model may already include rows held back until the end of this scroll.
        guard let postIndex = postIndexForRow(at: indexPath), postIDsInOrder.indices.contains(postIndex),
          postIndex >= postIDsInOrder.count - loadMorePrefetchThreshold
        else { return }
        let triggerPostID = postIDsInOrder[postIndex]
        let now = Date().timeIntervalSinceReferenceDate
        if triggerPostID == lastLoadMoreTriggerPostID,
          now - lastLoadMoreTriggerTimestamp < loadMoreTriggerDedupInterval
        {
          return
        }
        lastLoadMoreTriggerPostID = triggerPostID
        lastLoadMoreTriggerTimestamp = now
      }

      requestPage(.loadMore, automatic: true)
    }

    private func canAutomaticallyContinue(_ manager: FeedStateManager) -> Bool {
      !manager.posts.isEmpty && (!manager.feedModel.usesCommunityPagination || currentFooterState == .loading)
    }

    private func requestPage(_ action: FeedModel.PageAction, automatic: Bool = false) {
      guard !isLoadMoreRequestInFlight, !isAppInBackground else { return }
      let generation = feedGeneration
      let manager = stateManager
      let account = manager.appState.userDID
      isLoadMoreRequestInFlight = true
      loadMoreTask = Task { @MainActor [weak self] in
        guard let self, generation == self.feedGeneration, manager === self.stateManager else { return }
        var continueFromFooter = false
        defer {
          if generation == self.feedGeneration, !Task.isCancelled {
            self.loadMoreTask = nil
            self.isLoadMoreRequestInFlight = false
            if continueFromFooter { self.requestPage(.loadMore, automatic: true) }
          }
        }
        guard !Task.isCancelled, !self.isAppInBackground, manager.appState.userDID == account,
          !manager.appState.isAccountSwitchSuspended, !manager.isCleanedUp
        else { return }
        guard !automatic || self.canAutomaticallyContinue(manager) else { return }
        switch action {
        case .loadMore:
          let count = manager.posts.count
          await manager.loadMore()
          // A short page can reveal the footer during this request, before
          // willDisplay is allowed to trigger. Recheck only on real progress.
          guard !Task.isCancelled, generation == self.feedGeneration,
            manager.feedModel.usesCommunityPagination, manager.posts.count > count,
            self.currentFooterState == .loading
          else { return }
          await self.performUpdate()
          continueFromFooter = self.collectionView.visibleCells.contains { $0 is FeedPaginationFooterCell }
        case .refresh:
          await manager.refreshUserInitiated(displayScale: self.traitCollection.displayScale)
        }
      }
    }

    // MARK: - App Lifecycle

    private func setupAppLifecycleObservers() {
      #if !targetEnvironment(macCatalyst)
        backgroundObserver = NotificationCenter.default.addObserver(
          forName: UIApplication.didEnterBackgroundNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          self?.handleAppDidEnterBackground()
        }

        foregroundObserver = NotificationCenter.default.addObserver(
          forName: UIApplication.willEnterForegroundNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          self?.handleAppWillEnterForeground()
        }
      #endif
    }

    private func handleAppDidEnterBackground() {
      controllerLogger.debug("📱 App entering background")
      if viewportState.keepsPlace, viewIfLoaded?.window != nil { captureCurrentScrollPosition() }
      isAppInBackground = true
      viewportInteractionGeneration += 1
      isUserScrolling = false
      if hasDeferredChanges { hasSkippedBackgroundUpdate = true }
      cancelScrollToTop()
      setScrollHighFrameRateActive(false)
      cancelPendingLoadMoreRequest()
    }

    private func handleAppWillEnterForeground() {
      controllerLogger.debug("📱 App entering foreground")
      isAppInBackground = false
      scheduleFirstUsePreparation()
      guard hasSkippedBackgroundUpdate else { return }
      hasSkippedBackgroundUpdate = false
      Task { @MainActor [weak self] in await self?.performUpdate() }
    }

    // MARK: - State Manager Updates

    /// Invalidate outstanding work before changing either the account or the window.
    private func cancelOutgoingFeedUpdates() {
      feedGeneration += 1
      settledHeadID = nil
      titleAnchor = nil
      velocity.pendingSwapAnchor = nil
      velocity.touchPrefetchController?.abort()
      isUserScrolling = false
      hasDeferredChanges = false
      resumeTask?.cancel()
      resumeTask = nil
      resumePagesRemaining = FeedHeadMerge.maxConnectingPages
      cancelScrollToTop()
      scrollReturnPill.offer.dismiss()
      newPostsPill.dismiss()
      if isRefreshing {
        #if !targetEnvironment(macCatalyst)
          refreshControl.endRefreshing()
        #endif
        isRefreshing = false
      }
      cancelPendingLoadMoreRequest()
      prefetchTasks.values.forEach { $0.task.cancel() }
      prefetchTasks.removeAll()
      nativeRows.feedDidReset()
      initialLoadTask?.cancel()
      firstUsePreparationTask?.cancel()
      firstUsePreparationTask = nil
      firstUsePreparationGeneration &+= 1
      firstContentVisibleSince = nil
      initialLoadTask = nil
      stateObserver?.stopObserving()
      newPostsObserver?.stopObserving()
      themeObserver?.stopObserving()
      liveEventObserver?.stopObserving()
      feedbackObserver?.stopObserving()
      appStateObserver?.stopObserving()
      tabTapObserver?.stopObserving()
    }

    func updateStateManager(_ newStateManager: FeedStateManager, viewportState newViewportState: FeedViewportState) {
      let dataManagerChanged = newStateManager !== stateManager
      guard dataManagerChanged || newViewportState !== viewportState else { return }

      controllerLogger.info(
        "🔄 Fast switching state manager: \\(self.stateManager.currentFeedType.identifier) → \\(newStateManager.currentFeedType.identifier)"
      )

      let feedTypeChanged = newStateManager.currentFeedType != stateManager.currentFeedType
      if feedTypeChanged {
        captureSwapAnchorForCurrentFeed()
      } else {
        captureCurrentScrollPosition()
      }
      viewportState.unregisterScrollToTopHandler(ownerID: viewportOwnerID)

      cancelOutgoingFeedUpdates()

      stateManager = newStateManager
      viewportState = newViewportState
      prepareIncomingSwapAnchor(
        for: newStateManager,
        viewportState: newViewportState,
        feedTypeChanged: feedTypeChanged
      )
      resetTriggerDedupState()

      setupObservers()
      setupScrollToTopCallback()
      setupThemeObserver()
      setupFeedbackObserver()
      setupAccountSwitchObserver()
      setupTabTapObserver()
      installScrollReturnPill()
      installNewPostsPill()

      if applyWarmFeedSwitchSynchronously() { return }

      shouldReloadDataOnce = true
      let generation = feedGeneration
      Task { @MainActor [weak self] in
        guard let self, self.feedGeneration == generation else { return }
        if dataManagerChanged {
          await self.loadInitialData()
        } else {
          await self.performUpdate()
        }
      }
    }
  }

  // MARK: - Feed preferences

  extension FeedCollectionViewControllerIntegrated {
    private func preferenceForRow(_ postID: String) -> FeedRowPreference? {
      let manager = stateManager
      guard let target = manager.feedInteractionTarget, let post = postsByID[postID] else { return nil }
      let generation = feedGeneration
      return FeedRowPreference(
        post: post, target: target, viewerDID: sceneContext.accountDID, appState: manager.appState,
        resolve: { [weak self, weak manager] in
          guard let self, let manager, self.stateManager === manager, self.feedGeneration == generation,
            let current = self.visiblePreferenceRow(postID)
          else { return nil }
          return (current, manager.feedInteractionTarget)
        },
        confirmLess: { [weak self] confirm in self?.confirmLessFeedback(confirm) })
    }

    private func visiblePreferenceRow(_ postID: String) -> CachedFeedViewPost? {
      let manager = stateManager
      let viewer = sceneContext.accountDID
      let row = Item.post(account: viewer, feed: manager.currentFeedType.identifier, id: postID)
      guard !isAppInBackground, currentScenePhase == .active, !manager.isCleanedUp,
        manager.appState.userDID == viewer, manager.appState.ageAccess.allows(.generalContent),
        appliedSnapshotGeneration == feedGeneration,
        let post = manager.post(withID: postID), appliedPostSignatures[postID]?.matches(post) == true,
        let indexPath = dataSource?.indexPath(for: row),
        let collectionView, collectionView.indexPathsForVisibleItems.contains(indexPath),
        let cell = collectionView.cellForItem(at: indexPath), cell.window != nil, !cell.isHidden
      else { return nil }
      if let native = cell as? NativeFeedPostCell {
        guard let item = try? post.feedViewPost, native.postURI == item.post.uri.uriString() else { return nil }
      } else {
        guard let hosted = cell as? FeedPostCollectionViewCell, hosted.postID == postID,
          hosted.contentSignature?.matches(post) == true
        else { return nil }
      }
      return post
    }
  }

  // MARK: - Native Rows

  extension FeedCollectionViewControllerIntegrated {
    private func setupNativeRows() {
      nativeRows.collectionView = collectionView
      nativeRows.preferenceForRow = { [weak self] in self?.preferenceForRow($0) }
      nativeRows.installPresentationHost(in: self)
      nativeRows.onNeedsReconfigure = { [weak self] in
        Task { @MainActor [weak self] in await self?.performUpdate() }
      }
      nativeRows.onSettingsChanged = { [weak self] in self?.forceCellReconfiguration() }
      nativeRows.startObservingSettings()
      // The collection view's traits are the ones every snapshot reads; registering on the
      // controller would fire before the collection view's traits and bounds follow.
      collectionView.registerForTraitChanges([
        UITraitHorizontalSizeClass.self,
        UITraitDisplayScale.self,
        UITraitUserInterfaceStyle.self,
        UITraitAccessibilityContrast.self,
        UITraitPreferredContentSizeCategory.self,
        UITraitLegibilityWeight.self,
      ]) {
        [weak self] (collectionView: UICollectionView, previousTraits: UITraitCollection) in
        self?.collectionViewTraitsDidChange(from: previousTraits, to: collectionView.traitCollection)
      }
    }

    /// Re-resolves typography, theme, contrast, and native row layouts whenever the collection
    /// view's traits change live (including Control Center Light ↔ Dark, Increase Contrast,
    /// Dynamic Type, Bold Text, size class, or display scale).
    private func collectionViewTraitsDidChange(
      from previousTraits: UITraitCollection,
      to currentTraits: UITraitCollection
    ) {
      guard let collectionView, dataSource != nil else { return }
      let typographyChanged = previousTraits.preferredContentSizeCategory != currentTraits.preferredContentSizeCategory
        || previousTraits.legibilityWeight != currentTraits.legibilityWeight
      let appearanceChanged = previousTraits.userInterfaceStyle != currentTraits.userInterfaceStyle
        || previousTraits.accessibilityContrast != currentTraits.accessibilityContrast
      if typographyChanged {
        rowHeightCache.removeAll()
        nativeRows.invalidateLayouts()
      }
      if appearanceChanged {
        updateThemeColors()
        updateBackgroundState()
      }
      let nativeSettingsChanged = nativeRows.updateTraits(currentTraits)
      if nativeSettingsChanged {
        relayoutVisibleNativeRows(boundsWidth: collectionView.bounds.width)
      }
      if typographyChanged || appearanceChanged || nativeSettingsChanged {
        forceCellReconfiguration()
      }
    }

    private func configureNativeCell(_ cell: NativeFeedPostCell, row: NativeFeedRowCoordinator.Row) {
      let signpostId = PerformanceSignposts.beginCellConfiguration(postId: row.postID)
      let nativeInterval = PerformanceSignposts.beginInterval("FeedRowConfigNative")
      defer {
        PerformanceSignposts.endInterval("FeedRowConfigNative", nativeInterval)
        PerformanceSignposts.endCellConfiguration(id: signpostId)
      }
      let width = nativeRows.layoutWidth(forBoundsWidth: collectionView.bounds.width)
      // A row is only native once a snapshot resolved the row settings, so both exist here.
      guard let typography = nativeRows.typography, let content = nativeRows.content(for: row, width: width) else {
        controllerLogger.fault("Native feed row \(row.postID, privacy: .public) configured without row settings")
        cell.clearContent()
        annotateNativeCell(cell, entityURI: nil)
        return
      }
      updateDiagnostics?.postConfigurations += 1
      cell.configure(
        content, typography: typography, actions: nativeRows.sharedActions(),
        shadowUpdates: nil)

      annotateNativeCell(cell, entityURI: row.entityURIString)
      cell.configurationUpdateHandler = nil
    }

    /// The same annotation is exercised on an offscreen cell during idle first-use preparation.
    private func annotateNativeCell(_ cell: NativeFeedPostCell, postURI: String?) {
      annotateNativeCell(cell, entityURI: postURI.flatMap(AppEntityAnnotationIdentifiers.postURI))
    }

    private func annotateNativeCell(_ cell: NativeFeedPostCell, entityURI: String?) {
      if #available(anyAppleOS 26.0, *) {
          guard !cell.hasAppliedEntityAnnotation || cell.appliedEntityURI != entityURI else { return }
          cell.hasAppliedEntityAnnotation = true
          cell.appliedEntityURI = entityURI
          if let entityURI {
          cell.appEntityIdentifier = EntityIdentifier(for: PostEntity.self, identifier: entityURI)
        } else {
          cell.appEntityIdentifier = nil
        }
      }
    }

    /// Configures `cell` for `row` as the cell provider does.
    func configureNativeCellForTesting(_ cell: NativeFeedPostCell, row: NativeFeedRowCoordinator.Row) {
      configureNativeCell(cell, row: row)
    }

    /// Prepares the native rows around the first visible post, off the main actor, so cells that
    /// scroll in find them ready, and starts the preparation window over for the new snapshot.
    func prepareNativeRows(near posts: [CachedFeedViewPost]) {
      let firstVisibleID = collectionView.indexPathsForVisibleItems.sorted().compactMap { postIDAt($0) }.first
      let start = firstVisibleID.flatMap { id in posts.firstIndex { $0.id == id } } ?? 0
      let window = nativeRowPreparationWindow.reset(at: start, count: posts.count)
      nativeRows.prepareRows(forPostIDs: posts[window].map(\.id), boundsWidth: collectionView.bounds.width)
    }

    /// The post at `indexPath` is about to show: prepares the next window of native rows in the
    /// direction of travel once the prepared ones ahead run low. No snapshot is needed for this.
    private func advanceNativeRowPreparation(to indexPath: IndexPath) {
      guard let index = postIndexForRow(at: indexPath), postIDsInOrder.indices.contains(index),
        let window = nativeRowPreparationWindow.advance(to: index, count: postIDsInOrder.count)
      else { return }
      nativeRows.prepareRows(forPostIDs: Array(postIDsInOrder[window]), boundsWidth: collectionView.bounds.width)
    }

    /// Configures the visible native cells with layouts for `boundsWidth` right away, during a size
    /// transition, instead of waiting for the reconfigure that follows it.
    private func relayoutVisibleNativeRows(boundsWidth: CGFloat, horizontalSafeArea: CGFloat? = nil) {
      guard let collectionView, boundsWidth > 0 else { return }
      let width = nativeRows.layoutWidth(forBoundsWidth: boundsWidth, horizontalSafeArea: horizontalSafeArea)
      for indexPath in collectionView.indexPathsForVisibleItems {
        guard let cell = collectionView.cellForItem(at: indexPath) as? NativeFeedPostCell,
          let id = postIDAt(indexPath), let row = nativeRows.nativeRow(forPostID: id),
          let typography = nativeRows.typography,
          let content = nativeRows.content(for: row, width: width)
        else { continue }
        cell.configure(
          content, typography: typography, actions: nativeRows.sharedActions(),
          shadowUpdates: nil)
      }
    }
  }

  // MARK: - UICollectionViewDelegate

  extension FeedCollectionViewControllerIntegrated: UICollectionViewDelegate {
    func collectionView(
      _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
      forItemAt indexPath: IndexPath
    ) {
      if let nativeCell = cell as? NativeFeedPostCell {
        nativeRows.refreshActionBars(for: nativeCell)
        nativeCell.didEnterViewport(appSettings: stateManager.appState.appSettings)
      }
      trackPostSeenIfNeeded(at: indexPath)
      triggerLoadMoreIfNeeded(at: indexPath)
      triggerHeadGapFillIfNeeded(at: indexPath)
      advanceNativeRowPreparation(to: indexPath)
    }

    func collectionView(
      _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
      forItemAt indexPath: IndexPath
    ) {
      if let nativeCell = cell as? NativeFeedPostCell {
        nativeCell.didLeaveViewport()
      }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
      velocity.pendingSwapAnchor = nil
      scrollRestoration.cancel()
      cancelScrollToTop()
      velocity.touchPrefetchController?.scrollDidStart()
      viewportInteractionGeneration += 1
      isUserScrolling = true
      setScrollHighFrameRateActive(true, velocity: abs(scrollView.panGestureRecognizer.velocity(in: scrollView).y))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
      if !decelerate { finishScrolling() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
      finishScrolling()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
      scrollToTopDriver.scrollingAnimationDidEnd()
      finishScrolling()
    }

    private func finishScrolling() {
      isUserScrolling = false
      setScrollHighFrameRateActive(false)
      captureCurrentScrollPosition()
      resumeDeferredChanges()
    }

    /// A status-bar tap keeps UIKit's own scroll, which also expands a large title. It gets the
    /// same way back, and `scrollViewDidScrollToTop` finishes the trip if UIKit stops short.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
      guard let collectionView else { return true }
      scrollRestoration.cancel()
      viewportInteractionGeneration += 1
      offerReturnBeforeScrollingToTop(in: collectionView)
      scrollToTopDriver.cancel()
      // UIKit can stop a system animation without delivering its completion.
      clearSystemScrollToTop()
      if revealDeferredPostsBeforeScrollingToTop() { return false }
      if ScrollToTopDriver.distanceFromTop(in: collectionView) > 0.5 {
        systemScrollToTopTimeout = Task { @MainActor [weak self] in
          do {
            try await Task.sleep(for: .seconds(2))
          } catch {
            return
          }
          guard !Task.isCancelled else { return }
          self?.systemScrollToTopTimeout = nil
        }
      }
      return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
      guard isSystemScrollToTopInFlight, let collectionView else { return }
      clearSystemScrollToTop()
      let distance = ScrollToTopDriver.distanceFromTop(in: collectionView)
      if distance > 0.5 {
        scrollToTopDriver.start(in: collectionView)
      } else if distance < -0.5, !isRefreshing, !collectionView.isTracking, !collectionView.isDragging {
        let inset = collectionView.adjustedContentInset
        collectionView.setContentOffset(CGPoint(x: -inset.left, y: -inset.top), animated: false)
      }
      captureCurrentScrollPosition()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard !CollectionViewCellResizeAnchor.isPerformingResize else { return }
      if scrollView.isDragging || scrollView.isDecelerating {
        velocity.touchPrefetchController?.scrollDidStart()
      }
      if firstUsePreparationTask != nil {
        lastScrollAt = ProcessInfo.processInfo.systemUptime
      }
      onScrollOffsetChanged?(scrollView.contentOffset.y)
      VideoCoordinator.shared.viewportDidScroll()
      let distanceFromTop = max(0, scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
      // UIKit can report the old top during insertion, before the reading position settles.
      if !stateManager.insertedPostsAreVisible || settledHeadID == stateManager.posts.first?.id {
        stateManager.updateScrollPosition(distanceFromTop: distanceFromTop)
      }
      dismissScrollReturnOfferIfScrolledAway(in: scrollView)
      trackScrollReturnPull(in: scrollView)
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
      super.viewWillTransition(to: size, with: coordinator)
      isTransitioningSize = true
      rowHeightCache.removeAll()
      nativeRows.invalidateLayouts(includingCellWidths: true)
      // Native rows get layouts for the new width before the collection view resizes them, so a
      // rotation never draws a row with frames for the old width.
      coordinator.animate(alongsideTransition: { [weak self] _ in
        // By now the collection view has its new size and traits (a rotation that changes the size
        // class included); `size` is the scene's, which can be wider than the feed's safe area.
        guard let self, let collectionView = self.collectionView else { return }
        let horizontalInset = max(0, self.view.safeAreaInsets.left) + max(0, self.view.safeAreaInsets.right)
        self.lastHorizontalSafeAreaInset = horizontalInset
        _ = self.nativeRows.updateTraits(collectionView.traitCollection)
        self.relayoutVisibleNativeRows(boundsWidth: collectionView.bounds.width, horizontalSafeArea: horizontalInset)
      }) { [weak self] _ in
        guard let self else { return }
        self.isTransitioningSize = false
        self.lastHorizontalSafeAreaInset =
          max(0, self.view.safeAreaInsets.left) + max(0, self.view.safeAreaInsets.right)
        self.nativeRows.invalidateLayouts(includingCellWidths: true)
        // Rows carry the window size for embed media; refresh it once the new size is in place.
        self.forceCellReconfiguration()
      }
    }
  }

  // MARK: - UICollectionViewDataSourcePrefetching

  extension FeedCollectionViewControllerIntegrated: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath])
    {
      nativeRows.prepareRows(
        forPostIDs: indexPaths.compactMap { postIDAt($0) }, boundsWidth: collectionView.bounds.width)
      let appState = stateManager.appState
      guard let client = appState.atProtoClient else { return }
      let autoplayVideos = appState.appSettings.autoplayVideos
      let policy = appState.moderationPolicy
      let displayScale = max(collectionView.traitCollection.displayScale, 1)

      for indexPath in indexPaths {
        guard prefetchTasks.count < 6,
              let item = dataSource.itemIdentifier(for: indexPath),
              case .post(_, _, let id) = item,
              prefetchTasks[id] == nil,
              let cached = postsByID[id] else { continue }
        // Native rows already prefetch exact layout-sized images (including video posters) via
        // `NativeFeedRowPreparation`. Skip duplicate wrong-key image prefetches; only prewarm HLS
        // assets for native video rows when autoplay is enabled.
        if nativeRows.isCachedNativeRow(forPostID: id) {
          if autoplayVideos, let videoModel = nativeRows.cachedVideoModel(forPostID: id) {
            let token = UUID()
            let task = Task(priority: .utility) { [weak self] in
              defer {
                if self?.prefetchTasks[id]?.token == token {
                  self?.prefetchTasks[id] = nil
                }
              }
              guard !Task.isCancelled else { return }
              await VideoAssetManager.shared.prewarm(videoModel)
            }
            prefetchTasks[id] = (token, task)
          }
          continue
        }
        guard let feedViewPostBox = try? cached.feedViewPostBox else { continue }

        // A cancelled prefetch can finish after a new one for the same post was scheduled;
        // the token keeps it from removing its replacement.
        let token = UUID()
        let task = Task(priority: .utility) { [weak self] in
          defer {
            if self?.prefetchTasks[id]?.token == token {
              self?.prefetchTasks[id] = nil
            }
          }
          guard !Task.isCancelled else { return }
          await FeedPrefetchingManager.shared.prefetchPostData(
            postBox: feedViewPostBox, client: client, policy: policy, displayScale: displayScale)
          guard !Task.isCancelled, autoplayVideos else { return }
          if case .appBskyEmbedVideoView(let video)? = feedViewPostBox.value.post.embed,
             let url = video.playlist.url {
            let media = policy.decide(post: feedViewPostBox.value.post).ui(.contentMedia)
            if !media.filter, !media.blur {
              let model = VideoModel(
                id: url.absoluteString, url: url,
                type: .hlsStream(playlistURL: url, cid: video.cid, aspectRatio: nil),
                aspectRatio: 16.0 / 9.0)
              await VideoAssetManager.shared.prewarm(model)
            }
          }
        }
        prefetchTasks[id] = (token, task)
      }
    }

    func collectionView(
      _ collectionView: UICollectionView,
      cancelPrefetchingForItemsAt indexPaths: [IndexPath]
    ) {
      for indexPath in indexPaths {
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case .post(_, _, let id) = item else { continue }
        prefetchTasks.removeValue(forKey: id)?.task.cancel()
      }
    }
  }

  // MARK: - Helper Functions

  extension FeedCollectionViewControllerIntegrated {
    private func getEffectiveColorScheme() -> ColorScheme {
      #if os(iOS)
        let systemScheme: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        return stateManager.appState.themeManager.effectiveColorScheme(for: systemScheme)
      #else
        return .light
      #endif
    }
  }

  // MARK: - Background State (Loading / Empty)

  enum FeedBackgroundState {
    case content
    case loading(message: String)
    case error(error: Error, retry: () -> Void)
    case emptyTimeline(action: () -> Void)
    case emptyFeed(action: () -> Void)
    case emptyPage(FeedModel.PageAction, failure: Error?, filtered: Bool, perform: () -> Void)
    case filteredEmpty(editFilters: () -> Void, clearQuickFilters: () -> Void)

    var isContent: Bool {
      if case .content = self {
        return true
      }
      return false
    }
  }

  extension FeedCollectionViewControllerIntegrated {
    private var currentBackgroundState: FeedBackgroundState {
      let content = stateManager.contentState
      if content == .empty || content == .filteredEmpty, let action = stateManager.feedModel.pageAction {
        let generation = feedGeneration
        return .emptyPage(
          action, failure: stateManager.paginationError, filtered: content == .filteredEmpty
        ) { [weak self] in
          guard let self, generation == self.feedGeneration,
            self.stateManager.feedModel.pageAction == action
          else { return }
          self.requestPage(action)
        }
      }
      switch content {
      case .error:
        let loadError = stateManager.feedLoadError ?? NetworkError.connectionFailed
        return .error(error: loadError) { [weak self] in
          guard let self else { return }
          Task { @MainActor in
            await self.stateManager.retry()
          }
        }
      case .loading:
        return .loading(message: String(localized: "Loading feed…", comment: "Status message shown while loading a feed"))
      case .empty:
        switch stateManager.currentFeedType {
        case .timeline:
          return .emptyTimeline { [weak self] in
            self?.sceneContext.navigationManager.tabSelection?(1)
          }
        default:
          return .emptyFeed { [weak self] in
            guard let self else { return }
            Task { @MainActor in
              await self.stateManager.refreshUserInitiated(displayScale: self.traitCollection.displayScale)
            }
          }
        }
      case .filteredEmpty:
        return .filteredEmpty(
          editFilters: { [weak self] in
            self?.sceneContext.presentSettings(.followingFeed)
          },
          clearQuickFilters: { [weak self] in
            guard let self else { return }
            Task { @MainActor in
              await self.stateManager.clearQuickFiltersAndReload()
            }
          }
        )
      case .content:
        return .content
      }
    }

    @ViewBuilder
    private func backgroundViewForState(_ state: FeedBackgroundState) -> some View {
      switch state {
      case .content:
        EmptyView()
      case .loading(let message):
        LoadingStateView(message: message)
          .background(Color.clear)
      case .error(let error, let retry):
        ErrorStateView(
          error: error,
          title: String(localized: "Couldn’t Load Feed", comment: "Error state title when loading a feed fails"),
          serverTarget: .appView,
          retryAction: retry
        )
        .background(Color.clear)
      case .emptyTimeline(let action):
        CatbirdEmptyState(
          "Start Your Timeline",
          message: "Follow a few people and their posts will gather here.",
          mood: .curious
        ) {
          Button("Discover People", action: action)
            .buttonStyle(.catbird(.primary, size: .md))
        }
        .background(Color.clear)
      case .emptyFeed(let action):
        CatbirdEmptyState(
          "No Posts Yet",
          message: "There’s nothing in this feed right now. Pull down to refresh or try again later.",
          mood: .neutral
        ) {
          Button("Refresh", action: action)
            .buttonStyle(.catbird(.primary, size: .md))
        }
        .background(Color.clear)
      case .emptyPage(let action, let failure, let filtered, let perform):
        emptyPageView(action, failure: failure, filtered: filtered, perform: perform)
      case .filteredEmpty(let editFilters, let clearQuickFilters):
        FilteredEmptyFeedStateView(
          onEditFilters: editFilters,
          onClearQuickFilters: clearQuickFilters
        )
        .background(Color.clear)
      }
    }

    @ViewBuilder
    private func emptyPageView(
      _ action: FeedModel.PageAction, failure: Error?, filtered: Bool, perform: @escaping () -> Void
    ) -> some View {
      let page = VStack(spacing: Space.md) {
        if let failure {
          ErrorStateView(
            error: failure, title: String(localized: "Couldn’t Load More Posts"),
            serverTarget: .appView, style: .overlay, retryAction: perform
          )
        } else {
          CatbirdEmptyState(
            "No posts to show on this page.",
            message: action == .loadMore ? "There may be more posts ahead." : "Refresh to check for new posts."
          ) {
            Button(action.title, action: perform)
              .buttonStyle(.catbird(.primary, size: .lg))
              .accessibilityIdentifier(action == .loadMore ? "feed.page.loadMore" : "feed.page.refresh")
          }
        }
        if filtered {
          FeedFilterRecoveryActions(
            onEditFilters: { [weak self] in self?.sceneContext.presentSettings(.followingFeed) },
            onClearQuickFilters: { [weak self] in
              Task { @MainActor in await self?.stateManager.clearQuickFiltersAndReload() }
            }
          )
          .padding(.bottom, Space.xl)
        }
      }
      ViewThatFits(in: .vertical) {
        page.fixedSize(horizontal: false, vertical: true)
        ScrollView { page }
      }
    }

    private func configureFooterCell(_ cell: FeedPaginationFooterCell) {
      let state = currentFooterState
      let generation = feedGeneration
      cell.configure(state: state, fontManager: stateManager.appState.fontManager) { [weak self] in
        guard let self, generation == self.feedGeneration, self.currentFooterState == state else { return }
        if case .action(let action) = state {
          self.requestPage(action)
        } else if state == .failed {
          self.requestPage(.loadMore)
        }
      }
    }

    /// What the end of a non-empty feed shows: a spinner while more pages may load,
    /// a retry after a failed page, or a quiet end-of-feed line.
    var currentFooterState: FeedPaginationFooterState {
      if stateManager.paginationError != nil { return .failed }
      let model = stateManager.feedModel
      if model.usesCommunityPagination {
        if stateManager.isLoading || model.isLoadingMore { return .loading }
        if let action = model.pageAction { return .action(action) }
        if !model.hasMore { return .end }
      }
      if stateManager.hasReachedEnd { return .end }
      return .loading
    }

    func updateScenePhase(_ phase: ScenePhase) {
      guard currentScenePhase != phase else { return }
      currentScenePhase = phase
      if backgroundHostingController != nil {
        updateBackgroundState()
      }
    }

    func updateBackgroundState() {
      guard let collectionView = collectionView else { return }

      let currentState = currentBackgroundState

      // An empty collection has no accessible cells. Expose its hosted
      // controls directly, then restore UIKit's row navigation on success.
      if let background = collectionView.backgroundView,
        collectionView.accessibilityElements?.first as? UIView === background
      {
        collectionView.accessibilityElements = nil
      }
      if currentState.isContent {
        // Remove background when showing content
        collectionView.backgroundView = nil
        backgroundHostingController = nil
      } else {
        // Show appropriate background view
        let backgroundView = AnyView(
          backgroundViewForState(currentState)
            .applyAppStateEnvironment(stateManager.appState)
            .environment(\.fontManager, stateManager.appState.fontManager)
            .environment(\.scenePhase, currentScenePhase)
        )

        // Create or update hosting controller
        if let host = backgroundHostingController {
          host.rootView = backgroundView
          host.view.frame = collectionView.bounds
        } else {
          let host = UIHostingController(rootView: backgroundView)
          host.view.backgroundColor = .clear
          host.view.frame = collectionView.bounds
          host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
          collectionView.backgroundView = host.view
          backgroundHostingController = host
        }
        if case .emptyPage = currentState, dataSource.snapshot().numberOfItems == 0,
          let background = collectionView.backgroundView
        {
          collectionView.accessibilityElements = [background]
        }
      }
    }

  }

  // MARK: - Pagination Footer

  enum FeedPaginationFooterState: Equatable {
    case loading
    case action(FeedModel.PageAction)
    case failed
    case end
  }

#else
  // MARK: - macOS Stub

  final class FeedCollectionViewControllerIntegrated: NSViewController {
    var stateManager: FeedStateManager
    private var sceneContext: SceneNavigationContext
    private let navigationPath: Binding<CatbirdNavigationPath>
    private let onScrollOffsetChanged: ((CGFloat) -> Void)?

    init(
      stateManager: FeedStateManager,
      sceneContext: SceneNavigationContext,
      navigationPath: Binding<CatbirdNavigationPath>,
      onScrollOffsetChanged: ((CGFloat) -> Void)? = nil
    ) {
      self.stateManager = stateManager
      self.sceneContext = sceneContext
      self.navigationPath = navigationPath
      self.onScrollOffsetChanged = onScrollOffsetChanged
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    func updateStateManager(_ newStateManager: FeedStateManager) {
      stateManager = newStateManager
    }
  }
#endif
