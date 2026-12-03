#if DEBUG && os(iOS)
import SwiftUI
import UIKit

/// Hosts the production composer outside a transcript, for offline fixtures that
/// show a staged post (share-to-chat) without opening a conversation.
struct ChatComposerFixtureView: UIViewRepresentable {
  @Binding var text: String
  @Binding var attachedPost: ChatSharedPostPreview?
  var onSend: () -> Void
  @Environment(\.fontManager) private var fontManager

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> ChatComposerView {
    let composer = ChatComposerView(fontManager: fontManager)
    composer.capabilities = .bluesky(characterLimit: ChatManager.maxMessageGraphemes)
    composer.delegate = context.coordinator
    return composer
  }

  func updateUIView(_ composer: ChatComposerView, context: Context) {
    context.coordinator.parent = self
    if composer.text != text { composer.text = text }
    composer.attachment = attachedPost.map(BlueskyConversationTranscript.attachment(for:))
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: ChatComposerView, context: Context) -> CGSize? {
    let width = proposal.width ?? uiView.bounds.width
    let height = uiView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    ).height
    return CGSize(width: width, height: height)
  }

  @MainActor
  final class Coordinator: NSObject, ChatComposerDelegate {
    var parent: ChatComposerFixtureView?

    func composerDidChangeText(_ composer: ChatComposerView, text: String) { parent?.text = text }
    func composerDidTapSend(_ composer: ChatComposerView, text: String) { parent?.onSend() }
    func composerDidRemoveAttachment(_ composer: ChatComposerView) { parent?.attachedPost = nil }
    func composerDidFocus(_ composer: ChatComposerView) {}
    func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {
      composer.invalidateIntrinsicContentSize()
    }
    func composerDidTapAttach(_ composer: ChatComposerView) {}
    func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {}
    func composerDidTapPhoto(_ composer: ChatComposerView) {}
    func composerDidTapGif(_ composer: ChatComposerView) {}
    func composerDidTapSharePost(_ composer: ChatComposerView) {}
    func composerDidPasteImage(_ composer: ChatComposerView, data: Data) {}
    func composerDidTapCancelReply(_ composer: ChatComposerView) {}
    func composerDidTapCancelEdit(_ composer: ChatComposerView) {}
    func composerDidStartVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidLockVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidStopVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidCancelVoiceRecording(_ composer: ChatComposerView) {}
    func composerDidTapSendVoice(_ composer: ChatComposerView) {}
    func composerDidTapDiscardVoice(_ composer: ChatComposerView) {}
  }
}
#endif
