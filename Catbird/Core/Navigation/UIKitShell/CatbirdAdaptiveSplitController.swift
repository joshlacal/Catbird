#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Split Policy

  enum CatbirdSplitPolicy: Equatable, Sendable {
    /// Splits at regular horizontal size class AND usable width >= 800pt; aligns to iPhone Duo fold;
    /// collapses detail pane when stack is empty (Home, Notifications, Profile, iPad Library/Feeds).
    case wideAdaptive(minWidth: CGFloat = AdaptiveDetailLayout.minimumSplitWidth)
    /// Splits whenever horizontalSizeClass == .regular; fixed 320...400pt primary list column;
    /// keeps detail column visible with an empty placeholder when nothing is selected (Messages).
    case regularSplit(
      minPrimaryWidth: CGFloat = 320,
      idealPrimaryWidth: CGFloat = 360,
      maxPrimaryWidth: CGFloat = 400
    )
  }

  // MARK: - CatbirdAdaptiveSplitController

  /// Generalized UIKit two-column split container replacing both `AdaptiveDetailNavigationStack`
  /// and SwiftUI `NavigationSplitView` across iOS tabs.
  ///
  /// Transfers pushed view controllers between `primaryNavigationController` and
  /// `detailNavigationController` with zero recreation (`===`) on live compact ↔ regular
  /// size transitions and supports fold-aware division regions on iOS 27.1+.
  @MainActor
  final class CatbirdAdaptiveSplitController: UIViewController {
    let policy: CatbirdSplitPolicy
    let primaryNavigationController: CatbirdNavigationController
    private(set) var detailNavigationController: CatbirdNavigationController?

    var isSplitActive = false
    var showsDetailPane = false

    var onIsRootChanged: ((Bool) -> Void)?
    var onHidesBottomBarChanged: (@MainActor (Bool) -> Void)?

    var shouldHideBottomBar: Bool {
      !self.isSplitActive && self.primaryNavigationController.hidesBottomBarForStack
    }

    /// Exposed for layout verification and testing.
    let separatorView = UIView()
    var currentPrimaryWidth: CGFloat = 0
    var currentSeparatorWidth: CGFloat = 0

    /// Optional override used by unit tests to inject synthetic fold divisions.
    var testDivisionsOverride: [AdaptiveDetailDivision]? {
      didSet {
        if self.isViewLoaded {
          self.view.setNeedsLayout()
        }
      }
    }

    let shellEnvironment: CatbirdShellEnvironment
    private let makeViewController: @MainActor (CatbirdRoute) -> UIViewController
    private let onRoutesChanged: @MainActor ([CatbirdRoute]) -> Void
    private var detailRootViewController: UIViewController

    var currentRoutes: [CatbirdRoute] = []
    var lastReportedIsRoot: Bool?
    var lastReportedHidesBottomBar: Bool?
    var isDetailMounted = false
    var isSeparatorFoldGap = false
    private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var traitRegistration: (any UITraitChangeRegistration)?

    init(
      policy: CatbirdSplitPolicy,
      primaryRootViewController: UIViewController,
      detailPlaceholderViewController: UIViewController? = nil,
      shellEnvironment: CatbirdShellEnvironment? = nil,
      makeViewController: @escaping @MainActor (CatbirdRoute) -> UIViewController,
      onRoutesChanged: @escaping @MainActor ([CatbirdRoute]) -> Void
    ) {
      let resolvedEnv = shellEnvironment ?? CatbirdShellEnvironment()
      self.policy = policy
      self.shellEnvironment = resolvedEnv
      self.makeViewController = makeViewController
      self.onRoutesChanged = onRoutesChanged

      switch policy {
      case .wideAdaptive:
        self.detailRootViewController =
          detailPlaceholderViewController
          ?? AdaptiveDetailBackdropViewController(shellEnvironment: resolvedEnv)
      case .regularSplit:
        self.detailRootViewController = detailPlaceholderViewController ?? UIViewController()
      }

      var primaryCallback: (@MainActor ([CatbirdRoute]) -> Void)?
      self.primaryNavigationController = CatbirdNavigationController(
        rootViewController: primaryRootViewController,
        makeViewController: makeViewController,
        onRoutesChanged: { updated in
          primaryCallback?(updated)
        }
      )

      super.init(nibName: nil, bundle: nil)

      primaryCallback = { [weak self] updated in
        self?.handlePrimaryRoutesChanged(updated)
      }
      self.primaryNavigationController.onHidesBottomBarChanged = { [weak self] _ in
        self?.reportHidesBottomBarIfNeeded()
      }
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.themeObserver?.stopObserving()
    }

    override func viewDidLoad() {
      super.viewDidLoad()

      self.applyThemeSurface(self.shellEnvironment.catbirdTheme)
      self.separatorView.isAccessibilityElement = false

      self.addChild(self.primaryNavigationController)
      self.primaryNavigationController.view.translatesAutoresizingMaskIntoConstraints = true
      self.view.addSubview(self.primaryNavigationController.view)
      self.primaryNavigationController.didMove(toParent: self)

      self.traitRegistration = self.registerForTraitChanges(
        [UITraitHorizontalSizeClass.self, UITraitDisplayScale.self, UITraitAccessibilityContrast.self]
      ) { (controller: Self, _) in
        controller.view.setNeedsLayout()
      }

      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = environment.catbirdTheme
        },
        onChange: { [weak self] environment in
          guard let self else { return }
          self.applyThemeSurface(environment.catbirdTheme)
          self.updateSeparatorAppearance()
        }
      )

      self.reconcileSplitLayout(animated: false)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.reconcileSplitLayout(animated: false)
    }

    // MARK: - Public Navigation API

    /// Applies a full route stack from the model (`AppNavigationManager` or local slot).
    func apply(routes: [CatbirdRoute], animated: Bool) {
      self.currentRoutes = routes

      if self.isSplitActive {
        let detailNav = self.ensureDetailNavigationController()
        detailNav.apply(routes: routes, animated: animated && self.isDetailMounted)
        self.reconcileSplitLayout(animated: animated)
      } else {
        self.primaryNavigationController.apply(routes: routes, animated: animated)
        self.reportIsRootIfNeeded()
      }
    }

    /// Handles a navigation triggered from the primary pane:
    /// - In compact mode, pushes onto `primaryNavigationController`.
    /// - In split mode (`.wideAdaptive`), replaces the detail stack with `[route]`.
    /// - In split mode (`.regularSplit`), replaces the detail root and clears nested detail routes.
    func navigateFromPrimary(_ route: CatbirdRoute, animated: Bool = true) {
      if self.isSplitActive {
        switch self.policy {
        case .wideAdaptive:
          self.currentRoutes = [route]
          let detailNav = self.ensureDetailNavigationController()
          detailNav.apply(routes: [route], animated: animated && self.isDetailMounted)
          self.reconcileSplitLayout(animated: animated)
          self.onRoutesChanged([route])
        case .regularSplit:
          self.currentRoutes = []
          let replacementRoot = self.makeViewController(route)
          self.setDetailRootViewController(replacementRoot)
          self.onRoutesChanged([])
        }
      } else {
        var updated = self.currentRoutes
        updated.append(route)
        self.apply(routes: updated, animated: animated)
        self.onRoutesChanged(updated)
      }
    }

    /// Appends a route inside the currently active stack (detail pane when split, primary when compact).
    func navigateInDetail(_ route: CatbirdRoute, animated: Bool = true) {
      var updated = self.currentRoutes
      updated.append(route)
      self.apply(routes: updated, animated: animated)
      self.onRoutesChanged(updated)
    }

    /// Replaces the detail navigation controller's root view controller (used by Messages `.regularSplit`
    /// to swap the selected conversation root or `EmptyConversationViewController`) and clears nested routes.
    func setDetailRootViewController(_ controller: UIViewController) {
      self.detailRootViewController = controller
      self.currentRoutes = []
      if let detailNav = self.detailNavigationController {
        detailNav.replaceRootViewController(controller, animated: false)
      } else if self.isSplitActive {
        _ = self.ensureDetailNavigationController()
      }
      self.reconcileSplitLayout(animated: false)
    }

    func ensureDetailNavigationController() -> CatbirdNavigationController {
      if let existing = self.detailNavigationController {
        return existing
      }
      let detailNav = CatbirdNavigationController(
        rootViewController: self.detailRootViewController,
        makeViewController: self.makeViewController,
        onRoutesChanged: { [weak self] updated in
          self?.handleDetailRoutesChanged(updated)
        }
      )
      self.detailNavigationController = detailNav
      return detailNav
    }

    private func handlePrimaryRoutesChanged(_ updated: [CatbirdRoute]) {
      guard !self.isSplitActive else { return }
      self.currentRoutes = updated
      self.onRoutesChanged(updated)
      self.reportIsRootIfNeeded()
    }

    private func handleDetailRoutesChanged(_ updated: [CatbirdRoute]) {
      guard self.isSplitActive else { return }
      self.currentRoutes = updated
      self.onRoutesChanged(updated)
      self.reconcileSplitLayout(animated: true)
      self.reportIsRootIfNeeded()
    }
  }
#endif
