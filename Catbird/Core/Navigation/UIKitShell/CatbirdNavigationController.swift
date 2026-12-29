#if os(iOS)
  import UIKit

  /// Bidirectional route-reconciling `UINavigationController` for `CatbirdRoute` stacks.
  ///
  /// Model → UIKit updates preserve longest-common-prefix `UIViewController` instances (`===`)
  /// so scroll state and active view models are never torn down. UIKit → Model updates
  /// (interactive swipe-back, back button, back-button history menu) synchronize via
  /// `UINavigationControllerDelegate` while guarding against re-entrant programmatic mutations
  /// and cancelled interactive pops.
  @MainActor
  final class CatbirdNavigationController: UINavigationController, UINavigationControllerDelegate,
    UIGestureRecognizerDelegate
  {
    private(set) var renderedRoutes: [CatbirdRoute] = []
    var onHidesBottomBarChanged: (@MainActor (Bool) -> Void)?
    var onDidShowViewController: (@MainActor (UIViewController) -> Void)?

    var hidesBottomBarForStack: Bool {
      self.viewControllers.contains(where: \.hidesBottomBarWhenPushed)
    }

    private let makeViewController: @MainActor (CatbirdRoute) -> UIViewController
    private let onRoutesChanged: @MainActor ([CatbirdRoute]) -> Void

    private var isReconciling = false
    private var reconcileGeneration: UInt64 = 0
    private var lastReportedHidesBottomBar = false

    init(
      rootViewController: UIViewController,
      makeViewController: @escaping @MainActor (CatbirdRoute) -> UIViewController,
      onRoutesChanged: @escaping @MainActor ([CatbirdRoute]) -> Void
    ) {
      self.makeViewController = makeViewController
      self.onRoutesChanged = onRoutesChanged
      super.init(rootViewController: rootViewController)
      self.delegate = self
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.delegate = self
      self.interactivePopGestureRecognizer?.isEnabled = true
      self.interactivePopGestureRecognizer?.delegate = self
    }

    override func pushViewController(_ viewController: UIViewController, animated: Bool) {
      super.pushViewController(viewController, animated: animated)
      self.notifyHidesBottomBarIfNeeded()
    }

    override func popViewController(animated: Bool) -> UIViewController? {
      let popped = super.popViewController(animated: animated)
      self.notifyHidesBottomBarIfNeeded()
      return popped
    }

    override func popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
      let popped = super.popToViewController(viewController, animated: animated)
      self.notifyHidesBottomBarIfNeeded()
      return popped
    }

    override func popToRootViewController(animated: Bool) -> [UIViewController]? {
      let popped = super.popToRootViewController(animated: animated)
      self.notifyHidesBottomBarIfNeeded()
      return popped
    }

    override func setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
      super.setViewControllers(viewControllers, animated: animated)
      self.notifyHidesBottomBarIfNeeded()
    }

    /// Reconciles the navigation stack to match `routes` using longest-common-prefix preservation.
    func apply(routes: [CatbirdRoute], animated: Bool) {
      if self.renderedRoutes == routes, self.viewControllers.count == routes.count + 1 {
        return
      }
      guard let rootViewController = self.viewControllers.first else {
        return
      }

      let existingControllers = self.viewControllers
      let existingPushedCount = max(0, existingControllers.count - 1)
      let sharedBound = min(self.renderedRoutes.count, min(routes.count, existingPushedCount))

      var prefixCount = 0
      while prefixCount < sharedBound && self.renderedRoutes[prefixCount] == routes[prefixCount] {
        prefixCount += 1
      }

      self.renderedRoutes = routes
      let generation = self.beginReconciling()

      if routes.count == prefixCount && existingPushedCount > prefixCount {
        let target = existingControllers[prefixCount]
        self.popToViewController(target, animated: animated)
        self.finishReconciling(generation: generation, animated: animated)
        return
      }

      if routes.count == existingPushedCount + 1 && prefixCount == existingPushedCount,
        let tailRoute = routes.last
      {
        let tailController = self.buildViewController(for: tailRoute)
        self.pushViewController(tailController, animated: animated)
        self.finishReconciling(generation: generation, animated: animated)
        return
      }

      let keptControllers = Array(existingControllers.prefix(prefixCount + 1))
      let newControllers = routes.dropFirst(prefixCount).map { self.buildViewController(for: $0) }
      let finalControllers =
        keptControllers.isEmpty ? [rootViewController] + newControllers : keptControllers + newControllers
      self.setViewControllers(finalControllers, animated: animated)
      self.finishReconciling(generation: generation, animated: animated)
    }

    /// Detaches all pushed view controllers above the root without firing `onRoutesChanged`.
    /// Used by `CatbirdAdaptiveSplitController` for zero-recreation live transfers.
    func detachPushedStack() -> (routes: [CatbirdRoute], controllers: [UIViewController]) {
      let pushedControllers = Array(self.viewControllers.dropFirst())
      let pushedRoutes = self.renderedRoutes
      guard !pushedControllers.isEmpty || !pushedRoutes.isEmpty else {
        return ([], [])
      }

      let generation = self.beginReconciling()
      self.renderedRoutes = []
      if let root = self.viewControllers.first {
        self.setViewControllers([root], animated: false)
      }
      self.finishReconciling(generation: generation, animated: false)
      return (pushedRoutes, pushedControllers)
    }

    /// Installs pre-existing pushed view controllers onto this navigation controller
    /// without recreating them or firing `onRoutesChanged`.
    func installPushedStack(
      routes: [CatbirdRoute],
      controllers: [UIViewController],
      animated: Bool
    ) {
      guard routes.count == controllers.count, let root = self.viewControllers.first else {
        return
      }

      let generation = self.beginReconciling()
      self.renderedRoutes = routes
      self.setViewControllers([root] + controllers, animated: animated)
      self.finishReconciling(generation: generation, animated: animated)
    }

    /// Replaces the root view controller and clears any pushed routes without firing `onRoutesChanged`.
    func replaceRootViewController(_ rootViewController: UIViewController, animated: Bool = false) {
      let generation = self.beginReconciling()
      self.renderedRoutes = []
      self.setViewControllers([rootViewController], animated: animated)
      self.finishReconciling(generation: generation, animated: animated)
    }

    // MARK: - UINavigationControllerDelegate

    func navigationController(
      _ navigationController: UINavigationController,
      didShow viewController: UIViewController,
      animated: Bool
    ) {
      self.notifyHidesBottomBarIfNeeded()
      self.onDidShowViewController?(viewController)
      guard !self.isReconciling else { return }

      let actualPushedCount = max(0, self.viewControllers.count - 1)
      guard actualPushedCount != self.renderedRoutes.count else {
        return
      }

      let trimmed = Array(self.renderedRoutes.prefix(actualPushedCount))
      self.renderedRoutes = trimmed
      self.onRoutesChanged(trimmed)
    }

    private func notifyHidesBottomBarIfNeeded() {
      let shouldHide = self.hidesBottomBarForStack
      guard shouldHide != self.lastReportedHidesBottomBar else { return }
      self.lastReportedHidesBottomBar = shouldHide
      self.onHidesBottomBarChanged?(shouldHide)
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      if gestureRecognizer === self.interactivePopGestureRecognizer {
        return self.viewControllers.count > 1
      }
      return true
    }

    // MARK: - Helpers

    private func buildViewController(for route: CatbirdRoute) -> UIViewController {
      let controller = self.makeViewController(route)
      if case .destination(.videoFeedZoom) = route {
        // Preserve factory-configured `.zoom` transition when provided, or leave standard push fallback.
        _ = controller.preferredTransition
      }
      return controller
    }

    private func beginReconciling() -> UInt64 {
      self.reconcileGeneration &+= 1
      self.isReconciling = true
      return self.reconcileGeneration
    }

    private func finishReconciling(generation: UInt64, animated: Bool) {
      if animated, let coordinator = self.transitionCoordinator {
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
          guard let self, self.reconcileGeneration == generation else { return }
          self.isReconciling = false
        }
      } else {
        self.isReconciling = false
      }
    }
  }
#endif
