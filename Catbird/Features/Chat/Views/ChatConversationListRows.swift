#if os(iOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - Conversation List Rows

  private struct MLSRowPayload {
    let id: String
    let conversation: MLSConversationModel
    let participants: [MLSParticipantViewModel]
    let unreadCount: Int
    let lastMessage: MLSLastMessagePreview?
    let memberChange: MemberChangeInfo?
  }

  extension ChatConversationListView {
    @ViewBuilder
    func selectableConversationRow<Content: View>(
      id: String,
      @ViewBuilder content: () -> Content
    ) -> some View {
      if self.isSplitActive {
        content()
          .tag(id)
      } else {
        Button {
          self.onSelectConversation(id)
        } label: {
          content()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }

    @ViewBuilder
    func unifiedRow(for item: UnifiedConversation) -> some View {
      switch item {
      case .bluesky(let convo):
        self.blueskyRow(id: item.id, conversation: convo)

      case .mls(let convo, let participants, let unreadCount, let lastMessage, let memberChange, _):
        self.mlsRow(
          MLSRowPayload(
            id: item.id,
            conversation: convo,
            participants: participants,
            unreadCount: unreadCount,
            lastMessage: lastMessage,
            memberChange: memberChange
          )
        )
      }
    }

    private func blueskyRow(id: String, conversation: ChatBskyConvoDefs.ConvoView) -> some View {
      let isPinned = self.session.coordinator.isPinned(id)
      let isManuallyUnread = self.session.coordinator.isManuallyUnread(id)
      let isEffectivelyUnread = conversation.unreadCount > 0 || isManuallyUnread
      return self.selectableConversationRow(id: id) {
        ConversationRow(
          convo: conversation,
          currentUserDID: self.appState.userDID,
          isPinned: isPinned,
          isManuallyUnread: isManuallyUnread
        )
      }
      .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
      .modifier(
        BlueskySwipeActions(
          conversation: conversation,
          isPinned: isPinned,
          isEffectivelyUnread: isEffectivelyUnread,
          onToggleRead: { self.toggleBlueskyReadState(conversation) },
          onTogglePin: { self.togglePin(conversationID: conversation.id) },
          onRequestLeave: { convo, isOwnedGroup in
            self.inboxPrompt = .leaveBluesky(convo, isOwnedGroup: isOwnedGroup)
          }
        )
      )
      .modifier(
        ConversationContextMenu(
          conversation: conversation,
          isPinned: isPinned,
          isEffectivelyUnread: isEffectivelyUnread,
          onToggleRead: { self.toggleBlueskyReadState(conversation) },
          onTogglePin: { self.togglePin(conversationID: conversation.id) },
          onRequestLeave: { convo, isOwnedGroup in
            self.inboxPrompt = .leaveBluesky(convo, isOwnedGroup: isOwnedGroup)
          }
        )
      )
    }

    private func mlsRow(_ row: MLSRowPayload) -> some View {
      let conversation = row.conversation
      let isPinned = self.session.coordinator.isPinned(row.id)
      let isManuallyUnread = self.session.coordinator.isManuallyUnread(row.id)
      let isEffectivelyUnread = row.unreadCount > 0 || isManuallyUnread
      return self.selectableConversationRow(id: row.id) {
        MLSConversationRowView(
          conversation: conversation,
          participants: row.participants,
          recentMemberChange: row.memberChange,
          unreadCount: row.unreadCount,
          lastMessage: row.lastMessage,
          isPinned: isPinned,
          isManuallyUnread: isManuallyUnread
        )
      }
      .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
      .modifier(
        MLSConversationSwipeActions(
          conversation: conversation,
          isPinned: isPinned,
          isEffectivelyUnread: isEffectivelyUnread,
          onToggleRead: { self.toggleMLSReadState(conversation, unreadCount: row.unreadCount) },
          onTogglePin: { self.togglePin(conversationID: conversation.conversationID) },
          onDeleteForMe: {
            self.inboxPrompt = .deleteMLSForMe(conversation, targetDID: self.appState.userDID)
          },
          onLeave: { self.inboxPrompt = .leaveMLS(conversation) },
          onToggleMute: { self.toggleMLSMute(conversation) }
        )
      )
      .modifier(
        MLSConversationContextMenu(
          conversation: conversation,
          isPinned: isPinned,
          isEffectivelyUnread: isEffectivelyUnread,
          onToggleRead: { self.toggleMLSReadState(conversation, unreadCount: row.unreadCount) },
          onTogglePin: { self.togglePin(conversationID: conversation.conversationID) },
          onToggleMute: { self.toggleMLSMute(conversation) },
          onOpenInfo: { self.openMLSConversationInfo(conversation.conversationID) },
          onDeleteForMe: {
            self.inboxPrompt = .deleteMLSForMe(conversation, targetDID: self.appState.userDID)
          },
          onLeave: { self.inboxPrompt = .leaveMLS(conversation) }
        )
      )
    }

    @ViewBuilder
    func contactRow(
      for profileBasic: ChatBskyActorDefs.ProfileViewBasic,
      isDisabled: Bool
    ) -> some View {
      Button {
        self.startConversation(with: profileBasic)
      } label: {
        HStack {
          ChatProfileAvatarView(profile: profileBasic, size: AvatarSize.md)
          VStack(alignment: .leading) {
            Text(profileBasic.chatDisplayName)
              .appFont(AppTextRole.headline)
              .foregroundStyle(self.theme.text(.primary))
            Text(verbatim: "@\(profileBasic.handle.description)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(self.theme.text(.secondary))
            if isDisabled {
              Text("Can’t be messaged")
                .appFont(AppTextRole.caption)
                .foregroundStyle(self.theme.text(.secondary))
            }
          }
        }
        .padding(.vertical, Space.sm)
      }
      .buttonStyle(.plain)
      .disabled(isDisabled)
      .opacity(isDisabled ? 0.5 : 1)
      .themedListRowBackground(self.appState.themeManager, appSettings: self.appState.appSettings)
    }
  }

  // MARK: - Row Action Modifiers

  private struct BlueskySwipeActions: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme

    let conversation: ChatBskyConvoDefs.ConvoView
    let isPinned: Bool
    let isEffectivelyUnread: Bool
    let onToggleRead: () -> Void
    let onTogglePin: () -> Void
    let onRequestLeave: (ChatBskyConvoDefs.ConvoView, Bool) -> Void

    func body(content: Content) -> some View {
      content
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
          Button(action: self.onToggleRead) {
            if self.isEffectivelyUnread {
              Label("Read", systemImage: "envelope.open")
            } else {
              Label("Unread", systemImage: "envelope.badge")
            }
          }
          .tint(self.theme.accentChrome)

          Button(action: self.onTogglePin) {
            if self.isPinned {
              Label("Unpin", systemImage: "pin.slash")
            } else {
              Label("Pin", systemImage: "pin")
            }
          }
          .tint(self.theme.semantic(.warning))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive) {
            let isOwnedGroup = self.conversation.isOwnedGroupConversation(
              currentUserDID: self.appState.userDID
            )
            self.onRequestLeave(self.conversation, isOwnedGroup)
          } label: {
            Label("Leave", systemImage: "rectangle.portrait.and.arrow.right")
          }

          Button {
            if self.conversation.muted {
              Task { await self.appState.chatManager.unmuteConversation(convoId: self.conversation.id) }
            } else {
              Task { await self.appState.chatManager.muteConversation(convoId: self.conversation.id) }
            }
          } label: {
            if self.conversation.muted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }
          .tint(self.conversation.muted ? self.theme.accentChrome : self.theme.semantic(.warning))
        }
    }
  }

  private struct MLSConversationSwipeActions: ViewModifier {
    @Environment(\.catbirdTheme) private var theme

    let conversation: MLSConversationModel
    let isPinned: Bool
    let isEffectivelyUnread: Bool
    let onToggleRead: () -> Void
    let onTogglePin: () -> Void
    let onDeleteForMe: () -> Void
    let onLeave: () -> Void
    let onToggleMute: () -> Void

    func body(content: Content) -> some View {
      content
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
          Button(action: self.onToggleRead) {
            if self.isEffectivelyUnread {
              Label("Read", systemImage: "envelope.open")
            } else {
              Label("Unread", systemImage: "envelope.badge")
            }
          }
          .tint(self.theme.accentChrome)

          Button(action: self.onTogglePin) {
            if self.isPinned {
              Label("Unpin", systemImage: "pin.slash")
            } else {
              Label("Pin", systemImage: "pin")
            }
          }
          .tint(self.theme.semantic(.warning))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive, action: self.onDeleteForMe) {
            Label("Delete for Me", systemImage: "trash")
          }
          Button(role: .destructive, action: self.onLeave) {
            Label("Leave", systemImage: "rectangle.portrait.and.arrow.right")
          }
          Button(action: self.onToggleMute) {
            if self.conversation.isMuted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }
          .tint(self.conversation.isMuted ? self.theme.accentChrome : self.theme.semantic(.warning))
        }
    }
  }

  private struct MLSConversationContextMenu: ViewModifier {
    let conversation: MLSConversationModel
    let isPinned: Bool
    let isEffectivelyUnread: Bool
    let onToggleRead: () -> Void
    let onTogglePin: () -> Void
    let onToggleMute: () -> Void
    let onOpenInfo: () -> Void
    let onDeleteForMe: () -> Void
    let onLeave: () -> Void

    func body(content: Content) -> some View {
      content
        .contextMenu {
          Button(action: self.onToggleRead) {
            if self.isEffectivelyUnread {
              Label("Mark as Read", systemImage: "envelope.open")
            } else {
              Label("Mark as Unread", systemImage: "envelope.badge")
            }
          }

          Button(action: self.onTogglePin) {
            if self.isPinned {
              Label("Unpin", systemImage: "pin.slash")
            } else {
              Label("Pin", systemImage: "pin")
            }
          }

          Button(action: self.onToggleMute) {
            if self.conversation.isMuted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }

          Divider()

          Button(action: self.onOpenInfo) {
            Label("Chat Info", systemImage: "info.circle")
          }

          Divider()

          Button(role: .destructive, action: self.onDeleteForMe) {
            Label("Delete for Me", systemImage: "trash")
          }

          Button(role: .destructive, action: self.onLeave) {
            Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
          }
        }
    }
  }
#endif
