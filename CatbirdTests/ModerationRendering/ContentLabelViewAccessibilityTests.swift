#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// Each post label chip is its own button: VoiceOver reaches every chip by its label name, and
  /// activating a chip opens the details sheet, as a tap does.
  @MainActor
  @Suite("Moderation rendering: post label chip accessibility", .serialized, .timeLimit(.minutes(1)))
  struct ContentLabelViewAccessibilityTests {
    private func cause(_ value: String) throws -> ModerationCause {
      let definition = try #require(KnownLabels.definitions[value])
      let label = try RenderingFixtures.label(value)
      return ModerationCause(
        kind: .label(
          .init(
            label: label, labelDef: definition, target: .content,
            setting: .warn, behavior: definition.behaviors.content, noOverride: false)),
        source: .labeler(label.src),
        priority: 7)
    }

    private func waitForChips(
      in view: UIView,
      identifiers: [String]
    ) async throws -> [String: AppAccessibility.Element] {
      var found: [String: AppAccessibility.Element] = [:]
      for _ in 0..<40 where found.count < identifiers.count {
        view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        let elements = AppAccessibility.elements(in: view)
        found = Dictionary(
          identifiers.compactMap { identifier in
            elements.first { $0.identifier == identifier }.map { (identifier, $0) }
          },
          uniquingKeysWith: { first, _ in first }
        )
      }
      return found
    }

    @Test("Each post label chip is a VoiceOver button and activating it opens the details sheet")
    func chipActivationOpensDetails() async throws {
      let restoreAccessibility = AppAccessibility.enable()
      defer { restoreAccessibility() }
      let causes = [try cause("porn"), try cause("graphic-media")]
      // The reserved invalid domain keeps the details sheet's labeler lookup off the network.
      let client = await ATProtoClient(
        baseURL: try #require(URL(string: "https://label-summary.invalid")))
      let state = AppState(userDID: "did:plc:labelsummaryviewer", client: client)
      defer { state.cleanup() }

      let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 640)
      let host = UIHostingController(rootView: ContentLabelView(causes: causes).environment(state))
      window.rootViewController = host
      window.makeKeyAndVisible()
      defer {
        window.isHidden = true
        previousKeyWindow?.makeKey()
      }

      let expectedIdentifiers = ["postLabelChip.porn", "postLabelChip.graphic-media"]
      let chipsByIdentifier = try await waitForChips(in: host.view, identifiers: expectedIdentifiers)
      let chips = try zip(causes, expectedIdentifiers).map { cause, identifier in
        let chip = try #require(
          chipsByIdentifier[identifier],
          "VoiceOver must reach the \(cause.labelCause?.label.val ?? "") post label chip"
        )
        let title = ModerationPresentation.title(for: cause)
        #expect(chip.label == "Post label: \(title)")
        #expect(
          chip.traits.contains(.button),
          "VoiceOver must announce the \(cause.labelCause?.label.val ?? "") chip as a button"
        )
        return chip
      }

      #expect(chips[1].object.accessibilityActivate())
      for _ in 0..<40 where host.presentedViewController == nil {
        try await Task.sleep(for: .milliseconds(25))
      }
      #expect(host.presentedViewController != nil, "Activation must present the label details sheet")
      host.presentedViewController?.dismiss(animated: false)
    }
  }
#endif
