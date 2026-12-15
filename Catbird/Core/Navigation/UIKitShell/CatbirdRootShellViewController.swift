#if os(iOS)
  import SwiftData
  import SwiftUI
  import UIKit

  // MARK: - CatbirdRootShellViewController

  /// Single UIKit outer shell controller mounted by `CatbirdMainShellRepresentable`.
  @MainActor
  final class CatbirdRootShellViewController: UIViewController {
    private(set) var appState: AppState
    let appStateManager: AppStateManager
    private(set) var sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment

    let mainTabBarController: CatbirdMainTabBarController
    let inspectorColumnController: CatbirdInspectorColumnController
    let sideDrawerController: CatbirdSideDrawerController
    let modalCoordinator: CatbirdModalCoordinator

    override var tabBarController: UITabBarController? {
      self.mainTabBarController
    }

    var onPrimaryTabSelected: (@MainActor (Int) -> Void)?
    var onModalBlockedChange: (@MainActor (Bool) -> Void)?

    private var isInspectorMounted = false
    private var isInspectorVisible = false
    private var isHomeAtRoot = true
    private var currentPrimaryTabIndex: Int
    private var lastReportedModalBlocked: Bool?
    private var copilotObserver: UIKitStateObserver<SceneNavigationContext>?
    private var traitRegistration: (any UITraitChangeRegistration)?

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      sidebarFeedStore: IPadSidebarFeedStore? = nil,
      initialTabIndex: Int = 0,
      onExternalComposeIntent: (@MainActor (String?) -> Void)? = nil
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.currentPrimaryTabIndex = initialTabIndex

      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        sidebarFeedStore: sidebarFeedStore,
        initialTabIndex: initialTabIndex
      )
      self.mainTabBarController = tabBar

      var closeCopilotProxy: (@MainActor () -> Void)?
      self.inspectorColumnController = CatbirdInspectorColumnController(
        appState: appState, appStateManager: appStateManager,
        sceneContext: sceneContext, shellEnvironment: shellEnvironment,
        initialRequest: sceneContext.copilotRequest,
        onCloseInspector: { closeCopilotProxy?() }
      )

      var feedSelectedProxy: (@MainActor (FetchType, String) -> Void)?
      var drawerOpenChangeProxy: (@MainActor (Bool) -> Void)?
      let drawer = CatbirdSideDrawerController(
        appState: appState, appStateManager: appStateManager,
        sceneContext: sceneContext, shellEnvironment: shellEnvironment,
        selectedFeed: tabBar.feedSelectionState.selectedFeed,
        currentFeedName: tabBar.feedSelectionState.currentFeedName,
        onFeedSelected: { feed, name in feedSelectedProxy?(feed, name) },
        onOpenChange: { isOpen in drawerOpenChangeProxy?(isOpen) }
      )
      self.sideDrawerController = drawer

      weak var weakSelf: CatbirdRootShellViewController?
      self.modalCoordinator = CatbirdModalCoordinator(
        hostViewController: tabBar, appState: appState, appStateManager: appStateManager,
        sceneContext: sceneContext, environment: shellEnvironment,
        usesInspectorForCopilot: { weakSelf?.usesInspectorForCopilot ?? false },
        activeFABZoomSource: { weakSelf?.activeFABZoomSourceView }
      )
      self.modalCoordinator.onExternalComposeIntent = onExternalComposeIntent

      super.init(nibName: nil, bundle: nil)

      weakSelf = self
      closeCopilotProxy = { [weak self] in self?.sceneContext.copilotRequest = nil }
      feedSelectedProxy = { [weak self] feed, name in self?.mainTabBarController.selectFeedFromDrawer(feed, name: name)
      }
      drawerOpenChangeProxy = { [weak self] isOpen in self?.mainTabBarController.setDrawerOpenState(isOpen) }
      self.wireTabBarCallbacks()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.copilotObserver?.stopObserving()
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
      guard CopilotAvailability.isAvailable,
        !self.appState.userDID.isEmpty,
        self.appState.ageAccess.allows(.generalContent)
      else { return super.keyCommands }
      let askCommand = UIKeyCommand(
        title: String(localized: "Ask Catbird", comment: "Keyboard shortcut command to toggle Ask Catbird."),
        action: #selector(self.handleAskCatbirdKeyCommand),
        input: "k",
        modifierFlags: .command
      )
      return (super.keyCommands ?? []) + [askCommand]
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))

      self.addChild(self.mainTabBarController)
      self.mainTabBarController.view.translatesAutoresizingMaskIntoConstraints = true
      self.view.addSubview(self.mainTabBarController.view)
      self.mainTabBarController.didMove(toParent: self)

      self.addChild(self.sideDrawerController)
      self.sideDrawerController.view.translatesAutoresizingMaskIntoConstraints = true
      self.view.addSubview(self.sideDrawerController.view)
      self.sideDrawerController.didMove(toParent: self)
      self.sideDrawerController.attachPanGesture(to: self.view)

      self.traitRegistration = self.registerForTraitChanges(
        [UITraitHorizontalSizeClass.self]
      ) { (controller: Self, _) in
        controller.syncDrawerGestureGate()
        controller.reconcileInspectorLayout(animated: true)
      }

      self.startObservingCopilot()
      self.syncDrawerGestureGate()
      self.reconcileInspectorLayout(animated: false)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.reconcileInspectorLayout(animated: false)
      let drawerView = self.sideDrawerController.view
      if drawerView?.frame != self.view.bounds { drawerView?.frame = self.view.bounds }
    }

    var usesInspectorForCopilot: Bool {
      guard self.isViewLoaded else { return false }
      return CatbirdInspectorColumnController.usesInspector(
        horizontalSizeClass: self.traitCollection.horizontalSizeClass,
        fullShellWidth: self.view.bounds.width
      )
    }

    var activeFABZoomSourceView: UIView? {
      guard
        let selectedViewController = self.mainTabBarController.selectedTab?.viewController
          ?? self.mainTabBarController.selectedViewController
      else {
        return nil
      }
      let topController: UIViewController?
      if let split = selectedViewController as? CatbirdAdaptiveSplitController {
        topController = split.primaryNavigationController.topViewController
      } else if let nav = selectedViewController as? UINavigationController {
        topController = nav.topViewController
      } else {
        topController = selectedViewController
      }
      let unwrapped =
        (topController as? AgeProtectedContainerViewController)?.unwrappedContentController ?? topController
      return (unwrapped as? CatbirdShellChildController)?.fabZoomSourceView
    }

    func selectPrimaryTab(index: Int) {
      self.currentPrimaryTabIndex = index
      self.mainTabBarController.selectPrimaryTab(index: index)
      self.syncDrawerGestureGate()
    }

    func updateAccount(appState newAppState: AppState, sceneContext newSceneContext: SceneNavigationContext) {
      self.copilotObserver?.stopObserving()
      self.appState = newAppState
      self.sceneContext = newSceneContext

      self.modalCoordinator.updateAccount(appState: newAppState, sceneContext: newSceneContext)
      self.inspectorColumnController.updateAccount(appState: newAppState, sceneContext: newSceneContext)
      self.mainTabBarController.applyAccountSwitch(appState: newAppState, sceneContext: newSceneContext)
      self.currentPrimaryTabIndex = self.mainTabBarController.currentPrimaryTabIndex
      self.isHomeAtRoot = self.mainTabBarController.feedSelectionState.isRootView

      self.startObservingCopilot()
      self.syncDrawerGestureGate()
      self.reconcileInspectorLayout(animated: false)
    }
  }

  extension CatbirdRootShellViewController {
    fileprivate func wireTabBarCallbacks() {
      self.mainTabBarController.sideDrawerController = self.sideDrawerController
      self.mainTabBarController.onPrimaryTabSelected = { [weak self] index in
        guard let self else { return }
        self.currentPrimaryTabIndex = index
        self.syncDrawerGestureGate()
        self.onPrimaryTabSelected?(index)
      }
      self.mainTabBarController.onHomeIsRootChanged = { [weak self] isRoot in
        guard let self else { return }
        self.isHomeAtRoot = isRoot
        self.syncDrawerGestureGate()
      }
      self.mainTabBarController.onDrawerOpenRequested = { [weak self] open in
        self?.sideDrawerController.setOpen(open, animated: true)
      }
    }

    @objc fileprivate func handleAskCatbirdKeyCommand() {
      guard CopilotAvailability.isAvailable,
        !self.appState.userDID.isEmpty,
        self.appState.ageAccess.allows(.generalContent)
      else { return }
      if self.sceneContext.copilotRequest != nil {
        self.sceneContext.copilotRequest = nil
      } else {
        self.sceneContext.presentCopilot(context: .general)
      }
    }

    fileprivate func startObservingCopilot() {
      self.copilotObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { _ = $0.copilotRequest?.id },
        onChange: { [weak self] _ in self?.reconcileInspectorLayout(animated: true) }
      )
    }

    fileprivate func syncDrawerGestureGate() {
      let isRegular = self.traitCollection.horizontalSizeClass == .regular
      self.sideDrawerController.updateGestureGate(
        isEnabled: !isRegular,
        isHomeSelected: self.currentPrimaryTabIndex == 0,
        isHomeAtRoot: self.isHomeAtRoot
      )
    }

    fileprivate func reconcileInspectorLayout(animated: Bool) {
      guard self.isViewLoaded else { return }
      let bounds = self.view.bounds
      let request = self.sceneContext.copilotRequest
      let usesInspector = self.usesInspectorForCopilot
      let shouldShowInspector = usesInspector && request != nil

      self.syncCopilotRequestTargets(request: request, usesInspector: usesInspector)
      let wasVisible = self.isInspectorVisible
      self.isInspectorVisible = shouldShowInspector
      let canAnimate = animated && self.viewIfLoaded?.window != nil

      if shouldShowInspector {
        self.showInspectorLayout(in: bounds, animated: canAnimate, wasVisible: wasVisible)
      } else if self.isInspectorMounted {
        self.hideInspectorLayout(in: bounds, animated: canAnimate, wasVisible: wasVisible)
      } else if self.mainTabBarController.view.frame != bounds {
        self.mainTabBarController.view.frame = bounds
      }
      let blocked = self.modalCoordinator.isBlockedByOtherModal
      if self.lastReportedModalBlocked != blocked {
        self.lastReportedModalBlocked = blocked
        if let callback = self.onModalBlockedChange { Task { @MainActor in callback(blocked) } }
      }
    }

    fileprivate func syncCopilotRequestTargets(request: SceneCopilotRequest?, usesInspector: Bool) {
      if usesInspector, let request {
        self.modalCoordinator.dismissCompactCopilotIfNeeded()
        self.inspectorColumnController.update(request: request)
      } else {
        self.inspectorColumnController.update(request: nil)
        if let request, !usesInspector, self.modalCoordinator.activeCopilotController == nil {
          self.modalCoordinator.presentCompactCopilot(request)
        }
      }
    }

    fileprivate func showInspectorLayout(in bounds: CGRect, animated: Bool, wasVisible: Bool) {
      let inspectorWidth = min(self.inspectorColumnController.columnWidth, max(0, bounds.width))
      let mainWidth = max(0, bounds.width - inspectorWidth)
      let isRTL = self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let mainFrame = CGRect(x: isRTL ? inspectorWidth : 0, y: 0, width: mainWidth, height: bounds.height)
      let inspectorFrame = CGRect(
        x: isRTL ? 0 : mainWidth, y: 0,
        width: self.inspectorColumnController.columnWidth, height: bounds.height
      )
      let isNewlyMounted = !self.isInspectorMounted
      if isNewlyMounted {
        self.mountInspectorColumn()
        if animated {
          let offscreenX = isRTL ? -self.inspectorColumnController.columnWidth : bounds.width
          self.inspectorColumnController.view.frame = CGRect(
            x: offscreenX, y: 0, width: self.inspectorColumnController.columnWidth, height: bounds.height
          )
        }
      }
      CatbirdUIMotion.animate(.enter, animated: animated && (isNewlyMounted || !wasVisible)) {
        self.mainTabBarController.view.frame = mainFrame
        self.inspectorColumnController.view.frame = inspectorFrame
      }
    }

    fileprivate func hideInspectorLayout(in bounds: CGRect, animated: Bool, wasVisible: Bool) {
      let isRTL = self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let offscreenX = isRTL ? -self.inspectorColumnController.columnWidth : bounds.width
      CatbirdUIMotion.animate(
        .exit,
        animated: animated && wasVisible,
        changes: {
          self.mainTabBarController.view.frame = bounds
          self.inspectorColumnController.view.frame = CGRect(
            x: offscreenX, y: 0, width: self.inspectorColumnController.columnWidth, height: bounds.height
          )
        },
        completion: { [weak self] in
          guard let self, !self.isInspectorVisible else { return }
          self.unmountInspectorColumn()
        }
      )
    }

    fileprivate func mountInspectorColumn() {
      guard !self.isInspectorMounted else { return }
      self.isInspectorMounted = true
      self.addChild(self.inspectorColumnController)
      self.inspectorColumnController.view.translatesAutoresizingMaskIntoConstraints = true
      self.view.insertSubview(self.inspectorColumnController.view, belowSubview: self.sideDrawerController.view)
      self.inspectorColumnController.didMove(toParent: self)
    }

    fileprivate func unmountInspectorColumn() {
      guard self.isInspectorMounted else { return }
      self.isInspectorMounted = false
      if self.inspectorColumnController.parent === self {
        self.inspectorColumnController.willMove(toParent: nil)
        self.inspectorColumnController.view.removeFromSuperview()
        self.inspectorColumnController.removeFromParent()
      }
    }
  }

  // MARK: - CatbirdMainShellRepresentable

  /// Single outer SwiftUI -> UIKit boundary for iOS `ContentView`.
  struct CatbirdMainShellRepresentable: UIViewControllerRepresentable {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace

    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let composeOverlayActions: MainComposeOverlayActions
    @Binding var selectedTab: Int
    var onShellReady: (@MainActor (CatbirdRootShellViewController) -> Void)?
    var onExternalComposeIntent: (@MainActor (String?) -> Void)?
    var onModalBlockedChange: (@MainActor (Bool) -> Void)?

    func makeUIViewController(context: Context) -> CatbirdRootShellViewController {
      let shellEnv = CatbirdShellEnvironment()
      shellEnv.update(
        from: context.environment, modelContext: self.modelContext, composeOverlayActions: self.composeOverlayActions,
        scenePhase: self.scenePhase, platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      let controller = CatbirdRootShellViewController(
        appState: self.appState, appStateManager: self.appStateManager,
        sceneContext: self.sceneContext, shellEnvironment: shellEnv,
        initialTabIndex: self.selectedTab, onExternalComposeIntent: self.onExternalComposeIntent
      )
      let selectedTabBinding = self.$selectedTab
      controller.onPrimaryTabSelected = { (newIndex: Int) in
        guard selectedTabBinding.wrappedValue != newIndex else { return }
        Task { @MainActor in
          if selectedTabBinding.wrappedValue != newIndex { selectedTabBinding.wrappedValue = newIndex }
        }
      }
      controller.onModalBlockedChange = self.onModalBlockedChange
      let readyCallback = self.onShellReady
      Task { @MainActor in readyCallback?(controller) }
      return controller
    }

    func updateUIViewController(_ uiViewController: CatbirdRootShellViewController, context: Context) {
      uiViewController.shellEnvironment.update(
        from: context.environment, modelContext: self.modelContext, composeOverlayActions: self.composeOverlayActions,
        scenePhase: self.scenePhase, platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      uiViewController.modalCoordinator.onExternalComposeIntent = self.onExternalComposeIntent
      uiViewController.onModalBlockedChange = self.onModalBlockedChange
      let accountChanged =
        uiViewController.appState !== self.appState || uiViewController.sceneContext !== self.sceneContext
        || uiViewController.mainTabBarController.trackedUserDID != self.appState.userDID
      if accountChanged { uiViewController.updateAccount(appState: self.appState, sceneContext: self.sceneContext) }
      if uiViewController.mainTabBarController.currentPrimaryTabIndex != self.selectedTab {
        uiViewController.selectPrimaryTab(index: self.selectedTab)
      }
    }
  }
#endif
