import CatbirdMLSCore
import Foundation
import Petrel

// MARK: - Local Triage (Pins & Manual Unread)

extension ChatTabSessionController {
  func reloadTriageState(for userDID: String) {
    coordinator.pinnedConversationIDs = ChatInboxTriageStore.pinnedIDs(
      accountDID: userDID,
      in: triageDefaults
    )
    coordinator.manuallyUnreadConversationIDs = ChatInboxTriageStore.manualUnreadIDs(
      accountDID: userDID,
      in: triageDefaults
    )
  }

  func handleTriageNotification(_ notification: Notification, userDID: String) {
    if let noteDID = notification.userInfo?["accountDID"] as? String,
      noteDID.caseInsensitiveCompare(userDID) != .orderedSame
    {
      return
    }
    reloadTriageState(for: userDID)
  }

  @discardableResult
  func togglePin(conversationID: String, appState: AppState) -> ChatInboxPinResult {
    let result = ChatInboxTriageStore.togglePin(
      accountDID: appState.userDID,
      conversationID: conversationID,
      in: triageDefaults
    )
    reloadTriageState(for: appState.userDID)
    return result
  }

  func setManualUnread(_ isUnread: Bool, conversationID: String, appState: AppState) {
    ChatInboxTriageStore.setManuallyUnread(
      isUnread,
      accountDID: appState.userDID,
      conversationID: conversationID,
      in: triageDefaults
    )
    reloadTriageState(for: appState.userDID)
    appState.updateChatUnreadCount()
    appState.updateMLSUnreadCount()
  }

  func clearManualUnread(conversationID: String, appState: AppState) {
    let isStoredUnread = ChatInboxTriageStore.isManuallyUnread(
      accountDID: appState.userDID,
      conversationID: conversationID,
      in: triageDefaults
    )
    guard coordinator.isManuallyUnread(conversationID) || isStoredUnread else {
      return
    }
    setManualUnread(false, conversationID: conversationID, appState: appState)
  }

  func clearAllManualUnread(appState: AppState) {
    ChatInboxTriageStore.clearAllManualUnread(accountDID: appState.userDID, in: triageDefaults)
    reloadTriageState(for: appState.userDID)
    appState.updateChatUnreadCount()
    appState.updateMLSUnreadCount()
  }

  func removeConversationTriageState(conversationID: String, appState: AppState) {
    ChatInboxTriageStore.removeConversation(
      accountDID: appState.userDID,
      conversationID: conversationID,
      in: triageDefaults
    )
    reloadTriageState(for: appState.userDID)
    appState.updateChatUnreadCount()
    appState.updateMLSUnreadCount()
  }

  func toggleBlueskyReadState(
    _ conversation: ChatBskyConvoDefs.ConvoView,
    appState: AppState
  ) async {
    let isEffectivelyUnread = conversation.unreadCount > 0 || coordinator.isManuallyUnread(conversation.id)
    if isEffectivelyUnread {
      clearManualUnread(conversationID: conversation.id, appState: appState)
      if conversation.unreadCount > 0 {
        await appState.chatManager.markConversationAsRead(convoId: conversation.id)
        appState.updateChatUnreadCount()
      }
    } else {
      setManualUnread(true, conversationID: conversation.id, appState: appState)
    }
  }

  func toggleMLSReadState(
    _ conversation: MLSConversationModel,
    unreadCount: Int,
    appState: AppState
  ) async -> String? {
    let isEffectivelyUnread = unreadCount > 0 || coordinator.isManuallyUnread(conversation.conversationID)
    if isEffectivelyUnread {
      clearManualUnread(conversationID: conversation.conversationID, appState: appState)
      if unreadCount > 0 {
        return await markMLSConversationAsRead(conversation, appState: appState)
      }
      return nil
    } else {
      setManualUnread(true, conversationID: conversation.conversationID, appState: appState)
      return nil
    }
  }
}
