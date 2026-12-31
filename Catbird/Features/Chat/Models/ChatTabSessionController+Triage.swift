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

  // MARK: - Filter Pagination

  var isFilteredResultEmpty: Bool {
    guard effectiveFilter != .all, !coordinator.conversations.isEmpty else {
      return false
    }
    return filteredMatchCount == 0
  }

  private var filteredMatchCount: Int {
    let partitions = filteredPartitions()
    return partitions.pinned.count + partitions.unpinned.count
  }

  func isPaginationRowEligible(for chatManager: ChatManager) -> Bool {
    !chatManager.acceptedConversations.isEmpty || isFilteredResultEmpty
  }

  func hasUnloadedBlueskyPages(for chatManager: ChatManager) -> Bool {
    effectiveFilter.paginatesBlueskyConversations
      && chatManager.conversationsCursor != nil
  }

  func hasMoreBlueskyPages(for chatManager: ChatManager) -> Bool {
    hasUnloadedBlueskyPages(for: chatManager)
      && (isLoadingNextBlueskyPage
        || (!chatManager.lastConversationsLoadFailed && !blueskyPaginationStoppedOnFailure))
  }

  func loadNextBlueskyPage(for chatManager: ChatManager) async {
    guard shouldShowPagination(for: chatManager), !isLoadingNextBlueskyPage else {
      return
    }
    await runBlueskyPagination(for: chatManager)
  }

  func retryBlueskyPagination(for chatManager: ChatManager) async {
    guard !isLoadingNextBlueskyPage,
      hasUnloadedBlueskyPages(for: chatManager),
      !chatManager.loadingConversations,
      isPaginationRowEligible(for: chatManager)
    else {
      return
    }
    blueskyPaginationStoppedOnFailure = false
    await runBlueskyPagination(for: chatManager)
  }

  private func runBlueskyPagination(for chatManager: ChatManager) async {
    let initialMatchCount = filteredMatchCount
    isLoadingNextBlueskyPage = true
    defer { isLoadingNextBlueskyPage = false }

    while !Task.isCancelled {
      guard let cursorBefore = chatManager.conversationsCursor else {
        return
      }
      await chatManager.loadConversations(refresh: false)
      guard !Task.isCancelled else { return }

      coordinator.blueskyConversations = chatManager.acceptedConversations

      if chatManager.lastConversationsLoadFailed
        || chatManager.conversationsCursor == cursorBefore
      {
        blueskyPaginationStoppedOnFailure = true
        return
      }

      if filteredMatchCount > initialMatchCount {
        return
      }

      guard hasUnloadedBlueskyPages(for: chatManager),
        !chatManager.loadingConversations
      else {
        return
      }
    }
  }
}
