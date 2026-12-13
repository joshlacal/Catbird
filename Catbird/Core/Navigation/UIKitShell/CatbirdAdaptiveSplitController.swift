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

  private(set) var isSplitActive = false
  private(set) var showsDetailPane = false

  var onIsRootChanged: ((Bool) -> Void)?

  /// Exposed for layout verification and testing.
  let separatorView = UIView()
  private(set) var currentPrimaryWidth: CGFloat = 0
  private(set) var currentSeparatorWidth: CGFloat = 0

  /// Optional override used by unit tests to inject synthetic fold divisions.
  var testDivisionsOverride: [AdaptiveDetailDivision]? {
    didSet {
      if self.isViewLoaded {
        self.view.setNeedsLayout()
      }
    }
  }

  private let shellEnvironment: CatbirdShellEnvironment
  private let makeViewController: @MainActor (CatbirdRoute) -> UIViewController
  private let onRoutesChanged: @MainActor ([CatbirdRoute]) -> Void
  private var detailRootViewController: UIViewController

  private var currentRoutes: [CatbirdRoute] = []
  private var lastReportedIsRoot: Bool?
  private var isDetailMounted = false
  private var isSeparatorFoldGap = false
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
      self.detailRootViewController = detailPlaceholderViewController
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

  // MARK: - Split Reconciliation

  private func ensureDetailNavigationController() -> CatbirdNavigationController {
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

  private func reconcileSplitLayout(animated: Bool) {
    guard self.isViewLoaded else { return }

    let bounds = self.view.bounds
    let usableWidth = bounds.width
    let isRegular = self.traitCollection.horizontalSizeClass == .regular

    let newIsSplit: Bool
    switch self.policy {
    case .wideAdaptive(let minWidth):
      newIsSplit = isRegular && usableWidth.isFinite && usableWidth >= minWidth
    case .regularSplit:
      newIsSplit = isRegular
    }

    let wasSplit = self.isSplitActive
    self.isSplitActive = newIsSplit

    // Live zero-recreation VC transfer on compact ↔ split transitions.
    if newIsSplit != wasSplit {
      if newIsSplit {
        let detached = self.primaryNavigationController.detachPushedStack()
        self.currentRoutes = detached.routes
        let detailNav = self.ensureDetailNavigationController()
        if !detached.controllers.isEmpty {
          detailNav.installPushedStack(
            routes: detached.routes,
            controllers: detached.controllers,
            animated: false
          )
        } else if detailNav.renderedRoutes != self.currentRoutes {
          detailNav.apply(routes: self.currentRoutes, animated: false)
        }
      } else if let detailNav = self.detailNavigationController {
        let detached = detailNav.detachPushedStack()
        self.currentRoutes = detached.routes
        if !detached.controllers.isEmpty {
          self.primaryNavigationController.installPushedStack(
            routes: detached.routes,
            controllers: detached.controllers,
            animated: false
          )
        } else if self.primaryNavigationController.renderedRoutes != self.currentRoutes {
          self.primaryNavigationController.apply(routes: self.currentRoutes, animated: false)
        }
      }
    }

    let newShowsDetail: Bool
    switch self.policy {
    case .wideAdaptive:
      newShowsDetail = newIsSplit && !self.currentRoutes.isEmpty
    case .regularSplit:
      newShowsDetail = newIsSplit
    }

    let previousShowsDetail = self.showsDetailPane
    self.showsDetailPane = newShowsDetail

    let canAnimate = animated && self.viewIfLoaded?.window != nil

    if newShowsDetail {
      let detailNav = self.ensureDetailNavigationController()
      let (primaryWidth, separatorWidth, isFoldGap) = self.columnWidths(for: usableWidth)
      self.currentPrimaryWidth = primaryWidth
      self.currentSeparatorWidth = separatorWidth
      self.isSeparatorFoldGap = isFoldGap
      self.updateSeparatorAppearance()

      let detailWidth = max(0, usableWidth - primaryWidth - separatorWidth)
      let height = bounds.height

      let primaryFrame = self.directionalRect(x: 0, width: primaryWidth, height: height, in: usableWidth)
      let separatorFrame = self.directionalRect(
        x: primaryWidth,
        width: separatorWidth,
        height: height,
        in: usableWidth
      )
      let detailFrame = self.directionalRect(
        x: primaryWidth + separatorWidth,
        width: detailWidth,
        height: height,
        in: usableWidth
      )

      let isNewlyShowing = !self.isDetailMounted
      if isNewlyShowing {
        self.mountDetailPane(detailNav)
        if canAnimate {
          let offscreenX = self.isRTL ? -detailWidth : usableWidth
          detailNav.view.frame = CGRect(x: offscreenX, y: 0, width: detailWidth, height: height)
          self.separatorView.alpha = 0
        }
      }

      if canAnimate && isNewlyShowing {
        CatbirdUIMotion.animate(.enter, animated: true) {
          self.primaryNavigationController.view.frame = primaryFrame
          self.separatorView.frame = separatorFrame
          self.separatorView.alpha = 1
          detailNav.view.frame = detailFrame
        }
      } else {
        self.primaryNavigationController.view.frame = primaryFrame
        self.separatorView.frame = separatorFrame
        self.separatorView.alpha = 1
        detailNav.view.frame = detailFrame
      }
    } else {
      self.currentPrimaryWidth = usableWidth
      self.currentSeparatorWidth = 0
      self.isSeparatorFoldGap = false

      if self.isDetailMounted, let detailNav = self.detailNavigationController {
        let shouldAnimateExit = canAnimate && previousShowsDetail
        let offscreenX = self.isRTL ? -detailNav.view.bounds.width : bounds.width
        CatbirdUIMotion.animate(
          .exit,
          animated: shouldAnimateExit,
          changes: {
            self.primaryNavigationController.view.frame = bounds
            self.separatorView.alpha = 0
            detailNav.view.frame = CGRect(
              x: offscreenX,
              y: 0,
              width: detailNav.view.bounds.width,
              height: bounds.height
            )
          },
          completion: { [weak self] in
            guard let self, !self.showsDetailPane else { return }
            self.unmountDetailPane()
          }
        )
      } else {
        self.primaryNavigationController.view.frame = bounds
      }
    }

    self.reportIsRootIfNeeded()
  }

  private func mountDetailPane(_ detailNav: CatbirdNavigationController) {
    guard !self.isDetailMounted else { return }
    self.isDetailMounted = true

    if self.separatorView.superview !== self.view {
      self.view.addSubview(self.separatorView)
    }

    if detailNav.parent !== self {
      self.addChild(detailNav)
      detailNav.view.translatesAutoresizingMaskIntoConstraints = true
      self.view.addSubview(detailNav.view)
      detailNav.didMove(toParent: self)
    }
  }

  private func unmountDetailPane() {
    guard self.isDetailMounted else { return }
    self.isDetailMounted = false
    self.separatorView.removeFromSuperview()
    if let detailNav = self.detailNavigationController, detailNav.parent === self {
      detailNav.willMove(toParent: nil)
      detailNav.view.removeFromSuperview()
      detailNav.removeFromParent()
    }
  }

  // MARK: - Geometry Helpers

  private var isRTL: Bool {
    self.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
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

  private func directionalRect(x: CGFloat, width: CGFloat, height: CGFloat, in totalWidth: CGFloat) -> CGRect {
    let resolvedX = self.isRTL ? max(0, totalWidth - x - width) : x
    return CGRect(x: resolvedX, y: 0, width: width, height: height)
  }

  private func columnWidths(for usableWidth: CGFloat) -> (primaryWidth: CGFloat, separatorWidth: CGFloat, isFoldGap: Bool) {
    switch self.policy {
    case .wideAdaptive:
      let divisions = self.testDivisionsOverride ?? self.hardwareDivisions()
      let fold = AdaptiveDetailLayout.selectVerticalFold(from: divisions, containerWidth: usableWidth)
      let layout = AdaptiveDetailLayout(width: usableWidth, fold: fold)
      let isFoldGap = layout.foldWidth > 0
      let separatorWidth = isFoldGap ? layout.foldWidth : self.hairlineThickness
      return (layout.listWidth, separatorWidth, isFoldGap)

    case .regularSplit(let minPrimaryWidth, let idealPrimaryWidth, let maxPrimaryWidth):
      let target = usableWidth > 0 ? (usableWidth * 0.36).rounded() : idealPrimaryWidth
      let clamped = min(max(minPrimaryWidth, target), maxPrimaryWidth)
      return (clamped, self.hairlineThickness, false)
    }
  }

  private func hardwareDivisions() -> [AdaptiveDetailDivision] {
    if #available(iOS 27.1, *) {
      return self.view.reservedRegions(kind: .division, options: .includeInactive).map { region in
        AdaptiveDetailDivision(frame: region.frame, isActive: region.isActive)
      }
    }
    return []
  }

  private func applyThemeSurface(_ theme: CatbirdThemeColors) {
    self.view.backgroundColor = UIColor(theme.surface(.canvas))
  }

  private func updateSeparatorAppearance() {
    let theme = self.shellEnvironment.catbirdTheme
    if self.isSeparatorFoldGap {
      self.separatorView.backgroundColor = UIColor(theme.surface(.canvas))
    } else {
      self.separatorView.backgroundColor = UIColor(
        theme.border(self.isHighContrast ? .prominent : .subtle)
      )
    }
  }

  private func reportIsRootIfNeeded() {
    let isRoot = self.primaryNavigationController.renderedRoutes.isEmpty
    guard self.lastReportedIsRoot != isRoot else { return }
    self.lastReportedIsRoot = isRoot
    self.onIsRootChanged?(isRoot)
  }
}

// MARK: - AdaptiveDetailBackdropViewController

/// What lies under `.wideAdaptive`'s detail pane while its last screen is popped and the pane closes.
@MainActor
private final class AdaptiveDetailBackdropViewController: UIViewController {
  private let shellEnvironment: CatbirdShellEnvironment
  private var themeObserver: UIKitStateObserver<CatbirdShellEnvironment>?

  init(shellEnvironment: CatbirdShellEnvironment) {
    self.shellEnvironment = shellEnvironment
    super.init(nibName: nil, bundle: nil)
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
    self.view.isAccessibilityElement = false
    self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    self.themeObserver = UIKitStateObserver(
      observing: self.shellEnvironment,
      tracking: { environment in
        _ = environment.catbirdTheme
      },
      onChange: { [weak self] environment in
        self?.view.backgroundColor = UIColor(environment.catbirdTheme.surface(.canvas))
      }
    )
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    self.navigationController?.setNavigationBarHidden(true, animated: animated)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    self.navigationController?.setNavigationBarHidden(false, animated: animated)
  }
}
#endif
