#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Ask Catbird composer surface", .serialized)
  struct AskCatbirdComposerSurfaceTests {
    @Test("Proposal hint renders on a backed surface only when an unresolved proposal exists")
    func proposalHintSurfaceVisibility() async throws {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let windowScene = try await activeWindowScene()
      let expectedHint = String(localized: "Review the proposed action above, or send a message to dismiss it.")

      let shownElements = try await composerElements(hasUnresolvedProposal: true, in: windowScene)
      let shownHint = try #require(
        shownElements.first {
          $0.identifier == "ask-catbird-proposal-hint" || $0.label == expectedHint
        }
      )
      #expect(shownHint.frame.height > 0)
      #expect(shownHint.frame.width > 0)

      let hiddenElements = try await composerElements(hasUnresolvedProposal: false, in: windowScene)
      #expect(
        hiddenElements.contains {
          $0.identifier == "ask-catbird-send" || $0.label == String(localized: "Send message")
        }
      )
      #expect(
        !hiddenElements.contains {
          $0.identifier == "ask-catbird-proposal-hint" || $0.label == expectedHint
        }
      )
    }

    private func composerElements(
      hasUnresolvedProposal: Bool,
      in windowScene: UIWindowScene
    ) async throws -> [AppAccessibility.Element] {
      let composer = AskCatbirdComposer(
        text: .constant(""),
        attachedCandidates: [],
        reattachableCandidates: [],
        isResponding: false,
        isDisabled: false,
        hasUnresolvedProposal: hasUnresolvedProposal,
        onSend: {},
        onStop: {}
      )
      let host = UIHostingController(rootView: composer)
      let window = UIWindow(windowScene: windowScene)
      window.rootViewController = host
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let deadline = ContinuousClock.now.advanced(by: .seconds(4))
      var elements: [AppAccessibility.Element] = []
      let sendLabel = String(localized: "Send message")
      repeat {
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        elements = AppAccessibility.elements(in: host.view)
      } while !elements.contains(where: { $0.identifier == "ask-catbird-send" || $0.label == sendLabel })
        && ContinuousClock.now < deadline
      return elements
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
