#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Account switcher toolbar")
  struct AccountSwitcherToolbarTests {
    @Test("Toolbar does not duplicate the Add Account action")
    func toolbarOmitsDuplicateAddAccountButton() throws {
      let host = UIHostingController(
        rootView: AccountSwitcherView(showsDismissButton: false)
          .environment(AppStateManager.shared)
      )
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = host
      window.makeKeyAndVisible()
      host.view.frame = window.bounds
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      func allViews(in root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap(allViews(in:))
      }

      let navBarItems = allViews(in: host.view)
        .compactMap { $0 as? UINavigationBar }
        .flatMap { $0.items ?? [] }
        .flatMap { ($0.leftBarButtonItems ?? []) + ($0.rightBarButtonItems ?? []) }
      #expect(!navBarItems.contains { $0.accessibilityLabel == "Add Account" })
    }
  }
#endif
