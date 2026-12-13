#if os(macOS)
import CatbirdMLSCore
import Petrel
import SwiftUI

// MARK: - macOS Bluesky Conversation Detail

/// Displays a single Bluesky DM conversation on macOS using the shared ChatListView
/// for message rendering and UnifiedInputBar for composition.
struct MacOSBlueskyConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  let convoId: String

  @State private var controller: BlueskyConversationDetailController
  @State private var showingEmojiPicker = false
  @State private var emojiPickerMessageID: String?
  @State private var showingReportSheet = false
  @State private var messageToReport: String?
  @State private var showingPostPicker = false
  @State private var isOnScreen = false

  init(convoId: String) {
    self.convoId = convoId
    _controller = State(initialValue: BlueskyConversationDetailController(convoId: convoId))
  }

  private var chatNavigationPath: Binding<NavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  private var chatManager: ChatManager {
    appState.chatManager
  }

  private var currentConversation: ChatBskyConvoDefs.ConvoView? {
    controller.currentConversation(in: chatManager)
  }

  private var isOtherMemberDeleted: Bool {
    controller.isOtherMemberDeleted(in: chatManager, currentUserDID: appState.userDID)
  }

  private var unavailableComposerReason: String? {
    controller.unavailableComposerReason(in: chatManager, currentUserDID: appState.userDID)
  }

  var body: some View {
    Group {
      if let dataSource = controller.dataSource {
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
            controller.requestDeleteMessage(id: message.id)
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
        .overlay {
          transcriptStateOverlay
        }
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
    .task(id: "\(appState.userDID):\(convoId)") {
      await controller.loadInitialMessages(appState: appState)
    }
    .onAppear {
      isOnScreen = true
      controller.handleOnAppear(appState: appState, isChatTabSelection: true)
      controller.updateReadGate(
        isOnScreen: true,
        isAtBottom: true,
        isSceneActive: scenePhase == .active
      )
    }
    .onChange(of: scenePhase) { _, phase in
      controller.updateReadGate(
        isOnScreen: isOnScreen,
        isAtBottom: true,
        isSceneActive: phase == .active
      )
    }
    .onChange(of: controller.dataSource?.messages.count) { oldCount, newCount in
      guard let oldCount, let newCount, newCount > oldCount else { return }
      if controller.dataSource?.messages.last?.isFromCurrentUser == false {
        controller.notifyIncomingMessageArrived()
      }
    }
    .onDisappear {
      isOnScreen = false
      controller.handleOnDisappear(appState: appState)
    }
    .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
      guard let messageID = emojiPickerMessageID else { return }
      controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
      emojiPickerMessageID = nil
    }
    .alert("Delete Message", isPresented: $controller.showingDeleteAlert) {
      Button("Cancel", role: .cancel) {
        controller.cancelDeleteMessage()
      }
      Button("Delete", role: .destructive) {
        Task { await controller.confirmDeleteMessage(appState: appState) }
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
    guard let draft = controller.dataSource?.draft else { return }
    draft.value.attachedEmbed = PendingChatShare.makePreviewEmbed(from: post)
    draft.value.postRef = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
  }

  // MARK: - Transcript States

  @ViewBuilder
  private var transcriptStateOverlay: some View {
    switch controller.transcriptOverlayState {
    case .none:
      EmptyView()
    case .loading:
      ProgressView()
        .allowsHitTesting(false)
        .fixedSize(horizontal: false, vertical: true)
    case .empty:
      CatbirdEmptyState(
        "Say Hello",
        message: "This conversation is brand new. The first message is yours.",
        mood: .curious
      )
      .fixedSize(horizontal: false, vertical: true)
    case .interrupted:
      ContentUnavailableView {
        Label("Messages Not Loaded", systemImage: "bubble.left")
      } description: {
        Text("Try again to load this conversation.")
      } actions: {
        Button("Try Again") {
          Task { await controller.reloadMessages(appState: appState) }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    case .failed(let message):
      ContentUnavailableView {
        Label("Couldn’t Load Messages", systemImage: "wifi.exclamationmark")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again") {
          Task { await controller.reloadMessages(appState: appState) }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - Conversation Info

  private var conversationTitle: String {
    controller.conversationTitle(
      in: chatManager,
      currentUserDID: appState.userDID,
      fallback: String(
        localized: "Messages",
        comment: "Fallback navigation title for a direct message conversation on macOS"
      )
    )
  }

  /// Verified badge for a 1:1 conversation header only (single other member).
  private var conversationBadgeKind: VerificationBadgeKind? {
    controller.conversationBadgeKind(in: chatManager, currentUserDID: appState.userDID)
  }
}
#endif
