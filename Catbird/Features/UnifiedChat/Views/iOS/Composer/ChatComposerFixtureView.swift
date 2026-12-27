#if DEBUG && os(iOS)
  import SwiftUI
  import UIKit

  /// Hosts the production composer outside a transcript, for offline fixtures that
  /// stage an image without sending a message or opening a real conversation.
  struct ChatComposerFixtureView: UIViewRepresentable {
    @Binding var text: String
    @Binding var stagedImage: ChatComposerAttachment?
    var onBluemoji: () -> Void
    var onSend: () -> Void
    @Environment(\.fontManager) private var fontManager

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ChatComposerView {
      let composer = ChatComposerView(fontManager: fontManager)
      composer.capabilities = .encrypted
      composer.delegate = context.coordinator
      return composer
    }

    func updateUIView(_ composer: ChatComposerView, context: Context) {
      context.coordinator.parent = self
      if composer.text != text { composer.text = text }
      composer.attachment = stagedImage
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
      func composerDidRemoveAttachment(_ composer: ChatComposerView) { parent?.stagedImage = nil }
      func composerDidTapBluemoji(_ composer: ChatComposerView) { parent?.onBluemoji() }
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
  /// The picker and the composer use their real menu, image preparation and
  /// thumbnail rendering. No transport or logged-in account is needed.
  struct BluemojiChatPreview: View {
    @State private var draft = "Look what I found"
    @State private var staged: ChatComposerAttachment?
    @State private var showingPicker = false
    @State private var error = false
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      NavigationStack {
        VStack(spacing: Space.md) {
          Spacer()
          if error { CatbirdNotice(tone: .warning, message: "Couldn’t prepare the attachment.") }
          ChatComposerFixtureView(
            text: $draft, stagedImage: $staged, onBluemoji: { showingPicker = true }, onSend: {})
        }
        .background(theme.surface(.canvas))
        .navigationTitle("Draft message")
        .sheet(isPresented: $showingPicker) {
          BluemojiPicker { data, alt in
            do {
              let image = try MLSImageSender.prepareImageForUpload(from: data)
              staged = ChatComposerAttachment(
                kind: .photo, subtitle: alt, thumbnail: MLSImageSender.makePreviewThumbnail(from: image.data))
              error = false
            } catch {
              self.error = true
            }
          }
        }
      }
    }
  }
#endif
