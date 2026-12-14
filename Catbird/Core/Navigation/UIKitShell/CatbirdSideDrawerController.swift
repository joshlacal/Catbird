#if os(iOS)
import CatbirdShared
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
private final class SideDrawerBridgeState {
  var selectedFeed: FetchType
  var currentFeedName: String
  var isDrawerOpen: Bool = false
  var drawerViewportSize: CGSize = .zero

  init(selectedFeed: FetchType, currentFeedName: String) {
    self.selectedFeed = selectedFeed
    self.currentFeedName = currentFeedName
  }
}

private struct SideDrawerFeedsRootView: View {
  let appState: AppState
  @Bindable var bridge: SideDrawerBridgeState
  let onFeedSelected: @MainActor (FetchType, String) -> Void
  let onSetOpen: @MainActor (Bool) -> Void

  var body: some View {
    FeedsStartPage(
      appState: appState,
      selectedFeed: Binding(get: { bridge.selectedFeed }, set: { bridge.selectedFeed = $0; onFeedSelected($0, bridge.currentFeedName) }),
      currentFeedName: Binding(get: { bridge.currentFeedName }, set: { bridge.currentFeedName = $0; onFeedSelected(bridge.selectedFeed, $0) }),
      isDrawerOpen: Binding(get: { bridge.isDrawerOpen }, set: { onSetOpen($0) })
    )
    .id(appState.userDID)
    .environment(\.inSideDrawer, true)
    .environment(\.containerViewportSize, bridge.drawerViewportSize)
  }
}

private final class SideDrawerOverlayView: UIView {
  var shouldAcceptTouches: () -> Bool = { false }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard self.shouldAcceptTouches() else { return false }
    return super.point(inside: point, with: event)
  }
}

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
  private let onFeedSelected: @MainActor (FetchType, String) -> Void
  private let onOpenChange: @MainActor (Bool) -> Void

  private var dragState = SideDrawerDragState()
  private let backdropMetrics = ConcentricDrawerBackdropMetrics()
  private let backdropContainerView = UIView()
  private let progressiveBlurView = ProgressiveBlurUIView()
  private let scrimView = UIView()
  private let drawerContainerView = UIView()
  private var glassBackgroundController: CatbirdHostingController<ConcentricLiquidGlassDrawer<EmptyView>>?
  private var panCoordinator: DrawerPanGesture.Coordinator?
  private weak var panHostView: UIView?
  private var gateIsEnabled = true
  private var gateIsHomeSelected = true
  private var gateIsHomeAtRoot = true
  private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?
  private var closeBarButtonItem: UIBarButtonItem?
  private var shortcutToolbarItems: [UIBarButtonItem] = []
  private let overlayView = SideDrawerOverlayView()

  init(
    appState: AppState, appStateManager: AppStateManager, sceneContext: SceneNavigationContext,
    shellEnvironment: CatbirdShellEnvironment, selectedFeed: FetchType = .timeline,
    currentFeedName: String = String(localized: "Timeline", comment: "Display name for Following timeline."),
    onFeedSelected: @escaping @MainActor (FetchType, String) -> Void = { _, _ in },
    onOpenChange: @escaping @MainActor (Bool) -> Void = { _ in },
    makeRouteViewController: (@MainActor (CatbirdRoute) -> UIViewController)? = nil
  ) {
    self.appState = appState
    self.appStateManager = appStateManager
    self.sceneContext = sceneContext
    self.shellEnvironment = shellEnvironment
    self.bridgeState = SideDrawerBridgeState(selectedFeed: selectedFeed, currentFeedName: currentFeedName)
    self.onFeedSelected = onFeedSelected
    self.onOpenChange = onOpenChange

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
      return factory.makeViewController(for: route, pathBinding: self.sceneContext.navigationManager.pathBinding(for: 0))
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
      observing: self.shellEnvironment, tracking: { _ = $0.catbirdTheme; _ = $0.accessibilityReduceTransparency },
      onChange: { [weak self] _ in self?.applyDrawerVisualState() }
    )
    self.applyDrawerVisualState()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    self.layoutDrawer(progress: self.currentProgress)
  }

  func setOpen(_ open: Bool, animated: Bool) {
    let wasOpen = self.isOpen
    self.isOpen = open
    self.bridgeState.isDrawerOpen = open
    self.dragState.settle()
    if !open && !self.drawerNavigationController.renderedRoutes.isEmpty {
      self.drawerNavigationController.apply(routes: [], animated: false)
    }
    self.syncPanGestureState()
    let targetProgress: CGFloat = open ? 1 : 0
    if animated && self.viewIfLoaded?.window != nil {
      CatbirdUIMotion.animate(open ? .enter : .exit, animated: true) { self.applyProgressVisuals(progress: targetProgress) }
    } else {
      self.applyProgressVisuals(progress: targetProgress)
    }
    if wasOpen != open {
      (UserDefaults(suiteName: AppGroupConstants.suiteName) ?? .standard).set(open, forKey: "drawer_was_open")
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
    if (!isEnabled || !isHomeSelected) && self.isOpen { self.setOpen(false, animated: true) }
  }

  func attachPanGesture(to hostView: UIView) {
    if let existing = self.attachedPanRecognizer, let previousHost = self.panHostView {
      previousHost.removeGestureRecognizer(existing)
    }
    let coordinator = DrawerPanGesture.Coordinator(
      onChanged: { [weak self] in self?.handlePanChanged($0) },
      onEnded: { [weak self] in self?.handlePanEnded(translation: $0, velocity: $1) },
      onCancelled: { [weak self] in self?.handlePanCancelled() },
      canOpen: { [weak self] in self?.canRecognizePan ?? false },
      isDrawerOpen: { [weak self] in self?.isOpen ?? false }
    )
    let recognizer = DrawerPanGestureRecognizer(target: coordinator, action: #selector(DrawerPanGesture.Coordinator.handlePan(_:)))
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

private extension CatbirdSideDrawerController {
  var canRecognizePan: Bool {
    SideDrawer<EmptyView, EmptyView>.allowsSwipeGesture(
      isEnabled: self.gateIsEnabled, isHomeSelected: self.gateIsHomeSelected, isRootView: self.gateIsHomeAtRoot
    ) || self.isOpen
  }

  var currentProgress: CGFloat {
    let width = self.resolvedDrawerWidth(in: self.viewIfLoaded?.bounds.width ?? 0)
    guard width > 0 else { return self.isOpen ? 1 : 0 }
    return min(max(((self.isOpen ? width : 0) + self.dragState.dragOffset) / width, 0), 1)
  }

  func setupBackdropAndGlass() {
    self.backdropContainerView.backgroundColor = .clear
    self.backdropContainerView.isOpaque = false
    self.view.addSubview(self.backdropContainerView)
    self.backdropContainerView.addSubview(self.progressiveBlurView)
    self.scrimView.isUserInteractionEnabled = false
    self.backdropContainerView.addSubview(self.scrimView)
    self.backdropContainerView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.handleBackdropTap)))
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

  func syncPanGestureState() {
    let canRecognize = SideDrawer<EmptyView, EmptyView>.allowsSwipeGesture(
      isEnabled: self.gateIsEnabled, isHomeSelected: self.gateIsHomeSelected, isRootView: self.gateIsHomeAtRoot
    )
    let shouldEnable = DrawerPanGesture.shouldEnableRecognizer(canRecognize: canRecognize, isOpenState: self.isOpen)
    if let recognizer = self.attachedPanRecognizer, recognizer.isEnabled != shouldEnable { recognizer.isEnabled = shouldEnable }
  }

  func handlePanChanged(_ translation: CGFloat) {
    if !self.isOpen && !self.canRecognizePan { return }
    self.dragState.track(translation: translation, isDrawerOpen: self.isOpen)
    self.applyProgressVisuals(progress: self.currentProgress)
  }

  func handlePanEnded(translation: CGFloat, velocity: CGFloat) {
    let width = self.resolvedDrawerWidth(in: self.view.bounds.width)
    let isRegular = self.traitCollection.horizontalSizeClass == .regular
    let dragThreshold: CGFloat = isRegular ? 0.2 : 0.3
    let velocityThreshold: CGFloat = isRegular ? 150 : 100
    let shouldOpen = self.isOpen
      ? !(translation < -width * dragThreshold || velocity < -velocityThreshold)
      : self.canRecognizePan && (translation > width * dragThreshold || velocity > velocityThreshold)
    self.setOpen(shouldOpen, animated: true)
  }

  func handlePanCancelled() {
    self.dragState.settle()
    CatbirdUIMotion.animate(.enter, animated: true) { self.applyProgressVisuals(progress: self.isOpen ? 1 : 0) }
  }
  @objc func handleBackdropTap() { self.setOpen(false, animated: true) }
  func resolvedDrawerWidth(in totalWidth: CGFloat) -> CGFloat {
    totalWidth.isFinite && totalWidth > 0 ? min(totalWidth * 0.85, 360) : 0
  }

  func layoutDrawer(progress: CGFloat) {
    let bounds = self.view.bounds
    let drawerWidth = self.resolvedDrawerWidth(in: bounds.width)
    self.bridgeState.drawerViewportSize = CGSize(width: drawerWidth, height: bounds.height)
    self.backdropContainerView.frame = bounds
    self.progressiveBlurView.frame = bounds
    self.scrimView.frame = bounds
    let isRTL = self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    let xOffset = isRTL ? (bounds.width - drawerWidth) + drawerWidth * (1 - progress) : -drawerWidth * (1 - progress)
    self.drawerContainerView.frame = CGRect(x: xOffset, y: 0, width: drawerWidth, height: bounds.height)
    self.glassBackgroundController?.view.frame = self.drawerContainerView.bounds
    self.drawerNavigationController.view.frame = self.drawerContainerView.bounds
  }

  func applyProgressVisuals(progress: CGFloat) {
    guard self.isViewLoaded else { return }
    self.layoutDrawer(progress: progress)
    let reduceTransparency = self.shellEnvironment.accessibilityReduceTransparency
      || UIAccessibility.isReduceTransparencyEnabled
    self.progressiveBlurView.isHidden = reduceTransparency
    self.progressiveBlurView.fraction = reduceTransparency ? 0 : self.backdropMetrics.blurFraction(for: progress)
    self.scrimView.backgroundColor = reduceTransparency
      ? UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
      : UIColor(CatbirdSRGBColor.trueBlackBackground.swiftUIColor)
    self.scrimView.alpha = reduceTransparency ? progress * 0.65 : self.backdropMetrics.scrimOpacity(for: progress)
    let interactive = progress > 0.01
    self.backdropContainerView.isUserInteractionEnabled = interactive
    self.drawerContainerView.accessibilityElementsHidden = !interactive
    self.view.accessibilityViewIsModal = self.isOpen
    let chromeAlpha: CGFloat = self.isOpen ? 1 : progress
    self.closeBarButtonItem?.isHidden = !interactive
    self.shortcutToolbarItems.forEach { $0.isHidden = !interactive }
    self.drawerNavigationController.navigationBar.alpha = chromeAlpha
    self.drawerNavigationController.toolbar.alpha = chromeAlpha
  }

  func applyDrawerVisualState() { self.applyProgressVisuals(progress: self.currentProgress) }

  func configureDrawerNavigationChrome() {
    let navAppearance = UINavigationBarAppearance()
    navAppearance.configureWithTransparentBackground()
    let navBar = self.drawerNavigationController.navigationBar
    (navBar.standardAppearance, navBar.scrollEdgeAppearance, navBar.compactAppearance) = (navAppearance, navAppearance, navAppearance)
    let toolbarAppearance = UIToolbarAppearance()
    toolbarAppearance.configureWithTransparentBackground()
    if let toolbar = self.drawerNavigationController.toolbar {
      (toolbar.standardAppearance, toolbar.scrollEdgeAppearance, toolbar.compactAppearance) = (toolbarAppearance, toolbarAppearance, toolbarAppearance)
    }
    self.drawerNavigationController.setToolbarHidden(false, animated: false)
  }

  func buildRootViewController(
    onFeedSelected: @escaping @MainActor (FetchType, String) -> Void,
    onSetOpen: @escaping @MainActor (Bool) -> Void
  ) -> UIViewController {
    let hosting = CatbirdHostingController(
      appState: self.appState, appStateManager: self.appStateManager, sceneContext: self.sceneContext,
      shellEnvironment: self.shellEnvironment, usesTransparentBackground: true,
      rootView: SideDrawerFeedsRootView(appState: self.appState, bridge: self.bridgeState, onFeedSelected: onFeedSelected, onSetOpen: onSetOpen)
    )
    let closeItem = UIBarButtonItem(image: UIImage(systemName: "xmark"), style: .plain, target: self, action: #selector(self.handleCloseTapped))
    closeItem.accessibilityLabel = String(localized: "Close Feeds Menu", comment: "Close feeds drawer")
    self.closeBarButtonItem = closeItem
    let profileItem = self.makeShortcutItem("Profile", image: "person", action: #selector(self.handleProfileShortcutTapped))
    let bookmarksItem = self.makeShortcutItem("Bookmarks", image: "bookmark", action: #selector(self.handleBookmarksShortcutTapped))
    let listsItem = self.makeShortcutItem("Lists & Packs", image: "list.bullet", action: #selector(self.handleListsShortcutTapped))
    self.shortcutToolbarItems = [profileItem, bookmarksItem, listsItem]
    let gated = AgeProtectedContainerViewController(
      operation: .generalContent, appState: self.appState, appStateManager: self.appStateManager,
      sceneContext: self.sceneContext, shellEnvironment: self.shellEnvironment, usesTransparentBackground: true, makeContentController: { hosting }
    )
    gated.navigationItem.rightBarButtonItem = closeItem
    gated.toolbarItems = [profileItem, UIBarButtonItem.flexibleSpace(), bookmarksItem, UIBarButtonItem.flexibleSpace(), listsItem]
    return gated
  }

  func makeShortcutItem(_ title: String, image: String, action: Selector) -> UIBarButtonItem {
    let item = UIBarButtonItem(title: title, image: UIImage(systemName: image), target: self, action: action)
    item.accessibilityLabel = title
    return item
  }

  @objc func handleCloseTapped() { self.setOpen(false, animated: true) }
  @objc func handleProfileShortcutTapped() { self.navigateDrawerShortcut(.profile(self.appState.userDID)) }
  @objc func handleBookmarksShortcutTapped() { self.navigateDrawerShortcut(.bookmarks) }
  @objc func handleListsShortcutTapped() { self.navigateDrawerShortcut(.listManager) }
  func navigateDrawerShortcut(_ destination: NavigationDestination) {
    self.sceneContext.navigationManager.navigate(to: destination, in: 0)
    self.setOpen(false, animated: true)
  }
}
#endif
