import SwiftUI
#if os(iOS)
//import MCEmojiPicker
#endif

/// Cross-platform unified chat view that uses UICollectionView on iOS and SwiftUI List on macOS
struct UnifiedChatView<DataSource: UnifiedChatDataSource>: View {
  @Environment(AppState.self) private var appState
  @Bindable var dataSource: DataSource
  @Binding var navigationPath: CatbirdNavigationPath
  var title: String = String(localized: "Chat", comment: "Default navigation title for a chat conversation")
  /// The conversation kind; an encrypted chat shows a lock beside its title.
  var kind: ChatConversationKind = .bluesky
  /// Avatar for the Messages-style header. When set, the title shows as a glass
  /// capsule under this avatar instead of plain navigation bar text.
  var headerAvatar: AnyView? = nil
  /// Called when the header is tapped (for example, to open chat details).
  var onHeaderTap: (() -> Void)? = nil
  #if os(iOS)
  var composerConfig: InlineComposerConfig? = nil
  #endif
  var onMessageLongPress: ((DataSource.Message) -> Void)? = nil
  var onEditMessage: ((DataSource.Message) -> Void)? = nil
  var onReportMessage: ((DataSource.Message) -> Void)? = nil
  var onReply: ((DataSource.Message) -> Void)? = nil
  var onDeleteMessage: ((DataSource.Message) -> Void)? = nil
  var onRestoreFromBackup: (() -> Void)? = nil

  private enum UnsendStatus {
    case unsent
    case failed

    var message: LocalizedStringResource {
      switch self {
      case .unsent:
        return LocalizedStringResource("Message unsent for everyone.", comment: "Status banner when an encrypted message is successfully unsent")
      case .failed:
        return LocalizedStringResource("Message could not be unsent. Try again.", comment: "Status banner when unsending an encrypted message fails")
      }
    }

    var systemImage: String {
      switch self {
      case .unsent: return "checkmark.circle.fill"
      case .failed: return "exclamationmark.triangle.fill"
      }
    }
  }

  @Environment(\.catbirdTheme) private var theme
  @State private var showingEmojiPicker = false
  @State private var emojiPickerMessageID: String?
  @State private var unsendStatus: UnsendStatus?
  @State private var unsendDismissTask: Task<Void, Never>?

  var body: some View {
    chatContent
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
      .chatConversationHeaderOverhang(isActive: headerAvatar != nil, onTap: onHeaderTap)
      .navigationTitle(title)
      .modifier(UnifiedChatInlineTitleDisplayMode())
      .toolbar {
        if let headerAvatar {
          ToolbarItem(placement: .principal) {
            ChatConversationHeader(title: title, isEncrypted: kind.showsLock, onTap: onHeaderTap) {
              headerAvatar
            }
          }
        } else if kind.showsLock {
          ToolbarItem(placement: .principal) {
            HStack(spacing: Space.xs) {
              Image(systemName: "lock.fill")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.semantic(.encryptionShield))
                .accessibilityHidden(true)
              Text(title)
                .appFont(AppTextRole.headline)
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
              Text(
                "\(title), encrypted chat",
                comment: "Accessibility label for encrypted chat header. %@ is the conversation title."
              )
            )
            .accessibilityIdentifier("chat.header.encrypted")
          }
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
          .padding(.top, headerAvatar == nil ? Space.sm : ChatConversationHeaderMetrics.overhang + Space.sm)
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
      .customEmojiPicker(isPresented: $showingEmojiPicker) { emoji in
        guard let messageID = emojiPickerMessageID else { return }
        dataSource.addReaction(messageID: messageID, emoji: emoji)
        emojiPickerMessageID = nil
      }
      .onChange(of: showingEmojiPicker) { _, isPresented in
        if !isPresented {
          emojiPickerMessageID = nil
        }
      }
  }

  @ViewBuilder
  private var chatContent: some View {
    #if os(iOS)
    ChatCollectionViewBridge(
      dataSource: dataSource,
      navigationPath: $navigationPath,
      onMessageLongPress: onMessageLongPress,
      onRequestEmojiPicker: { messageID in
        emojiPickerMessageID = messageID
        showingEmojiPicker = true
      },
      onRetryMessage: { messageID in
        Task { await dataSource.retryFailedSend(pendingID: messageID) }
      },
      onEditMessage: onEditMessage,
      onUnsendMessage: { message in
        Task {
          let messageID = message.id
          await dataSource.deleteMessage(messageID: messageID)
          showUnsendStatus(dataSource.message(for: messageID) == nil ? .unsent : .failed)
        }
      },
      onReply: onReply,
      composerConfig: composerConfig,
      onDeleteMessage: onDeleteMessage,
      onReportMessage: onReportMessage,
      onRestoreFromBackup: onRestoreFromBackup
    )
    #else
    ChatListView(
      dataSource: dataSource,
      navigationPath: $navigationPath,
      onRequestEmojiPicker: { messageID in
        emojiPickerMessageID = messageID
        showingEmojiPicker = true
      },
        onReply: onReply,
        onEditMessage: onEditMessage,
        onReportMessage: onReportMessage,
        onDeleteMessage: onDeleteMessage,
      onRestoreFromBackup: onRestoreFromBackup
    )
    #endif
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
}

private struct UnifiedChatInlineTitleDisplayMode: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

// MARK: - Preview

#Preview {
  Text(verbatim: "Unified Chat Preview")
}
