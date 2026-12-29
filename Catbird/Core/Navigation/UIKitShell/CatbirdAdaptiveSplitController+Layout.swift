#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Split Layout & Geometry

  extension CatbirdAdaptiveSplitController {
    private struct SplitColumnMetrics {
      let primaryWidth: CGFloat
      let separatorWidth: CGFloat
      let isFoldGap: Bool
    }

    func reconcileSplitLayout(animated: Bool) {
      guard self.isViewLoaded else { return }

      let bounds = self.view.bounds
      let usableWidth = bounds.width
      let isRegular = self.traitCollection.horizontalSizeClass == .regular
      self.pinnedDetailState.updateGeometry(width: usableWidth, isRegularHorizontalSizeClass: isRegular)

      let newIsSplit = self.shouldActivateSplit(for: usableWidth)
      let wasSplit = self.isSplitActive
      self.isSplitActive = newIsSplit

      if newIsSplit != wasSplit {
        self.handleSplitTransition(enteringSplit: newIsSplit)
      }

      let newShowsDetail = self.shouldShowDetailPane(isSplit: newIsSplit)
      let previousShowsDetail = self.showsDetailPane
      self.showsDetailPane = newShowsDetail

      let canAnimate = animated && self.viewIfLoaded?.window != nil
      if newShowsDetail {
        self.layoutSplitColumns(in: bounds, canAnimate: canAnimate)
      } else {
        self.layoutSingleColumn(
          in: bounds,
          canAnimate: canAnimate,
          previousShowsDetail: previousShowsDetail
        )
      }

      self.syncPinToolbarButtons()
      self.reportIsRootIfNeeded()
      self.reportHidesBottomBarIfNeeded()
      if newIsSplit != wasSplit {
        self.onPinStateChanged?()
      }
    }

    private func shouldActivateSplit(for usableWidth: CGFloat) -> Bool {
      let isRegular = self.traitCollection.horizontalSizeClass == .regular
      switch self.policy {
      case .wideAdaptive(let minWidth):
        return isRegular && usableWidth.isFinite && usableWidth >= minWidth
      case .regularSplit:
        return isRegular
      }
    }

    private func shouldShowDetailPane(isSplit: Bool) -> Bool {
      switch self.policy {
      case .wideAdaptive:
        return isSplit && (!self.currentRoutes.isEmpty || self.isDetailPanePinned)
      case .regularSplit:
        return isSplit
      }
    }

    private func handleSplitTransition(enteringSplit: Bool) {
      if self.isDetailPanePinned {
        if enteringSplit {
          self.dockedThreadState?.clearCollapsedPinnedFallbackIfNeeded()
          let detailNav = self.ensureDetailNavigationController()
          if detailNav.renderedRoutes != self.pinnedDetailState.pinnedRoutes {
            detailNav.apply(routes: self.pinnedDetailState.pinnedRoutes, animated: false)
          }
          self.rebindDetailControllersToDetailPath()
        } else {
          self.surfaceCollapsedPinnedFallbackIfPossible()
        }
        return
      }
      self.transferPushedStack(enteringSplit: enteringSplit)
    }

    private func transferPushedStack(enteringSplit: Bool) {
      if enteringSplit {
        let detached = self.primaryNavigationController.detachPushedStack()
        self.currentRoutes = detached.routes
        let detailNav = self.ensureDetailNavigationController()
        self.applyDetachedStack(detached, to: detailNav)
      } else if let detailNav = self.detailNavigationController {
        let detached = detailNav.detachPushedStack()
        self.currentRoutes = detached.routes
        self.applyDetachedStack(detached, to: self.primaryNavigationController)
      }
    }

    private func applyDetachedStack(
      _ detached: (routes: [CatbirdRoute], controllers: [UIViewController]),
      to target: CatbirdNavigationController
    ) {
      if !detached.controllers.isEmpty {
        target.installPushedStack(
          routes: detached.routes,
          controllers: detached.controllers,
          animated: false
        )
      } else if target.renderedRoutes != self.currentRoutes {
        target.apply(routes: self.currentRoutes, animated: false)
      }
    }

    private func layoutSplitColumns(in bounds: CGRect, canAnimate: Bool) {
      let usableWidth = bounds.width
      let height = bounds.height
      let detailNav = self.ensureDetailNavigationController()
      let metrics = self.columnMetrics(for: usableWidth)
      self.currentPrimaryWidth = metrics.primaryWidth
      self.currentSeparatorWidth = metrics.separatorWidth
      self.isSeparatorFoldGap = metrics.isFoldGap
      self.updateSeparatorAppearance()

      let detailWidth = max(0, usableWidth - metrics.primaryWidth - metrics.separatorWidth)
      let primaryFrame = self.directionalRect(
        originX: 0,
        width: metrics.primaryWidth,
        height: height,
        in: usableWidth
      )
      let separatorFrame = self.directionalRect(
        originX: metrics.primaryWidth,
        width: metrics.separatorWidth,
        height: height,
        in: usableWidth
      )
      let detailFrame = self.directionalRect(
        originX: metrics.primaryWidth + metrics.separatorWidth,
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

      let applyFrames = {
        self.primaryNavigationController.view.frame = primaryFrame
        self.separatorView.frame = separatorFrame
        self.separatorView.alpha = 1
        detailNav.view.frame = detailFrame
      }

      if isNewlyShowing {
        CatbirdUIMotion.animate(.enter, animated: canAnimate) {
          self.updateTabBarRoom()
          applyFrames()
        }
      } else {
        applyFrames()
      }
    }

    private func layoutSingleColumn(
      in bounds: CGRect,
      canAnimate: Bool,
      previousShowsDetail: Bool
    ) {
      self.currentPrimaryWidth = bounds.width
      self.currentSeparatorWidth = 0
      self.isSeparatorFoldGap = false

      guard self.isDetailMounted, let detailNav = self.detailNavigationController else {
        self.primaryNavigationController.view.frame = bounds
        return
      }

      let shouldAnimateExit = canAnimate && previousShowsDetail
      let offscreenX = self.isRTL ? -detailNav.view.bounds.width : bounds.width
      self.unmountDetailPane(detailNav)
      CatbirdUIMotion.animate(
        .exit,
        animated: shouldAnimateExit,
        changes: {
          self.updateTabBarRoom()
          self.primaryNavigationController.view.frame = bounds
          self.separatorView.alpha = 0
          detailNav.view.frame = CGRect(
            x: offscreenX,
            y: 0,
            width: detailNav.view.bounds.width,
            height: bounds.height
          )
          // The first pass moves the bar back up, the second gives the page below it the room.
          self.view.layoutIfNeeded()
          self.primaryNavigationController.view.setNeedsLayout()
          self.view.layoutIfNeeded()
        },
        completion: { [weak self] in
          guard let self, !self.isDetailMounted else { return }
          self.separatorView.removeFromSuperview()
          detailNav.view.removeFromSuperview()
        }
      )
    }

    /// An iPad’s tab bar shares the row of a single column’s bar and has a row of its own above two columns. UIKit works
    /// that out when a tab appears, but takes no notice of a column that comes or goes. A changed safe area makes it look
    /// again.
    private func updateTabBarRoom() {
      self.additionalSafeAreaInsets.top += 1
      self.additionalSafeAreaInsets.top -= 1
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

    /// Leaves the column’s view where it is, so that it can slide away.
    private func unmountDetailPane(_ detailNav: CatbirdNavigationController) {
      self.isDetailMounted = false
      detailNav.willMove(toParent: nil)
      detailNav.removeFromParent()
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

    private func directionalRect(
      originX: CGFloat,
      width: CGFloat,
      height: CGFloat,
      in totalWidth: CGFloat
    ) -> CGRect {
      let resolvedX = self.isRTL ? max(0, totalWidth - originX - width) : originX
      return CGRect(x: resolvedX, y: 0, width: width, height: height)
    }

    private func columnMetrics(for usableWidth: CGFloat) -> SplitColumnMetrics {
      switch self.policy {
      case .wideAdaptive:
        let divisions = self.testDivisionsOverride ?? self.hardwareDivisions()
        let fold = AdaptiveDetailLayout.selectVerticalFold(from: divisions, containerWidth: usableWidth)
        let layout = AdaptiveDetailLayout(width: usableWidth, fold: fold)
        let isFoldGap = layout.foldWidth > 0
        let separatorWidth = isFoldGap ? layout.foldWidth : self.hairlineThickness
        return SplitColumnMetrics(
          primaryWidth: layout.listWidth,
          separatorWidth: separatorWidth,
          isFoldGap: isFoldGap
        )

      case .regularSplit(let minPrimaryWidth, let idealPrimaryWidth, let maxPrimaryWidth):
        let target = usableWidth > 0 ? (usableWidth * 0.36).rounded() : idealPrimaryWidth
        let clamped = min(max(minPrimaryWidth, target), maxPrimaryWidth)
        return SplitColumnMetrics(
          primaryWidth: clamped,
          separatorWidth: self.hairlineThickness,
          isFoldGap: false
        )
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

    func applyThemeSurface(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }

    func updateSeparatorAppearance() {
      let theme = self.shellEnvironment.catbirdTheme
      if self.isSeparatorFoldGap {
        self.separatorView.backgroundColor = UIColor(theme.surface(.canvas))
      } else {
        self.separatorView.backgroundColor = UIColor(
          theme.border(self.isHighContrast ? .prominent : .subtle)
        )
      }
    }

    func reportIsRootIfNeeded() {
      let isRoot = self.primaryNavigationController.renderedRoutes.isEmpty
      guard self.lastReportedIsRoot != isRoot else { return }
      self.lastReportedIsRoot = isRoot
      self.onIsRootChanged?(isRoot)
    }

    func reportHidesBottomBarIfNeeded() {
      let shouldHide = self.shouldHideBottomBar
      guard self.lastReportedHidesBottomBar != shouldHide else { return }
      self.lastReportedHidesBottomBar = shouldHide
      self.onHidesBottomBarChanged?(shouldHide)
    }
  }

  // MARK: - AdaptiveDetailBackdropViewController

  /// What lies under `.wideAdaptive`'s detail pane while its last screen is popped and the pane closes.
  @MainActor
  final class AdaptiveDetailBackdropViewController: UIViewController {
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
