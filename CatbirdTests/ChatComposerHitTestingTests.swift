#if os(iOS)
import Testing
import UIKit
@testable import Catbird

/// Taps on the composer must reach its controls: the voice panel overlays the
/// input row and must never swallow a tap meant for the text view.
@Suite("Chat composer hit testing")
@MainActor
struct ChatComposerHitTestingTests {
  private func mountedComposer(capabilities: ChatComposerCapabilities) throws -> (UIWindow, ChatComposerView) {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    let composer = ChatComposerView(fontManager: FontManager())
    composer.capabilities = capabilities
    root.view.addSubview(composer)
    NSLayoutConstraint.activate([
      composer.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
      composer.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
      composer.bottomAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.bottomAnchor)
    ])
    window.layoutIfNeeded()
    return (window, composer)
  }

  private func hit(_ view: UIView, in window: UIWindow) -> UIView? {
    let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window)
    return window.hitTest(center, with: nil)
  }

  @Test("A tap on the text reaches the text view", arguments: [
    ChatComposerCapabilities.bluesky(characterLimit: 1000), .encrypted
  ])
  func textViewReceivesTaps(capabilities: ChatComposerCapabilities) throws {
    let (window, composer) = try mountedComposer(capabilities: capabilities)
    defer { window.isHidden = true }
    let target = try #require(hit(composer.textView, in: window))
    #expect(target === composer.textView || target.isDescendant(of: composer.textView))
  }

  @Test("A tap on the plus button reaches the plus button")
  func attachButtonReceivesTaps() throws {
    let (window, composer) = try mountedComposer(capabilities: .encrypted)
    defer { window.isHidden = true }
    let target = try #require(hit(composer.attachButton, in: window))
    #expect(target === composer.attachButton || target.isDescendant(of: composer.attachButton))
  }
}
#endif
