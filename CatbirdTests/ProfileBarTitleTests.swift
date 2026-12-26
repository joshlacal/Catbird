#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("The name in a profile's bar", .serialized, .timeLimit(.minutes(1)))
  struct ProfileBarTitleTests {
    @Test("It comes in once the header has scrolled away, and not before")
    func comesInWithScrolling() async throws {
      try await withOwnProfile { page, name, bar, window in
        #expect(self.opacity(of: name) == 0)

        page.postListController.collectionView.setContentOffset(
          CGPoint(x: 0, y: ProfileViewController.bannerHeight + 100), animated: false)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          self.opacity(of: name) == 1
        }
        #expect(name.bounds.width >= name.intrinsicContentSize.width.rounded(.down))
        #expect(bar.bounds.contains(name.convert(name.bounds, to: bar)))
      }
    }

    @Test("It has the wide letters of every other title in a bar")
    func wideLetters() async throws {
      try await withOwnProfile { page, name, _, _ in
        #expect(name.font == NavigationFontConfig.createTitleFont(fontManager: page.appState.fontManager))
      }
    }

    /// Opens the viewer's own profile the way the app does, with the slide from the side: the bar lays out its title
    /// again when that ends. Waits until the name has arrived and the bar has come to rest.
    private func withOwnProfile(
      _ body: (ProfileViewController, UILabel, UINavigationBar, UIWindow) async throws -> Void
    ) async throws {
      let server = ProfileSectionStubProtocol.makeServer()
      defer { ProfileSectionStubProtocol.release(server) }
      let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
        await ATProtoClient(baseURL: server.baseURL)
      }
      let owner = ProfileSectionStubServer.ownerDID
      let app = await writableTestAppState(userDID: owner, client: client)
      let scene = SceneNavigationContext(appState: app, sceneID: UUID())
      let page = ProfileViewController(
        did: owner, appState: app, appStateManager: .isolatedForTesting(), sceneContext: scene,
        shellEnvironment: CatbirdShellEnvironment(), pathBinding: .constant(CatbirdNavigationPath())
      )
      let navigation = UINavigationController(rootViewController: UIViewController())
      let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: windowScene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      window.rootViewController = navigation
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
      defer {
        window.isHidden = true
        window.rootViewController = nil
        scene.invalidate()
        app.cleanup()
      }
      navigation.pushViewController(page, animated: true)
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
        navigation.transitionCoordinator == nil && page.inlineTitleLabel?.text == "owner.section.test"
      }
      try await Task.sleep(for: .milliseconds(200))
      try await body(page, #require(page.inlineTitleLabel), navigation.navigationBar, window)
    }

    /// What is left of a view's opacity once every view around it has had its say.
    private func opacity(of view: UIView) -> CGFloat {
      sequence(first: view, next: \.superview).reduce(1) { $0 * $1.alpha }
    }
  }
#endif
