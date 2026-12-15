#if os(iOS)
  import SwiftData
  import SwiftUI
  import UIKit

  // MARK: - Shell Child Protocol & UIViewController Helpers

  /// Implemented by direct UIKit view controllers hosted inside `AgeProtectedContainerViewController`
  /// or `CatbirdNavigationController` to customize the outer shell's `UINavigationItem` and expose
  /// an optional FAB zoom transition source view.
  @MainActor
  protocol CatbirdShellChildController: AnyObject {
    var fabZoomSourceView: UIView? { get }
    func configureShellNavigationItem(_ navigationItem: UINavigationItem)
  }

  extension CatbirdShellChildController {
    var fabZoomSourceView: UIView? { nil }
  }

  extension UIViewController {
    /// Returns the `UINavigationItem` owned by an enclosing `AgeProtectedContainerViewController`
    /// when hosted inside one, or `self.navigationItem` when pushed directly.
    var shellNavigationItem: UINavigationItem {
      (self.parent as? AgeProtectedContainerViewController)?.navigationItem ?? self.navigationItem
    }

    /// Registers `scrollView` on `self` and forwards it to any enclosing
    /// `AgeProtectedContainerViewController` so `UINavigationController` / `UITabBarController`
    /// scroll-edge effects track the underlying scroll view.
    func setShellContentScrollView(
      _ scrollView: UIScrollView?,
      for edges: NSDirectionalRectEdge = .all
    ) {
      self.setContentScrollView(scrollView, for: edges)
      if let container = self.parent as? AgeProtectedContainerViewController {
        container.setContentScrollView(scrollView, for: edges)
      }
    }
  }

  // MARK: - Leaf Root Wrapper

  /// Injects the live `CatbirdShellEnvironment` and scene/account dependencies into
  /// a leaf `CatbirdHostingController` so theme, font, Dynamic Type, and accessibility updates
  /// propagate reactively without recreating the hosting controller.
  struct CatbirdLeafRootView<Content: View>: View {
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let content: Content

    private var resolvedFontManager: FontManager {
      if self.shellEnvironment.fontManager !== FontManager.environmentDefault {
        return self.shellEnvironment.fontManager
      }
      return self.appState.fontManager
    }

    private var resolvedTheme: CatbirdThemeColors {
      let policy = self.appState.appSettings.accessibilityPolicy
      let effectiveScheme = self.appState.themeManager.effectiveColorScheme(
        for: self.shellEnvironment.colorScheme
      )
      let effectiveContrast = policy.effectiveColorSchemeContrast(
        systemContrast: self.shellEnvironment.colorSchemeContrast
      )
      return self.appState.themeManager.resolvedTheme(
        for: effectiveScheme,
        contrast: effectiveContrast
      )
    }

    var body: some View {
      self.content
        .environment(\.colorScheme, self.shellEnvironment.colorScheme)
        .environment(\.legibilityWeight, self.shellEnvironment.legibilityWeight)
        .environment(\.dynamicTypeSize, self.shellEnvironment.dynamicTypeSize)
        .environment(\.displayScale, self.shellEnvironment.displayScale)
        .environment(\.scenePhase, self.shellEnvironment.scenePhase)
        .environment(\.platformAgePresenter, self.shellEnvironment.platformAgePresenter)
        .environment(\.composerTransitionNamespace, self.shellEnvironment.composerTransitionNamespace)
        .applyAppStateEnvironment(self.appState)
        .environment(\.catbirdTheme, self.resolvedTheme)
        .environment(\.fontManager, self.resolvedFontManager)
        .environment(self.appStateManager)
        .environment(self.sceneContext)
        .environment(\.mainComposeOverlayActions, self.shellEnvironment.composeOverlayActions)
        .modifier(OptionalModelContextModifier(modelContext: self.shellEnvironment.modelContext))
    }
  }

  private struct OptionalModelContextModifier: ViewModifier {
    let modelContext: ModelContext?

    @ViewBuilder
    func body(content: Content) -> some View {
      if let modelContext {
        content.environment(\.modelContext, modelContext)
      } else {
        content
      }
    }
  }

  // MARK: - CatbirdHostingController

  /// Leaf `UIHostingController` for pure SwiftUI screens inside the UIKit navigation shell.
  /// Preserves default `safeAreaRegions = .all` so SwiftUI `List`/`ScrollView` leaves inherit
  /// exact UIKit navigation-bar and tab-bar safe areas.
  @MainActor
  final class CatbirdHostingController<Content: View>: UIHostingController<CatbirdLeafRootView<Content>> {
    private let shellEnvironment: CatbirdShellEnvironment
    private let usesTransparentBackground: Bool
    private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      usesTransparentBackground: Bool = false,
      rootView: Content
    ) {
      self.shellEnvironment = shellEnvironment
      self.usesTransparentBackground = usesTransparentBackground
      let wrapped = CatbirdLeafRootView(
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        content: rootView
      )
      super.init(rootView: wrapped)
      self.safeAreaRegions = .all
    }

    convenience init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      usesTransparentBackground: Bool = false,
      @ViewBuilder rootView: () -> Content
    ) {
      self.init(
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        usesTransparentBackground: usesTransparentBackground,
        rootView: rootView()
      )
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.safeAreaRegions = .all
      self.applyThemeBackground(self.shellEnvironment.catbirdTheme)
      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = environment.catbirdTheme
        },
        onChange: { [weak self] environment in
          self?.applyThemeBackground(environment.catbirdTheme)
        }
      )
    }

    isolated deinit {
      self.themeObserver?.stopObserving()
    }

    private func applyThemeBackground(_ theme: CatbirdThemeColors) {
      if self.usesTransparentBackground {
        self.view.isOpaque = false
        self.view.backgroundColor = .clear
      } else {
        self.view.backgroundColor = UIColor(theme.surface(.canvas))
      }
    }
  }

  // MARK: - AgeProtectedContainerViewController

  /// UIKit gatekeeper for age-restricted operations.
  /// Mounts the underlying UIKit `contentController` directly full-bleed (zero SwiftUI wrapper)
  /// when `appState.ageAccess.allows(operation)` is true, and swaps in
  /// `PlatformAgeProtectedContent` inside a `CatbirdHostingController` when withheld.
  @MainActor
  final class AgeProtectedContainerViewController: UIViewController {
    private let operation: AgeRestrictedOperation
    private let safetyTarget: String?
    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let usesTransparentBackground: Bool
    private let makeContentController: @MainActor () -> UIViewController

    private(set) var activeContentController: UIViewController?
    private var ageGateController: CatbirdHostingController<PlatformAgeProtectedContent<EmptyView>>?
    private var currentChildController: UIViewController?
    private var ageObserver: UIKitStateObserver<PlatformAgeAccess>?
    private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?

    var unwrappedContentController: UIViewController? {
      self.loadViewIfNeeded()
      return self.activeContentController
    }

    init(
      operation: AgeRestrictedOperation,
      safetyTarget: String? = nil,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      usesTransparentBackground: Bool = false,
      makeContentController: @escaping @MainActor () -> UIViewController
    ) {
      self.operation = operation
      self.safetyTarget = safetyTarget
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.usesTransparentBackground = usesTransparentBackground
      self.makeContentController = makeContentController
      super.init(nibName: nil, bundle: nil)
    }

    convenience init(
      operation: AgeRestrictedOperation,
      safetyTarget: String? = nil,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      contentController: UIViewController
    ) {
      self.init(
        operation: operation,
        safetyTarget: safetyTarget,
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        makeContentController: { contentController }
      )
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override var hidesBottomBarWhenPushed: Bool {
      get { (self.activeContentController?.hidesBottomBarWhenPushed ?? false) || super.hidesBottomBarWhenPushed }
      set { super.hidesBottomBarWhenPushed = newValue }
    }

    override var childForStatusBarStyle: UIViewController? {
      self.currentChildController
    }

    override var childForStatusBarHidden: UIViewController? {
      self.currentChildController
    }

    override var childForHomeIndicatorAutoHidden: UIViewController? {
      self.currentChildController
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
      if let activeContentController = self.activeContentController {
        return activeContentController.contentScrollView(for: edge)
      }
      return super.contentScrollView(for: edge)
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground(self.shellEnvironment.catbirdTheme)
      self.reconcileAccessState()

      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = environment.catbirdTheme
        },
        onChange: { [weak self] environment in
          self?.applyThemeBackground(environment.catbirdTheme)
        }
      )

      let observedOperation = self.operation
      self.ageObserver = UIKitStateObserver(
        observing: self.appState.ageAccess,
        tracking: { ageAccess in
          _ = ageAccess.revision
          _ = ageAccess.allows(observedOperation)
        },
        onChange: { [weak self] _ in
          self?.reconcileAccessState()
        }
      )
    }

    isolated deinit {
      self.ageObserver?.stopObserving()
      self.themeObserver?.stopObserving()
    }

    func reconcileAccessState() {
      guard self.isViewLoaded else { return }
      let isAllowed = self.appState.ageAccess.allows(self.operation)

      if isAllowed {
        if self.ageGateController != nil {
          self.removeChildController(self.ageGateController)
          self.ageGateController = nil
        }
        if self.activeContentController == nil {
          let controller = self.makeContentController()
          self.activeContentController = controller
          self.embedFullBleed(controller)
          self.currentChildController = controller
        }
      } else {
        if self.activeContentController != nil {
          self.removeChildController(self.activeContentController)
          self.activeContentController = nil
        }
        self.navigationItem.rightBarButtonItems = nil
        self.navigationItem.leftBarButtonItems = nil
        self.navigationItem.titleMenuProvider = nil
        self.navigationItem.titleView = nil
        self.navigationItem.searchController = nil
        self.setContentScrollView(nil, for: .all)
        if self.ageGateController == nil {
          let gate = CatbirdHostingController(
            appState: self.appState,
            appStateManager: self.appStateManager,
            sceneContext: self.sceneContext,
            shellEnvironment: self.shellEnvironment,
            usesTransparentBackground: self.usesTransparentBackground,
            rootView: PlatformAgeProtectedContent(
              operation: self.operation,
              safetyTarget: self.safetyTarget
            ) {
              EmptyView()
            }
          )
          self.ageGateController = gate
          self.embedFullBleed(gate)
          self.currentChildController = gate
        }
      }
      self.setNeedsStatusBarAppearanceUpdate()
      self.setNeedsUpdateOfHomeIndicatorAutoHidden()
    }

    private func embedFullBleed(_ child: UIViewController) {
      self.addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(child.view)
      NSLayoutConstraint.activate([
        child.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        child.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        child.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        child.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      child.didMove(toParent: self)

      if child === self.activeContentController {
        self.mirrorNavigationItem(from: child)
        (child as? CatbirdShellChildController)?.configureShellNavigationItem(self.navigationItem)
        for edge: NSDirectionalRectEdge in [.top, .bottom] {
          if let scrollView = child.contentScrollView(for: edge) {
            self.setContentScrollView(scrollView, for: edge)
          }
        }
      }
    }

    private func mirrorNavigationItem(from child: UIViewController) {
      let source = child.navigationItem
      let target = self.navigationItem
      if let title = source.title {
        target.title = title
      }
      if source.largeTitleDisplayMode != .automatic {
        target.largeTitleDisplayMode = source.largeTitleDisplayMode
      }
      if let titleView = source.titleView {
        target.titleView = titleView
      }
      if let titleMenuProvider = source.titleMenuProvider {
        target.titleMenuProvider = titleMenuProvider
      }
      if let leftItems = source.leftBarButtonItems, !leftItems.isEmpty {
        target.leftBarButtonItems = leftItems
      }
      if let rightItems = source.rightBarButtonItems, !rightItems.isEmpty {
        target.rightBarButtonItems = rightItems
      }
      if let searchController = source.searchController {
        target.searchController = searchController
        target.hidesSearchBarWhenScrolling = source.hidesSearchBarWhenScrolling
      } else if !source.hidesSearchBarWhenScrolling {
        target.hidesSearchBarWhenScrolling = false
      }
      if source.preferredSearchBarPlacement != .automatic {
        target.preferredSearchBarPlacement = source.preferredSearchBarPlacement
      }
      if let backAction = source.backAction {
        target.backAction = backAction
      }
      if source.style != .navigator {
        target.style = source.style
      }
    }

    private func removeChildController(_ child: UIViewController?) {
      guard let child else { return }
      child.willMove(toParent: nil)
      child.view.removeFromSuperview()
      child.removeFromParent()
    }

    private func applyThemeBackground(_ theme: CatbirdThemeColors) {
      if self.usesTransparentBackground {
        self.view.isOpaque = false
        self.view.backgroundColor = .clear
      } else {
        self.view.backgroundColor = UIColor(theme.surface(.canvas))
      }
    }
  }
#endif
