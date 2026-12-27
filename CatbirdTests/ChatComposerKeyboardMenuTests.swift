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
      #expect(sections.first?.entries.map(\.id) == ["post", "gif", "bluemoji", "photo"])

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
      #expect(spy.picks == ["post", "gif", "bluemoji", "photo"])
    }

    @Test("Bluemoji opens its picker without sending or disturbing the draft")
    func bluemojiPickerOnlyStages() throws {
      let container = UIView()
      let host = ChatComposerHost(containerView: container, draftStore: ChatComposerDraftStore())
      let fonts = FontManager()
      var picks = 0
      var sends = 0
      var config = InlineComposerConfig(
        capabilities: .encrypted,
        onSend: { _ in sends += 1 },
        onAttachTapped: {},
        onBluemojiPicker: { picks += 1 }
      )
      host.update(config: config, fontManager: fonts)
      let composer = try #require(host.composer)
      composer.text = "draft"
      let entry = try #require(composer.keyboardMenuSections.first?.entries.first { $0.id == "bluemoji" })
      entry.action()
      #expect(picks == 1)
      #expect(sends == 0)
      #expect(composer.text == "draft")

      config.isSendBlocked = true
      host.update(config: config, fontManager: fonts)
      let blocked = try #require(composer.keyboardMenuSections.first?.entries.first { $0.id == "bluemoji" })
      #expect(blocked.isDisabled)
      entry.action()
      #expect(picks == 1)
      #expect(composer.text == "draft")
      config.isSendBlocked = false
      config.isEditMode = true
      host.update(config: config, fontManager: fonts)
      entry.action()
      config.isEditMode = false
      config.capabilities = .bluesky(characterLimit: 1000)
      host.update(config: config, fontManager: fonts)
      entry.action()
      #expect(picks == 1)
      #expect(sends == 0)
      withExtendedLifetime(container) {}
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
    func composerDidTapBluemoji(_ composer: ChatComposerView) { picks.append("bluemoji") }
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
