import SwiftUI
import OSLog
import Petrel
//import MCEmojiPicker

#if os(iOS)

// MARK: - Conversation View (Using Unified Chat UI)

struct ConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.horizontalSizeClass) private var hSizeClass
  @Environment(\.dismiss) private var dismiss
  let convoId: String
  /// Whether ChatTabView shows this view for its selection, at the root of its detail stack,
  /// rather than pushed onto a navigation stack.
  var isChatTabSelection = false

  private var contentMaxWidth: CGFloat {
    hSizeClass == .compact ? .infinity : 600
  }
  @State private var unifiedDataSource: BlueskyConversationDataSource?
  @State private var isInitialized = false
  @State private var draftAccountDID: String?
  @State private var draftSceneID: UUID?
  @State private var shareAwaitingReplacement: PendingChatShare?
  @State private var showShareReplacement = false
  private var chatNavigationPath: Binding<NavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  @State private var showingReportSheet = false
  @State private var messageToReport: String?
  @State private var showingDeleteAlert = false
  @State private var messageToDelete: String?
  @State private var showingEmojiPicker = false
  @State private var selectedEmoji = ""
  @State private var emojiPickerMessageID: String?
  @State private var showingConversationInfo = false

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
    guard isCurrentScene, unifiedDataSource == nil else { return }
    draftAccountDID = sceneContext.accountDID
    draftSceneID = sceneContext.sceneID
    unifiedDataSource = BlueskyConversationDataSource(
      chatManager: chatManager,
      convoID: convoId,
      currentUserDID: appState.userDID,
      appState: appState
    )
  }

  @MainActor
  private func consumePendingShareIfNeeded() {
    guard isCurrentScene,
          draftAccountDID == sceneContext.accountDID,
          draftSceneID == sceneContext.sceneID,
          let pending = PendingChatShareStore.shared.peek(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID, convoId: convoId
          ),
          let draft = unifiedDataSource?.draft else { return }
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
          let draft = unifiedDataSource?.draft,
          let owned = PendingChatShareStore.shared.consume(
            sceneID: sceneContext.sceneID, accountDID: sceneContext.accountDID,
            convoId: convoId, expectedID: pending.id
          ) else { return }
    owned.apply(to: &draft.value)
  }

  /// Applies a Siri/Shortcuts draft (Messages-schema intents) targeting this
  /// conversation, only when the composer is empty so typed text is never lost.
  @MainActor
  private func consumePendingDraftIfNeeded() {
    guard isCurrentScene,
          draftAccountDID == sceneContext.accountDID,
          draftSceneID == sceneContext.sceneID,
          let dataSource = unifiedDataSource,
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
          .task {
            // Initialize data source before loading
            ensureUnifiedDataSource()
            consumePendingShareIfNeeded()
            consumePendingDraftIfNeeded()
            if let dataSource = unifiedDataSource {
              await dataSource.loadMessages()
            }
            isInitialized = true
          }
    }
    .frame(maxWidth: contentMaxWidth)
    // Applied outside the 600pt width cap so the Dim/Black theme fills the
    // whole detail column on iPad, not just the transcript strip.
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .chatConversationHeaderOverhang(onTap: { showingConversationInfo = true })
    .navigationTitle(conversationTitle)
    .toolbarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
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
    .sheet(isPresented: $showingConversationInfo) {
      if let currentConversation {
        ConversationManagementView(conversation: currentConversation)
      }
    }
    .onAppear {
      ensureUnifiedDataSource()
      consumePendingShareIfNeeded()
      consumePendingDraftIfNeeded()
      Task {
        await chatManager.markConversationAsRead(convoId: convoId)
      }
      chatManager.conversationViewAppeared(convoId, isChatTabSelection: isChatTabSelection)
      appState.chatHeartbeatManager.viewAppeared()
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
      chatManager.conversationViewDisappeared(convoId)
      appState.chatHeartbeatManager.viewDisappeared()
    }
    .alert("Delete for Me?", isPresented: $showingDeleteAlert) {
      Button("Cancel", role: .cancel) {
        messageToDelete = nil
      }
      Button("Delete", role: .destructive) {
        if let messageId = messageToDelete {
          Task {
            await unifiedDataSource?.deleteMessage(messageID: messageId)
          }
        }
        messageToDelete = nil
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
    if let dataSource = unifiedDataSource {
      ChatCollectionViewBridge(
        dataSource: dataSource,
        navigationPath: chatNavigationPath,
        onMessageLongPress: { message in
          presentMessageActions(for: message)
        },
        onRequestEmojiPicker: { messageID in
          emojiPickerMessageID = messageID
          showingEmojiPicker = true
        },
        onRetryMessage: { messageID in
          Task {
            await dataSource.retryFailedSend(pendingID: messageID)
          }
        },
        onReply: { message in
          guard !message.isSystemMessage, message.canReply else { return }
          dataSource.draft.value.replyTarget = message
        },
        onDeleteMessage: { message in
          messageToDelete = message.id
          showingDeleteAlert = true
        },
        onReportMessage: { message in
          messageToReport = message.id
          showingReportSheet = true
        }
      )
      .overlay {
        transcriptStateOverlay(dataSource: dataSource)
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
          } else {
            ConversationInputBar(
              dataSource: dataSource,
              convoId: convoId,
              onDraftEmptied: { consumePendingDraftIfNeeded() }
            )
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
  private func transcriptStateOverlay(dataSource: BlueskyConversationDataSource) -> some View {
    if dataSource.messages.isEmpty {
      Group {
        switch dataSource.messageLoadState {
        case .idle, .loading:
          ProgressView()
            .allowsHitTesting(false)
        case .loaded:
          ContentUnavailableView(
            "No Messages Yet",
            systemImage: "bubble.left",
            description: Text("Send a message to start the conversation.")
          )
          .allowsHitTesting(false)
        case .interrupted:
          ContentUnavailableView {
            Label("Messages Not Loaded", systemImage: "bubble.left")
          } description: {
            Text("Try again to load this conversation.")
          } actions: {
            Button("Try Again") {
              Task { await dataSource.loadMessages() }
            }
          }
        case .failed(let error):
          ContentUnavailableView {
            Label("Couldn’t Load Messages", systemImage: "wifi.exclamationmark")
          } description: {
            Text(error.localizedDescription)
          } actions: {
            Button("Try Again") {
              Task { await dataSource.loadMessages() }
            }
          }
        }
      }
    }
  }

  // MARK: - Input Bar
  

  // MARK: - Input Bar
  // Eager reads of draft.value moved out of ConversationView.body to ConversationInputBar (P140)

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
      chatManager.conversations.first(where: { $0.id == convoId })
    }

    private var conversationBlockState: BlueskyConversationBlockState {
      currentConversation?.moderationBlockState(currentUserDID: appState.userDID) ?? .none
    }

    // Check if the other member's account has been deleted

    private var isOtherMemberDeleted: Bool {
      guard let convo = currentConversation, !convo.isGroupConversation else { return false }
      let clientDid = appState.userDID
      if let otherMember = convo.members.first(where: { $0.did.didString() != clientDid }) {
        return otherMember.handle.description == "missing.invalid"
      }
      return false
    }

    private var isConversationLocked: Bool {
      currentConversation?.isLockedForSending ?? false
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
    currentConversation?.displayTitle(currentUserDID: appState.userDID)
      ?? String(localized: "Chat", comment: "Fallback navigation title for a direct conversation")
  }
}

private struct ConversationInputBar: View {
  let dataSource: BlueskyConversationDataSource
  let convoId: String
  let onDraftEmptied: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 0) {
      if let staged = dataSource.draft.value.replyTarget {
        HStack(alignment: .center, spacing: 8) {
          Image(systemName: "arrowshape.turn.up.left.fill")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(Color.accentColor)

          VStack(alignment: .leading, spacing: 2) {
            Group {
              if let senderName = staged.senderDisplayName {
                Text("Replying to \(senderName)", comment: "Reply banner header in chat composer (%@ = sender display name)")
              } else {
                Text("Replying to message", comment: "Reply banner header in chat composer when sender name is unavailable")
              }
            }
            .appFont(AppTextRole.caption2)
            .fontWeight(.semibold)
            .foregroundStyle(.primary)
            .lineLimit(1)

            Text(verbatim: staged.text)
              .appFont(AppTextRole.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }

          Spacer(minLength: 0)

          CatbirdIconButton(
            systemImage: "xmark.circle.fill",
            label: "Cancel reply",
            size: .sm,
            style: .quiet
          ) {
            self.dataSource.draft.value.replyTarget = nil
          }
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.xs)
        .catbirdCard(.embed, radius: .sm)
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.xs)
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }

      ChatMessageComposerView(
        text: Binding(
          get: { dataSource.draftText },
          set: { dataSource.draftText = $0 }
        ),
        attachedPost: Binding(
          get: { dataSource.draft.value.attachedEmbed },
          set: {
            dataSource.draft.value.attachedEmbed = $0
            if $0 == nil { dataSource.draft.value.postRef = nil }
          }
        ),
        conversationId: convoId,
        onSend: { _, _ in
          PlatformHaptics.light()
          dataSource.submitDraft()
        },
        clearsDraftOnSend: false,
        dismissKeyboardOnSend: false
      )
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: dataSource.draft.value.replyTarget?.id)
    .onChange(of: dataSource.draftText) { _, text in
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        onDraftEmptied()
      }
    }
  }
}

#Preview("ConversationView") {
  NavigationStack {
    ConversationView(convoId: "preview-conversation-id")
  }
  .previewWithAuthenticatedState()
}

#endif
