#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird
  @testable import Petrel

  @MainActor
  @Suite("Searching the Feeds drawer", .serialized, .timeLimit(.minutes(1)))
  struct FeedsDrawerSearchTests {
    @Test("The drawer's search button shows the search, and closing the drawer puts it away")
    func searchButton() async throws {
      try await withDrawer { drawer, window in
        window.rootViewController = drawer
        window.layoutIfNeeded()
        let bar = drawer.drawerNavigationController.topViewController?.toolbarItems ?? []
        let button = try #require(bar.first { $0.accessibilityIdentifier == "feeds.search.toggle" })
        let action = try #require(button.action)
        #expect(button.accessibilityLabel == "Search your feeds")
        #expect(button.isHidden, "A closed drawer shows no buttons")

        drawer.setOpen(true, animated: false)
        #expect(!button.isHidden)
        #expect(searchField(in: window) == nil)

        UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          searchField(in: window)?.isFirstResponder == true
        }
        searchField(in: window)?.insertText("garden")

        drawer.setOpen(false, animated: false)
        #expect(searchField(in: window)?.isFirstResponder != true, "The keyboard must not outlive the drawer")
        drawer.setOpen(true, animated: false)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          searchField(in: window) == nil
        }

        UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          searchField(in: window)?.text?.isEmpty == true
        }
      }
    }

    /// The drawer is built at launch, closed. SwiftUI keeps room for a toolbar in it at the bottom of the whole
    /// window, and whatever is laid out in that moment stays too high.
    @Test("The closed drawer takes no room from the window")
    func closedDrawerReservesNothing() async throws {
      try await withDrawer { drawer, window in
        let root = Root(rootView: Shell(drawer: drawer).ignoresSafeArea())
        window.rootViewController = root
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          (drawer.drawerNavigationController.topViewController as? AgeProtectedContainerViewController)?
            .activeContentController?.viewIfLoaded?.window != nil
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(root.largestBottomInset == window.safeAreaInsets.bottom)
      }
    }

    /// Stands for the app's SwiftUI root.
    private final class Root<Content: View>: UIHostingController<Content> {
      private(set) var largestBottomInset: CGFloat = 0

      override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        self.largestBottomInset = max(self.largestBottomInset, self.view.safeAreaInsets.bottom)
      }
    }

    /// Stands for the UIKit shell in it.
    private struct Shell: UIViewControllerRepresentable {
      let drawer: CatbirdSideDrawerController

      func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.addChild(self.drawer)
        self.drawer.view.frame = controller.view.bounds
        self.drawer.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(self.drawer.view)
        self.drawer.didMove(toParent: controller)
        return controller
      }

      func updateUIViewController(_ controller: UIViewController, context: Context) {}
    }

    private func searchField(in view: UIView) -> UITextField? {
      if let field = view as? UITextField, field.placeholder == "Search your feeds" { return field }
      return view.subviews.lazy.compactMap { self.searchField(in: $0) }.first
    }

    private func withDrawer(
      _ body: @MainActor (CatbirdSideDrawerController, UIWindow) async throws -> Void
    ) async throws {
      let server = ProfileSectionStubProtocol.makeServer()
      defer { ProfileSectionStubProtocol.release(server) }
      let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
        await ATProtoClient(baseURL: server.baseURL)
      }
      let app = AppState(userDID: "did:plc:drawersearch", client: client)
      let scene = SceneNavigationContext(appState: app, sceneID: UUID())
      let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: windowScene)
      defer {
        window.isHidden = true
        window.rootViewController = nil
        scene.invalidate()
        app.cleanup()
      }
      window.makeKeyAndVisible()
      // Only a drawer that has its page when it is built shows the fault, and the page waits for the age check.
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
        app.ageAccess.allows(.generalContent)
      }
      let drawer = CatbirdSideDrawerController(
        appState: app, appStateManager: .isolatedForTesting(), sceneContext: scene,
        shellEnvironment: CatbirdShellEnvironment(), drawerDefaults: nil
      )
      try await body(drawer, window)
    }
  }
#endif
