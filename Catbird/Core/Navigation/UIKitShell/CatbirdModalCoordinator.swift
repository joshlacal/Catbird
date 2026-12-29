#if os(iOS)
  import SwiftUI
  import UIKit

  @MainActor
  final class CatbirdModalContainerController: UIViewController {
    private let child: UIViewController
    var onDismissed: (() -> Void)?
    private var didNotifyDismissal = false

    init(child: UIViewController, onDismissed: (() -> Void)? = nil) {
      self.child = child
      self.onDismissed = onDismissed
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override var childForStatusBarStyle: UIViewController? { self.child }
    override var childForStatusBarHidden: UIViewController? { self.child }
    override var childForHomeIndicatorAutoHidden: UIViewController? { self.child }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.backgroundColor = .clear
      self.addChild(self.child)
      self.child.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(self.child.view)
      NSLayoutConstraint.activate([
        self.child.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        self.child.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        self.child.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        self.child.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      self.child.didMove(toParent: self)
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      let isDismissed = self.isBeingDismissed || self.presentingViewController == nil
      if isDismissed && !self.didNotifyDismissal {
        self.didNotifyDismissal = true
        self.onDismissed?()
      }
    }
  }

  /// Unified iOS scene modal owner replacing scattered SwiftUI `.sheet` / `.fullScreenCover`
  /// modifiers in `SceneNavigationHost` and `MainContentView`.
  @MainActor
  final class CatbirdModalCoordinator: NSObject, UIAdaptivePresentationControllerDelegate {
    private weak var hostViewController: UIViewController?
    var appState: AppState
    let appStateManager: AppStateManager
    var sceneContext: SceneNavigationContext
    let environment: CatbirdShellEnvironment
    private let usesInspectorForCopilot: @MainActor () -> Bool
    let activeFABZoomSource: @MainActor () -> UIView?

    var cameraCapabilities: CameraCaptureCapabilities = .live
    var onExternalComposeIntent: (@MainActor (String?) -> Void)?
    var onModalBlockedChange: (@MainActor (Bool) -> Void)? {
      didSet {
        if self.onModalBlockedChange != nil {
          self.notifyModalBlockedIfNeeded()
        }
      }
    }

    weak var activeComposerController: UIViewController?
    weak var activeSettingsController: UIViewController?
    weak var activeAccountSwitcherController: UIViewController?
    weak var activeCopilotController: UIViewController?
    weak var activeDraftsController: UIViewController? {
      didSet { self.notifyModalBlockedIfNeeded() }
    }
    weak var activeCameraController: UIViewController? {
      didSet { self.notifyModalBlockedIfNeeded() }
    }
    weak var activeNewConversationController: UIViewController? {
      didSet { self.notifyModalBlockedIfNeeded() }
    }
    weak var activeExternalIntentController: UIViewController? {
      didSet { self.notifyModalBlockedIfNeeded() }
    }

    var presentedComposerRequestID: UUID?
    var presentedSettingsRequestID: UUID?
    var presentedCopilotRequestID: UUID?
    var presentedExternalIntent: ExternalURLIntent?
    let recordInspector = CatbirdRecordInspectorModalState()

    private var lastReportedModalBlocked = false
    private var wasAppLockWithholdingContent = false

    private var composerObserver: UIKitStateObserver<SceneNavigationContext>?
    private var settingsObserver: UIKitStateObserver<SceneNavigationContext>?
    private var switcherObserver: UIKitStateObserver<SceneNavigationContext>?
    private var copilotObserver: UIKitStateObserver<SceneNavigationContext>?
    private var intentObserver: UIKitStateObserver<ExternalURLIntentPresenter>?
    private var appLockObserver: UIKitStateObserver<AppLockCoordinator>?
    private var lifecycleObserver: UIKitStateObserver<AppStateManager>?

    init(
      hostViewController: UIViewController,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      environment: CatbirdShellEnvironment,
      usesInspectorForCopilot: @escaping @MainActor () -> Bool = { false },
      activeFABZoomSource: @escaping @MainActor () -> UIView? = { nil },
      onModalBlockedChange: (@MainActor (Bool) -> Void)? = nil
    ) {
      self.hostViewController = hostViewController
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.environment = environment
      self.usesInspectorForCopilot = usesInspectorForCopilot
      self.activeFABZoomSource = activeFABZoomSource
      self.onModalBlockedChange = onModalBlockedChange
      super.init()
      self.startObserving()
      self.reconcilePendingModals()
    }

    isolated deinit {
      self.stopObserving()
    }

    var isBlockedByOtherModal: Bool {
      self.activeDraftsController != nil
        || self.activeCameraController != nil
        || self.activeNewConversationController != nil
        || self.activeExternalIntentController != nil
        || self.sceneContext.isAccountSwitcherPresented
    }

    var isAppLockWithholdingContent: Bool {
      self.appStateManager.appLock.shouldWithholdContent(for: self.appStateManager.lifecycle)
    }

    var isHostAttachedToWindow: Bool {
      self.hostViewController?.viewIfLoaded?.window != nil
    }

    var canPresentModals: Bool {
      !self.sceneContext.isInvalidated && !self.isAppLockWithholdingContent && self.isHostAttachedToWindow
    }

    func notifyModalBlockedIfNeeded() {
      guard let handler = self.onModalBlockedChange else { return }
      let blocked = self.isBlockedByOtherModal
      guard self.lastReportedModalBlocked != blocked else { return }
      self.lastReportedModalBlocked = blocked
      handler(blocked)
    }

    func reconcilePendingModals() {
      guard self.canPresentModals else { return }
      self.reconcileComposerRequest(self.sceneContext.postComposerRequest)
      self.reconcileSettingsRequest(self.sceneContext.settingsRequest)
      self.reconcileAccountSwitcher(showing: self.sceneContext.showingAccountSwitcher)
      self.reconcileCopilotRequest(self.sceneContext.copilotRequest)
      self.reconcileRecordInspector()
      self.reconcileExternalIntent(self.sceneContext.urlHandler.externalIntentPresenter.activeIntent)
    }

    /// Where a composer grows from and shrinks back to: the button that asked for it, or else the page's own.
    func composerZoomSource(for requestID: UUID) -> (@MainActor () -> UIView?)? {
      let bridge = SceneComposerPresentationBridge.shared
      guard bridge.usesZoomTransition(for: requestID) else { return nil }
      guard let anchor = bridge.zoomAnchor(for: requestID) else { return self.activeFABZoomSource }
      return { anchor.view }
    }

    func teardownForDismantle() {
      self.stopObserving()
      self.sceneContext.postComposerRequest = nil
      self.sceneContext.settingsRequest = nil
      self.sceneContext.showingAccountSwitcher = false
      self.sceneContext.copilotRequest = nil
      self.sceneContext.recordInspectorRequest = nil
      self.sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
      self.dismissAllModals(animated: false)
      self.notifyModalBlockedIfNeeded()
    }

    func updateAccount(appState: AppState, sceneContext: SceneNavigationContext) {
      self.stopObserving()
      self.dismissAllModals(animated: false)
      self.appState = appState
      self.sceneContext = sceneContext
      self.startObserving()
      self.reconcilePendingModals()
      self.notifyModalBlockedIfNeeded()
    }

    func startObserving() {
      self.wasAppLockWithholdingContent = self.isAppLockWithholdingContent
      self.composerObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { _ = $0.postComposerRequest?.id },
        onChange: { [weak self] in self?.reconcileComposerRequest($0.postComposerRequest) }
      )
      self.settingsObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { _ = $0.settingsRequest?.id },
        onChange: { [weak self] in self?.reconcileSettingsRequest($0.settingsRequest) }
      )
      self.switcherObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: {
          _ = $0.showingAccountSwitcher
          _ = $0.isAccountSwitcherPresented
        },
        onChange: { [weak self] context in
          guard let self else { return }
          self.reconcileAccountSwitcher(showing: context.showingAccountSwitcher)
          self.notifyModalBlockedIfNeeded()
        }
      )
      self.copilotObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { _ = $0.copilotRequest?.id },
        onChange: { [weak self] in self?.reconcileCopilotRequest($0.copilotRequest) }
      )
      self.startObservingRecordInspector()
      self.intentObserver = UIKitStateObserver(
        observing: self.sceneContext.urlHandler.externalIntentPresenter,
        tracking: { _ = $0.activeIntent },
        onChange: { [weak self] in self?.reconcileExternalIntent($0.activeIntent) }
      )
      self.appLockObserver = UIKitStateObserver(
        observing: self.appStateManager.appLock,
        tracking: {
          _ = $0.isEnabled
          _ = $0.isLocked
        },
        onChange: { [weak self] _ in self?.handleAppLockStateChanged() }
      )
      self.lifecycleObserver = UIKitStateObserver(
        observing: self.appStateManager,
        tracking: { _ = $0.lifecycle },
        onChange: { [weak self] _ in self?.handleAppLockStateChanged() }
      )
    }

    func stopObserving() {
      self.composerObserver?.stopObserving()
      self.settingsObserver?.stopObserving()
      self.switcherObserver?.stopObserving()
      self.copilotObserver?.stopObserving()
      self.recordInspector.stopObserving()
      self.intentObserver?.stopObserving()
      self.appLockObserver?.stopObserving()
      self.lifecycleObserver?.stopObserving()
      self.composerObserver = nil
      self.settingsObserver = nil
      self.switcherObserver = nil
      self.copilotObserver = nil
      self.intentObserver = nil
      self.appLockObserver = nil
      self.lifecycleObserver = nil
    }
  }

  extension CatbirdModalCoordinator {
    func dismissCompactCopilotIfNeeded() {
      guard let copilot = self.activeCopilotController else { return }
      self.activeCopilotController = nil
      self.presentedCopilotRequestID = nil
      if copilot.presentingViewController != nil {
        copilot.dismiss(animated: self.shouldAnimate(from: copilot))
      }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      let dismissed = presentationController.presentedViewController
      if dismissed === self.activeComposerController {
        self.handleComposerDismissed(container: dismissed, requestID: self.presentedComposerRequestID)
      } else if dismissed === self.activeSettingsController {
        self.handleSettingsDismissed(container: dismissed, requestID: self.presentedSettingsRequestID)
      } else if dismissed === self.activeAccountSwitcherController {
        self.handleAccountSwitcherDismissed(container: dismissed)
      } else if dismissed === self.activeCopilotController {
        self.handleCopilotDismissed(container: dismissed, requestID: self.presentedCopilotRequestID)
      } else if dismissed === self.activeDraftsController {
        self.activeDraftsController = nil
      } else if dismissed === self.activeCameraController {
        self.activeCameraController = nil
      } else if dismissed === self.activeNewConversationController {
        self.activeNewConversationController = nil
      } else if dismissed === self.activeExternalIntentController {
        self.handleExternalIntentDismissed(container: dismissed)
      }
    }

    func isActive(_ controller: UIViewController?) -> Bool {
      guard let controller else { return false }
      return controller.presentingViewController != nil || controller.isBeingPresented
    }

    func topMostPresenter() -> UIViewController? {
      guard let root = self.hostViewController, root.viewIfLoaded?.window != nil else { return nil }
      var current = root
      while let presented = current.presentedViewController, !presented.isBeingDismissed {
        current = presented
      }
      return current
    }

    func shouldAnimate(from presenter: UIViewController) -> Bool {
      presenter.viewIfLoaded?.window != nil && !CatbirdUIMotion.isReduceMotionEnabled
    }

    fileprivate func reconcileComposerRequest(_ request: ScenePostComposerRequest?) {
      if let request {
        if self.presentedComposerRequestID != request.id { self.presentPostComposer(request) }
      } else if let active = self.activeComposerController {
        let oldID = self.presentedComposerRequestID
        self.activeComposerController = nil
        self.presentedComposerRequestID = nil
        if let oldID { SceneComposerPresentationBridge.shared.clear(requestID: oldID) }
        if active.presentingViewController != nil && !active.isBeingDismissed {
          active.dismiss(animated: self.shouldAnimate(from: active))
        }
      }
    }

    fileprivate func reconcileSettingsRequest(_ request: SceneSettingsRequest?) {
      if let request {
        if self.presentedSettingsRequestID != request.id { self.presentSettings(request) }
      } else if let active = self.activeSettingsController {
        self.activeSettingsController = nil
        self.presentedSettingsRequestID = nil
        if active.presentingViewController != nil { active.dismiss(animated: self.shouldAnimate(from: active)) }
      }
    }

    fileprivate func reconcileAccountSwitcher(showing: Bool) {
      if showing {
        if self.activeAccountSwitcherController == nil { self.presentAccountSwitcher() }
      } else if let active = self.activeAccountSwitcherController {
        self.activeAccountSwitcherController = nil
        if active.presentingViewController != nil { active.dismiss(animated: self.shouldAnimate(from: active)) }
      }
    }

    fileprivate func reconcileCopilotRequest(_ request: SceneCopilotRequest?) {
      guard !self.usesInspectorForCopilot() else {
        self.dismissCompactCopilotIfNeeded()
        return
      }
      if let request {
        if self.presentedCopilotRequestID != request.id { self.presentCompactCopilot(request) }
      } else {
        self.dismissCompactCopilotIfNeeded()
      }
    }

    fileprivate func reconcileExternalIntent(_ intent: ExternalURLIntent?) {
      guard let intent else { return }
      self.presentExternalIntent(intent)
    }

    fileprivate func handleAppLockStateChanged() {
      let isWithholding = self.isAppLockWithholdingContent
      let wasWithholding = self.wasAppLockWithholdingContent
      self.wasAppLockWithholdingContent = isWithholding
      if wasWithholding && !isWithholding {
        self.reconcilePendingModals()
      }
    }

    fileprivate func dismissAllModals(animated: Bool) {
      if let oldID = self.presentedComposerRequestID { SceneComposerPresentationBridge.shared.clear(requestID: oldID) }
      self.activeComposerController = nil
      self.activeSettingsController = nil
      self.activeAccountSwitcherController = nil
      self.activeCopilotController = nil
      self.activeDraftsController = nil
      self.activeCameraController = nil
      self.activeNewConversationController = nil
      self.activeExternalIntentController = nil
      self.presentedComposerRequestID = nil
      self.presentedSettingsRequestID = nil
      self.presentedCopilotRequestID = nil
      self.presentedExternalIntent = nil
      self.recordInspector.reset()
      if let host = self.hostViewController, host.presentedViewController != nil {
        host.dismiss(animated: animated)
      }
    }
  }
#endif
