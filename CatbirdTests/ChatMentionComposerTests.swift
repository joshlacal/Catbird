#if os(iOS)
  import Foundation
  import Testing
  import UIKit
  @testable import Catbird

  extension ChatMentionSuggestionsTests {
    @Test("iOS ChatComposerView inserts mention at cursor, preserves trailing text, and does not send on accept")
    @MainActor
    func iosComposerMentionSelectionAndCursor() {
      final class SpyDelegate: ChatComposerDelegate {
        var sentMessages: [String] = []
        var changedTexts: [String] = []
        func composerDidFocus(_ composer: ChatComposerView) {}
        func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {}
        func composerDidChangeText(_ composer: ChatComposerView, text: String) { changedTexts.append(text) }
        func composerDidTapSend(_ composer: ChatComposerView, text: String) { sentMessages.append(text) }
        func composerDidTapAttach(_ composer: ChatComposerView) {}
        func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {}
        func composerDidTapPhoto(_ composer: ChatComposerView) {}
        func composerDidTapGif(_ composer: ChatComposerView) {}
        func composerDidTapSharePost(_ composer: ChatComposerView) {}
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

      let composer = ChatComposerView(fontManager: FontManager())
      let spy = SpyDelegate()
      composer.delegate = spy
      composer.configureMentionSource(
        .encryptedLocalOnly(
          currentUserDID: "did:plc:self",
          members: {
            [
              ChatMentionCandidate(
                did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice", isLocalMember: true)
            ]
          }
        )
      )

      composer.textView.text = "Hello @al world"
      composer.textView.selectedRange = NSRange(location: 9, length: 0)
      composer.textDidChange(fromUser: true)

      #expect(composer.activeMentionSuggester?.isPresented == true)
      let accepted = composer.acceptSelectedMention()
      #expect(accepted)
      #expect(composer.text == "Hello @alice.bsky.social  world")
      #expect(
        composer.textView.selectedRange
          == NSRange(location: ("Hello @alice.bsky.social " as NSString).length, length: 0))
      #expect(composer.activeMentionSuggester?.isPresented == false)
      #expect(spy.sentMessages.isEmpty)
    }
  }
#endif
