#if os(iOS)
import Petrel
import SwiftUI

/// The Bluesky DM transcript with the shared UIKit composer mounted inside it.
/// Reading the draft here (not in `ConversationView.body`) keeps keystrokes
/// from re-evaluating the whole conversation screen.
struct BlueskyConversationTranscript: View {
  let dataSource: BlueskyConversationDataSource
  let convoId: String
  let accountDID: String
    @Binding var navigationPath: CatbirdNavigationPath
  /// `false` while a blocked, locked or deleted-account footer replaces the composer.
  let showsComposer: Bool
  var onRequestEmojiPicker: (String) -> Void
  var onMessageLongPress: (BlueskyMessageAdapter) -> Void
  var onDeleteMessage: (BlueskyMessageAdapter) -> Void
  var onReportMessage: (BlueskyMessageAdapter) -> Void
  /// The draft became empty, so a waiting Siri/Shortcuts handoff may apply.
  var onDraftEmptied: () -> Void
  var onSharePost: () -> Void

  var body: some View {
    ChatCollectionViewBridge(
      dataSource: dataSource,
      navigationPath: $navigationPath,
      onMessageLongPress: onMessageLongPress,
      onRequestEmojiPicker: onRequestEmojiPicker,
      onRetryMessage: { messageID in
        Task { await dataSource.retryFailedSend(pendingID: messageID) }
      },
      onReply: { message in
        guard !message.isSystemMessage, message.canReply else { return }
        dataSource.draft.value.replyTarget = message
      },
      composerConfig: showsComposer ? composerConfig : nil,
      onDeleteMessage: onDeleteMessage,
      onReportMessage: onReportMessage
    )
  }

  private var composerConfig: InlineComposerConfig {
    let draft = dataSource.draft.value
    return InlineComposerConfig(
      capabilities: .bluesky(characterLimit: ChatManager.maxMessageGraphemes),
      onSend: { _ in
        dataSource.submitDraft()
        // Sending empties the draft without a keystroke, so say so here.
        onDraftEmptied()
      },
      onAttachTapped: {},
      onPostPicker: onSharePost,
      attachment: draft.attachedEmbed.map(Self.attachment(for:)),
      onEmbedRemoved: {
        dataSource.draft.value.attachedEmbed = nil
        dataSource.draft.value.postRef = nil
      },
      reply: draft.replyTarget.map { ChatComposerReply(senderName: $0.senderDisplayName, text: $0.text) },
      onCancelReply: { dataSource.draft.value.replyTarget = nil },
      boundText: draft.text,
      onTextChanged: { text in
        dataSource.draftText = text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          onDraftEmptied()
        }
      },
      draftKey: ChatComposerDraftKey(accountDID: accountDID, conversationID: convoId),
        smartReply: ChatSmartReplyConversation(threadID: convoId, selfIDs: [accountDID]),
        mentionSource: dataSource.makeMentionSource()
    )
  }

  static func attachment(for post: ChatSharedPostPreview) -> ChatComposerAttachment {
    let author = post.authorDisplayName ?? post.authorHandle.map { "@\($0)" }
    let parts = [author, post.text].compactMap { $0 }.filter { !$0.isEmpty }
    return ChatComposerAttachment(
      kind: .post, subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "), thumbnail: nil)
  }
}
#endif
