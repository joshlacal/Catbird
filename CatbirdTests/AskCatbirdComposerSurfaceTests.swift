#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Ask Catbird composer surface")
  struct AskCatbirdComposerSurfaceTests {
    @Test("Proposal hint renders on a backed surface only when an unresolved proposal exists")
    func proposalHintSurfaceVisibility() async throws {
      let windowScene = try await activeWindowScene()
      let shown = try await proposalHintView(hasUnresolvedProposal: true, in: windowScene)
      #expect(shown != nil)
      #expect((shown?.bounds.height ?? 0) > 0)

      let hidden = try await proposalHintView(hasUnresolvedProposal: false, in: windowScene)
      #expect(hidden == nil)
    }

    private func proposalHintView(
      hasUnresolvedProposal: Bool,
      in windowScene: UIWindowScene
    ) async throws -> UIView? {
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

      for _ in 0..<20 {
        window.layoutIfNeeded()
        if let match = descendants(of: host.view).first(where: {
          $0.accessibilityIdentifier == "ask-catbird-proposal-hint"
        }) {
          return match
        }
        if !hasUnresolvedProposal {
          let composerFound = descendants(of: host.view).contains {
            $0.accessibilityIdentifier == "ask-catbird-composer"
          }
          if composerFound { return nil }
        }
        try await Task.sleep(for: .milliseconds(50))
      }
      return nil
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
