#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Account switcher toolbar", .serialized)
  struct AccountSwitcherToolbarTests {
    @Test("Account switcher exposes a single Add Account button and none in the toolbar")
    func switcherExposesSingleAddAccountAction() async throws {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let scene = try await activeWindowScene()
      let window = UIWindow(windowScene: scene)
      let host = UIHostingController(
        rootView: AccountSwitcherView(showsDismissButton: false)
          .environment(AppStateManager.shared)
      )
      window.rootViewController = host
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let deadline = ContinuousClock.now.advanced(by: .seconds(4))
      var buttons: [AppAccessibility.Element] = []
      var addButtons: [AppAccessibility.Element] = []
      repeat {
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        buttons = AppAccessibility.elements(in: host.view).filter { $0.traits.contains(.button) }
        addButtons = buttons.filter { $0.label == "Add Account" }
      } while addButtons.isEmpty && ContinuousClock.now < deadline

      #expect(addButtons.count == 1, "Expected exactly one Add Account button, found \(addButtons.count)")
      let addButton = try #require(addButtons.first)
      let allowedIDs: Set<String> = ["accountSwitcher.addAccount", "accountSwitcher.empty.addAccount"]
      #expect(allowedIDs.contains(addButton.identifier ?? ""))
    }

    private func activeWindowScene() async throws -> UIWindowScene {
      var scene: UIWindowScene?
      for _ in 0..<100 where scene == nil {
        scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if scene == nil { try await Task.sleep(for: .milliseconds(100)) }
      }
      return try #require(scene)
    }
  }
#endif
