#if os(iOS)
  import SwiftUI
  import UIKit

  extension ChatComposerCapabilities {
    /// The first message of a new one-to-one chat is text only: it creates the conversation
    /// (for encrypted chats it travels inside the request). The rest arrives once it exists.
    static func firstMessage(_ kind: ChatConversationKind) -> ChatComposerCapabilities {
      ChatComposerCapabilities(
        attachments: [], allowsVoice: false, allowsEdit: false, allowsReply: false,
        characterLimit: kind == .bluesky ? ChatManager.maxMessageGraphemes : nil)
    }
  }

  /// Bridges SwiftUI mention-row taps to the mounted UIKit `ChatComposerView` without
  /// mutating SwiftUI state inside `updateUIView`.
  @MainActor
  private final class DirectChatDraftComposerBridge {
    weak var composer: ChatComposerView?
  }

  /// The shared chat composer on the new one-to-one chat screen, so writing the first message
  /// looks and behaves exactly like writing in the conversation it creates — including
  /// `@handle` mention suggestions directly above the bar.
  struct DirectChatDraftComposer: View {
    @Binding var text: String
    let kind: ChatConversationKind
    let isSendBlocked: Bool
    var mentionSource: ChatMentionSource?
    var mentionRefreshToken: String?
    var onSend: (String) -> Void

    @State private var mentionSuggester: ChatMentionSuggester?
    @State private var composerBridge = DirectChatDraftComposerBridge()

    var body: some View {
      VStack(spacing: Space.xs) {
        if let suggester = mentionSuggester, suggester.isPresented {
          ChatMentionSuggestionListView(
            suggestions: suggester.suggestions,
            selectedIndex: suggester.selectedIndex,
            showsInChatBadge: suggester.showsInChatBadge,
            onSelect: { candidate in
              composerBridge.composer?.selectMentionCandidate(candidate)
            }
          )
          .padding(.horizontal, Space.md)
          .transition(.opacity)
        }

        DirectChatDraftComposerRepresentable(
          text: $text,
          kind: kind,
          isSendBlocked: isSendBlocked,
          mentionSuggester: mentionSuggester,
          bridge: composerBridge,
          onSend: onSend
        )
      }
      .catbirdAnimation(Motion.instant, value: mentionSuggester?.isPresented ?? false)
      .onAppear {
        syncMentionSuggester(with: mentionSource)
      }
      .onChange(of: kind) { _, _ in
        syncMentionSuggester(with: mentionSource)
      }
      .onChange(of: mentionRefreshToken) { _, _ in
        syncMentionSuggester(with: mentionSource)
        mentionSuggester?.refreshIfActive()
      }
    }

    private func syncMentionSuggester(with source: ChatMentionSource?) {
      guard let source else {
        mentionSuggester?.dismiss(rememberCurrentQuery: false)
        mentionSuggester = nil
        return
      }
      if let existing = mentionSuggester {
        existing.updateSource(source)
      } else {
        mentionSuggester = ChatMentionSuggester(source: source)
      }
    }

    static func placeholder(for kind: ChatConversationKind) -> String {
      switch kind {
      case .encrypted:
        String(localized: "Encrypted message", comment: "Placeholder in the composer of a new encrypted chat")
      case .bluesky:
        String(localized: "Bluesky DM", comment: "Placeholder in the composer of a new Bluesky DM")
      }
    }
  }

  private struct DirectChatDraftComposerRepresentable: UIViewRepresentable {
    @Binding var text: String
    let kind: ChatConversationKind
    let isSendBlocked: Bool
    let mentionSuggester: ChatMentionSuggester?
    let bridge: DirectChatDraftComposerBridge
    var onSend: (String) -> Void
    @Environment(\.fontManager) private var fontManager

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ChatComposerView {
      let composer = ChatComposerView(fontManager: fontManager)
      composer.delegate = context.coordinator
      // The composer opts out of autoresizing for its transcript host; here SwiftUI sizes it
      // by frame, so the frame must become its width.
      composer.translatesAutoresizingMaskIntoConstraints = true
      composer.accessibilityIdentifier = "directChatDraft.composer"
      composer.textView.accessibilityIdentifier = "directChatDraft.composer.text"
      composer.sendButton.accessibilityIdentifier = "directChatDraft.send"
      composer.attachExternalMentionSuggester(mentionSuggester)
      bridge.composer = composer
      return composer
    }

    func updateUIView(_ composer: ChatComposerView, context: Context) {
      context.coordinator.parent = self
      bridge.composer = composer
      composer.attachExternalMentionSuggester(mentionSuggester)
      let capabilities = ChatComposerCapabilities.firstMessage(kind)
      if composer.capabilities != capabilities { composer.capabilities = capabilities }
      if composer.text != text { composer.text = text }
      if composer.isSendBlocked != isSendBlocked { composer.isSendBlocked = isSendBlocked }
      let placeholder = DirectChatDraftComposer.placeholder(for: kind)
      if composer.placeholderText != placeholder { composer.placeholderText = placeholder }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ChatComposerView, context: Context) -> CGSize? {
      guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
      let height = uiView.systemLayoutSizeFitting(
        CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
      return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, ChatComposerDelegate {
      var parent: DirectChatDraftComposerRepresentable?

      func composerDidChangeText(_ composer: ChatComposerView, text: String) { parent?.text = text }
      func composerDidTapSend(_ composer: ChatComposerView, text: String) {
        // The composer has cleared itself; mirror that before the send so the binding does
        // not write the text back.
        parent?.text = ""
        parent?.onSend(text)
      }
      func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {
        composer.invalidateIntrinsicContentSize()
      }
      func composerDidFocus(_ composer: ChatComposerView) {}
      func composerDidRemoveAttachment(_ composer: ChatComposerView) {}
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
