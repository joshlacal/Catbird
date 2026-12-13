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
  var onRestoreFromBackup: (() -> Void)? = nil
  var onDeleteMessageForMe: ((String) -> Void)? = nil
  var isOtherMemberDeleted: Bool = false
  var unavailableComposerReason: String? = nil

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
      case let (.message(aID, aPos, aStatus), .message(bID, bPos, bStatus)):
        return aID == bID && aPos == bPos && aStatus == bStatus
      default:
        return lhs.id == rhs.id
      }
    }
  }

  // MARK: - State

  /// The one message whose exact time is showing under its bubble.
  @State private var timeReveal = ChatTimeRevealModel()

  private enum UnsendStatus {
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
  @State private var reactionOverlay: (messageID: String, bubbleGlobalFrame: CGRect, isFromCurrentUser: Bool)?
  @State private var reactionBarSize: CGSize = .zero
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
          .accessibilityLabel(Text("Dismiss status", comment: "Accessibility label for dismissing the unsend confirmation pill"))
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
    case let .message(id, groupPosition, ownsStatusLine):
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
            reactionOverlay = (id, bubbleGlobalFrame, message.isFromCurrentUser)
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

  // MARK: - Context Menu

  @ViewBuilder
  private func messageContextMenu(for message: DataSource.Message) -> some View {
    let actions = ChatMessageMenuActions.available(
      for: message,
      callbacks: ChatMessageMenuCallbacks(
        canReply: onReply != nil,
        canDelete: onDeleteMessage != nil || onDeleteMessageForMe != nil,
        canReport: onReportMessage != nil
      ),
      quickReactions: UnifiedQuickReactionBar.defaultQuickReactions
    )
    let quickEmojis = actions.compactMap { action -> String? in
      if case .reaction(let emoji) = action { return emoji }
      return nil
    }
    let hasMoreReactions = actions.contains(.moreReactions)
    let standardActions = actions.filter { isStandardMenuAction($0) }
    let destructiveActions = actions.filter(\.isDestructive)

    ForEach(standardActions, id: \.identifier) { action in
      menuActionButton(action, for: message)
    }

    if !quickEmojis.isEmpty || hasMoreReactions {
      Menu("React") {
        ForEach(quickEmojis, id: \.self) { emoji in
          Button(emoji) {
            dataSource.addReaction(messageID: message.diffableID, emoji: emoji)
          }
        }
        if hasMoreReactions {
          Divider()
          Button(ChatMessageMenuAction.moreReactions.title) {
            onRequestEmojiPicker?(message.diffableID)
          }
        }
      }
    }

    if !destructiveActions.isEmpty {
      Divider()
      ForEach(destructiveActions, id: \.identifier) { action in
        menuActionButton(action, for: message)
      }
    }
  }

  private func isStandardMenuAction(_ action: ChatMessageMenuAction) -> Bool {
    switch action {
    case .reply, .copy:
      return true
    case .edit:
      return onEditMessage != nil
    case .reaction, .moreReactions, .deleteForMe, .report, .unsend:
      return false
    }
  }

  @ViewBuilder
  private func menuActionButton(
    _ action: ChatMessageMenuAction,
    for message: DataSource.Message
  ) -> some View {
    Button(role: action.isDestructive ? .destructive : nil) {
      performMenuAction(action, for: message)
    } label: {
      if let symbolName = action.symbolName {
        Label(action.title, systemImage: symbolName)
      } else {
        Text(action.title)
      }
    }
  }

  private func performMenuAction(_ action: ChatMessageMenuAction, for message: DataSource.Message) {
    let messageID = message.diffableID
    switch action {
    case .reply:
      onReply?(message)
    case .copy:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(message.text, forType: .string)
    case .edit:
      onEditMessage?(message)
    case .unsend:
      Task {
        await dataSource.deleteMessage(messageID: messageID)
        showUnsendStatus(dataSource.message(for: messageID) == nil ? .unsent : .failed)
      }
    case .deleteForMe:
      if let onDeleteMessage {
        onDeleteMessage(message)
      } else if let onDeleteMessageForMe {
        onDeleteMessageForMe(messageID)
      } else {
        Task { await dataSource.deleteMessageForMe(messageID: messageID) }
      }
    case .report:
      onReportMessage?(message)
    case .reaction(let emoji):
      dataSource.addReaction(messageID: messageID, emoji: emoji)
    case .moreReactions:
      onRequestEmojiPicker?(messageID)
    }
  }

  private var resolvedUnavailableComposerReason: String? {
    if let unavailableComposerReason, !unavailableComposerReason.isEmpty {
      return unavailableComposerReason
    }
    if isOtherMemberDeleted {
      return String(localized: "This account has been deleted", comment: "Banner shown when messaging a deleted account on macOS")
    }
    return nil
  }

  private func showUnsendStatus(_ status: UnsendStatus) {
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

  // MARK: - Reaction Overlay

  @ViewBuilder
  private func reactionOverlayView(
    overlay: (messageID: String, bubbleGlobalFrame: CGRect, isFromCurrentUser: Bool)
  ) -> some View {
    GeometryReader { geo in
      let container = geo.frame(in: .global)

      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { reactionOverlay = nil }

      UnifiedQuickReactionBar(
        quickReactions: UnifiedQuickReactionBar.defaultQuickReactions,
        onReactionSelected: { emoji in
          dataSource.addReaction(messageID: overlay.messageID, emoji: emoji)
          reactionOverlay = nil
        },
        onMoreTapped: {
          reactionOverlay = nil
          onRequestEmojiPicker?(overlay.messageID)
        }
      )
      .background(
        GeometryReader { barProxy in
          Color.clear
            .onAppear { reactionBarSize = barProxy.size }
            .onChange(of: barProxy.size) { _, newValue in reactionBarSize = newValue }
        }
      )
      .position(
        x: (
          (overlay.isFromCurrentUser
            ? (overlay.bubbleGlobalFrame.maxX - reactionBarSize.width)
            : overlay.bubbleGlobalFrame.minX)
            - container.minX
            + (reactionBarSize.width / 2)
        ),
        y: (
          (overlay.bubbleGlobalFrame.minY - reactionBarSize.height - 8)
            - container.minY
            + (reactionBarSize.height / 2)
        )
      )
    }
    .ignoresSafeArea()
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

// MARK: - Typing Indicator (macOS)

private struct MacTypingIndicatorView: View {
  let avatarURL: URL?
  @State private var animate = false

  var body: some View {
    HStack(spacing: 8) {
      if let avatarURL {
        LazyImage(url: avatarURL) { state in
          if let image = state.image {
            image
              .resizable()
              .scaledToFill()
          } else {
            Circle()
              .fill(Color.gray.opacity(0.3))
          }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
      } else {
        Circle()
          .fill(Color.gray.opacity(0.3))
          .frame(width: 28, height: 28)
      }

      HStack(spacing: 6) {
        ForEach(0..<3, id: \.self) { index in
          Circle()
            .fill(Color.secondary)
            .frame(width: 8, height: 8)
            .scaleEffect(animate ? 1.0 : 0.6)
            .opacity(animate ? 1 : 0.4)
            .animation(
              .easeInOut(duration: 0.6)
                .repeatForever()
                .delay(Double(index) * 0.15),
              value: animate
            )
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, 12)
    .onAppear { animate = true }
  }
}

#Preview {
  Text(verbatim: "macOS Chat Preview")
}
#endif
