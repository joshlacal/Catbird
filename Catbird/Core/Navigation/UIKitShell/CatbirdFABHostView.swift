#if os(iOS)
  import SwiftUI
  import UIKit

  /// Intrinsic-sized SwiftUI FAB host anchored directly to a UIKit controller's `safeAreaLayoutGuide`.
  ///
  /// Uses `safeAreaRegions = []` and `sizingOptions = .intrinsicContentSize` so the inner SwiftUI
  /// `FAB` / `ChatFAB` Liquid Glass chrome retains single-sourced tokens while UIKit owns exact
  /// placement and exposes `zoomSourceView` for `UIViewController.Transition.zoom`.
  @MainActor
  final class CatbirdFABHostView: UIView {
    /// Source view passed to `UIViewController.Transition.zoom` when presenting modals from the FAB.
    var zoomSourceView: UIView {
      self.hostingController.view
    }

    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let hostingController: UIHostingController<CatbirdLeafRootView<AnyView>>
    private weak var attachedParent: UIViewController?
    private var dockedThreadObserver: UIKitStateObserver<DockedThreadState>?

    init<Content: View>(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      @ViewBuilder rootView: () -> Content
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment

      let leaf = CatbirdLeafRootView(
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        content: AnyView(rootView())
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      host.view.translatesAutoresizingMaskIntoConstraints = false
      self.hostingController = host

      super.init(frame: .zero)

      self.translatesAutoresizingMaskIntoConstraints = false
      self.backgroundColor = .clear
      self.addSubview(host.view)

      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: self.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: self.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: self.bottomAnchor)
      ])

      self.dockedThreadObserver = UIKitStateObserver(
        observing: sceneContext.dockedThreadState,
        tracking: { state in
          _ = state.descriptor
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.hostingController.view.invalidateIntrinsicContentSize()
          self.invalidateIntrinsicContentSize()
          self.superview?.setNeedsLayout()
        }
      )
    }

    isolated deinit {
      self.dockedThreadObserver?.stopObserving()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
      self.hostingController.view.intrinsicContentSize
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
      self.hostingController.view.sizeThatFits(size)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    /// Updates the hosted SwiftUI FAB view without recreating the hosting controller.
    func update<Content: View>(@ViewBuilder rootView: () -> Content) {
      self.hostingController.rootView = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: AnyView(rootView())
      )
      self.hostingController.view.invalidateIntrinsicContentSize()
      self.invalidateIntrinsicContentSize()
    }

    /// Attaches the inner hosting controller as a child of `parentController` without adding its view
    /// directly (its view stays owned by `self`).
    func attach(to parentController: UIViewController) {
      guard self.attachedParent !== parentController else { return }
      self.detachFromParent()
      parentController.addChild(self.hostingController)
      self.hostingController.didMove(toParent: parentController)
      self.attachedParent = parentController
    }

    /// Detaches the inner hosting controller from its parent controller.
    func detachFromParent() {
      guard self.attachedParent != nil else { return }
      self.hostingController.willMove(toParent: nil)
      self.hostingController.removeFromParent()
      self.attachedParent = nil
    }

    /// Installs `self` inside `parentController.view` pinned directly to `safeAreaLayoutGuide`.
    func install(
      in parentController: UIViewController,
      trailingInset: CGFloat = Space.xl,
      bottomInset: CGFloat = Space.xl
    ) {
      if self.superview !== parentController.view {
        self.removeFromSuperview()
        parentController.view.addSubview(self)
        NSLayoutConstraint.activate([
          self.trailingAnchor.constraint(
            equalTo: parentController.view.safeAreaLayoutGuide.trailingAnchor,
            constant: -trailingInset
          ),
          self.bottomAnchor.constraint(
            equalTo: parentController.view.safeAreaLayoutGuide.bottomAnchor,
            constant: -bottomInset
          ),
          self.leadingAnchor.constraint(
            greaterThanOrEqualTo: parentController.view.safeAreaLayoutGuide.leadingAnchor,
            constant: trailingInset
          )
        ])
      }
      self.attach(to: parentController)
    }
  }
#endif
