#if os(iOS)
  import SwiftUI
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

    @Test("Only the active composer mode is available to VoiceOver")
    func voiceControlVisibility() throws {
      let (window, composer) = try mountedComposer(capabilities: .encrypted)
      defer { window.isHidden = true }
      let panel = composer.voicePanel

      func check(input: Bool, recording: Bool, preview: Bool) {
        #expect(composer.inputRow.accessibilityElementsHidden == !input)
        #expect(panel.accessibilityElementsHidden == input)
        #expect((panel.recordingStack.window === window) == recording)
        #expect((panel.previewStack.window === window) == preview)
        #expect(panel.subviews.count == (input ? 0 : 1))
      }

      check(input: true, recording: false, preview: false)
      composer.setMode(.recording(locked: false), animated: false)
      check(input: false, recording: true, preview: false)
      composer.setMode(.recording(locked: true), animated: false)
      check(input: false, recording: true, preview: false)
      composer.setMode(.preview(duration: 1, waveform: []), animated: false)
      check(input: false, recording: false, preview: true)
      composer.setMode(.compose, animated: false)
      check(input: true, recording: false, preview: false)
      composer.setMode(.recording(locked: true), animated: false)
      check(input: false, recording: true, preview: false)
      composer.setMode(.compose, animated: false)
      check(input: true, recording: false, preview: false)
    }

    @Test("A mounted message prompt follows the current palette and contrast")
    func promptContrast() throws {
      let (window, composer) = try mountedComposer(capabilities: .bluesky(characterLimit: 1000))
      defer { window.isHidden = true }
      for dark in [false, true] {
        for increased in [false, true] {
          composer.traitOverrides.userInterfaceStyle = dark ? .dark : .light
          composer.traitOverrides.accessibilityContrast = increased ? .high : .normal
          composer.updateTraitsIfNeeded()
          let theme = CatbirdThemeColors.resolve(
            colorScheme: dark ? .dark : .light, isHighContrast: increased)
          #expect(composer.placeholderLabel.textColor == UIColor(theme.text(.secondary)))
          #expect(theme.textSRGB(.secondary).contrastRatio(with: theme.surfaceSRGB(.canvas)) >= 4.5)
          #expect(!composer.placeholderLabel.isAccessibilityElement)
          #expect(composer.textView.accessibilityLabel == composer.placeholderLabel.text)
        }
      }
    }

    @Test("An open composer follows font changes without losing the draft or cursor")
    func typographyChanges() async throws {
      let (window, composer) = try mountedComposer(capabilities: .bluesky(characterLimit: 1000))
      defer { window.isHidden = true }
      composer.text = "A local draft"
      let selection = NSRange(location: 3, length: 2)
      composer.textView.selectedRange = selection
      let original = try #require(composer.textView.font)
      composer.fontManager.fontSize = "extraLarge"
      for _ in 0..<40 where composer.textView.font == original { await Task.yield() }
      let larger = try #require(composer.textView.font)
      #expect(larger.pointSize > original.pointSize)
      #expect(composer.placeholderLabel.font == larger)
      composer.fontManager.fontSize = "default"
      for _ in 0..<40 where composer.textView.font == larger { await Task.yield() }
      #expect(composer.textView.font == original)
      #expect(composer.text == "A local draft")
      #expect(composer.textView.selectedRange == selection)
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

  @Test("A tap just outside the plus button still reaches it")
  func attachButtonMarginReceivesTaps() throws {
    let (window, composer) = try mountedComposer(capabilities: .encrypted)
    defer { window.isHidden = true }
    let button = composer.attachButton
    let margin = (ControlHeight.minHitTarget - button.bounds.width) / 2
    #expect(margin > 1, "The plus button draws smaller than the minimum touch target")
    let outside = button.convert(CGPoint(x: -(margin - 1), y: button.bounds.midY), to: window)
    #expect(window.hitTest(outside, with: nil) === button)
    let above = button.convert(CGPoint(x: button.bounds.midX, y: -(margin - 1)), to: window)
    #expect(window.hitTest(above, with: nil) === button)
  }

  @Test("A tap just outside the trailing control still reaches it")
  func trailingControlMarginReceivesTaps() throws {
    let (window, composer) = try mountedComposer(capabilities: .encrypted)
    defer { window.isHidden = true }
    let button = composer.sendButton
    let margin = (ControlHeight.minHitTarget - button.bounds.width) / 2
    let outside = button.convert(CGPoint(x: button.bounds.maxX + margin - 1, y: button.bounds.midY), to: window)
    let target = window.hitTest(outside, with: nil)
    #expect(target === composer.sendButton || target === composer.voiceButton)
  }

  @Test("The widened margin never takes a tap meant for the text")
  func textKeepsItsEdgeTaps() throws {
    let (window, composer) = try mountedComposer(capabilities: .encrypted)
    defer { window.isHidden = true }
    let textView = composer.textView
    let edge = textView.convert(CGPoint(x: 1, y: textView.bounds.midY), to: window)
    let target = try #require(window.hitTest(edge, with: nil))
    #expect(target === textView || target.isDescendant(of: textView))
  }
}
#endif
