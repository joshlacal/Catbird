#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Ask Catbird composer surface")
  struct AskCatbirdComposerSurfaceTests {
    @Test("Proposal hint renders on a backed surface only when an unresolved proposal exists")
    func proposalHintSurfaceVisibility() throws {
      func proposalHintView(hasUnresolvedProposal: Bool) -> UIView? {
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
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        defer {
          window.isHidden = true
          window.rootViewController = nil
        }
        func find(in view: UIView) -> UIView? {
          if view.accessibilityIdentifier == "ask-catbird-proposal-hint" { return view }
          for subview in view.subviews {
            if let match = find(in: subview) { return match }
          }
          return nil
        }
        return find(in: host.view)
      }

      let shown = try #require(proposalHintView(hasUnresolvedProposal: true))
      #expect(shown.bounds.height > 0)
      #expect(proposalHintView(hasUnresolvedProposal: false) == nil)
    }
  }
#endif
