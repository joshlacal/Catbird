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
    /// The item of a SwiftUI page this controller embeds, where SwiftUI puts that page's toolbar.
    /// The enclosing `AgeProtectedContainerViewController` shows its buttons in the navigation bar.
    var hostedToolbarItem: UINavigationItem? { get }
    func configureShellNavigationItem(_ navigationItem: UINavigationItem)
  }

  extension CatbirdShellChildController {
    var fabZoomSourceView: UIView? { nil }
    var hostedToolbarItem: UINavigationItem? { nil }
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
#endif
