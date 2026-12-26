#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Message request page", .serialized)
  struct MessageRequestDetailTests {
    @Test("Report and Block are tall enough to hit")
    func safetyButtons() async throws {
      let item = try #require(FixtureMessageRequestsStore(empty: false).item(withID: "bsky:maya"))
      let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let restore = AppAccessibility.enable()
      let window = UIWindow(windowScene: windowScene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      let page = UIHostingController(
        rootView: MessageRequestDetailView(
          item: item, inFlight: nil, onOpenProfile: { _ in }, onAccept: {}, onDecline: {}, onBlock: {}, onReport: {}))
      window.rootViewController = page
      window.makeKeyAndVisible()
      defer {
        window.isHidden = true
        window.rootViewController = nil
        restore()
      }

      for title in ["Report", "Block"] {
        var button: AppAccessibility.Element?
        for _ in 0..<100 where button == nil {
          page.view.layoutIfNeeded()
          button = AppAccessibility.elements(in: page.view).first { $0.label == title }
          if button == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let frame = try #require(button?.frame, "\(title) is missing")
        #expect(frame.height >= ControlHeight.minHitTarget, "\(title): \(frame)")
        #expect(frame.width >= ControlHeight.minHitTarget, "\(title): \(frame)")
      }
    }
  }
#endif
