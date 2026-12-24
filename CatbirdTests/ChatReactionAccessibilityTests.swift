#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Message reactions", .serialized)
  struct ChatReactionAccessibilityTests {
    @Test("Reaction groups and Show reactors wrap without giving up their touch targets", arguments: [false, true])
    func reactionTargets(outgoing: Bool) throws {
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

      let restore = AppAccessibility.enable()
      defer { restore() }
      let host = UIHostingController(rootView: content)
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 230, height: 280))
      defer { window.isHidden = true }
      window.rootViewController = host
      window.isHidden = false
      host.view.frame = window.bounds
      host.view.layoutIfNeeded()

      let buttons = AppAccessibility.elements(in: host.view).filter { $0.traits.contains(.button) }
      #expect(buttons.count == Set(reactions.map(\.emoji)).count + 1)
      #expect(buttons.contains { $0.label == String(localized: "Show reactors") })
      let bounds = window.bounds.insetBy(dx: -0.5, dy: -0.5)
      for (index, button) in buttons.enumerated() {
        #expect(min(button.frame.width, button.frame.height) >= ControlHeight.minHitTarget)
        #expect(bounds.contains(button.frame))
        for other in buttons.dropFirst(index + 1) {
          #expect(!button.frame.insetBy(dx: 0.5, dy: 0.5).intersects(other.frame))
        }
      }
    }

    @Test("The transcript's loading indicator has a spoken label")
    func loadingLabel() {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let state = BlueskyOverlayUIState()
      state.overlay = .loading
      let host = UIHostingController(rootView: BlueskyTranscriptStateOverlayView(state: state, onRetry: {}))
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 160))
      defer { window.isHidden = true }
      window.rootViewController = host
      window.isHidden = false
      host.view.layoutIfNeeded()
      let elements = AppAccessibility.elements(in: host.view)
      #expect(elements.contains { $0.label == String(localized: "Loading…") })
    }
  }
#endif
