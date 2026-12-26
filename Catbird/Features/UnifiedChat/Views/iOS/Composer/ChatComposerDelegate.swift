#if os(iOS)
import UIKit

// MARK: - Composer Mode

enum ComposerMode: Equatable {
  case compose
  case recording(locked: Bool)
  case preview(duration: TimeInterval, waveform: [Float])
}

// MARK: - Staged Content

/// What the attached-content row shows.
struct ChatComposerAttachment: Equatable {
  var kind: ChatComposerAttachmentKind
  /// Secondary line, for example a shared post's author and text.
  var subtitle: String?
  var thumbnail: UIImage?
}

/// The message a reply is being written to.
struct ChatComposerReply: Equatable {
  var senderName: String?
  var text: String
}

// MARK: - Delegate

@MainActor
protocol ChatComposerDelegate: AnyObject {
  func composerDidFocus(_ composer: ChatComposerView)
  /// Called inside the animation that changes the composer's height, so the
  /// transcript's inset moves in the same animation.
  func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat)
  func composerDidChangeText(_ composer: ChatComposerView, text: String)
  func composerDidTapSend(_ composer: ChatComposerView, text: String)
  func composerDidTapAttach(_ composer: ChatComposerView)
  func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool)
  func composerDidTapPhoto(_ composer: ChatComposerView)
    func composerDidTapBluemoji(_ composer: ChatComposerView)
  func composerDidTapGif(_ composer: ChatComposerView)
  func composerDidTapSharePost(_ composer: ChatComposerView)
  func composerDidPasteImage(_ composer: ChatComposerView, data: Data)
  func composerDidRemoveAttachment(_ composer: ChatComposerView)
  func composerDidTapCancelReply(_ composer: ChatComposerView)
  func composerDidTapCancelEdit(_ composer: ChatComposerView)

  // Voice recording lifecycle
  func composerDidStartVoiceRecording(_ composer: ChatComposerView)
  func composerDidLockVoiceRecording(_ composer: ChatComposerView)
  func composerDidStopVoiceRecording(_ composer: ChatComposerView)
  func composerDidCancelVoiceRecording(_ composer: ChatComposerView)
  func composerDidTapSendVoice(_ composer: ChatComposerView)
  func composerDidTapDiscardVoice(_ composer: ChatComposerView)
}

  // Draft-only delegates have no encrypted conversation to attach images to.
  extension ChatComposerDelegate {
    func composerDidTapBluemoji(_ composer: ChatComposerView) {}
  }
#endif
