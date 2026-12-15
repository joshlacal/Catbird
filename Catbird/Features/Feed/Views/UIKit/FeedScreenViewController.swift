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
    private static let logger = Logger(subsystem: "blue.catbird", category: "FeedScreenViewController")

    let fetchType: FetchType
    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let pathBinding: Binding<CatbirdNavigationPath>
    private let showsComposeFAB: Bool
    private let showsSettingsAvatar: Bool
    private let onShowInHome: (() -> Void)?

    private let metadata: FeedScreenMetadata
    private let listContext = HomeFeedContextModel()
    private var syncedFeedViewPref: FeedViewPreference?

    private(set) var feedController: FeedCollectionViewControllerIntegrated?
    private(set) var stateManager: FeedStateManager?
    private(set) var fabHostView: CatbirdFABHostView?

    private var libraryButtonHost: UIHostingController<CatbirdLeafRootView<FeedLibraryButton>>?
    private var quickFilterToolbarHost: UIHostingController<CatbirdLeafRootView<HomeQuickFilterToolbarButton>>?
    private var settingsAvatarToolbarHost: UIHostingController<CatbirdLeafRootView<SettingsAvatarToolbarButton>>?
    private var quickFilterBarButtonItem: UIBarButtonItem?
    private var overflowBarButtonItem: UIBarButtonItem?

    private var metadataObserver: UIKitStateObserver<FeedScreenMetadata>?
    private var listContextObserver: UIKitStateObserver<HomeFeedContextModel>?
    private var feedLibraryObserver: UIKitStateObserver<FeedLibraryActions>?
    private var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var appStateObserver: UIKitStateObserver<AppState>?
    private var sceneContextObserver: UIKitStateObserver<SceneNavigationContext>?
    private var filterObservers: [NSObjectProtocol] = []
    private var traitRegistration: (any UITraitChangeRegistration)?

    private var activeSheetController: UIViewController?
    private var loadTask: Task<Void, Never>?
    private var initialLoadTask: Task<Void, Never>?
    private var trendingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var likeTask: Task<Void, Never>?
    private var lastLoadedTrendingRequestID: String?
    private var hasAttemptedInitialLoad = false
    private var isTornDown = false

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

    private func tearDown() {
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
        if self.showsSettingsAvatar {
          navigationItem.titleMenuProvider = self.makeSidebarTitleMenuProvider(isList: false)
        } else {
          navigationItem.titleMenuProvider = nil
        }
      case .list:
        navigationItem.titleMenuProvider = self.makeSidebarTitleMenuProvider(isList: true)
      default:
        navigationItem.titleMenuProvider = nil
      }

      #if targetEnvironment(macCatalyst)
        navigationItem.rightBarButtonItems = nil
      #else
        if self.showsSettingsAvatar {
          let settingsItem = self.makeSettingsAvatarBarButtonItem()
          let filterItem = self.makeQuickFilterHostBarButtonItem()
          navigationItem.rightBarButtonItems = [settingsItem, filterItem]
          return
        }

        switch self.fetchType {
        case .feed(let uri):
          var items: [UIBarButtonItem] = []
          if self.hasOverflowMenuItems {
            let overflow = self.makeOverflowBarButtonItem()
            self.overflowBarButtonItem = overflow
            items.append(overflow)
          }
          let filterItem = self.makePushedQuickFilterBarButtonItem()
          self.quickFilterBarButtonItem = filterItem
          items.append(filterItem)
          if !ClusterTrendItem.isClusterTrendFeedURI(uri) {
            items.append(self.makeLibraryBarButtonItem(uri: uri))
          }
          navigationItem.rightBarButtonItems = items

        case .timeline, .list, .author, .likes:
          navigationItem.rightBarButtonItems = nil
        }
      #endif
    }

    // MARK: - Computed Metadata

    private var resolvedNavigationTitle: String {
      switch self.fetchType {
      case .timeline:
        return String(localized: "Timeline", comment: "Navigation destination title for the home timeline.")
      case .feed:
        return self.metadata.resolvedTitle
      case .list:
        if let name = self.listContext.listDetails?.name, !name.isEmpty {
          return name
        }
        if let initialTitle = self.metadata.initialTitle, !initialTitle.isEmpty {
          return initialTitle
        }
        return String(localized: "List", comment: "Fallback display name for an unnamed list feed.")
      default:
        return self.fetchType.displayName
      }
    }

    private var hasActiveFilters: Bool {
      QuickFilterSheet.hasAnyActiveFeedFilters(
        appState: self.appState,
        syncedFeedViewPref: self.syncedFeedViewPref
      )
    }

    private var hasOverflowMenuItems: Bool {
      self.metadata.generator != nil || self.onShowInHome != nil || CopilotAvailability.isAvailable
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
            selectedFeed: self.fetchType,
            currentFeedName: self.resolvedNavigationTitle,
            matchedSourceID: "compose",
            embedsInUIKitHost: true
          )
        }
        host.install(in: self, trailingInset: Space.xl, bottomInset: Space.xl)
        self.fabHostView = host
        self.updateFABVisibility()
      #endif
    }

    private func updateFABVisibility() {
      self.fabHostView?.isHidden = !self.showsComposeFAB || !self.pathBinding.wrappedValue.isEmpty
    }

    // MARK: - Navigation Bar Items & Menus

    private func makeSidebarTitleMenuProvider(isList: Bool) -> (([UIMenuElement]) -> UIMenu?) {
      { [weak self] _ in
        let title =
          isList
          ? String(localized: "List Info", comment: "Navigation title menu action to open List Info sheet.")
          : String(localized: "Feed Info", comment: "Navigation title menu action to open Feed Info sheet.")
        let action = UIAction(title: title, image: UIImage(systemName: "info.circle")) { [weak self] _ in
          self?.presentFeedInfoSheet()
        }
        action.accessibilityIdentifier = "home.feedInfo"
        return UIMenu(children: [action])
      }
    }

    private func makeLibraryBarButtonItem(uri: ATProtocolURI) -> UIBarButtonItem {
      let buttonView = FeedLibraryButton(
        uri: uri,
        displayName: self.metadata.resolvedTitle,
        presentation: .toolbar,
        showsEducation: true
      )
      if let existing = self.libraryButtonHost {
        existing.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: buttonView
        )
        let size = existing.sizeThatFits(in: CGSize(width: 160, height: ControlHeight.minHitTarget))
        existing.view.frame = CGRect(origin: .zero, size: size)
        return UIBarButtonItem(customView: existing.view)
      }
      let host = self.makeToolbarHostingController(rootView: buttonView, maxWidth: 160)
      self.libraryButtonHost = host
      return UIBarButtonItem(customView: host.view)
    }

    private func makePushedQuickFilterBarButtonItem() -> UIBarButtonItem {
      let active = self.hasActiveFilters
      let imageName = active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
      let item = UIBarButtonItem(
        image: UIImage(systemName: imageName),
        primaryAction: UIAction { [weak self] _ in
          self?.presentQuickFilterSheet()
        }
      )
      item.tintColor =
        active
        ? UIColor(self.shellEnvironment.catbirdTheme.accentChrome)
        : UIColor(self.shellEnvironment.catbirdTheme.text(.secondary))
      item.accessibilityLabel =
        active
        ? String(
          localized: "Feed Filters (Active)",
          comment: "Accessibility label for the feed filter toolbar button when filters are enabled"
        )
        : String(
          localized: "Feed Filters",
          comment: "Accessibility label for the feed filter toolbar button"
        )
      item.accessibilityIdentifier = "feedScreen.quickFilters"
      return item
    }

    private func makeOverflowBarButtonItem() -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: "ellipsis"),
        menu: self.buildOverflowMenu()
      )
      item.accessibilityLabel = String(
        localized: "Feed Options",
        comment: "Accessibility label for the custom feed overflow menu button."
      )
      return item
    }

    private func buildOverflowMenu() -> UIMenu {
      var groups: [UIMenu] = []

      if let onShowInHome = self.onShowInHome {
        let showAction = UIAction(
          title: String(localized: "Show in Home", comment: "Menu action to open a custom feed in the Home tab."),
          image: UIImage(systemName: "house")
        ) { _ in
          onShowInHome()
        }
        showAction.accessibilityIdentifier = "feed.discovery.showInHome"
        groups.append(UIMenu(options: .displayInline, children: [showAction]))
      }

      if CopilotAvailability.isAvailable {
        let askAction = UIAction(
          title: String(localized: "Ask Catbird", comment: "Menu action to open Ask Catbird for the current feed."),
          image: UIImage(systemName: "sparkles")
        ) { [weak self] _ in
          self?.openFeedCopilot()
        }
        groups.append(UIMenu(options: .displayInline, children: [askAction]))
      }

      if let generator = self.metadata.generator, case .feed(let uri) = self.fetchType {
        var primaryActions: [UIAction] = []
        let likeAction = UIAction(
          title: self.metadata.likeMenuTitle,
          image: UIImage(systemName: self.metadata.isLiked ? "heart.fill" : "heart"),
          attributes: self.metadata.isLiking ? [.disabled] : []
        ) { [weak self] _ in
          guard let self, !self.isTornDown else { return }
          self.likeTask?.cancel()
          self.likeTask = Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            await self.metadata.toggleLike(uri: uri, appState: self.appState, logger: Self.logger)
          }
        }
        primaryActions.append(likeAction)

        if self.metadata.displayedLikeCount > 0 {
          let likedByAction = UIAction(
            title: String(localized: "Liked By", comment: "Menu action to view accounts who liked this feed."),
            image: UIImage(systemName: "person.2")
          ) { [weak self] _ in
            self?.pathBinding.wrappedValue.append(NavigationDestination.postLikes(generator.uri.uriString()))
          }
          primaryActions.append(likedByAction)
        }

        if let shareURL = self.metadata.shareURL {
          let shareAction = UIAction(
            title: String(localized: "Share Feed", comment: "Menu action to share a link to this feed."),
            image: UIImage(systemName: "square.and.arrow.up")
          ) { [weak self] _ in
            self?.presentShareSheet(url: shareURL)
          }
          primaryActions.append(shareAction)
        }

        groups.append(UIMenu(options: .displayInline, children: primaryActions))

        let reportAction = UIAction(
          title: String(localized: "Report Feed", comment: "Destructive menu action to report a custom feed."),
          image: UIImage(systemName: "exclamationmark.circle"),
          attributes: .destructive
        ) { [weak self] _ in
          PlatformHaptics.light()
          self?.presentFeedReportSheet()
        }
        groups.append(UIMenu(options: .displayInline, children: [reportAction]))
      }

      return UIMenu(children: groups)
    }

    private func makeQuickFilterHostBarButtonItem() -> UIBarButtonItem {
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
      rootView: Content,
      maxWidth: CGFloat = 120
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
      let size = host.sizeThatFits(in: CGSize(width: maxWidth, height: ControlHeight.minHitTarget))
      host.view.frame = CGRect(origin: .zero, size: size)
      return host
    }

    // MARK: - Actions & Sheets

    private func openFeedCopilot() {
      guard case .feed(let uri) = self.fetchType else { return }
      let feedName = self.resolvedNavigationTitle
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
    }

    private func presentQuickFilterSheet() {
      self.presentHostedSheet(QuickFilterSheet())
    }

    private func presentFeedInfoSheet() {
      let feedTitle = self.resolvedNavigationTitle
      let sheet = HomeFeedInfoSheet(
        fetchType: self.fetchType,
        feedTitle: feedTitle,
        model: self.listContext,
        onOpenProfile: { [weak self] did in
          self?.dismissActiveSheet {
            self?.pathBinding.wrappedValue.append(NavigationDestination.profile(did))
          }
        },
        onOpenFullPage: { [weak self] destination in
          self?.dismissActiveSheet {
            self?.pathBinding.wrappedValue.append(destination)
          }
        }
      )
      self.presentHostedSheet(sheet) { [weak self] in
        self?.handleFeedInfoDismissed()
      }
    }

    private func handleFeedInfoDismissed() {
      guard let followUp = self.listContext.pendingInfoFollowUp else { return }
      self.listContext.pendingInfoFollowUp = nil
      switch followUp {
      case .askCatbird:
        self.openFeedCopilot()
      case .report:
        self.presentFeedReportSheet()
      }
    }

    private func presentFeedReportSheet() {
      guard let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      switch self.fetchType {
      case .feed:
        guard let generatorView = self.metadata.generator ?? self.listContext.generator else { return }
        let reportView = ReportFormView(
          reportingService: reportingService,
          subject: reportingService.createFeedSubject(uri: generatorView.uri, cid: generatorView.cid),
          contentDescription: String(
            localized: "Feed: \(generatorView.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name"
          )
        )
        self.presentHostedSheet(reportView)
      case .list(let uri):
        guard let listDetails = self.listContext.listDetails else { return }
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

    private func presentShareSheet(url: URL) {
      let presenter = self.topMostSheetPresenter()
      let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      if let popover = activityVC.popoverPresentationController {
        popover.barButtonItem = self.overflowBarButtonItem
      }
      presenter.present(activityVC, animated: !CatbirdUIMotion.isReduceMotionEnabled)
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

    // MARK: - Data Loading & Observation

    private func attemptInitialLoadIfNeeded(with manager: FeedStateManager) {
      guard !self.hasAttemptedInitialLoad else { return }
      if manager.posts.isEmpty {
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
      } else {
        self.hasAttemptedInitialLoad = true
      }
    }

    private func scheduleMetadataLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if self.showsSettingsAvatar {
          await self.listContext.loadMetadata(for: self.fetchType, appState: self.appState)
        }
        if case .feed(let uri) = self.fetchType {
          await self.loadGenerator(uri: uri)
          await self.appState.feedLibraryActions.refresh()
          if let prefs = try? await self.appState.preferencesManager.getPreferences() {
            self.syncedFeedViewPref = prefs.feedViewPref
            self.configureShellNavigationItem(self.shellNavigationItem)
          }
        }
      }
    }

    private func loadGenerator(uri: ATProtocolURI) async {
      guard !self.metadata.isLoading else { return }
      if let trendId = ClusterTrendItem.parseTrendFeedURI(uri.uriString()) {
        self.metadata.error = nil
        guard self.metadata.initialTitle == nil, let client = self.appState.atProtoClient else { return }
        self.metadata.isLoading = true
        defer { self.metadata.isLoading = false }
        let service = LiveCatbirdIntelligenceService(appState: self.appState, client: client)
        if let output = try? await service.getClusterTrendFeed(trendId: trendId, limit: 1, cursor: nil),
          let trend = output.trend
        {
          let desc = TrendingTopicPresentation.description(for: trend)
          self.metadata.applyClusterTrendPlaceholder(title: trend.resolvedDisplayName, description: desc)
          _ = self.appState.seedClusterTrendFeedPlaceholder(for: trend)
        }
        return
      }

      self.metadata.isLoading = true
      self.metadata.error = nil
      let likeGenerationBeforeFetch = self.metadata.likeMutationGeneration
      defer { self.metadata.isLoading = false }

      do {
        guard let client = self.appState.atProtoClient else {
          if self.metadata.generator == nil {
            self.metadata.error = String(
              localized: "Couldn’t load this feed’s details. Sign in again and try again.",
              comment: "Error message when feed details fail to load due to missing session"
            )
          }
          return
        }
        let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
        try Task.checkCancellation()
        guard response.responseCode == 200, let data = response.data else {
          if self.metadata.generator == nil {
            self.metadata.error = String(
              localized: "Couldn’t load this feed’s details. Try again.",
              comment: "Error message when loading feed details fails"
            )
          }
          return
        }
        self.metadata.applyGenerator(data.view, expectedLikeGeneration: likeGenerationBeforeFetch)
        self.appState.feedGeneratorInfoCache.store(data.view, forFeedURI: uri.uriString())
        if self.metadata.likeMutationGeneration != likeGenerationBeforeFetch {
          self.appState.feedGeneratorInfoCache.updateLikeState(
            forFeedURI: uri.uriString(),
            likeURI: self.metadata.likeRecordURI,
            likeCount: self.metadata.displayedLikeCount
          )
        }
      } catch {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        if self.metadata.generator == nil {
          self.metadata.error = UserFacingError.message(for: error, action: "load this feed’s details")
        }
        Self.logger.error("Failed to load generator for uri=\(uri.uriString()): \(error.localizedDescription)")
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
      self.metadataObserver = UIKitStateObserver(
        observing: self.metadata,
        tracking: { meta in
          _ = (meta.generator, meta.clusterTrendTitle, meta.isLiked, meta.isLiking)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.listContextObserver = UIKitStateObserver(
        observing: self.listContext,
        tracking: { model in
          _ = (model.generator, model.listDetails)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.feedLibraryObserver = UIKitStateObserver(
        observing: self.appState.feedLibraryActions,
        tracking: { actions in
          _ = (actions.pinnedFeeds, actions.savedFeeds)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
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

      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = (
            state.feedFilterSettings.activeFilterSignature,
            state.appSettings.hideNonPreferredLanguages,
            state.appSettings.showTrendingTopics,
            state.appSettings.showTrendingVideos
          )
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: self.appState)
          self.configureShellNavigationItem(self.shellNavigationItem)
          self.scheduleTrendingLoadIfNeeded()
        }
      )

      for name in [NSNotification.Name("FeedFiltersChanged"), NSNotification.Name("FeedPreferencesChanged")] {
        let token = NotificationCenter.default.addObserver(
          forName: name,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            self.syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: self.appState)
            self.configureShellNavigationItem(self.shellNavigationItem)
          }
        }
        self.filterObservers.append(token)
      }
    }

    private func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }
#endif
