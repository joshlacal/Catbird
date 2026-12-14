#if os(macOS)
  import NukeUI
  import SwiftUI

  struct ReactionOverlayState: Equatable {
    let messageID: String
    let bubbleGlobalFrame: CGRect
    let isFromCurrentUser: Bool
  }

  // MARK: - Context Menu & Typing Indicator

  extension ChatListView {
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

    func showUnsendStatus(_ status: UnsendStatus) {
      unsendDismissTask?.cancel()
      unsendStatus = status
      unsendDismissTask = Task { @MainActor in
        try? await Task.sleep(for: .seconds(3.5))
        guard !Task.isCancelled else { return }
        unsendStatus = nil
      }
    }

    func dismissUnsendStatus() {
      unsendDismissTask?.cancel()
      unsendDismissTask = nil
      unsendStatus = nil
    }

    @ViewBuilder
    func reactionOverlayView(overlay: ReactionOverlayState) -> some View {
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
          x: ((overlay.isFromCurrentUser
            ? (overlay.bubbleGlobalFrame.maxX - reactionBarSize.width)
            : overlay.bubbleGlobalFrame.minX)
            - container.minX
            + (reactionBarSize.width / 2)),
          y: ((overlay.bubbleGlobalFrame.minY - reactionBarSize.height - Space.sm)
            - container.minY
            + (reactionBarSize.height / 2))
        )
      }
      .ignoresSafeArea()
    }

    @ViewBuilder
    func messageContextMenu(for message: DataSource.Message) -> some View {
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
  }

  // MARK: - Typing Indicator (macOS)

  struct MacTypingIndicatorView: View {
    @Environment(\.catbirdTheme) private var theme
    let avatarURL: URL?
    @State private var animate = false

    var body: some View {
      HStack(spacing: Space.sm) {
        if let avatarURL {
          LazyImage(url: avatarURL) { state in
            if let image = state.image {
              image
                .resizable()
                .scaledToFill()
            } else {
              Circle()
                .fill(theme.surface(.elevated))
            }
          }
          .frame(width: 28, height: 28)
          .clipShape(Circle())
        } else {
          Circle()
            .fill(theme.surface(.elevated))
            .frame(width: 28, height: 28)
        }

        HStack(spacing: Space.xs) {
          ForEach(0..<3, id: \.self) { index in
            Circle()
              .fill(theme.text(.secondary))
              .frame(width: 8, height: 8)
              .scaleEffect(animate ? 1.0 : 0.6)
              .opacity(animate ? 1 : 0.4)
              .catbirdAnimation(
                Motion.enter.repeatForever().delay(Double(index) * 0.15),
                reducedFallback: nil,
                value: animate
              )
          }
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .background(theme.surface(.elevated), in: Radius.lg.shape)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.leading, Space.md)
      .onAppear { animate = true }
    }
  }
#endif
