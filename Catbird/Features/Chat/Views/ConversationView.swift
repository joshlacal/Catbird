import SwiftUI
import OSLog
import Petrel
// import MCEmojiPicker

#if os(iOS)

// MARK: - Conversation View (Using Unified Chat UI)

struct ConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dismiss) private var dismiss
  let convoId: String
  /// Whether ChatTabView shows this view for its selection, at the root of its detail stack,
  /// rather than pushed onto a navigation stack.
  var isChatTabSelection = false

  @State private var controller: BlueskyConversationDetailController
  @State private var draftAccountDID: String?
  @State private var draftSceneID: UUID?
  @State private var shareAwaitingReplacement: PendingChatShare?
  @State private var showShareReplacement = false
    private var chatNavigationPath: Binding<CatbirdNavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  @State private var showingReportSheet = false
  @State private var messageToReport: String?
  @State private var showingEmojiPicker = false
  @State private var selectedEmoji = ""
  @State private var emojiPickerMessageID: String?
  @State private var showingConversationInfo = false
  @State private var showingPostPicker = false

  init(convoId: String, isChatTabSelection: Bool = false) {
    self.convoId = convoId
    self.isChatTabSelection = isChatTabSelection
    _controller = State(initialValue: BlueskyConversationDetailController(convoId: convoId))
  }

  private var chatManager: ChatManager {
    appState.chatManager
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "ConversationView")

  private var isCurrentScene: Bool {
    !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
  }

  // MARK: - Data Source Management

  @MainActor
  private func ensureUnifiedDataSource() {
    guard isCurrentScene else { return }
    if controller.dataSource == nil || draftAccountDID != sceneContext.accountDID || draftSceneID != sceneContext.sceneID {
      draftAccountDID = sceneContext.accountDID
      draftSceneID = sceneContext.sceneID
    }
    controller.ensureDataSource(appState: appState)
  }

  @MainActor
  private func consumePendingShareIfNeeded() {
    guard isCurrentScene,
          draftAccountDID == sceneContext.accountDID,
          draftSceneID == sceneContext.sceneID,
          let pending = PendingChatShareStore.shared.peek(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID, convoId: convoId
          ),
          let draft = controller.dataSource?.draft else { return }
    if let existing = draft.value.postRef, existing != pending.postRef {
      shareAwaitingReplacement = pending
      showShareReplacement = true
      return
    }
    applyPendingShare(pending)
  }

  @MainActor
  private func applyPendingShare(_ pending: PendingChatShare) {
    guard isCurrentScene,
          draftAccountDID == sceneContext.accountDID,
          draftSceneID == sceneContext.sceneID,
          let draft = controller.dataSource?.draft,
          let owned = PendingChatShareStore.shared.consume(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID,
            convoId: convoId, expectedID: pending.id
          ) else { return }
    owned.apply(to: &draft.value)
  }

  /// Stages a post picked from the composer's plus menu, keeping text and reply.
  @MainActor
  private func attachPickedPost(_ post: AppBskyFeedDefs.PostView) {
    guard isCurrentScene, let draft = controller.dataSource?.draft else { return }
    draft.value.attachedEmbed = PendingChatShare.makePreviewEmbed(from: post)
    draft.value.postRef = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
  }

  /// Applies a Siri/Shortcuts draft (Messages-schema intents) targeting this
  /// conversation, only when the composer is empty so typed text is never lost.
  @MainActor
  private func consumePendingDraftIfNeeded() {
    guard isCurrentScene,
          draftAccountDID == sceneContext.accountDID,
          draftSceneID == sceneContext.sceneID,
          let dataSource = controller.dataSource,
          dataSource.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          let pending = ChatDraftHandoff.shared.peek(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID,
            conversationID: convoId
          ),
          let owned = ChatDraftHandoff.shared.consume(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID,
            conversationID: convoId, expectedID: pending.id
          ) else { return }
    dataSource.draftText = owned.text
  }

  var body: some View {
      Group {
        chatContent
          .task(id: "\(appState.userDID):\(convoId)") {
            // Initialize data source before loading
            ensureUnifiedDataSource()
            consumePendingShareIfNeeded()
            consumePendingDraftIfNeeded()
            await controller.loadInitialMessages(appState: appState)
          }
    }
    .catbirdMeasure(.feed)
    // Applied outside the Measure.feed width cap so the Dim/Black theme fills the
    // whole detail column on iPad, not just the transcript strip.
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .chatConversationHeaderOverhang(onTap: { showingConversationInfo = true })
    .navigationTitle(conversationTitle)
    .toolbarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .principal) {
        ChatConversationHeader(title: conversationTitle, onTap: { showingConversationInfo = true }) {
          headerAvatar
        }
      }
      ToolbarItem(placement: .primaryAction) {
        ConversationToolbarMenu(conversation: chatManager.conversations.first { $0.id == convoId })
      }
    }
    .sheet(isPresented: $showingPostPicker) {
      MLSPostPickerView { post in
        attachPickedPost(post)
      }
    }
    .sheet(isPresented: $showingConversationInfo) {
      if let currentConversation {
        ConversationManagementView(conversation: currentConversation)
      }
    }
    .onAppear {
      ensureUnifiedDataSource()
      consumePendingShareIfNeeded()
      consumePendingDraftIfNeeded()
      // Read state follows the transcript's read gate (ChatReadGate), not appearance.
      controller.handleOnAppear(appState: appState, isChatTabSelection: isChatTabSelection)
    }
    .onChange(of: PendingChatShareStore.shared.revision) { _, _ in
      consumePendingShareIfNeeded()
    }
    .onChange(of: sceneContext.isInvalidated) { _, isInvalidated in
      if isInvalidated {
        shareAwaitingReplacement = nil
        showShareReplacement = false
      }
    }
    .alert("Replace Shared Post?", isPresented: $showShareReplacement) {
      Button("Keep Current", role: .cancel) {
        if isCurrentScene, let pending = shareAwaitingReplacement {
          PendingChatShareStore.shared.consume(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID,
            convoId: convoId, expectedID: pending.id
          )
        }
        shareAwaitingReplacement = nil
      }
      Button("Replace Post") {
        if let pending = shareAwaitingReplacement { applyPendingShare(pending) }
        shareAwaitingReplacement = nil
      }
    } message: {
      Text("Your message already has a post attached. Your text and reply will be kept.")
    }
    .onReceive(NotificationCenter.default.publisher(for: ChatDraftHandoff.didStoreDraft)) { _ in
      consumePendingDraftIfNeeded()
    }
    .onDisappear {
      controller.handleOnDisappear(appState: appState)
    }
    .alert("Delete for Me?", isPresented: $controller.showingDeleteAlert) {
      Button("Cancel", role: .cancel) {
        controller.cancelDeleteMessage()
      }
      Button("Delete", role: .destructive) {
        Task { await controller.confirmDeleteMessage(appState: appState) }
      }
    } message: {
      Text("The message will be removed for you. Others in the conversation will still see it.")
    }
    .sheet(isPresented: $showingReportSheet, onDismiss: { messageToReport = nil }) {
      if let messageId = messageToReport,
         !convoId.isEmpty,
         let originalMessage = chatManager.originalMessagesMap[convoId]?[messageId] {
        ReportChatMessageView(
          message: originalMessage,
          convoId: convoId,
          onDismiss: { showingReportSheet = false }
        )
      }
    }
  }
  
  // MARK: - Chat Content
  
  @ViewBuilder
  private var chatContent: some View {
    if let dataSource = controller.dataSource {
      BlueskyConversationTranscript(
        dataSource: dataSource,
        convoId: convoId,
        accountDID: sceneContext.accountDID,
        navigationPath: chatNavigationPath,
        showsComposer: controller.showsComposer(in: chatManager, currentUserDID: appState.userDID),
        onRequestEmojiPicker: { messageID in
          emojiPickerMessageID = messageID
          showingEmojiPicker = true
        },
        onMessageLongPress: { message in
          presentMessageActions(for: message)
        },
        onDeleteMessage: { message in
          controller.requestDeleteMessage(id: message.id)
        },
        onReportMessage: { message in
          messageToReport = message.id
          showingReportSheet = true
        },
        onDraftEmptied: { consumePendingDraftIfNeeded() },
        onSharePost: { showingPostPicker = true }
      )
      .overlay {
        transcriptStateOverlay
      }
      .onChange(of: selectedEmoji) { _, newEmoji in
        guard let messageID = emojiPickerMessageID, !newEmoji.isEmpty else { return }
        dataSource.addReaction(messageID: messageID, emoji: newEmoji)
        showingEmojiPicker = false
        selectedEmoji = ""
        emojiPickerMessageID = nil
      }
      .onChange(of: showingEmojiPicker) { _, isPresented in
        if !isPresented {
          selectedEmoji = ""
          emojiPickerMessageID = nil
        }
      }
      .chatTranscriptViewport {
        if chatNavigationPath.wrappedValue.isEmpty {
          if conversationBlockState.isBlocked {
            BlockedConversationFooter(
              convoId: convoId,
              isGroup: currentConversation?.isGroupConversation ?? false,
              blockState: conversationBlockState,
              onUnblocked: {
                Task {
                  await chatManager.refreshConversation(convoId: convoId)
                }
              },
              onLeft: {
                if !chatNavigationPath.wrappedValue.isEmpty {
                  chatNavigationPath.wrappedValue.removeLast()
                }
                dismiss()
              }
            )
          } else if isConversationLocked {
            lockedConversationBanner
          } else if isOtherMemberDeleted {
            deletedAccountBanner
          }
        }
      }
      .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
        selectedEmoji = emoji
      }
    } else {
      // Show loading while data source is being created
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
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
        ErrorStateView(
          message: String(
            localized: "Try again to load this conversation.",
            comment: "Error state message when a conversation stopped loading before it finished."),
          title: String(
            localized: "Messages Not Loaded",
            comment: "Error state title when a conversation stopped loading before it finished."),
          style: .overlay,
          retryAction: { Task { await controller.reloadMessages(appState: appState) } }
        )
        .fixedSize(horizontal: false, vertical: true)
      case .failed(let message):
        ErrorStateView(
          message: message,
          title: String(localized: "Couldn’t Load Messages", comment: "Error state title when messages fail to load."),
          systemImage: "wifi.exclamationmark",
          style: .overlay,
          retryAction: { Task { await controller.reloadMessages(appState: appState) } }
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }

    // MARK: - Deleted Account Banner

    private var deletedAccountBanner: some View {
      HStack(spacing: 8) {
        Image(systemName: "person.slash")
          .foregroundStyle(.secondary)
        Text("This account has been deleted")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 16)
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
  }

    // MARK: - Locked Conversation Banner

    private var lockedConversationBanner: some View {
      HStack(spacing: 8) {
        Image(systemName: "lock.fill")
          .foregroundStyle(.secondary)
        Text("This group chat is locked")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 16)
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    }
  
  // MARK: - Message Actions
  
  private func presentMessageActions(for message: BlueskyMessageAdapter) {
    PlatformHaptics.soft()
  }

  private var currentConversation: ChatBskyConvoDefs.ConvoView? {
    controller.currentConversation(in: chatManager)
  }

  private var conversationBlockState: BlueskyConversationBlockState {
    controller.conversationBlockState(in: chatManager, currentUserDID: appState.userDID)
  }

  private var isOtherMemberDeleted: Bool {
    controller.isOtherMemberDeleted(in: chatManager, currentUserDID: appState.userDID)
  }

  private var isConversationLocked: Bool {
    controller.isConversationLocked(in: chatManager)
  }

  @ViewBuilder
  private var headerAvatar: some View {
    let size = ChatConversationHeaderMetrics.avatarSize
    if let convo = currentConversation, convo.isGroupConversation {
      MLSGroupAvatarView(
        participants: convo.displayMembersExcludingCurrentUser(currentUserDID: appState.userDID).map { member in
          MLSParticipantViewModel(
            id: member.did.didString(),
            handle: member.handle.description,
            displayName: member.displayName,
            avatarURL: member.finalAvatarURL()
          )
        },
        size: size
      )
    } else {
      ChatProfileAvatarView(
        profile: currentConversation?.directDisplayMember(currentUserDID: appState.userDID),
        size: size
      )
    }
  }

  // Compute conversation title based on the other member
  private var conversationTitle: String {
    controller.conversationTitle(
      in: chatManager,
      currentUserDID: appState.userDID,
      fallback: String(localized: "Chat", comment: "Fallback navigation title for a direct conversation")
    )
  }
}

#if DEBUG
#Preview("ConversationView") {
  NavigationStack {
    ConversationView(convoId: "preview-conversation-id")
  }
  .previewWithAuthenticatedState()
}
#endif

#endif
