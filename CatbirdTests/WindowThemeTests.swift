#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// The theme that the app's real window root hands to the sign-in screen, the lock screen and the loading screen.
  @Suite("A window's theme", .serialized, .timeLimit(.minutes(1)))
  @MainActor
  struct WindowThemeTests {
    @Test("With nobody signed in, it follows the phone's look", arguments: [UIUserInterfaceStyle.light, .dark])
    func signedOut(style: UIUserInterfaceStyle) async throws {
      let theme = try await self.windowTheme(signedIn: nil, style: style)
      #expect(theme.isDark == (style == .dark))
      #expect(!theme.isHighContrast)
    }

    @Test("With nobody signed in, it follows Increase Contrast")
    func signedOutWithIncreasedContrast() async throws {
      let theme = try await self.windowTheme(signedIn: nil, style: .dark, contrast: .high)
      #expect(theme.isHighContrast)
    }

    @Test("With an account, it has the colors that account chose")
    func signedIn() async throws {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://window-theme.invalid")))
      let account = await writableTestAppState(userDID: "did:plc:windowtheme", client: client)
      defer { account.cleanup() }
      account.themeManager.darkThemeMode = .black
      account.themeManager.currentAccentColor = .sunrise
      let theme = try await self.windowTheme(signedIn: account, style: .dark)
      #expect(theme.isTrueBlack)
      #expect(theme.accentOption == .sunrise)
    }

    private func windowTheme(
      signedIn account: AppState?, style: UIUserInterfaceStyle, contrast: UIAccessibilityContrast = .normal
    ) async throws -> CatbirdThemeColors {
      let manager = AppStateManager.isolatedForTesting()
      manager.setLifecycleForTesting(account.map(AppLifecycle.authenticated) ?? .unauthenticated)
      let seen = Seen()
      let root = CatbirdWindowRoot(
        appStateManager: manager, onOpenURL: { _, _ in }, onAccountReady: { _ in },
        content: { scene in ThemeProbe(seen: seen).onAppear { seen.scene = scene } })
      let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: windowScene)
      window.traitOverrides.userInterfaceStyle = style
      window.traitOverrides.accessibilityContrast = contrast
      window.rootViewController = UIHostingController(rootView: root.environment(\.scenePhase, .inactive))
      window.isHidden = false
      defer {
        seen.scene?.disconnect()
        window.isHidden = true
        window.rootViewController = nil
      }
      try await PostListTestSupport.waitUntil(window: window) { seen.scene != nil && seen.theme != nil }
      return try #require(seen.theme)
    }

    private final class Seen {
      var theme: CatbirdThemeColors?
      var scene: SceneWindowState?
    }

    private struct ThemeProbe: View {
      let seen: Seen
      @Environment(\.catbirdTheme) private var theme

      var body: some View {
        Color.clear.onChange(of: self.theme, initial: true) { _, theme in self.seen.theme = theme }
      }
    }
  }
#endif
