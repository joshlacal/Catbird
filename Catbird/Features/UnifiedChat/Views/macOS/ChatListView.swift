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
    @Bindable var dataSource: DataSource
    @Binding var navigationPath: NavigationPath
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
    var onCancelEdit: (() -> Void)?
    var onSendOverride: ((String) -> Void)?
    var composerPlaceholder: String?
    var isComposerDisabled: Bool = false
    var onRestoreFromBackup: (() -> Void)?
    var onDeleteMessageForMe: ((String) -> Void)?
    var isOtherMemberDeleted: Bool = false
    var unavailableComposerReason: String?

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

    enum UnsendStatus {
      case unsent
      case failed

      var message: LocalizedStringResource {
        switch self {
        case .unsent:
          return LocalizedStringResource("Message unsent for everyone.")
        case .failed:
          return LocalizedStringResource("Message could not be unsent. Try again.")
        }
      }

      var systemImage: String {
        switch self {
        case .unsent: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
      }
    }

    @State private var scrollProxy: ScrollViewProxy?
    @State var reactionOverlay: ReactionOverlayState?
    @State var reactionBarSize: CGSize = .zero
    @State private var hasPerformedInitialScroll = false
    @State private var lastScrollToBottomTrigger: Int = 0
    @State private var isLoadingOlderMessages = false
    @State private var unsendStatus: UnsendStatus?
    @State private var unsendDismissTask: Task<Void, Never>?

    // MARK: - Body

    var body: some View {
      ZStack {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 4) {
              // Older-messages loading indicator
              if dataSource.hasMoreMessages {
                ProgressView()
                  .frame(maxWidth: .infinity)
                  .padding(.vertical, 8)
                  .onAppear {
                    loadOlderMessagesIfNeeded()
                  }
              }

              ForEach(items) { item in
                itemView(for: item)
              }
            }
            .padding(.top, 8)
            .padding(.bottom, 8)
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
        }

        // Reaction overlay
        if let overlay = reactionOverlay {
          reactionOverlayView(overlay: overlay)
        }
      }
      .overlay(alignment: .top) {
        if let unsendStatus {
          HStack(spacing: Space.sm) {
            Label {
              Text(unsendStatus.message)
            } icon: {
              Image(systemName: unsendStatus.systemImage)
                .foregroundStyle(unsendStatus == .failed ? theme.semantic(.danger) : theme.semantic(.success))
            }
            .appFont(AppTextRole.footnote)

            Button {
              dismissUnsendStatus()
            } label: {
              Image(systemName: "xmark")
                .appFont(AppTextRole.caption2.weight(.semibold))
                .foregroundStyle(theme.text(.secondary))
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
              Text("Dismiss status", comment: "Accessibility label for dismissing the unsend confirmation pill"))
          }
          .padding(.leading, Space.md)
          .padding(.trailing, Space.xs)
          .catbirdGlass(.regular, in: Capsule())
          .padding(.top, Space.sm)
          .accessibilityLabel(Text(unsendStatus.message))
          .accessibilityIdentifier("mls-unsend-status")
          .transition(.opacity)
        }
      }
      .catbirdAnimation(Motion.exit, value: unsendStatus)
      .onDisappear {
        unsendDismissTask?.cancel()
        unsendDismissTask = nil
      }
      .safeAreaInset(edge: .bottom) {
        if let unavailableReason = resolvedUnavailableComposerReason {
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
            onCancelEdit: onCancelEdit,
            placeholder: composerPlaceholder
              ?? String(localized: "Message", comment: "Placeholder text in the chat message input bar"),
            isDisabled: isComposerDisabled,
            clearsDraftOnSend: false
          )
          .padding(.horizontal, 16)
          .padding(.bottom, 8)
        }
      }
      .task {
        await dataSource.loadMessages()
      }
    }

    // MARK: - Items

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
          UnifiedMessageBubble(
            message: message,
            navigationPath: $navigationPath,
            onReactionTapped: { emoji in
              dataSource.toggleReaction(messageID: id, emoji: emoji)
            },
            onAddReaction: { emoji in
              dataSource.addReaction(messageID: id, emoji: emoji)
            },
            onRequestEmojiPicker: { messageID in
              onRequestEmojiPicker?(messageID)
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
          .id(id)
          .padding(.horizontal, 12)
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

    func showUnsendStatus(_ status: UnsendStatus) {
      unsendDismissTask?.cancel()
      unsendStatus = status
      unsendDismissTask = Task { @MainActor in
        try? await Task.sleep(for: .seconds(3.5))
        guard !Task.isCancelled else { return }
        unsendStatus = nil
      }
    }

    private func dismissUnsendStatus() {
      unsendDismissTask?.cancel()
      unsendDismissTask = nil
      unsendStatus = nil
    }

    // MARK: - Actions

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
