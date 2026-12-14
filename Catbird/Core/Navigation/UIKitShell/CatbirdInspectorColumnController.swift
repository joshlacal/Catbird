#if os(iOS)
  import SwiftUI
  import UIKit

  /// Trailing Ask Catbird column for wide iPadOS scenes (`horizontalSizeClass == .regular` and
  /// full shell width >= 800pt). Evaluates inspector eligibility strictly against full shell width
  /// so opening the 380pt column never bounces back into a modal sheet.
  @MainActor
  final class CatbirdInspectorColumnController: UIViewController {
    static let minWidth: CGFloat = 340
    static let idealWidth: CGFloat = 380
    static let maxWidth: CGFloat = 480

    let separatorView = UIView()
    private(set) var columnWidth: CGFloat
    private(set) var currentRequest: SceneCopilotRequest?

    private var appState: AppState
    private let appStateManager: AppStateManager
    private var sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let onCloseInspector: @MainActor () -> Void

    private var hostedController: UIViewController?
    private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var traitRegistration: (any UITraitChangeRegistration)?

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      initialRequest: SceneCopilotRequest? = nil,
      columnWidth: CGFloat = CatbirdInspectorColumnController.idealWidth,
      onCloseInspector: @escaping @MainActor () -> Void
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.currentRequest = initialRequest
      self.columnWidth = Self.clampedWidth(columnWidth)
      self.onCloseInspector = onCloseInspector
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.themeObserver?.stopObserving()
    }

    static func clampedWidth(_ width: CGFloat) -> CGFloat {
      guard width.isFinite else { return Self.idealWidth }
      return min(max(width, Self.minWidth), Self.maxWidth)
    }

    static func usesInspector(
      horizontalSizeClass: UIUserInterfaceSizeClass,
      fullShellWidth: CGFloat
    ) -> Bool {
      horizontalSizeClass == .regular
        && fullShellWidth.isFinite
        && fullShellWidth >= AdaptiveDetailLayout.minimumSplitWidth
    }

    override func viewDidLoad() {
      super.viewDidLoad()

      self.applyThemeSurface(self.shellEnvironment.catbirdTheme)
      self.separatorView.isAccessibilityElement = false
      self.view.addSubview(self.separatorView)
      self.updateSeparatorAppearance()

      self.traitRegistration = self.registerForTraitChanges(
        [UITraitDisplayScale.self, UITraitAccessibilityContrast.self]
      ) { (controller: Self, _) in
        controller.updateSeparatorAppearance()
        controller.view.setNeedsLayout()
      }

      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = environment.catbirdTheme
        },
        onChange: { [weak self] environment in
          self?.applyThemeSurface(environment.catbirdTheme)
          self?.updateSeparatorAppearance()
        }
      )

      if let initialRequest = self.currentRequest {
        self.mountHostedController(for: initialRequest)
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let bounds = self.view.bounds
      let thickness = self.hairlineThickness
      let isRTL = self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft

      let separatorX = isRTL ? max(0, bounds.width - thickness) : 0
      let contentX = isRTL ? 0 : thickness
      let contentWidth = max(0, bounds.width - thickness)

      self.separatorView.frame = CGRect(
        x: separatorX,
        y: 0,
        width: thickness,
        height: bounds.height
      )
      self.hostedController?.view.frame = CGRect(
        x: contentX,
        y: 0,
        width: contentWidth,
        height: bounds.height
      )
    }

    func update(request: SceneCopilotRequest?) {
      let previousID = self.currentRequest?.id
      self.currentRequest = request
      guard self.isViewLoaded else { return }

      guard let request else {
        self.removeHostedController()
        return
      }
      if previousID != request.id || self.hostedController == nil {
        self.mountHostedController(for: request)
      }
    }

    func updateWidth(_ width: CGFloat) {
      let clamped = Self.clampedWidth(width)
      guard self.columnWidth != clamped else { return }
      self.columnWidth = clamped
      self.view.setNeedsLayout()
    }

    func triggerClose() {
      self.onCloseInspector()
    }

    func updateAccount(appState: AppState, sceneContext: SceneNavigationContext) {
      self.appState = appState
      self.sceneContext = sceneContext
      if let request = self.currentRequest, self.isViewLoaded {
        self.mountHostedController(for: request)
      }
    }

    // MARK: - Helpers

    private func mountHostedController(for request: SceneCopilotRequest) {
      self.removeHostedController()

      let capturedAppState = self.appState
      let rootView = PlatformAgeProtectedContent(operation: .generalContent) {
        CatbirdCopilotSheet(
          requestID: request.id,
          context: request.context,
          contextPreview: request.contextPreview,
          offeredContext: request.offeredContext,
          initialPrompt: request.initialPrompt,
          autoSend: request.autoSend,
          seedTurns: request.seedTurns,
          isInspector: true,
          onCloseInspector: { [weak self] in
            self?.triggerClose()
          },
          imageModerationSource: request.imageModerationSource,
          onConfirmedAction: request.onConfirmedAction,
          onDedicatedAction: request.onDedicatedAction
        )
        .toastContainer(using: capturedAppState.toastManager)
      }

      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      self.hostedController = hosting
      self.addChild(hosting)
      hosting.view.translatesAutoresizingMaskIntoConstraints = true
      self.view.addSubview(hosting.view)
      hosting.didMove(toParent: self)
      self.view.setNeedsLayout()
    }

    private func removeHostedController() {
      guard let existing = self.hostedController else { return }
      existing.willMove(toParent: nil)
      existing.view.removeFromSuperview()
      existing.removeFromParent()
      self.hostedController = nil
    }

    private var isHighContrast: Bool {
      self.shellEnvironment.catbirdTheme.isHighContrast
        || self.traitCollection.accessibilityContrast == .high
    }

    private var hairlineThickness: CGFloat {
      if self.isHighContrast {
        return 1
      }
      return 1 / max(self.traitCollection.displayScale, 1)
    }

    private func applyThemeSurface(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }

    private func updateSeparatorAppearance() {
      let theme = self.shellEnvironment.catbirdTheme
      self.separatorView.backgroundColor = UIColor(
        theme.border(self.isHighContrast ? .prominent : .subtle)
      )
    }
  }
#endif
