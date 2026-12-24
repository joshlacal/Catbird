#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Message reactions", .serialized)
  struct ChatReactionAccessibilityTests {
    @Test("Reaction groups and Show reactors wrap without giving up their touch targets", arguments: [false, true])
    func reactionTargets(outgoing: Bool) async throws {
      let reactions = ["👍", "❤️", "👍", "🙂", "🎉", "✨", "🦉"].enumerated().map { index, emoji in
        UnifiedReaction(
          messageID: "local", emoji: emoji, senderDID: "test-\(index)",
          isFromCurrentUser: index == 0, reactedAt: nil
        )
      }
      let content = UnifiedMessageReactions(
        reactions: reactions, isCurrentUser: outgoing, onReactionTapped: { _ in }, onReactionLongPress: { _ in }
      )
      .dynamicTypeSize(.accessibility3)

      let size = CGSize(width: 230, height: 280)
      let buttons = try await elements(in: content, size: size).filter { $0.traits.contains(.button) }
      #expect(buttons.count == Set(reactions.map(\.emoji)).count + 1)
      #expect(buttons.contains { $0.label == String(localized: "Show reactors") })
      let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
      for (index, button) in buttons.enumerated() {
        // Converting a trailing-aligned screen frame back to local coordinates
        // can return 43.99999999999999 for a 44-point side.
        let shortestSide = min(button.frame.width, button.frame.height)
        #expect(shortestSide >= ControlHeight.minHitTarget - 0.0001, "Reaction target: \(button.frame)")
        #expect(bounds.contains(button.frame))
        for other in buttons.dropFirst(index + 1) {
          #expect(!button.frame.insetBy(dx: 0.5, dy: 0.5).intersects(other.frame))
        }
      }
    }

    @Test("The transcript's loading indicator has a spoken label")
    func loadingLabel() async throws {
      let state = BlueskyOverlayUIState()
      state.overlay = .loading
      let overlay = BlueskyTranscriptStateOverlayView(state: state, onRetry: {})
      let labels = try await elements(in: overlay, size: CGSize(width: 320, height: 160))
      #expect(labels.contains { $0.label == String(localized: "Loading…") })
    }

    private func elements(in content: some View, size: CGSize) async throws -> [AppAccessibility.Element] {
      let restore = AppAccessibility.enable()
      defer { restore() }
      // The accessibility walk converts screen coordinates through the window's scene.
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let parent = UIViewController()
      window.rootViewController = parent
      let host = UIHostingController(rootView: content)
      parent.addChild(host)
      parent.view.addSubview(host.view)
      host.view.frame = CGRect(origin: .zero, size: size)
      host.didMove(toParent: parent)
      window.isHidden = false
      defer { window.isHidden = true }

      let deadline = ContinuousClock.now.advanced(by: .seconds(4))
      var result: [AppAccessibility.Element]
      repeat {
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        result = AppAccessibility.elements(in: host.view)
      } while result.isEmpty && ContinuousClock.now < deadline
      #expect(host.view.bounds.size == size)
      return result
    }
  }
#endif
