#if os(macOS)
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - macOS Bluesky Conversation Detail

/// Displays a single Bluesky DM conversation on macOS using the shared ChatListView
/// for message rendering and UnifiedInputBar for composition.
struct MacOSBlueskyConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  let convoId: String

  @State private var dataSource: BlueskyConversationDataSource?
  @State private var showingEmojiPicker = false
  @State private var emojiPickerMessageID: String?
  @State private var showingDeleteAlert = false
  @State private var messageToDelete: String?
  @State private var showingReportSheet = false
  @State private var messageToReport: String?
  @State private var showingPostPicker = false

  private var chatNavigationPath: Binding<NavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  private var chatManager: ChatManager {
    appState.chatManager
  }

  private var currentConversation: ChatBskyConvoDefs.ConvoView? {
    chatManager.conversations.first(where: { $0.id == convoId })
  }

  private var conversationBlockState: BlueskyConversationBlockState {
    currentConversation?.moderationBlockState(currentUserDID: appState.userDID) ?? .none
  }

  private var isOtherMemberDeleted: Bool {
    guard let convo = currentConversation, !convo.isGroupConversation else { return false }
    guard let otherMember = convo.directDisplayMember(currentUserDID: appState.userDID) else { return false }
    return otherMember.isDeletedBlueskyChatAccount
  }

  private var isConversationLocked: Bool {
    currentConversation?.isLockedForSending ?? false
  }

  private var unavailableComposerReason: String? {
    if conversationBlockState.isBlocked {
      switch conversationBlockState {
      case .directBlock, .listBlock:
        return String(localized: "You blocked this account. Unblock to send messages.", comment: "Footer notice in macOS Bluesky DM when viewer blocked the peer")
      case .blockedBy:
        return String(localized: "You can’t message this account.", comment: "Footer notice in macOS Bluesky DM when peer blocked the viewer")
      case .none:
        return nil
      }
    }
    if isConversationLocked {
      return String(localized: "This group chat is locked", comment: "Footer notice in macOS Bluesky DM when group is locked")
    }
    if isOtherMemberDeleted {
      return String(localized: "This account has been deleted", comment: "Footer notice in macOS Bluesky DM when account is deleted")
    }
    return nil
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSBlueskyConvo")

  var body: some View {
    Group {
      if let dataSource {
        let canCompose = unavailableComposerReason == nil
        let draft = dataSource.draft.value
        ChatListView(
          dataSource: dataSource,
          navigationPath: chatNavigationPath,
          onRequestEmojiPicker: { messageID in
            emojiPickerMessageID = messageID
            showingEmojiPicker = true
          },
          onReply: canCompose
            ? { message in
              guard !message.isSystemMessage, message.canReply else { return }
              dataSource.draft.value.replyTarget = message
            }
            : nil,
          onReportMessage: { message in
            messageToReport = message.id
            showingReportSheet = true
          },
          onDeleteMessage: { message in
            messageToDelete = message.id
            showingDeleteAlert = true
          },
          attachedEmbed: stagedPostEmbed(from: draft),
          onRemoveEmbed: {
            dataSource.draft.value.attachedEmbed = nil
            dataSource.draft.value.postRef = nil
          },
          onAttachTapped: canCompose ? { showingPostPicker = true } : nil,
          replyBannerTitle: draft.replyTarget.map {
            String(
              localized: "Replying to \($0.senderDisplayName)",
              comment: "Reply banner title showing who is being replied to"
            )
          },
          replyBannerText: draft.replyTarget?.text,
          onCancelReply: {
            dataSource.draft.value.replyTarget = nil
          },
          isOtherMemberDeleted: isOtherMemberDeleted,
          unavailableComposerReason: unavailableComposerReason
        )
      } else {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(theme.surface(.canvas))
    .navigationTitle(conversationTitle)
    .toolbar {
      ToolbarItem(placement: .principal) {
        HStack(spacing: Space.xs) {
          Text(conversationTitle)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          if let badgeKind = conversationBadgeKind {
            VerificationBadgeView(kind: badgeKind)
              .appFont(AppTextRole.caption)
          }
          Image(systemName: "bubble.left.and.bubble.right")
            .catbirdSymbol(.inline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      ToolbarItem(placement: .primaryAction) {
        ConversationToolbarMenu(conversation: currentConversation)
      }
    }
    .task {
      ensureDataSource()
      if let dataSource {
        await dataSource.loadMessages()
      }
    }
    .onAppear {
      ensureDataSource()
      Task {
        await chatManager.markConversationAsRead(convoId: convoId)
      }
      chatManager.startMessagePolling(for: convoId)
      appState.chatHeartbeatManager.viewAppeared()
    }
    .onDisappear {
      chatManager.stopMessagePolling(for: convoId)
      appState.chatHeartbeatManager.viewDisappeared()
    }
    .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
      guard let messageID = emojiPickerMessageID else { return }
      dataSource?.addReaction(messageID: messageID, emoji: emoji)
      emojiPickerMessageID = nil
    }
    .alert("Delete Message", isPresented: $showingDeleteAlert) {
      Button("Cancel", role: .cancel) {
        messageToDelete = nil
      }
      Button("Delete", role: .destructive) {
        if let messageId = messageToDelete {
          Task { await dataSource?.deleteMessageForMe(messageID: messageId) }
        }
        messageToDelete = nil
      }
    } message: {
      Text("This will delete the message for you. Others will still be able to see it.")
    }
    .sheet(isPresented: $showingReportSheet, onDismiss: { messageToReport = nil }) {
      if let messageId = messageToReport,
         !convoId.isEmpty,
         let originalMessage = chatManager.originalMessagesMap[convoId]?[messageId]
      {
        ReportChatMessageView(
          message: originalMessage,
          convoId: convoId,
          onDismiss: { showingReportSheet = false }
        )
        .environment(appState)
        .frame(minWidth: 420, minHeight: 460)
      }
    }
    .sheet(isPresented: $showingPostPicker) {
      MLSPostPickerView { post in
        attachPickedPost(post)
      }
      .environment(appState)
      .frame(minWidth: 460, minHeight: 520)
    }
  }

  // MARK: - Composer Helpers

  private func stagedPostEmbed(from draft: BlueskyConversationDraft) -> UnifiedEmbed? {
    guard let preview = draft.attachedEmbed else { return nil }
    let authorLabel = preview.authorDisplayName ?? preview.authorHandle.map { "@\($0)" }
    return .post(
      PostEmbedData(
        uri: draft.postRef?.uri.uriString() ?? "",
        cid: draft.postRef?.cid.string ?? "",
        authorDID: "",
        authorHandle: authorLabel,
        text: preview.text
      )
    )
  }

  @MainActor
  private func attachPickedPost(_ post: AppBskyFeedDefs.PostView) {
    guard let draft = dataSource?.draft else { return }
    draft.value.attachedEmbed = PendingChatShare.makePreviewEmbed(from: post)
    draft.value.postRef = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
  }

  // MARK: - Data Source

  @MainActor
  private func ensureDataSource() {
    guard dataSource == nil else { return }
    dataSource = BlueskyConversationDataSource(
      chatManager: chatManager,
      convoID: convoId,
      currentUserDID: appState.userDID,
      appState: appState,
      pendingSendStore: .shared
    )
  }

  // MARK: - Conversation Info

  private var conversationTitle: String {
    currentConversation?.displayTitle(currentUserDID: appState.userDID)
      ?? String(localized: "Messages", comment: "Fallback navigation title for a direct message conversation on macOS")
  }

  /// Verified badge for a 1:1 conversation header only (single other member).
  private var conversationBadgeKind: VerificationBadgeKind? {
    guard let convo = currentConversation, !convo.isGroupConversation else {
      return nil
    }
    guard let first = convo.directDisplayMember(currentUserDID: appState.userDID) else { return nil }
    return VerificationBadge.kind(for: first.verification, did: first.did)
  }
}
#endif
