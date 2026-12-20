#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import Catbird

/// The chat composer's plus button with the glass menu drawn over the keyboard
/// (`KeyboardMenu`, shared with the post composer).
@MainActor
@Suite("Chat composer keyboard menu")
struct ChatComposerKeyboardMenuTests {
  private func makeComposer(capabilities: ChatComposerCapabilities) -> ChatComposerView {
    let composer = ChatComposerView(fontManager: FontManager())
    composer.capabilities = capabilities
    return composer
  }

  @Test("With the glass menu the plus button opens no system menu")
  func glassMenuReplacesSystemMenu() {
    let composer = makeComposer(capabilities: .encrypted)
    #expect(composer.attachButton.menu == nil)
    #expect(!composer.attachButton.showsMenuAsPrimaryAction)
    #expect(composer.attachButton.isEnabled)
  }

  @Test("The glass menu lists the chat's attachments with the first nearest the button")
  func glassMenuRows() {
    let encrypted = makeComposer(capabilities: .encrypted)
    let sections = encrypted.keyboardMenuSections
    #expect(sections.count == 1)
    #expect(sections.first?.iconStyle == .filled)
    #expect(sections.first?.entries.map(\.id) == ["post", "gif", "photo"])

    let bluesky = makeComposer(capabilities: .bluesky(characterLimit: 1000))
    #expect(bluesky.keyboardMenuSections.first?.entries.map(\.id) == ["post"])
  }

  @Test("A glass menu row reports its attachment kind to the delegate")
  func glassMenuRowActions() throws {
    let composer = makeComposer(capabilities: .encrypted)
    let spy = AttachmentPickSpy()
    composer.delegate = spy
    let entries = try #require(composer.keyboardMenuSections.first?.entries)
    for entry in entries { entry.action() }
    #expect(spy.picks == ["post", "gif", "photo"])
  }

  @Test("A composer off screen opens no glass menu")
  func noMenuWithoutWindow() {
    let composer = makeComposer(capabilities: .encrypted)
    composer.attachTapped()
    #expect(!composer.keyboardMenu.isPresented)
    #expect(!composer.isKeyboardMenuOpen)
  }
}

@MainActor
private final class AttachmentPickSpy: ChatComposerDelegate {
  var picks: [String] = []

  func composerDidTapPhoto(_ composer: ChatComposerView) { picks.append("photo") }
  func composerDidTapGif(_ composer: ChatComposerView) { picks.append("gif") }
  func composerDidTapSharePost(_ composer: ChatComposerView) { picks.append("post") }

  func composerDidFocus(_ composer: ChatComposerView) {}
  func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {}
  func composerDidChangeText(_ composer: ChatComposerView, text: String) {}
  func composerDidTapSend(_ composer: ChatComposerView, text: String) {}
  func composerDidTapAttach(_ composer: ChatComposerView) {}
  func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {}
  func composerDidPasteImage(_ composer: ChatComposerView, data: Data) {}
  func composerDidRemoveAttachment(_ composer: ChatComposerView) {}
  func composerDidTapCancelReply(_ composer: ChatComposerView) {}
  func composerDidTapCancelEdit(_ composer: ChatComposerView) {}
  func composerDidStartVoiceRecording(_ composer: ChatComposerView) {}
  func composerDidLockVoiceRecording(_ composer: ChatComposerView) {}
  func composerDidStopVoiceRecording(_ composer: ChatComposerView) {}
  func composerDidCancelVoiceRecording(_ composer: ChatComposerView) {}
  func composerDidTapSendVoice(_ composer: ChatComposerView) {}
  func composerDidTapDiscardVoice(_ composer: ChatComposerView) {}
}
#endif
