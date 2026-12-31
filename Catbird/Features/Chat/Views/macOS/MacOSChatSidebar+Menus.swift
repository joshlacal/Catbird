#if os(macOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - Context Menus & Actions

  extension MacOSChatSidebar {
    @ViewBuilder
    func conversationContextMenu(for item: UnifiedConversation) -> some View {
      let isPinned = coordinator.isPinned(item.id)
      let isEffectivelyUnread = coordinator.isEffectivelyUnread(item)

      switch item {
      case .bluesky(let convo):
        blueskyContextMenu(
          for: convo,
          isPinned: isPinned,
          isEffectivelyUnread: isEffectivelyUnread
        )
      case .mls(let convo, _, let unreadCount, _, _, _):
        mlsContextMenu(
          for: convo,
          unreadCount: unreadCount,
          isPinned: isPinned,
          isEffectivelyUnread: isEffectivelyUnread
        )
      }
    }

    @ViewBuilder
    private func blueskyContextMenu(
      for convo: ChatBskyConvoDefs.ConvoView,
      isPinned: Bool,
      isEffectivelyUnread: Bool
    ) -> some View {
      Button(isEffectivelyUnread ? "Mark as Read" : "Mark as Unread") {
        Task { await session.toggleBlueskyReadState(convo, appState: appState) }
      }
      Button(isPinned ? "Unpin" : "Pin") {
        togglePin(conversationID: convo.id)
      }
      if convo.muted {
        Button("Unmute") {
          Task { await appState.chatManager.unmuteConversation(convoId: convo.id) }
        }
      } else {
        Button("Mute") {
          Task { await appState.chatManager.muteConversation(convoId: convo.id) }
        }
      }
      Divider()
      let isOwnedGroup = convo.isOwnedGroupConversation(currentUserDID: appState.userDID)
      Button(isOwnedGroup ? "Lock & Leave Group…" : "Leave Conversation…", role: .destructive) {
        inboxPrompt = .leaveBluesky(convo, isOwnedGroup: isOwnedGroup)
      }
    }

    @ViewBuilder
    private func mlsContextMenu(
      for convo: MLSConversationModel,
      unreadCount: Int,
      isPinned: Bool,
      isEffectivelyUnread: Bool
    ) -> some View {
      Button(isEffectivelyUnread ? "Mark as Read" : "Mark as Unread") {
        toggleMLSReadState(convo, unreadCount: unreadCount)
      }
      Button(isPinned ? "Unpin" : "Pin") {
        togglePin(conversationID: convo.conversationID)
      }

      if convo.isMuted {
        Button("Unmute") {
          session.toggleMLSMute(convo, appState: appState)
        }
      } else {
        Button("Mute") {
          session.toggleMLSMute(convo, appState: appState)
        }
      }

      Divider()

      Button("Chat Info") {
        onOpenMLSConversationInfo(convo.conversationID)
      }

      Divider()

      Button("Delete for Me…", role: .destructive) {
        inboxPrompt = .deleteMLSForMe(convo, targetDID: appState.userDID)
      }

      Button("Leave Conversation…", role: .destructive) {
        inboxPrompt = .leaveMLS(convo)
      }
    }

    func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
      Task { @MainActor in
        let outcome = await session.resolveContactRoute(for: profile, appState: appState)
        switch outcome {
        case .openConversation(let convoID):
          session.selectedConvoId = convoID
        case .startNewConversation(let newRecipient):
          preselectedRecipient = newRecipient
        case .blockedDisabled, .ignoredAccountSwitch:
          break
        }
      }
    }

    func performPromptAction(_ prompt: ChatInboxPrompt) {
      switch prompt.kind {
      case .confirmLeaveBluesky(let convo, let isOwnedGroup):
        Task {
          await session.leaveBlueskyConversation(
            convo,
            isOwnedGroup: isOwnedGroup,
            appState: appState
          )
        }
      case .confirmLeaveMLS(let convo):
        leaveMLSConversation(convo)
      case .confirmDeleteMLSForMe(let convo, let targetDID):
        session.deleteMLSConversationForMe(convo, targetDID: targetDID, appState: appState)
      case .status:
        break
      }
    }

    func togglePin(conversationID: String) {
      let result = session.togglePin(conversationID: conversationID, appState: appState)
      if case .limitReached(let max) = result {
        inboxPrompt = .pinLimitReached(max: max)
      }
    }

    func toggleMLSReadState(_ conversation: MLSConversationModel, unreadCount: Int) {
      Task {
        if let errorMessage = await session.toggleMLSReadState(
          conversation,
          unreadCount: unreadCount,
          appState: appState
        ) {
          onMLSError(errorMessage)
        }
      }
    }

    func leaveMLSConversation(_ conversation: MLSConversationModel) {
      Task {
        let outcome = await session.leaveMLSConversation(conversation, appState: appState)
        if case .failed(let errorMessage) = outcome {
          onMLSError(errorMessage)
        }
      }
    }
  }
#endif
