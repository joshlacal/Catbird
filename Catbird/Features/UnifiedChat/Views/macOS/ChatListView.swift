#if os(macOS)
  import NukeUI
  import os
  import SwiftUI

  /// Native macOS SwiftUI chat message list — equivalent of the iOS ChatCollectionViewController.
  /// Uses ScrollView + LazyVStack with date separators, typing indicator, history boundaries,
  /// scroll-to-bottom on new messages, and load-more-on-scroll-to-top pagination.
  struct ChatListView<DataSource: UnifiedChatDataSource>: View {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var dataSource: DataSource
    @Binding var navigationPath: CatbirdNavigationPath
    var onRequestEmojiPicker: ((String) -> Void)?
    var onReply: ((DataSource.Message) -> Void)?
    var onEditMessage: ((DataSource.Message) -> Void)?
    var onReportMessage: ((DataSource.Message) -> Void)?
    var onDeleteMessage: ((DataSource.Message) -> Void)?
    var attachedEmbed: UnifiedEmbed?
    var onRemoveEmbed: (() -> Void)?
    var onAttachTapped: (() -> Void)?
    var onMicTapped: (() -> Void)?
    var isRecording: Bool = false
    var replyBannerTitle: String?
    var replyBannerText: String?
    var onCancelReply: (() -> Void)?
    var isEditing: Bool = false
    var editingPreviewText: String?
    var editingErrorMessage: String?
    var onEditDraftChanged: ((String) -> Void)?
    var onCancelEdit: (() -> Void)?
    var onSendOverride: ((String) -> Void)?
    var composerPlaceholder: String?
    var isComposerDisabled: Bool = false
    var onRestoreFromBackup: (() -> Void)?
    var onDeleteMessageForMe: ((String) -> Void)?
    var isOtherMemberDeleted: Bool = false
    var unavailableComposerReason: String?
    var characterLimit: Int?
    var mentionSource: ChatMentionSource?
    var mentionSourceID: String?
    var showsActionStatusBanner: Bool = true
    var scrollToMessageRequest: ChatScrollToMessageRequest?
    var showsSearchBottomBar: Bool = false
    var onOpenSharedGalleryFromSearch: (() -> Void)?

    private let chatLogger = Logger(subsystem: "blue.catbird", category: "ChatListView")

    // MARK: - Item Model

    /// Mirrors the iOS Item enum so we can intersperse date separators and boundaries
    /// between messages in a single flat list.
    private enum Item: Identifiable, Equatable {
      case message(id: String, groupPosition: UnifiedMessageGroupPosition, ownsStatusLine: Bool)
      case timeSeparator(messageID: String, date: Date)
      case typingIndicator(avatarURL: URL?)
      case historyBoundary(id: String, text: String)

      var id: String {
        switch self {
        case .message(let id, _, _): return "msg-\(id)"
        case .timeSeparator(let messageID, let date): return "time-\(messageID)-\(date.timeIntervalSince1970)"
        case .typingIndicator: return "typing"
        case .historyBoundary(let id, _): return "hb-\(id)"
        }
      }

      static func == (lhs: Item, rhs: Item) -> Bool {
        switch (lhs, rhs) {
        case (.message(let aID, let aPos, let aStatus), .message(let bID, let bPos, let bStatus)):
          return aID == bID && aPos == bPos && aStatus == bStatus
        default:
          return lhs.id == rhs.id
        }
      }
    }

    // MARK: - State

    /// The one message whose exact time is showing under its bubble.
    @State private var timeReveal = ChatTimeRevealModel()
    @State private var scrollProxy: ScrollViewProxy?
    @State var reactionOverlay: ReactionOverlayState?
    @State var reactionBarSize: CGSize = .zero
    @State private var hasPerformedInitialScroll = false
    @State private var lastScrollToBottomTrigger: Int = 0
    @State private var isLoadingOlderMessages = false
    @State var actionStatusDismissTask: Task<Void, Never>?
    @State private var highlightedMessageID: String?
    @State private var highlightClearTask: Task<Void, Never>?

    // MARK: - Body

    var body: some View {
      ZStack {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: Space.xs) {
              // Older-messages loading indicator
              if dataSource.hasMoreMessages {
                ProgressView()
                  .frame(maxWidth: .infinity)
                  .padding(.vertical, Space.sm)
                  .onAppear {
                    loadOlderMessagesIfNeeded()
                  }
              }

              ForEach(items) { item in
                itemView(for: item)
              }
            }
            .padding(.top, Space.sm)
            .padding(.bottom, Space.sm)
          }
          .onAppear {
            scrollProxy = proxy
            // Defer initial scroll so layout has settled.
            DispatchQueue.main.async {
              scrollToBottom(animated: false)
              hasPerformedInitialScroll = true
            }
          }
          .onChange(of: dataSource.messages.count) { _, _ in
            // Auto-scroll when new messages arrive.
            if hasPerformedInitialScroll {
              scrollToBottom(animated: true)
            }
          }
          .onChange(of: dataSource.scrollToBottomTrigger) { _, newValue in
            if newValue != lastScrollToBottomTrigger {
              lastScrollToBottomTrigger = newValue
              scrollToBottom(animated: true)
            }
          }
          .onChange(of: scrollToMessageRequest) { _, request in
            guard let request else { return }
            scrollToSearchedMessage(id: request.messageID)
          }
        }

        // Reaction overlay
        if let overlay = reactionOverlay {
          reactionOverlayView(overlay: overlay)
        }
      }
      .overlay(alignment: .top) {
        if showsActionStatusBanner, let status = dataSource.actionStatus {
          ChatActionStatusBanner(status: status) {
            dismissActionStatus()
          }
          .padding(.top, Space.sm)
        }
      }
      .catbirdAnimation(Motion.exit, value: dataSource.actionStatus)
      .onChange(of: dataSource.actionStatus?.id) { _, newID in
        guard showsActionStatusBanner else { return }
        scheduleActionStatusDismiss(for: newID)
      }
      .onDisappear {
        actionStatusDismissTask?.cancel()
        actionStatusDismissTask = nil
        highlightClearTask?.cancel()
        highlightClearTask = nil
      }
      .safeAreaInset(edge: .bottom) {
        if showsSearchBottomBar {
          ChatSearchBottomBar(
            onJumpToLatest: { scrollToBottom(animated: true) },
            onOpenSharedGallery: { onOpenSharedGalleryFromSearch?() }
          )
        } else if let unavailableReason = resolvedUnavailableComposerReason {
          HStack(spacing: Space.sm) {
            Image(systemName: isOtherMemberDeleted ? "person.slash" : "lock.fill")
              .foregroundStyle(theme.text(.secondary))
            Text(unavailableReason)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.lg)
          .background(theme.surface(.canvas))
        } else {
          UnifiedInputBar(
            text: Binding(
              get: { dataSource.draftText },
              set: { newVal in
                let wasEmpty = dataSource.draftText.isEmpty
                dataSource.draftText = newVal
                if isEditing {
                  onEditDraftChanged?(newVal)
                }
                if wasEmpty && !newVal.isEmpty {
                  dataSource.warmSendServiceAuthIfNeeded()
                }
              }
            ),
            onSend: { text in
              if let onSendOverride {
                onSendOverride(text)
              } else if let blueskyDataSource = dataSource as? BlueskyConversationDataSource {
                blueskyDataSource.submitDraft()
              } else {
                Task {
                  await dataSource.sendMessage(text: text)
                }
              }
            },
            attachedEmbed: isEditing ? nil : attachedEmbed,
            onRemoveEmbed: isEditing ? nil : onRemoveEmbed,
            onAttachTapped: isEditing ? nil : onAttachTapped,
            onMicTapped: isEditing ? nil : onMicTapped,
            onFocus: {
              dataSource.warmSendServiceAuthIfNeeded()
            },
            isRecording: isRecording,
            replyBannerTitle: replyBannerTitle,
            replyBannerText: replyBannerText,
            onCancelReply: onCancelReply,
            isEditing: isEditing,
            editingPreviewText: editingPreviewText,
            editingErrorMessage: editingErrorMessage,
            onCancelEdit: onCancelEdit,
            placeholder: composerPlaceholder
              ?? String(localized: "Message", comment: "Placeholder text in the chat message input bar"),
            isDisabled: isComposerDisabled,
            clearsDraftOnSend: false,
            characterLimit: characterLimit,
            mentionSource: mentionSource,
            mentionSourceID: mentionSourceID
          )
          .padding(.horizontal, Space.lg)
          .padding(.bottom, Space.sm)
        }
      }
      .task {
        await dataSource.loadMessages()
      }
    }
  }

  // MARK: - Items & Actions

  extension ChatListView {
    /// Build the flat list of display items from the data source, inserting date separators
    /// and handling history boundary markers, exactly like the iOS snapshot builder.
    private var items: [Item] {
      let calendar = Calendar.current
      let plan = ChatTranscriptPlan.build(messages: dataSource.messages) { calendar.startOfDay(for: $0) }
      var result: [Item] = plan.entries.map { entry in
        switch entry {
        case .timeSeparator(let messageID, let date):
          return .timeSeparator(messageID: messageID, date: date)
        case .historyBoundary(let id, let text):
          return .historyBoundary(id: id, text: text)
        case .message(let id):
          return .message(id: id, groupPosition: plan.position(for: id), ownsStatusLine: plan.ownsStatusLine(id))
        }
      }

      if dataSource.showsTypingIndicator {
        result.append(.typingIndicator(avatarURL: dataSource.typingParticipantAvatarURL))
      }

      return result
    }

    // MARK: - Item Views

    @ViewBuilder
    private func itemView(for item: Item) -> some View {
      switch item {
      case .message(let id, let groupPosition, let ownsStatusLine):
        if let message = dataSource.message(for: id) {
          messageItemView(message: message, id: id, groupPosition: groupPosition, ownsStatusLine: ownsStatusLine)
        }
      case .timeSeparator(_, let date):
        ChatTimestampSeparatorView(date: date)
      case .typingIndicator(let avatarURL):
        MacTypingIndicatorView(avatarURL: avatarURL)
          .id("typing-indicator")
      case .historyBoundary(_, let text):
        HistoryBoundaryView(text: text, onRestoreFromBackup: onRestoreFromBackup)
      }
    }

    private func messageItemView(
      message: DataSource.Message,
      id: String,
      groupPosition: UnifiedMessageGroupPosition,
      ownsStatusLine: Bool
    ) -> some View {
      UnifiedMessageBubble(
        message: message,
        navigationPath: $navigationPath,
        onReactionTapped: { emoji in
          dataSource.toggleReaction(messageID: id, emoji: emoji)
        },
        onLongPress: { bubbleGlobalFrame in
          reactionOverlay = ReactionOverlayState(
            messageID: id,
            bubbleGlobalFrame: bubbleGlobalFrame,
            isFromCurrentUser: message.isFromCurrentUser
          )
        },
        onReactionLongPress: nil,
        // A failed send keeps its row with a Retry button unless the account can no longer send.
        onRetry: dataSource.canRetryFailedSends
          ? {
            let pendingID = message.diffableID
            Task { await dataSource.retryFailedSend(pendingID: pendingID) }
          }
          : nil,
        showSenderInfo: dataSource.isGroupConversation,
        showSenderName: dataSource.isGroupConversation,
        groupPosition: groupPosition,
        ownsStatusLine: ownsStatusLine,
        timeReveal: timeReveal
      )
      .contextMenu {
        messageContextMenu(for: message)
      }
      .padding(.vertical, highlightedMessageID == id ? Space.xs : 0)
      .background(
        highlightedMessageID == id ? theme.surface(.elevated) : Color.clear,
        in: Radius.lg.shape
      )
      .overlay(
        Radius.lg.shape.strokeBorder(
          highlightedMessageID == id ? theme.accentChrome : Color.clear,
          lineWidth: 1.5
        )
      )
      .catbirdAnimation(Motion.enter, value: highlightedMessageID)
      .id(id)
      .padding(.horizontal, Space.md)
    }

    private var resolvedUnavailableComposerReason: String? {
      if let unavailableComposerReason, !unavailableComposerReason.isEmpty {
        return unavailableComposerReason
      }
      if isOtherMemberDeleted {
        return String(
          localized: "This account has been deleted", comment: "Banner shown when messaging a deleted account on macOS")
      }
      return nil
    }

    // MARK: - Actions

    private func scrollToSearchedMessage(id messageID: String) {
      let itemID = dataSource.message(for: messageID)?.diffableID ?? messageID
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        scrollProxy?.scrollTo(itemID, anchor: .center)
        highlightedMessageID = itemID
      }
      highlightClearTask?.cancel()
      highlightClearTask = Task {
        try? await Task.sleep(for: .seconds(1.6))
        guard !Task.isCancelled else { return }
        Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
          if highlightedMessageID == itemID {
            highlightedMessageID = nil
          }
        }
      }
    }

    private func scrollToBottom(animated: Bool) {
      guard let lastItem = items.last else { return }
      if animated {
        withAnimation(.easeOut(duration: 0.3)) {
          scrollProxy?.scrollTo(lastItem.id, anchor: .bottom)
        }
      } else {
        scrollProxy?.scrollTo(lastItem.id, anchor: .bottom)
      }
    }

    private func loadOlderMessagesIfNeeded() {
      guard
        dataSource.hasMoreMessages,
        !dataSource.isLoading,
        !isLoadingOlderMessages
      else { return }

      isLoadingOlderMessages = true
      Task {
        await dataSource.loadMoreMessages()
        await MainActor.run { isLoadingOlderMessages = false }
      }
    }
  }

  #Preview {
    Text(verbatim: "macOS Chat Preview")
  }
#endif
