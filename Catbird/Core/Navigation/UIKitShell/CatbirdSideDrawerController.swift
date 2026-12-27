#if os(iOS)
  import CatbirdShared
  import Observation
  import SwiftUI
  import UIKit

  /// UIKit overlay side drawer mounted above `UITabBarController` in `CatbirdRootShellViewController`.
  @MainActor
  final class CatbirdSideDrawerController: UIViewController {
    private(set) var isOpen = false
    let drawerNavigationController: CatbirdNavigationController
    private(set) var attachedPanRecognizer: DrawerPanGestureRecognizer?

    private var appState: AppState
    private let appStateManager: AppStateManager
    private var sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let bridgeState: SideDrawerBridgeState
    private let drawerDefaults: UserDefaults?
    private let onFeedSelected: @MainActor (FetchType, String) -> Void
    private let onOpenChange: @MainActor (Bool) -> Void

    private var dragState = SideDrawerDragState()
    private let backdropContainerView = SideDrawerBackdropView(frame: .zero)
    private let drawerContainerView = UIView()
    private var glassBackgroundController: CatbirdHostingController<ConcentricLiquidGlassDrawer<EmptyView>>?
    private var panCoordinator: DrawerPanGestureCoordinator?
    private weak var panHostView: UIView?
    private var gateIsEnabled = true
    private var gateIsHomeSelected = true
    private var gateIsHomeAtRoot = true
    private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var closeBarButtonItem: UIBarButtonItem?
    private var shortcutToolbarItems: [UIBarButtonItem] = []
    private var lastDrawerViewportSize: CGSize = .zero
    private var activeSettleRevision: UInt64 = 0
    private var isAnimatingSettle = false
    private let overlayView = SideDrawerOverlayView()

    init(
      appState: AppState, appStateManager: AppStateManager, sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment, selectedFeed: FetchType = .timeline,
      currentFeedName: String = String(localized: "Timeline", comment: "Display name for Following timeline."),
      onFeedSelected: @escaping @MainActor (FetchType, String) -> Void = { _, _ in },
      onOpenChange: @escaping @MainActor (Bool) -> Void = { _ in },
      drawerDefaults: UserDefaults? = UserDefaults(suiteName: AppGroupConstants.suiteName) ?? .standard,
      makeRouteViewController: (@MainActor (CatbirdRoute) -> UIViewController)? = nil
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.bridgeState = SideDrawerBridgeState(selectedFeed: selectedFeed, currentFeedName: currentFeedName)
      self.onFeedSelected = onFeedSelected
      self.onOpenChange = onOpenChange
      self.drawerDefaults = drawerDefaults

      var feedSelectedProxy: (@MainActor (FetchType, String) -> Void)?
      var setOpenProxy: (@MainActor (Bool) -> Void)?
      var factoryProxy: (@MainActor (CatbirdRoute) -> UIViewController)?

      self.drawerNavigationController = CatbirdNavigationController(
        rootViewController: UIViewController(),
        makeViewController: { makeRouteViewController?($0) ?? factoryProxy?($0) ?? UIViewController() },
        onRoutesChanged: { _ in }
      )
      super.init(nibName: nil, bundle: nil)

      feedSelectedProxy = { [weak self] in self?.onFeedSelected($0, $1) }
      setOpenProxy = { [weak self] in self?.setOpen($0, animated: true) }
      factoryProxy = { [weak self] route in
        guard let self else { return UIViewController() }
        let factory = CatbirdDestinationViewControllerFactory(
          appState: self.appState, appStateManager: self.appStateManager,
          sceneContext: self.sceneContext, shellEnvironment: self.shellEnvironment
        )
        return factory.makeViewController(
          for: route, pathBinding: self.sceneContext.navigationManager.pathBinding(for: 0))
      }

      let root = self.buildRootViewController(
        onFeedSelected: { feedSelectedProxy?($0, $1) },
        onSetOpen: { setOpenProxy?($0) }
      )
      self.drawerNavigationController.replaceRootViewController(root, animated: false)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.themeObserver?.stopObserving()
      if let recognizer = self.attachedPanRecognizer { self.panHostView?.removeGestureRecognizer(recognizer) }
    }

    override func loadView() {
      self.overlayView.shouldAcceptTouches = { [weak self] in
        guard let self else { return false }
        return self.isOpen || self.dragState.isDragging || self.currentProgress > 0.01
      }
      self.overlayView.backgroundColor = .clear
      self.overlayView.isOpaque = false
      self.view = self.overlayView
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.setupBackdropAndGlass()
      self.configureDrawerNavigationChrome()
      self.addChild(self.drawerNavigationController)
      self.drawerNavigationController.view.translatesAutoresizingMaskIntoConstraints = true
      self.drawerNavigationController.view.backgroundColor = .clear
      self.drawerNavigationController.view.isOpaque = false
      self.drawerContainerView.addSubview(self.drawerNavigationController.view)
      self.drawerNavigationController.didMove(toParent: self)
      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: {
          _ = $0.catbirdTheme
          _ = $0.accessibilityReduceTransparency
        },
        onChange: { [weak self] _ in self?.applyDrawerVisualState() }
      )
      self.applyDrawerVisualState()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if self.isAnimatingSettle {
        self.setFrame(self.backdropContainerView, to: self.view.bounds)
        self.setFrame(self.glassBackgroundController?.view, to: self.drawerContainerView.bounds)
        self.setFrame(self.drawerNavigationController.view, to: self.drawerContainerView.bounds)
      } else {
        self.layoutDrawer(progress: self.currentProgress)
      }
    }

    func setOpen(_ open: Bool, animated: Bool) {
      let wasOpen = self.isOpen
      let targetProgress: CGFloat = open ? 1 : 0
      self.isOpen = open
      self.bridgeState.isDrawerOpen = open
      self.dragState.settle()
      if !open { self.viewIfLoaded?.endEditing(true) }
      if !open && !self.drawerNavigationController.renderedRoutes.isEmpty {
        self.drawerNavigationController.apply(routes: [], animated: false)
      }
      self.syncPanGestureState()
      self.activeSettleRevision &+= 1
      let settleRevision = self.activeSettleRevision
      self.isAnimatingSettle = animated && self.viewIfLoaded?.window != nil
      self.backdropContainerView.settle(open: open, animated: animated) {
        self.applyProgressVisuals(progress: targetProgress)
      } onSettled: { [weak self] in
        guard let self, self.activeSettleRevision == settleRevision else { return }
        self.isAnimatingSettle = false
        if !open { self.bridgeState.isSearchingFeeds = false }
      }
      if wasOpen != open {
        self.drawerDefaults?.set(open, forKey: "drawer_was_open")
        if open { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        self.onOpenChange(open)
      }
    }

    func updateSelectedFeed(_ feed: FetchType, name: String) {
      if self.bridgeState.selectedFeed != feed { self.bridgeState.selectedFeed = feed }
      if self.bridgeState.currentFeedName != name { self.bridgeState.currentFeedName = name }
    }

    func updateGestureGate(isEnabled: Bool, isHomeSelected: Bool, isHomeAtRoot: Bool) {
      self.gateIsEnabled = isEnabled
      self.gateIsHomeSelected = isHomeSelected
      self.gateIsHomeAtRoot = isHomeAtRoot
      self.syncPanGestureState()
      if !isHomeSelected && self.isOpen { self.setOpen(false, animated: true) }
    }

    func attachPanGesture(to hostView: UIView) {
      if let existing = self.attachedPanRecognizer, let previousHost = self.panHostView {
        previousHost.removeGestureRecognizer(existing)
      }
      let coordinator = DrawerPanGestureCoordinator(
        onChanged: { [weak self] in self?.handlePanChanged($0) },
        onEnded: { [weak self] in self?.handlePanEnded(translation: $0, velocity: $1) },
        onCancelled: { [weak self] in self?.handlePanCancelled() },
        canOpen: { [weak self] in self?.canRecognizePan ?? false },
        isDrawerOpen: { [weak self] in self?.isOpen ?? false }
      )
      let recognizer = DrawerPanGestureRecognizer(
        target: coordinator, action: #selector(DrawerPanGestureCoordinator.handlePan(_:)))
      recognizer.coordinator = coordinator
      hostView.addGestureRecognizer(recognizer)
      self.panCoordinator = coordinator
      self.attachedPanRecognizer = recognizer
      self.panHostView = hostView
      self.syncPanGestureState()
    }

    func resetForAccountSwitch(appState: AppState, sceneContext: SceneNavigationContext) {
      self.appState = appState
      self.sceneContext = sceneContext
      self.setOpen(false, animated: false)
      let newRoot = self.buildRootViewController(
        onFeedSelected: { [weak self] feed, name in self?.onFeedSelected(feed, name) },
        onSetOpen: { [weak self] open in self?.setOpen(open, animated: true) }
      )
      self.drawerNavigationController.replaceRootViewController(newRoot, animated: false)
    }
  }

  extension CatbirdSideDrawerController {
    fileprivate var canRecognizePan: Bool {
      DrawerPanGestureRecognizer.allowsSwipeGesture(
        isEnabled: self.gateIsEnabled, isHomeSelected: self.gateIsHomeSelected, isRootView: self.gateIsHomeAtRoot
      ) || self.isOpen
    }

    fileprivate var currentProgress: CGFloat {
      let width = self.resolvedDrawerWidth(in: self.viewIfLoaded?.bounds.width ?? 0)
      guard width > 0 else { return self.isOpen ? 1 : 0 }
      return min(max(((self.isOpen ? width : 0) + self.dragState.dragOffset) / width, 0), 1)
    }

    fileprivate func setupBackdropAndGlass() {
      self.view.addSubview(self.backdropContainerView)
      self.backdropContainerView.addGestureRecognizer(
        UITapGestureRecognizer(target: self, action: #selector(self.handleBackdropTap)))
      self.drawerContainerView.backgroundColor = .clear
      self.drawerContainerView.isOpaque = false
      self.view.addSubview(self.drawerContainerView)

      let glassController = CatbirdHostingController(
        appState: self.appState, appStateManager: self.appStateManager, sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment, usesTransparentBackground: true,
        rootView: ConcentricLiquidGlassDrawer(surfaceStyle: .clear) { EmptyView() }
      )
      self.glassBackgroundController = glassController
      self.addChild(glassController)
      glassController.view.translatesAutoresizingMaskIntoConstraints = true
      glassController.view.isUserInteractionEnabled = false
      self.drawerContainerView.addSubview(glassController.view)
      glassController.didMove(toParent: self)
    }

    fileprivate func syncPanGestureState() {
      let canRecognize = DrawerPanGestureRecognizer.allowsSwipeGesture(
        isEnabled: self.gateIsEnabled, isHomeSelected: self.gateIsHomeSelected, isRootView: self.gateIsHomeAtRoot
      )
      let shouldEnable = DrawerPanGestureRecognizer.shouldEnableRecognizer(
        canRecognize: canRecognize, isOpenState: self.isOpen)
      if let recognizer = self.attachedPanRecognizer, recognizer.isEnabled != shouldEnable {
        recognizer.isEnabled = shouldEnable
      }
    }

    fileprivate func handlePanChanged(_ translation: CGFloat) {
      if !self.isOpen && !self.canRecognizePan { return }
      self.activeSettleRevision &+= 1
      self.isAnimatingSettle = false
      self.backdropContainerView.interrupt()
      self.dragState.track(translation: translation, isDrawerOpen: self.isOpen)
      self.applyProgressVisuals(progress: self.currentProgress)
    }

    fileprivate func handlePanEnded(translation: CGFloat, velocity: CGFloat) {
      let width = self.resolvedDrawerWidth(in: self.view.bounds.width)
      let isRegular = self.traitCollection.horizontalSizeClass == .regular
      let dragThreshold: CGFloat = isRegular ? 0.2 : 0.3
      let velocityThreshold: CGFloat = isRegular ? 150 : 100
      let shouldOpen =
        self.isOpen
        ? !(translation < -width * dragThreshold || velocity < -velocityThreshold)
        : self.canRecognizePan && (translation > width * dragThreshold || velocity > velocityThreshold)
      self.setOpen(shouldOpen, animated: true)
    }

    fileprivate func handlePanCancelled() {
      self.dragState.settle()
      self.activeSettleRevision &+= 1
      let settleRevision = self.activeSettleRevision
      self.isAnimatingSettle = self.viewIfLoaded?.window != nil
      self.backdropContainerView.settle(open: self.isOpen, animated: true) {
        self.applyProgressVisuals(progress: self.isOpen ? 1 : 0)
      } onSettled: { [weak self] in
        guard let self, self.activeSettleRevision == settleRevision else { return }
        self.isAnimatingSettle = false
      }
    }
    @objc fileprivate func handleBackdropTap() { self.setOpen(false, animated: true) }
    fileprivate func resolvedDrawerWidth(in totalWidth: CGFloat) -> CGFloat {
      totalWidth.isFinite && totalWidth > 0 ? ContainerLayoutMetrics.drawerWidth(availableWidth: totalWidth) : 0
    }

    fileprivate func setFrame(_ view: UIView?, to frame: CGRect) {
      if let view, view.frame != frame { view.frame = frame }
    }

    fileprivate func layoutDrawer(progress: CGFloat) {
      let bounds = self.view.bounds
      let drawerWidth = self.resolvedDrawerWidth(in: bounds.width)
      let viewportSize = CGSize(width: drawerWidth, height: bounds.height)
      if self.lastDrawerViewportSize != viewportSize {
        self.lastDrawerViewportSize = viewportSize
        self.bridgeState.drawerViewportSize = viewportSize
      }
      self.setFrame(self.backdropContainerView, to: bounds)
      let isRTL = self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let xOffset = isRTL ? (bounds.width - drawerWidth) + drawerWidth * (1 - progress) : -drawerWidth * (1 - progress)
      self.setFrame(self.drawerContainerView, to: CGRect(x: xOffset, y: 0, width: drawerWidth, height: bounds.height))
      self.setFrame(self.glassBackgroundController?.view, to: self.drawerContainerView.bounds)
      self.setFrame(self.drawerNavigationController.view, to: self.drawerContainerView.bounds)
    }

    fileprivate func applyProgressVisuals(progress: CGFloat) {
      guard self.isViewLoaded else { return }
      self.layoutDrawer(progress: progress)
      self.backdropContainerView.update(progress: progress, environment: self.shellEnvironment)
      let interactive = progress > 0.01
      self.backdropContainerView.isUserInteractionEnabled = interactive
      self.drawerContainerView.accessibilityElementsHidden = !interactive
      self.view.accessibilityViewIsModal = self.isOpen
      let chromeAlpha: CGFloat = self.isOpen ? 1 : progress
      self.closeBarButtonItem?.isHidden = !interactive
      for item in self.shortcutToolbarItems {
        item.isHidden = !interactive
      }
      self.drawerNavigationController.navigationBar.alpha = chromeAlpha
      self.drawerNavigationController.toolbar.alpha = chromeAlpha
    }

    fileprivate func applyDrawerVisualState() { self.applyProgressVisuals(progress: self.currentProgress) }

    fileprivate func configureDrawerNavigationChrome() {
      let navAppearance = UINavigationBarAppearance()
      navAppearance.configureWithTransparentBackground()
      let navBar = self.drawerNavigationController.navigationBar
      (navBar.standardAppearance, navBar.scrollEdgeAppearance, navBar.compactAppearance) = (
        navAppearance, navAppearance, navAppearance
      )
      let toolbarAppearance = UIToolbarAppearance()
      toolbarAppearance.configureWithTransparentBackground()
      if let toolbar = self.drawerNavigationController.toolbar {
        (toolbar.standardAppearance, toolbar.scrollEdgeAppearance, toolbar.compactAppearance) = (
          toolbarAppearance, toolbarAppearance, toolbarAppearance
        )
      }
      self.drawerNavigationController.setToolbarHidden(false, animated: false)
    }

    fileprivate func buildRootViewController(
      onFeedSelected: @escaping @MainActor (FetchType, String) -> Void,
      onSetOpen: @escaping @MainActor (Bool) -> Void
    ) -> UIViewController {
      let hosting = CatbirdHostingController(
        appState: self.appState, appStateManager: self.appStateManager, sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment, usesTransparentBackground: true,
        rootView: SideDrawerFeedsRootView(
          appState: self.appState, bridge: self.bridgeState, onFeedSelected: onFeedSelected, onSetOpen: onSetOpen)
      )
      let closeItem = UIBarButtonItem(
        image: UIImage(systemName: "xmark"), style: .plain, target: self, action: #selector(self.handleCloseTapped))
      closeItem.accessibilityLabel = String(localized: "Close Feeds Menu", comment: "Close feeds drawer")
      self.closeBarButtonItem = closeItem
      let profileItem = self.makeShortcutItem(
        "Profile", image: "person", action: #selector(self.handleProfileShortcutTapped))
      let bookmarksItem = self.makeShortcutItem(
        "Bookmarks", image: "bookmark", action: #selector(self.handleBookmarksShortcutTapped))
      let listsItem = self.makeShortcutItem(
        "Lists & Packs", image: "list.bullet", action: #selector(self.handleListsShortcutTapped))
      let searchItem = self.makeShortcutItem(
        "Search your feeds", image: "magnifyingglass", action: #selector(self.handleSearchTapped))
      searchItem.accessibilityIdentifier = "feeds.search.toggle"
      self.shortcutToolbarItems = [profileItem, bookmarksItem, listsItem, searchItem]
      let gated = AgeProtectedContainerViewController(
        operation: .generalContent, appState: self.appState, appStateManager: self.appStateManager,
        sceneContext: self.sceneContext, shellEnvironment: self.shellEnvironment, usesTransparentBackground: true,
        makeContentController: { hosting }
      )
      gated.navigationItem.rightBarButtonItem = closeItem
      gated.toolbarItems = Array(self.shortcutToolbarItems.map { [$0] }.joined(separator: [.flexibleSpace()]))
      return gated
    }

    @objc fileprivate func handleCloseTapped() { self.setOpen(false, animated: true) }
    @objc fileprivate func handleProfileShortcutTapped() {
      self.navigateDrawerShortcut(.profile(self.appState.userDID))
    }
    @objc fileprivate func handleBookmarksShortcutTapped() { self.navigateDrawerShortcut(.bookmarks) }
    @objc fileprivate func handleListsShortcutTapped() { self.navigateDrawerShortcut(.listManager) }
    @objc fileprivate func handleSearchTapped() { self.bridgeState.isSearchingFeeds.toggle() }
    fileprivate func navigateDrawerShortcut(_ destination: NavigationDestination) {
      self.sceneContext.navigationManager.navigate(to: destination, in: 0)
      self.setOpen(false, animated: true)
    }
  }
#endif
