#if os(macOS)
import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

// MARK: - macOS Bluesky Conversation Detail

/// Displays a single Bluesky DM conversation on macOS using the shared ChatListView
/// for message rendering and UnifiedInputBar for composition.
@available(macOS 13.0, *)
struct MacOSBlueskyConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  let convoId: String

  @State private var dataSource: BlueskyConversationDataSource?
  @State private var navigationPath = NavigationPath()
  @State private var showingEmojiPicker = false
  @State private var emojiPickerMessageID: String?
  @State private var showingDeleteAlert = false
  @State private var messageToDelete: String?

  private var chatManager: ChatManager {
    appState.chatManager
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSBlueskyConvo")

  var body: some View {
    Group {
      if let dataSource {
        ChatListView(
          dataSource: dataSource,
          navigationPath: $navigationPath,
          onRequestEmojiPicker: { messageID in
            emojiPickerMessageID = messageID
            showingEmojiPicker = true
          }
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
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive) {
        if let messageId = messageToDelete {
          Task { await dataSource?.deleteMessage(messageID: messageId) }
        }
      }
    } message: {
      Text("This will delete the message for you. Others will still be able to see it.")
    }
  }

  // MARK: - Data Source

  @MainActor
  private func ensureDataSource() {
    guard dataSource == nil else { return }
    dataSource = BlueskyConversationDataSource(
      chatManager: chatManager,
      convoID: convoId,
      currentUserDID: appState.userDID
    )
  }

  // MARK: - Conversation Info

  private var conversationTitle: String {
    guard let convo = chatManager.conversations.first(where: { $0.id == convoId }) else {
      return String(localized: "Messages", comment: "Fallback navigation title for a direct message conversation on macOS")
    }
    let otherMembers = convo.members.filter { $0.did.description != appState.userDID }
    if let first = otherMembers.first {
      return first.displayName.macOSNonEmpty ?? first.handle.description
    }
    return String(localized: "Messages", comment: "Fallback navigation title for a direct message conversation on macOS")
  }

  /// Verified badge for a 1:1 conversation header only (single other member).
  private var conversationBadgeKind: VerificationBadgeKind? {
    guard let convo = chatManager.conversations.first(where: { $0.id == convoId }) else {
      return nil
    }
    let otherMembers = convo.members.filter { $0.did.description != appState.userDID }
    guard otherMembers.count == 1, let first = otherMembers.first else { return nil }
    return VerificationBadge.kind(for: first.verification, did: first.did)
  }
}
#endif
