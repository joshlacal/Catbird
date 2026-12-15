#if os(iOS)
  import OSLog
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - HomeFeedViewController

  /// Direct UIKit Home feed controller mounting `FeedCollectionViewControllerIntegrated` full-bleed
  /// without an intermediate `UIHostingController`/`UIViewControllerRepresentable` bridge.
  @MainActor
  final class HomeFeedViewController: UIViewController, CatbirdShellChildController,
    UIAdaptivePresentationControllerDelegate
  {
    private static let logger = Logger(subsystem: "blue.catbird", category: "HomeFeedViewController")

    private var appState: AppState
    private let appStateManager: AppStateManager
    private var sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let feedState: HomeFeedShellState
    private let navigationPath: Binding<CatbirdNavigationPath>
    private let onOpenDrawer: @MainActor () -> Void

    private(set) var feedController: FeedCollectionViewControllerIntegrated?
    private(set) var stateManager: FeedStateManager?
    private(set) var fabHostView: CatbirdFABHostView?

    private let feedContext = HomeFeedContextModel()
    private let bannerState = HomeTopBannerState()
    private let catchUpBannerState = HomeCatchUpBannerState()
    private var catchUpDates: [Date] = []
    private var hasAttemptedInitialLoad = false
    private var lastLoadedTrendingRequestID: String?
    private var lastKnownPostsCount: Int = -1
    private var lastKnownFirstPostID: String?

    private let topBannerContainer = UIView()
    private var topBannerHostingController: UIHostingController<CatbirdLeafRootView<HomeTopBannerView>>?
    private var didInstallTopEdgeInteraction = false
    private var quickFilterToolbarHost: UIHostingController<CatbirdLeafRootView<HomeQuickFilterToolbarButton>>?
    private var settingsAvatarToolbarHost: UIHostingController<CatbirdLeafRootView<SettingsAvatarToolbarButton>>?
    private var drawerBarButtonItem: UIBarButtonItem?
    private var traitRegistration: (any UITraitChangeRegistration)?

    private var feedSelectionObserver: UIKitStateObserver<HomeFeedShellState>?
    private var appStateObserver: UIKitStateObserver<AppState>?
    private var feedPostsObserver: UIKitStateObserver<FeedStateManager>?
    private var onboardingObserver: UIKitStateObserver<OnboardingManager>?
    private var outboxObserver: UIKitStateObserver<ComposerOutbox>?
    private var reselectionObserver: UIKitStateObserver<AppNavigationManager>?
    private var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var askSettingsObserver: UIKitStateObserver<AskCatbirdSettings>?
    private var copilotAvailabilityObserver: UIKitStateObserver<CopilotAvailabilityToken>?
    private var sceneContextObserver: UIKitStateObserver<SceneNavigationContext>?

    private var activeSheetController: UIViewController?
    private var editorialCalmObserver: NSObjectProtocol?
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var willResignActiveObserver: NSObjectProtocol?
    private var initialLoadTask: Task<Void, Never>?
    private var metadataTask: Task<Void, Never>?
    private var trendingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var flushInteractionsTask: Task<Void, Never>?
    private var isTornDown = false

    var fabZoomSourceView: UIView? {
      guard self.feedState.isRootView,
        let fabHost = self.fabHostView,
        !fabHost.isHidden
      else {
        return nil
      }
      return fabHost.zoomSourceView
    }

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      feedState: HomeFeedShellState,
      navigationPath: Binding<CatbirdNavigationPath>,
      onOpenDrawer: @escaping @MainActor () -> Void
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.feedState = feedState
      self.navigationPath = navigationPath
      self.onOpenDrawer = onOpenDrawer
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.tearDown()
    }

    override func didMove(toParent parent: UIViewController?) {
      super.didMove(toParent: parent)
      if parent == nil {
        self.tearDown()
      }
    }

    private func tearDown() {
      guard !self.isTornDown else { return }
      self.isTornDown = true
      self.stopAllObservers()
      self.initialLoadTask?.cancel()
      self.metadataTask?.cancel()
      self.trendingTask?.cancel()
      self.reconnectTask?.cancel()
      self.flushInteractionsTask?.cancel()
      self.initialLoadTask = nil
      self.metadataTask = nil
      self.trendingTask = nil
      self.reconnectTask = nil
      self.flushInteractionsTask = nil
      if let manager = self.stateManager {
        FeedStateStore.shared.detach(manager)
      }
      if let editorialCalmObserver = self.editorialCalmObserver {
        NotificationCenter.default.removeObserver(editorialCalmObserver)
        self.editorialCalmObserver = nil
      }
      if let didBecomeActiveObserver = self.didBecomeActiveObserver {
        NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        self.didBecomeActiveObserver = nil
      }
      if let willResignActiveObserver = self.willResignActiveObserver {
        NotificationCenter.default.removeObserver(willResignActiveObserver)
        self.willResignActiveObserver = nil
      }
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground()

      if let modelContext = self.shellEnvironment.modelContext {
        FeedStateStore.shared.setModelContext(modelContext)
      }

      let manager = FeedStateStore.shared.stateManager(for: self.feedState.selectedFeed, appState: self.appState)
      FeedStateStore.shared.attach(manager)
      self.stateManager = manager

      let viewport = self.sceneContext.feedViewportStore.state(
        accountDID: self.sceneContext.accountDID,
        feedType: self.feedState.selectedFeed
      )
      let feedVC = FeedCollectionViewControllerIntegrated(
        stateManager: manager,
        viewportState: viewport,
        sceneContext: self.sceneContext,
        navigationPath: self.navigationPath
      )
      feedVC.updateScenePhase(self.shellEnvironment.scenePhase)
      self.feedController = feedVC

      self.addChild(feedVC)
      feedVC.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(feedVC.view)
      NSLayoutConstraint.activate([
        feedVC.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        feedVC.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        feedVC.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        feedVC.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      feedVC.didMove(toParent: self)
      self.setShellContentScrollView(feedVC.collectionView, for: .all)

      self.installTopBannerContainer()
      self.installFABHost()
      self.configureShellNavigationItem(self.shellNavigationItem)

      self.traitRegistration = self.registerForTraitChanges(
        [UITraitHorizontalSizeClass.self, UITraitDisplayScale.self]
      ) { (controller: Self, _) in
        controller.configureShellNavigationItem(controller.shellNavigationItem)
        controller.scheduleTrendingLoadIfNeeded()
      }

      self.startObserving()
      self.refreshTopBannerState()
      self.syncCatchUpWithCurrentPosts()
      self.scheduleMetadataLoad()
      self.scheduleTrendingLoadIfNeeded()
      self.scheduleReconnectRetryIfNeeded()
      self.attemptInitialLoadIfNeeded(with: manager)
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      self.applyThemeBackground()
      if let manager = self.stateManager {
        FeedStateStore.shared.attach(manager)
        self.attemptInitialLoadIfNeeded(with: manager)
      }
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if let manager = self.stateManager {
        FeedStateStore.shared.detach(manager)
      }
      self.appState.cancelTopicPreviewPrefetch(owner: .timeline)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.syncTopBannerInset()
    }

    // MARK: - CatbirdShellChildController & Public API

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.feedState.currentFeedName
      navigationItem.largeTitleDisplayMode = .always
      navigationItem.titleMenuProvider = self.makeTitleMenuProvider()

      #if targetEnvironment(macCatalyst)
        navigationItem.leftBarButtonItems = nil
        navigationItem.rightBarButtonItems = nil
      #else
        if self.traitCollection.horizontalSizeClass != .regular {
          let drawerItem = self.drawerBarButtonItem ?? self.makeDrawerBarButtonItem()
          self.drawerBarButtonItem = drawerItem
          drawerItem.isEnabled = self.feedState.isRootView
          drawerItem.tintColor =
            self.feedState.isRootView
            ? UIColor(self.shellEnvironment.catbirdTheme.accentChrome)
            : UIColor(self.shellEnvironment.catbirdTheme.text(.secondary))
          navigationItem.leftBarButtonItems = [drawerItem]
        } else {
          navigationItem.leftBarButtonItems = nil
        }

        let settingsItem = self.makeSettingsAvatarBarButtonItem()
        let filterItem = self.makeQuickFilterBarButtonItem()
        navigationItem.rightBarButtonItems = [settingsItem, filterItem]
      #endif
    }

    func selectFeed(_ feed: FetchType, name: String) {
      let resolvedName = name.isEmpty ? CatbirdMainTabBarController.displayName(for: feed) : name
      if self.feedState.selectedFeed != feed {
        self.feedState.selectedFeed = feed
      }
      if self.feedState.currentFeedName != resolvedName {
        self.feedState.currentFeedName = resolvedName
      }
      self.switchToCurrentSelectedFeed()
    }

    func handleTabReselection() {
      self.sceneContext.tabTappedAgain = nil
      self.feedController?.scrollToTopAndRefresh()
    }

    func refreshActiveFeed() async {
      guard let manager = self.stateManager else { return }
      await manager.refreshUserInitiated(displayScale: self.traitCollection.displayScale)
    }

    // MARK: - Feed Switching & Initial Load

    private func switchToCurrentSelectedFeed() {
      let targetFeed = self.feedState.selectedFeed
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.updateFABContent()

      if self.stateManager?.currentFeedType == targetFeed {
        return
      }

      self.catchUpDates.removeAll(keepingCapacity: false)
      self.setCatchUpState(nil)
      self.lastLoadedTrendingRequestID = nil

      let capturedAppState = self.appState
      self.flushInteractionsTask?.cancel()
      self.flushInteractionsTask = Task { @MainActor in
        await capturedAppState.feedFeedbackManager.flushInteractions()
      }

      if let oldManager = self.stateManager {
        FeedStateStore.shared.detach(oldManager)
      }

      let newManager = FeedStateStore.shared.stateManager(for: targetFeed, appState: self.appState)
      FeedStateStore.shared.attach(newManager)
      self.stateManager = newManager
      self.hasAttemptedInitialLoad = !newManager.posts.isEmpty

      if let feedVC = self.feedController {
        let viewport = self.sceneContext.feedViewportStore.state(
          accountDID: self.sceneContext.accountDID,
          feedType: targetFeed
        )
        feedVC.updateStateManager(newManager, viewportState: viewport)
      }

      self.observePosts(of: newManager)
      self.syncCatchUpWithCurrentPosts()
      self.scheduleMetadataLoad()
      self.scheduleTrendingLoadIfNeeded()
      self.scheduleReconnectRetryIfNeeded()
      self.attemptInitialLoadIfNeeded(with: newManager)
    }

    private func attemptInitialLoadIfNeeded(with manager: FeedStateManager) {
      guard !self.appState.isTransitioningAccounts else { return }
      guard self.needsInitialLoad(manager) else {
        if !manager.posts.isEmpty {
          self.hasAttemptedInitialLoad = true
        }
        return
      }
      self.hasAttemptedInitialLoad = true
      self.initialLoadTask?.cancel()
      self.initialLoadTask = Task { @MainActor [weak self, weak manager] in
        guard let self, let manager else { return }
        await manager.loadInitialData()
        guard !Task.isCancelled, self.stateManager === manager else { return }
        if manager.posts.isEmpty, case .idle = manager.loadingState {
          self.hasAttemptedInitialLoad = false
        }
      }
    }

    private func needsInitialLoad(_ manager: FeedStateManager) -> Bool {
      guard manager.posts.isEmpty else { return false }
      switch manager.loadingState {
      case .idle:
        return !self.hasAttemptedInitialLoad
      case .error:
        return true
      case .loading, .refreshing, .loadingMore:
        return false
      }
    }

    // MARK: - Top Banner Host (Outbox + Onboarding)

    private func installTopBannerContainer() {
      self.topBannerContainer.translatesAutoresizingMaskIntoConstraints = false
      self.topBannerContainer.backgroundColor = .clear
      self.topBannerContainer.isHidden = true
      self.view.addSubview(self.topBannerContainer)

      NSLayoutConstraint.activate([
        self.topBannerContainer.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        self.topBannerContainer.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor),
        self.topBannerContainer.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor)
      ])

      let bannerView = HomeTopBannerView(
        bannerState: self.bannerState,
        onReviewQueue: { [weak self] in
          self?.shellEnvironment.composeOverlayActions.showDrafts()
        },
        onRetryCommit: { [weak self] in
          guard let self else { return }
          self.appState.onboardingManager.retryPendingCommit(
            for: self.appState.userDID,
            atProtoClient: self.appState.atProtoClient,
            graphManager: self.appState.graphManager,
            feedLibraryActions: self.appState.feedLibraryActions
          )
        },
        onDismissCommit: { [weak self] in
          guard let self else { return }
          self.appState.onboardingManager.clearPendingCommitRetry(for: self.appState.userDID)
        },
        onOpenResumableLens: { [weak self] in
          self?.presentResumableLensTuner()
        },
        onDismissResumableLens: { [weak self] in
          guard let self else { return }
          self.appState.onboardingManager.dismissResumableLensPill(for: self.appState.userDID)
        }
      )

      let leaf = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: bannerView
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      host.view.translatesAutoresizingMaskIntoConstraints = false

      self.addChild(host)
      self.topBannerContainer.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: self.topBannerContainer.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: self.topBannerContainer.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.topBannerContainer.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: self.topBannerContainer.bottomAnchor)
      ])
      host.didMove(toParent: self)
      self.topBannerHostingController = host
    }

    private func refreshTopBannerState() {
      let pendingRetry = self.appState.onboardingManager.pendingCommitRetry
      self.bannerState.pendingRetry = pendingRetry?.isEmpty == false ? pendingRetry : nil
      self.bannerState.isRetryingCommit = self.appState.onboardingManager.isRetryingPendingCommit
      self.bannerState.showResumableLensPill = self.appState.onboardingManager.showResumableLensPill
      self.bannerState.hasOutboxItems = ComposerOutbox.shared.hasPendingItems(for: self.appState.userDID)

      let hasVisibleBanner = self.bannerState.hasAnyBanner
      self.topBannerContainer.isHidden = !hasVisibleBanner
      self.updateTopBannerEdgeInteraction(isVisible: hasVisibleBanner)
      self.view.setNeedsLayout()
      self.syncTopBannerInset()
    }

    private func syncTopBannerInset() {
      guard let feedVC = self.feedController else { return }
      let desiredTopInset: CGFloat
      if self.topBannerContainer.isHidden {
        desiredTopInset = 0
      } else {
        self.topBannerContainer.layoutIfNeeded()
        desiredTopInset = max(0, self.topBannerContainer.bounds.height)
      }
      if abs(feedVC.additionalSafeAreaInsets.top - desiredTopInset) > 0.5 {
        feedVC.additionalSafeAreaInsets.top = desiredTopInset
      }
    }

    private func updateTopBannerEdgeInteraction(isVisible: Bool) {
      #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
          if isVisible, !self.didInstallTopEdgeInteraction, let scrollView = self.feedController?.collectionView {
            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.scrollView = scrollView
            interaction.edge = .top
            self.topBannerContainer.addInteraction(interaction)
            self.didInstallTopEdgeInteraction = true
          } else if !isVisible, self.didInstallTopEdgeInteraction {
            for interaction in self.topBannerContainer.interactions
            where interaction is UIScrollEdgeElementContainerInteraction {
              self.topBannerContainer.removeInteraction(interaction)
            }
            self.didInstallTopEdgeInteraction = false
          }
        }
      #endif
    }

    // MARK: - FAB Host

    private func installFABHost() {
      #if !targetEnvironment(macCatalyst)
        let host = CatbirdFABHostView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ) {
          MainComposeOverlayView(
            selectedFeed: self.feedState.selectedFeed,
            currentFeedName: self.feedState.currentFeedName,
            matchedSourceID: "compose",
            embedsInUIKitHost: true
          )
        }
        host.install(in: self, trailingInset: Space.xl, bottomInset: Space.xl)
        self.fabHostView = host
        self.updateFABVisibility()
      #endif
    }

    private func updateFABContent() {
      self.fabHostView?.update {
        MainComposeOverlayView(
          selectedFeed: self.feedState.selectedFeed,
          currentFeedName: self.feedState.currentFeedName,
          matchedSourceID: "compose",
          embedsInUIKitHost: true
        )
      }
    }

    private func updateFABVisibility() {
      self.fabHostView?.isHidden = !self.feedState.isRootView
    }

    // MARK: - Catch-Up Header

    private var isPublicCatchUpFeed: Bool {
      switch self.feedState.selectedFeed {
      case .timeline, .feed:
        return true
      case .list, .author, .likes:
        return false
      }
    }

    private func syncCatchUpWithCurrentPosts() {
      guard let posts = self.stateManager?.posts else { return }
      self.handlePostsUpdated(posts)
    }

    private func handlePostsUpdated(_ posts: [CachedFeedViewPost]) {
      let settings = AskCatbirdSettings.shared
      guard settings.offerCatchUpAfterTimeAway(for: self.appState.userDID), self.isPublicCatchUpFeed else {
        if !self.catchUpDates.isEmpty { self.catchUpDates.removeAll(keepingCapacity: false) }
        self.setCatchUpState(nil)
        return
      }
      let now = Date()
      guard let lastVisit = settings.lastFeedVisitDate(for: self.appState.userDID),
        now.timeIntervalSince(lastVisit) >= AskCatbirdSettings.minimumCatchUpAbsenceInterval
      else {
        if !self.catchUpDates.isEmpty { self.catchUpDates.removeAll(keepingCapacity: false) }
        self.setCatchUpState(nil)
        return
      }
      var dates: [Date] = []
      dates.reserveCapacity(posts.count)
      var unreadCount = 0
      for post in posts {
        let createdAt = post.createdAt
        dates.append(createdAt)
        if createdAt >= lastVisit {
          unreadCount += 1
        }
      }
      self.catchUpDates = dates
      self.evaluateCatchUpState(unreadCount: unreadCount, now: now)
    }

    private func refreshCatchUpStateFromCache() {
      let settings = AskCatbirdSettings.shared
      guard settings.offerCatchUpAfterTimeAway(for: self.appState.userDID), self.isPublicCatchUpFeed else {
        if !self.catchUpDates.isEmpty { self.catchUpDates.removeAll(keepingCapacity: false) }
        self.setCatchUpState(nil)
        return
      }
      let now = Date()
      guard let lastVisit = settings.lastFeedVisitDate(for: self.appState.userDID),
        now.timeIntervalSince(lastVisit) >= AskCatbirdSettings.minimumCatchUpAbsenceInterval
      else {
        self.setCatchUpState(nil)
        return
      }
      let unreadCount = AskCatbirdCatchUpPolicy.recentPostCount(
        in: self.catchUpDates,
        since: lastVisit,
        now: now
      )
      self.evaluateCatchUpState(unreadCount: unreadCount, now: now)
    }

    private func evaluateCatchUpState(unreadCount: Int, now: Date) {
      let isEligible =
        self.isPublicCatchUpFeed
        && AskCatbirdCatchUpPolicy.isEligible(
          isCopilotAvailable: CopilotAvailability.isAvailable,
          accountDID: self.appState.userDID,
          isAccountSwitchSuspended: self.appState.isAccountSwitchSuspended,
          allowsGeneralContent: self.appState.ageAccess.allows(.generalContent),
          unreadCount: unreadCount,
          now: now
        )
      if isEligible {
        self.setCatchUpState(
          HomeCatchUpInfo(
            accountDID: self.appState.userDID,
            feed: self.feedState.selectedFeed,
            feedName: self.feedState.currentFeedName,
            unreadCount: unreadCount
          )
        )
      } else {
        self.setCatchUpState(nil)
      }
    }

    private func setCatchUpState(_ nextState: HomeCatchUpInfo?) {
      let wasPresent = self.catchUpBannerState.info != nil
      if self.catchUpBannerState.info != nextState {
        self.catchUpBannerState.info = nextState
      }
      let isPresent = nextState != nil
      guard wasPresent != isPresent || (isPresent && self.feedController != nil) else { return }
      if isPresent {
        let headerView = HomeCatchUpHeaderView(
          state: self.catchUpBannerState,
          onCatchUp: { [weak self] info in
            self?.activateCatchUp(info)
          },
          onDismiss: { [weak self] info in
            guard let self, self.appState.userDID == info.accountDID, !self.appState.isAccountSwitchSuspended
            else { return }
            AskCatbirdSettings.shared.dismissCatchUp(for: info.accountDID)
            self.setCatchUpState(nil)
          }
        )
        .applyAppStateEnvironment(self.appState)
        .environment(self.sceneContext)
        .environment(\.catbirdTheme, self.shellEnvironment.catbirdTheme)
        .environment(\.fontManager, self.shellEnvironment.fontManager)
        self.feedController?.setHeaderView(AnyView(headerView))
      } else {
        self.feedController?.setHeaderView(nil)
      }
    }

    private func activateCatchUp(_ info: HomeCatchUpInfo) {
      guard self.appState.userDID == info.accountDID,
        !self.appState.isAccountSwitchSuspended,
        self.appState.ageAccess.allows(.generalContent)
      else { return }
      AskCatbirdSettings.shared.dismissCatchUp(for: info.accountDID)
      self.setCatchUpState(nil)
      let copilotContext: CopilotContext
      switch info.feed {
      case .feed(let uri):
        copilotContext = .feed(uri: uri.uriString(), name: info.feedName)
      default:
        copilotContext = .general
      }
      self.sceneContext.presentCopilot(
        context: copilotContext,
        initialPrompt: String(
          localized: "Catch me up on what I missed",
          comment: "Auto-sent prompt when tapping the opt-in Home Catch-Up pill."
        ),
        autoSend: true
      )
    }

    // MARK: - Navigation Chrome & Menus

    private func makeTitleMenuProvider() -> (([UIMenuElement]) -> UIMenu?)? {
      switch self.feedState.selectedFeed {
      case .feed:
        return { [weak self] _ in
          let action = UIAction(
            title: String(localized: "Feed Info", comment: "Navigation title menu action to open Feed Info sheet."),
            image: UIImage(systemName: "info.circle")
          ) { [weak self] _ in
            self?.presentFeedInfoSheet()
          }
          action.accessibilityIdentifier = "home.feedInfo"
          return UIMenu(children: [action])
        }
      case .list:
        return { [weak self] _ in
          let action = UIAction(
            title: String(localized: "List Info", comment: "Navigation title menu action to open List Info sheet."),
            image: UIImage(systemName: "info.circle")
          ) { [weak self] _ in
            self?.presentFeedInfoSheet()
          }
          action.accessibilityIdentifier = "home.feedInfo"
          return UIMenu(children: [action])
        }
      default:
        return nil
      }
    }

    private func makeDrawerBarButtonItem() -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: "square.grid.3x3.fill"),
        primaryAction: UIAction { [weak self] _ in
          self?.onOpenDrawer()
        }
      )
      item.accessibilityLabel = String(
        localized: "Feed selector",
        comment: "Accessibility label for the Home leading drawer toolbar button."
      )
      item.accessibilityHint = String(
        localized: "Opens feed selection drawer",
        comment: "Accessibility hint for the Home leading drawer toolbar button."
      )
      return item
    }

    private func makeQuickFilterBarButtonItem() -> UIBarButtonItem {
      if let existing = self.quickFilterToolbarHost {
        let size = existing.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let view = HomeQuickFilterToolbarButton { [weak self] in
        self?.presentQuickFilterSheet()
      }
      let host = self.makeToolbarHostingController(rootView: view)
      self.quickFilterToolbarHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makeSettingsAvatarBarButtonItem() -> UIBarButtonItem {
      if let existing = self.settingsAvatarToolbarHost {
        let size = existing.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let view = SettingsAvatarToolbarButton { [weak self] in
        self?.sceneContext.presentSettings(.home)
      }
      let host = self.makeToolbarHostingController(rootView: view)
      self.settingsAvatarToolbarHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makeToolbarHostingController<Content: View>(
      rootView: Content
    ) -> UIHostingController<CatbirdLeafRootView<Content>> {
      let leaf = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: rootView
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      let size = host.sizeThatFits(in: CGSize(width: 120, height: ControlHeight.minHitTarget))
      host.view.frame = CGRect(origin: .zero, size: size)
      return host
    }

    // MARK: - Sheets

    private func presentQuickFilterSheet() {
      self.presentHostedSheet(QuickFilterSheet())
    }

    private func presentResumableLensTuner() {
      let capturedAppState = self.appState
      let tuner = NavigationStack {
        SceneIntelligenceOnboardingView(
          mode: .tuneExistingFeed,
          onComplete: { [weak self] in
            capturedAppState.onboardingManager.dismissResumableLensPill(for: capturedAppState.userDID)
            self?.dismissActiveSheet()
          },
          onSkip: { [weak self] in
            self?.dismissActiveSheet()
          }
        )
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Close", comment: "Close button for Lens tuner sheet.")) { [weak self] in
              self?.dismissActiveSheet()
            }
          }
        }
      }
      self.presentHostedSheet(tuner)
    }

    private func presentFeedInfoSheet() {
      let fetchType = self.feedState.selectedFeed
      let feedTitle = self.feedState.currentFeedName
      let sheet = HomeFeedInfoSheet(
        fetchType: fetchType,
        feedTitle: feedTitle,
        model: self.feedContext,
        onOpenProfile: { [weak self] did in
          self?.dismissActiveSheet {
            self?.navigationPath.wrappedValue.append(NavigationDestination.profile(did))
          }
        },
        onOpenFullPage: { [weak self] destination in
          self?.dismissActiveSheet {
            self?.navigationPath.wrappedValue.append(destination)
          }
        }
      )
      self.presentHostedSheet(sheet) { [weak self] in
        self?.handleFeedInfoDismissed()
      }
    }

    private func handleFeedInfoDismissed() {
      guard let followUp = self.feedContext.pendingInfoFollowUp else { return }
      self.feedContext.pendingInfoFollowUp = nil
      switch followUp {
      case .askCatbird:
        guard case .feed(let uri) = self.feedState.selectedFeed else { return }
        let feedName = self.feedState.currentFeedName
        let feedURI = uri.uriString()
        self.sceneContext.presentCopilot(
          context: .feed(uri: feedURI, name: feedName),
          onConfirmedAction: { [appState = self.appState] proposal in
            try await CopilotProposalCoordinator.executeConfirmed(
              proposal,
              context: .feed(uri: feedURI, name: feedName),
              expectedAccountDID: appState.userDID,
              appState: appState
            )
            await appState.feedLibraryActions.refresh()
          },
          onDedicatedAction: { [weak self] proposal in
            if case .preparePostDraft(let text) = proposal {
              self?.sceneContext.presentPostComposer(initialText: text)
            }
          }
        )
      case .report:
        self.presentFeedReportSheet()
      }
    }

    private func presentFeedReportSheet() {
      guard let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      switch self.feedState.selectedFeed {
      case .feed:
        guard let generator = self.feedContext.generator else { return }
        let reportView = ReportFormView(
          reportingService: reportingService,
          subject: reportingService.createFeedSubject(uri: generator.uri, cid: generator.cid),
          contentDescription: String(
            localized: "Feed: \(generator.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name."
          )
        )
        self.presentHostedSheet(reportView)
      case .list(let uri):
        guard let listDetails = self.feedContext.listDetails else { return }
        let reportView = ReportFormView(
          reportingService: reportingService,
          subject: reportingService.createListSubject(uri: uri, cid: listDetails.cid),
          contentDescription: String(
            localized: "List \"\(listDetails.name)\"",
            comment: "Report sheet target description for a user list — variable is the list name."
          )
        )
        self.presentHostedSheet(reportView)
      default:
        break
      }
    }

    private func presentHostedSheet<Content: View>(
      _ rootView: Content,
      onDismissed: (@MainActor () -> Void)? = nil
    ) {
      let presenter = self.topMostSheetPresenter()
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      let container = CatbirdModalContainerController(child: hosting) { [weak self] in
        self?.activeSheetController = nil
        onDismissed?()
      }
      container.presentationController?.delegate = self
      self.activeSheetController = container
      presenter.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func dismissActiveSheet(completion: (@MainActor () -> Void)? = nil) {
      guard let sheet = self.activeSheetController, sheet.presentingViewController != nil else {
        self.activeSheetController = nil
        completion?()
        return
      }
      self.activeSheetController = nil
      sheet.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled) {
        completion?()
      }
    }

    private func topMostSheetPresenter() -> UIViewController {
      var current: UIViewController = self.tabBarController ?? self
      while let presented = current.presentedViewController, !presented.isBeingDismissed {
        current = presented
      }
      return current
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      if presentationController.presentedViewController === self.activeSheetController {
        self.activeSheetController = nil
      }
    }

    // MARK: - Async Tasks & Observation

    private func scheduleMetadataLoad() {
      self.metadataTask?.cancel()
      let targetFeed = self.feedState.selectedFeed
      let targetAppState = self.appState
      self.metadataTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.feedContext.loadMetadata(for: targetFeed, appState: targetAppState)
      }
    }

    private func scheduleTrendingLoadIfNeeded() {
      guard let manager = self.stateManager else { return }
      let requestID =
        "\(self.appState.userDID)|\(manager.currentFeedType.identifier)|\(self.appState.appSettings.showTrendingTopics)|\(self.appState.appSettings.showTrendingVideos)"
      self.feedController?.setTrendingContent(manager.trendingContent(for: requestID))
      guard self.lastLoadedTrendingRequestID != requestID else { return }
      self.lastLoadedTrendingRequestID = requestID
      self.trendingTask?.cancel()
      let displayScale = self.traitCollection.displayScale
      self.trendingTask = Task { @MainActor [weak self, weak manager] in
        guard let self, let manager else { return }
        await manager.loadTrendingIfNeeded(requestID: requestID, displayScale: displayScale)
        guard !Task.isCancelled, self.stateManager === manager else { return }
        self.feedController?.setTrendingContent(manager.trendingContent(for: requestID))
      }
    }

    private func scheduleReconnectRetryIfNeeded() {
      guard let manager = self.stateManager else { return }
      self.reconnectTask?.cancel()
      self.reconnectTask = Task { @MainActor [weak manager] in
        guard let manager else { return }
        await manager.retryAfterConnectionRestored()
      }
    }

    private func startObserving() {
      self.feedSelectionObserver = UIKitStateObserver(
        observing: self.feedState,
        tracking: { state in
          _ = (state.selectedFeed, state.currentFeedName, state.isRootView)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.switchToCurrentSelectedFeed()
          self.updateFABVisibility()
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      var previousTransitioning = self.appState.isTransitioningAccounts
      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = (
            state.isTransitioningAccounts,
            state.userDID,
            state.appSettings.showTrendingTopics,
            state.appSettings.showTrendingVideos,
            state.isAccountSwitchSuspended
          )
        },
        onChange: { [weak self] state in
          guard let self else { return }
          if previousTransitioning && !state.isTransitioningAccounts, let manager = self.stateManager {
            self.attemptInitialLoadIfNeeded(with: manager)
          }
          previousTransitioning = state.isTransitioningAccounts
          self.scheduleTrendingLoadIfNeeded()
          self.refreshTopBannerState()
          self.syncCatchUpWithCurrentPosts()
        }
      )

      if let manager = self.stateManager {
        self.observePosts(of: manager)
      }

      self.onboardingObserver = UIKitStateObserver(
        observing: self.appState.onboardingManager,
        tracking: { manager in
          _ = (
            manager.pendingCommitRetry,
            manager.isRetryingPendingCommit,
            manager.showResumableLensPill
          )
        },
        onChange: { [weak self] _ in
          self?.refreshTopBannerState()
        }
      )

      self.outboxObserver = UIKitStateObserver(
        observing: ComposerOutbox.shared,
        tracking: { outbox in
          _ = outbox.items
        },
        onChange: { [weak self] _ in
          self?.refreshTopBannerState()
        }
      )

      var lastReselectionCount = self.sceneContext.navigationManager.reselectionCount(for: 0)
      self.reselectionObserver = UIKitStateObserver(
        observing: self.sceneContext.navigationManager,
        tracking: { manager in
          _ = manager.reselectionCount(for: 0)
        },
        onChange: { [weak self] manager in
          guard let self else { return }
          let current = manager.reselectionCount(for: 0)
          if current != lastReselectionCount {
            lastReselectionCount = current
            self.handleTabReselection()
          }
        }
      )

      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { env in
          _ = (env.catbirdTheme, env.scenePhase, env.modelContext)
        },
        onChange: { [weak self] env in
          guard let self, !self.isTornDown else { return }
          self.applyThemeBackground()
          self.feedController?.updateScenePhase(env.scenePhase)
          if let modelContext = env.modelContext {
            FeedStateStore.shared.setModelContext(modelContext)
          }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.sceneContextObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { context in
          _ = context.isInvalidated
        },
        onChange: { [weak self] context in
          if context.isInvalidated {
            self?.tearDown()
          }
        }
      )

      self.askSettingsObserver = UIKitStateObserver(
        observing: AskCatbirdSettings.shared,
        tracking: { [weak self] settings in
          guard let self else { return }
          _ = settings.offerCatchUpAfterTimeAway(for: self.appState.userDID)
        },
        onChange: { [weak self] _ in
          self?.refreshCatchUpStateFromCache()
        }
      )

      self.editorialCalmObserver = NotificationCenter.default.addObserver(
        forName: .onboardingRouteToEditorialCalmFeed,
        object: nil,
        queue: .main
      ) { [weak self] note in
        Task { @MainActor [weak self] in
          guard let self,
            let targetDID = note.object as? String,
            targetDID == self.appState.userDID
          else { return }
          self.selectFeed(
            .feed(EditorialCalmFeedGenerator.defaultURI),
            name: EditorialCalmFeedGenerator.displayName
          )
        }
      }

      self.didBecomeActiveObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.refreshCatchUpStateFromCache()
          if let manager = self.stateManager {
            self.attemptInitialLoadIfNeeded(with: manager)
          }
        }
      }

      self.willResignActiveObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.willResignActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          AskCatbirdSettings.shared.recordFeedVisit(for: self.appState.userDID)
        }
      }
    }

    private func observePosts(of manager: FeedStateManager) {
      self.feedPostsObserver?.stopObserving()
      self.lastKnownPostsCount = manager.posts.count
      self.lastKnownFirstPostID = manager.posts.first?.id
      self.feedPostsObserver = UIKitStateObserver(
        observing: manager,
        tracking: { stateManager in
          _ = (stateManager.posts.count, stateManager.posts.first?.id, stateManager.reconnectRetryKey)
        },
        onChange: { [weak self] stateManager in
          guard let self else { return }
          let count = stateManager.posts.count
          let firstID = stateManager.posts.first?.id
          if count != self.lastKnownPostsCount || firstID != self.lastKnownFirstPostID {
            self.lastKnownPostsCount = count
            self.lastKnownFirstPostID = firstID
            self.handlePostsUpdated(stateManager.posts)
          }
          self.scheduleReconnectRetryIfNeeded()
        }
      )
    }

    private func stopAllObservers() {
      self.feedSelectionObserver?.stopObserving()
      self.appStateObserver?.stopObserving()
      self.feedPostsObserver?.stopObserving()
      self.onboardingObserver?.stopObserving()
      self.outboxObserver?.stopObserving()
      self.reselectionObserver?.stopObserving()
      self.shellEnvObserver?.stopObserving()
      self.askSettingsObserver?.stopObserving()
      self.copilotAvailabilityObserver?.stopObserving()
      self.sceneContextObserver?.stopObserving()
      self.feedSelectionObserver = nil
      self.appStateObserver = nil
      self.feedPostsObserver = nil
      self.onboardingObserver = nil
      self.outboxObserver = nil
      self.reselectionObserver = nil
      self.shellEnvObserver = nil
      self.askSettingsObserver = nil
      self.copilotAvailabilityObserver = nil
      self.sceneContextObserver = nil
    }

    private func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }

  // MARK: - Supporting Observable Models & SwiftUI Leaves

  @MainActor
  @Observable
  private final class HomeTopBannerState {
    var pendingRetry: PendingCommitRetryState?
    var isRetryingCommit = false
    var showResumableLensPill = false
    var hasOutboxItems = false

    var hasAnyBanner: Bool {
      self.pendingRetry != nil || self.showResumableLensPill || self.hasOutboxItems
    }
  }

  private struct HomeTopBannerView: View {
    let bannerState: HomeTopBannerState
    let onReviewQueue: () -> Void
    let onRetryCommit: () -> Void
    let onDismissCommit: () -> Void
    let onOpenResumableLens: () -> Void
    let onDismissResumableLens: () -> Void

    var body: some View {
      VStack(spacing: 0) {
        if let pendingRetry = self.bannerState.pendingRetry, !pendingRetry.isEmpty {
          OnboardingCommitRetryBanner(
            pendingState: pendingRetry,
            isRetrying: self.bannerState.isRetryingCommit,
            onRetry: self.onRetryCommit,
            onDismiss: self.onDismissCommit
          )
        }
        if self.bannerState.showResumableLensPill {
          ResumableLensPill(
            onOpen: self.onOpenResumableLens,
            onDismiss: self.onDismissResumableLens
          )
        }
        if self.bannerState.hasOutboxItems {
          ComposerOutboxBanner(onReviewQueue: self.onReviewQueue)
            .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.sm)
        }
      }
    }
  }

  private struct HomeCatchUpInfo: Equatable {
    let accountDID: String
    let feed: FetchType
    let feedName: String
    let unreadCount: Int
  }

  @MainActor
  @Observable
  private final class HomeCatchUpBannerState {
    var info: HomeCatchUpInfo?
  }

  private struct HomeCatchUpHeaderView: View {
    let state: HomeCatchUpBannerState
    let onCatchUp: (HomeCatchUpInfo) -> Void
    let onDismiss: (HomeCatchUpInfo) -> Void

    var body: some View {
      if let info = self.state.info {
        AskCatbirdCatchUpPill(
          title: AskCatbirdCatchUpPolicy.homeTitle(unreadCount: info.unreadCount),
          onCatchUp: { self.onCatchUp(info) },
          onDismiss: { self.onDismiss(info) }
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.sm)
        .catbirdMeasure(.feed)
      }
    }
  }

  @MainActor
  @Observable
  private final class CopilotAvailabilityToken {}
#endif
