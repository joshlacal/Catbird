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
    static let logger = Logger(subsystem: "blue.catbird", category: "HomeFeedViewController")

    var appState: AppState
    let appStateManager: AppStateManager
    var sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let feedState: HomeFeedShellState
    let navigationPath: Binding<CatbirdNavigationPath>
    let onOpenDrawer: @MainActor () -> Void

    var feedController: FeedCollectionViewControllerIntegrated?
    var stateManager: FeedStateManager?
    var fabHostView: CatbirdFABHostView?

    let feedContext = HomeFeedContextModel()
    let bannerState = HomeTopBannerState()
    let catchUpBannerState = HomeCatchUpBannerState()
    var catchUpDates: [Date] = []
    var hasAttemptedInitialLoad = false
    var lastLoadedTrendingRequestID: String?
    var lastKnownPostsCount: Int = -1
    var lastKnownFirstPostID: String?

    let topBannerContainer = UIView()
    var topBannerHostingController: UIHostingController<CatbirdLeafRootView<HomeTopBannerView>>?
    var didInstallTopEdgeInteraction = false
    var settingsAvatarToolbarHost: UIHostingController<CatbirdLeafRootView<SettingsAvatarToolbarButton>>?
    var drawerBarButtonItem: UIBarButtonItem?
    var drawerSwitcherControl: FeedSwitcherQuickSwapControl?
    private var traitRegistration: (any UITraitChangeRegistration)?

    var feedSelectionObserver: UIKitStateObserver<HomeFeedShellState>?
    var appStateObserver: UIKitStateObserver<AppState>?
    var feedPostsObserver: UIKitStateObserver<FeedStateManager>?
    var onboardingObserver: UIKitStateObserver<OnboardingManager>?
    var reselectionObserver: UIKitStateObserver<AppNavigationManager>?
    var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var askSettingsObserver: UIKitStateObserver<AskCatbirdSettings>?
    var copilotAvailabilityObserver: UIKitStateObserver<CopilotAvailabilityToken>?
    var sceneContextObserver: UIKitStateObserver<SceneNavigationContext>?

    var activeSheetController: UIViewController?
    var editorialCalmObserver: NSObjectProtocol?
    var didBecomeActiveObserver: NSObjectProtocol?
    var willResignActiveObserver: NSObjectProtocol?
    var initialLoadTask: Task<Void, Never>?
    var metadataTask: Task<Void, Never>?
    var trendingTask: Task<Void, Never>?
    var reconnectTask: Task<Void, Never>?
    var flushInteractionsTask: Task<Void, Never>?
    var isTornDown = false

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

    func tearDown() {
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
      FeedStateStore.shared.recordActiveFeed(
        self.feedState.selectedFeed,
        displayName: self.feedState.currentFeedName,
        accountDID: self.appState.userDID
      )
      self.stateManager = manager

      self.installInitialFeedController(manager: manager)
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

    private func installInitialFeedController(manager: FeedStateManager) {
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
        // Shown at every width: on a wide iPad the sidebar lists only pinned and saved
        // feeds and can be hidden, so the Feeds drawer stays one tap away.
        let drawerItem = self.drawerBarButtonItem ?? self.makeDrawerBarButtonItem()
        self.drawerBarButtonItem = drawerItem
        let tintColor =
          self.feedState.isRootView
          ? UIColor(self.shellEnvironment.catbirdTheme.accentChrome)
          : UIColor(self.shellEnvironment.catbirdTheme.text(.secondary))
        drawerItem.isEnabled = self.feedState.isRootView
        drawerItem.tintColor = tintColor
        self.drawerSwitcherControl?.isEnabled = self.feedState.isRootView
        self.drawerSwitcherControl?.tintColor = tintColor
        self.drawerSwitcherControl?.previousFeedName =
          FeedStateStore.shared.previousFeed(for: self.appState.userDID)?.displayName
        navigationItem.leftBarButtonItems = [drawerItem]

        navigationItem.rightBarButtonItems = [self.makeSettingsAvatarBarButtonItem()]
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

    func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }
#endif
