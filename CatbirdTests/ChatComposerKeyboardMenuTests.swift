#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import Catbird

/// The chat composer's plus button with the glass menu drawn over the keyboard
/// (`KeyboardMenu`, shared with the post composer) and with the system menu.
@MainActor
@Suite("Chat composer keyboard menu")
struct ChatComposerKeyboardMenuTests {
  private func makeComposer(
    capabilities: ChatComposerCapabilities,
    usesKeyboardMenu: Bool
  ) -> ChatComposerView {
    let composer = ChatComposerView(fontManager: FontManager())
    composer.usesKeyboardMenu = usesKeyboardMenu
    composer.capabilities = capabilities
    return composer
  }

  @Test("With the glass menu the plus button opens no system menu")
  func glassMenuReplacesSystemMenu() {
    let composer = makeComposer(capabilities: .encrypted, usesKeyboardMenu: true)
    #expect(composer.attachButton.menu == nil)
    #expect(!composer.attachButton.showsMenuAsPrimaryAction)
    #expect(composer.attachButton.isEnabled)
  }

  @Test("The glass menu lists the chat's attachments with the first nearest the button")
  func glassMenuRows() {
    let encrypted = makeComposer(capabilities: .encrypted, usesKeyboardMenu: true)
    let sections = encrypted.keyboardMenuSections
    #expect(sections.count == 1)
    #expect(sections.first?.iconStyle == .filled)
    #expect(sections.first?.entries.map(\.id) == ["post", "gif", "photo"])

    let bluesky = makeComposer(capabilities: .bluesky(characterLimit: 1000), usesKeyboardMenu: true)
    #expect(bluesky.keyboardMenuSections.first?.entries.map(\.id) == ["post"])
  }

  @Test("A glass menu row reports its attachment kind to the delegate")
  func glassMenuRowActions() throws {
    let composer = makeComposer(capabilities: .encrypted, usesKeyboardMenu: true)
    let spy = AttachmentPickSpy()
    composer.delegate = spy
    let entries = try #require(composer.keyboardMenuSections.first?.entries)
    for entry in entries { entry.action() }
    #expect(spy.picks == ["post", "gif", "photo"])
  }

  @Test("Without the glass menu the system menu keeps the chat's attachments in order")
  func systemMenuStays() throws {
    let composer = makeComposer(capabilities: .encrypted, usesKeyboardMenu: false)
    let menu = try #require(composer.attachButton.menu)
    #expect(composer.attachButton.showsMenuAsPrimaryAction)
    #expect(menu.children.count == 3)
    let photoTitle = try #require(ChatComposerAttachmentKind.photo.menuTitle)
    #expect(menu.children.first?.title == String(localized: photoTitle))
  }

  @Test("Turning the glass menu on later swaps out the system menu")
  func switchingMenus() {
    let composer = makeComposer(capabilities: .encrypted, usesKeyboardMenu: false)
    #expect(composer.attachButton.menu != nil)
    composer.usesKeyboardMenu = true
    #expect(composer.attachButton.menu == nil)
    #expect(!composer.attachButton.showsMenuAsPrimaryAction)
  }

  @Test("A composer off screen opens no glass menu")
  func noMenuWithoutWindow() {
    let composer = makeComposer(capabilities: .encrypted, usesKeyboardMenu: true)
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
