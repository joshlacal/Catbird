#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Account switcher toolbar")
  struct AccountSwitcherToolbarTests {
    @Test("Toolbar mounts without duplicating the Add Account action")
    func toolbarOmitsDuplicateAddAccountButton() async throws {
      let windowScene = try await activeWindowScene()
      let host = UIHostingController(
        rootView: AccountSwitcherView(showsDismissButton: false)
          .environment(AppStateManager.shared)
      )
      let window = UIWindow(windowScene: windowScene)
      window.rootViewController = host
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      var navBarItems: [UIBarButtonItem] = []
      var navBars: [UINavigationBar] = []
      for _ in 0..<40 {
        window.layoutIfNeeded()
        navBars = descendants(of: window).compactMap { $0 as? UINavigationBar }
        navBarItems =
          navBars
          .flatMap { $0.items ?? [] }
          .flatMap { ($0.leftBarButtonItems ?? []) + ($0.rightBarButtonItems ?? []) }
        if !navBars.isEmpty && !navBarItems.isEmpty { break }
        try await Task.sleep(for: .milliseconds(50))
      }

      #expect(!navBars.isEmpty, "Expected NavigationStack to mount a UINavigationBar")
      #expect(!navBarItems.isEmpty, "Expected Edit toolbar item to mount")
      #expect(!navBarItems.contains { $0.accessibilityLabel == "Add Account" })
    }

    private func activeWindowScene() async throws -> UIWindowScene {
      var scene: UIWindowScene?
      for _ in 0..<100 where scene == nil {
        scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if scene == nil { try await Task.sleep(for: .milliseconds(100)) }
      }
      return try #require(scene)
    }

    private func descendants(of view: UIView) -> [UIView] {
      view.subviews + view.subviews.flatMap(descendants(of:))
    }
  }
#endif
