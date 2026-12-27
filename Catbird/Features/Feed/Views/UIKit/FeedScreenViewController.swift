#if os(iOS)
  import OSLog
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - FeedScreenViewController

  /// Direct UIKit feed screen for `.feed(uri)`, `.timeline`, and iPad sidebar Pinned/Saved feeds.
  /// Mounts `FeedCollectionViewControllerIntegrated` full-bleed with native `navigationItem`
  /// controls and optional Compose FAB when acting as an iPad sidebar root tab.
  @MainActor
  final class FeedScreenViewController: UIViewController, CatbirdShellChildController,
    UIAdaptivePresentationControllerDelegate
  {
    static let logger = Logger(subsystem: "blue.catbird", category: "FeedScreenViewController")

    let fetchType: FetchType
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>
    let showsComposeFAB: Bool
    let showsSettingsAvatar: Bool
    let onShowInHome: (() -> Void)?

    let metadata: FeedScreenMetadata
    let listContext = HomeFeedContextModel()
    var syncedFeedViewPref: FeedViewPreference?

    var feedController: FeedCollectionViewControllerIntegrated?
    var stateManager: FeedStateManager?
    var fabHostView: CatbirdFABHostView?

    var libraryButtonHost: UIHostingController<CatbirdLeafRootView<FeedLibraryButton>>?
    var settingsAvatarToolbarHost: UIHostingController<CatbirdLeafRootView<SettingsAvatarToolbarButton>>?
    var quickFilterBarButtonItem: UIBarButtonItem?
    var overflowBarButtonItem: UIBarButtonItem?

    var metadataObserver: UIKitStateObserver<FeedScreenMetadata>?
    var listContextObserver: UIKitStateObserver<HomeFeedContextModel>?
    var feedLibraryObserver: UIKitStateObserver<FeedLibraryActions>?
    var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var appStateObserver: UIKitStateObserver<AppState>?
    var sceneContextObserver: UIKitStateObserver<SceneNavigationContext>?
    var filterObservers: [NSObjectProtocol] = []
    private var traitRegistration: (any UITraitChangeRegistration)?

    var activeSheetController: UIViewController?
    var loadTask: Task<Void, Never>?
    var initialLoadTask: Task<Void, Never>?
    var trendingTask: Task<Void, Never>?
    var reconnectTask: Task<Void, Never>?
    var likeTask: Task<Void, Never>?
    var lastLoadedTrendingRequestID: String?
    var hasAttemptedInitialLoad = false
    var isTornDown = false
    var onNavigationChromeChange: (@MainActor (FeedScreenViewController) -> Void)?

    var fabZoomSourceView: UIView? {
      guard self.showsComposeFAB,
        self.pathBinding.wrappedValue.isEmpty,
        let fabHost = self.fabHostView,
        !fabHost.isHidden
      else {
        return nil
      }
      return fabHost.zoomSourceView
    }

    init(
      fetchType: FetchType,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>,
      initialGenerator: AppBskyFeedDefs.GeneratorView? = nil,
      initialTitle: String? = nil,
      initialDescription: String? = nil,
      showsComposeFAB: Bool = false,
      showsSettingsAvatar: Bool = false,
      onShowInHome: (() -> Void)? = nil
    ) {
      self.fetchType = fetchType
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.pathBinding = pathBinding
      self.showsComposeFAB = showsComposeFAB
      self.showsSettingsAvatar = showsSettingsAvatar
      self.onShowInHome = onShowInHome
      let matchingGenerator: AppBskyFeedDefs.GeneratorView?
      if case .feed(let uri) = fetchType, initialGenerator?.uri == uri {
        matchingGenerator = initialGenerator
      } else {
        matchingGenerator = nil
      }
      self.metadata = FeedScreenMetadata(
        generator: matchingGenerator,
        initialTitle: initialTitle,
        initialDescription: initialDescription
      )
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
      self.metadataObserver?.stopObserving()
      self.listContextObserver?.stopObserving()
      self.feedLibraryObserver?.stopObserving()
      self.shellEnvObserver?.stopObserving()
      self.appStateObserver?.stopObserving()
      self.sceneContextObserver?.stopObserving()
      self.metadataObserver = nil
      self.listContextObserver = nil
      self.feedLibraryObserver = nil
      self.shellEnvObserver = nil
      self.appStateObserver = nil
      self.sceneContextObserver = nil
      for token in self.filterObservers {
        NotificationCenter.default.removeObserver(token)
      }
      self.filterObservers.removeAll()
      self.loadTask?.cancel()
      self.initialLoadTask?.cancel()
      self.trendingTask?.cancel()
      self.reconnectTask?.cancel()
      self.likeTask?.cancel()
      self.loadTask = nil
      self.initialLoadTask = nil
      self.trendingTask = nil
      self.reconnectTask = nil
      self.likeTask = nil
      if let manager = self.stateManager {
        FeedStateStore.shared.detach(manager)
      }
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground()

      if let modelContext = self.shellEnvironment.modelContext {
        FeedStateStore.shared.setModelContext(modelContext)
      }

      let manager = FeedStateStore.shared.stateManager(for: self.fetchType, appState: self.appState)
      FeedStateStore.shared.attach(manager)
      self.stateManager = manager

      self.installFeedCollectionViewController(manager: manager)

      if self.showsComposeFAB {
        self.installFABHost()
      }

      self.syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: self.appState)
      self.configureShellNavigationItem(self.shellNavigationItem)

      self.traitRegistration = self.registerForTraitChanges([UITraitDisplayScale.self]) { (controller: Self, _) in
        controller.scheduleTrendingLoadIfNeeded()
      }

      self.startObserving()
      self.scheduleMetadataLoad()
      self.scheduleTrendingLoadIfNeeded()
      self.scheduleReconnectRetryIfNeeded()
      self.attemptInitialLoadIfNeeded(with: manager)
    }

    private func installFeedCollectionViewController(manager: FeedStateManager) {
      let viewport = self.sceneContext.feedViewportStore.state(
        accountDID: self.sceneContext.accountDID,
        feedType: self.fetchType
      )
      let feedVC = FeedCollectionViewControllerIntegrated(
        stateManager: manager,
        viewportState: viewport,
        sceneContext: self.sceneContext,
        navigationPath: self.pathBinding
      )
      feedVC.updateScenePhase(self.shellEnvironment.scenePhase)
      if case .feed(let uri) = self.fetchType {
        let header = FeedScreenMetadataHeader(
          uri: uri,
          metadata: self.metadata,
          onOpenCreator: { [weak self] did in
            self?.pathBinding.wrappedValue.append(NavigationDestination.profile(did))
          },
          onRetry: { [weak self] in
            self?.scheduleMetadataLoad()
          }
        )
        .applyAppStateEnvironment(self.appState)
        .environment(self.sceneContext)
        .environment(\.catbirdTheme, self.shellEnvironment.catbirdTheme)
        .environment(\.fontManager, self.shellEnvironment.fontManager)
        feedVC.setHeaderView(AnyView(header))
      }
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
      self.updateFABVisibility()
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if let manager = self.stateManager {
        FeedStateStore.shared.detach(manager)
      }
    }

    // MARK: - CatbirdShellChildController

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.resolvedNavigationTitle
      navigationItem.largeTitleDisplayMode = .always

      switch self.fetchType {
      case .feed:
        navigationItem.titleMenuProvider =
          self.showsSettingsAvatar ? self.makeSidebarTitleMenuProvider(isList: false) : nil
      case .list:
        navigationItem.titleMenuProvider = self.makeSidebarTitleMenuProvider(isList: true)
      default:
        navigationItem.titleMenuProvider = nil
      }

      self.configureRightBarButtonItems(on: navigationItem)
      self.onNavigationChromeChange?(self)
    }

    func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }
#endif
