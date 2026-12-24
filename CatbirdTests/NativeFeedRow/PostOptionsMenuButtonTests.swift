#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Hosted post options")
  struct PostOptionsMenuButtonTests {
    @Test("Taps near the edge of a compact header open its menu")
    func hostedOptionsTarget() throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      defer { window.isHidden = true }

      let header = Color.clear.frame(width: 36, height: 24).overlay {
        PostOptionsMenuButton(accessibilityLabel: "Options", accessibilityIdentifier: nil) { [] }
      }
      let host = UIHostingController(rootView: header)
      let view = try #require(host.view)
      view.frame = CGRect(x: 50, y: 150, width: 240, height: 120)
      window.addSubview(view)
      window.isHidden = false
      view.layoutIfNeeded()

      let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      let button = try #require(view.hitTest(center, with: nil) as? PostOptionsMenuButtonView)
      #expect(min(button.bounds.width, button.bounds.height) >= ControlHeight.minHitTarget)
      for offset: CGFloat in [-19, 19] {
        let point = CGPoint(x: center.x + offset, y: center.y + offset)
        #expect(view.hitTest(point, with: nil) === button)
      }
    }
  }
#endif
