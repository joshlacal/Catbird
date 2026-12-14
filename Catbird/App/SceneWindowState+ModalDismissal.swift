#if os(iOS)
  import UIKit

  extension SceneWindowState {
    func configurePlatformContext(_ context: SceneNavigationContext) {
      context.modalDismissalHandler = { [weak self] completion in
        self?.dismissPresentedModalsIfNeeded(completion: completion)
      }
      if let presentingController {
        context.urlHandler.registerTopViewController(presentingController)
      }
    }

    /// Dismisses any active UIKit modal stack (such as `MediaPagerViewController`,
    /// `UIActivityViewController`, `SFSafariViewController`, or an existing sheet) before
    /// presenting an external composer route on this scene.
    func dismissPresentedModalsIfNeeded(
      attempt: Int = 0,
      completion: @escaping @MainActor () -> Void
    ) {
      guard !isDisconnected else { return }
      guard let presenter = activeModalPresenter(), let presented = presenter.presentedViewController else {
        completion()
        return
      }
      // Guard against infinite waiting if a system presentation refuses to dismiss.
      guard attempt < 12 else {
        completion()
        return
      }

      // If any controller in the presented stack is mid-transition (e.g. UIActivityViewController
      // dismissing atop MediaPagerViewController right after ShareViewController completes), let
      // that transition finish before dismissing the remaining modal stack.
      if let transitioning = deepestTransitioningController(startingAt: presented) {
        if let coordinator = transitioning.transitionCoordinator {
          coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            Task { @MainActor [weak self] in
              self?.dismissPresentedModalsIfNeeded(attempt: attempt + 1, completion: completion)
            }
          }
        } else {
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            self?.dismissPresentedModalsIfNeeded(attempt: attempt + 1, completion: completion)
          }
        }
        return
      }

      let animated = !CatbirdUIMotion.isReduceMotionEnabled
      presenter.dismiss(animated: animated) { [weak self] in
        Task { @MainActor [weak self] in
          self?.dismissPresentedModalsIfNeeded(attempt: attempt + 1, completion: completion)
        }
      }
    }

    private func activeModalPresenter() -> UIViewController? {
      if let root = hostWindow?.rootViewController,
        let presenter = firstModalPresenter(in: root)
      {
        return presenter
      }
      if let fallback = presentingController,
        let presenter = firstModalPresenter(in: fallback)
      {
        return presenter
      }
      return nil
    }

    private func firstModalPresenter(in controller: UIViewController) -> UIViewController? {
      if controller.presentedViewController != nil {
        return controller
      }
      for child in controller.children {
        if let presenter = firstModalPresenter(in: child) {
          return presenter
        }
      }
      return nil
    }

    private func deepestTransitioningController(startingAt root: UIViewController) -> UIViewController? {
      var cursor: UIViewController? = root
      var transitioning: UIViewController?
      while let current = cursor {
        if current.isBeingDismissed || current.isBeingPresented {
          transitioning = current
        }
        cursor = current.presentedViewController
      }
      return transitioning
    }
  }
#endif
