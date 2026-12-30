import CatbirdMLSCore
import Foundation
import OSLog
import Petrel

// MARK: - Routing, Notifications, Errors & Spaces Notice

extension ChatTabSessionController {
  func clearStaleMLSSelectionIfNeeded(canonicalIDs: Set<String>) {
    if let selectedConvoId,
      !coordinator.blueskyConversations.contains(where: { $0.id == selectedConvoId }),
      UnifiedConversation.idLooksLikeMLSConversation(selectedConvoId),
      !canonicalIDs.contains(selectedConvoId)
    {
      self.selectedConvoId = nil
    }
  }

  func canonicalMLSRoute(for requestedID: String, appState: AppState) async -> String? {
    if MLSConversationIdentityBoundary.isCanonicalStableID(requestedID) {
      return requestedID
    }
    let expectedUserDID = appState.userDID
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator(),
      appState.userDID == expectedUserDID,
      let rows = try? await mlsCoordinator.listConversations(limit: 100),
      appState.userDID == expectedUserDID
    else {
      return nil
    }
    let records = rows.map {
      MLSConversationIdentityBoundary.Record(
        conversationID: $0.conversationId,
        groupID: $0.groupId.hexEncodedString()
      )
    }
    return try? MLSConversationIdentityBoundary.resolve(requestedID, in: records)
  }

  func handleMLSConversationLeftNotification(
    _ notification: Notification,
    appState: AppState? = nil
  ) {
    if let convoID = notification.object as? String {
      if let appState {
        removeConversationTriageState(conversationID: convoID, appState: appState)
      }
      if convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
  }

  func handleMLSConversationDeletedNotification(
    _ notification: Notification,
    appState: AppState
  ) {
    guard let convoID = notification.object as? String else { return }
    if let noteDID = notification.userInfo?["userDID"] as? String, noteDID != appState.userDID {
      return
    }
    removeConversationTriageState(conversationID: convoID, appState: appState)
    mlsController.removeConversationLocally(convoID, appState: appState, from: coordinator)
    if convoID == selectedConvoId {
      selectedConvoId = nil
    }
  }

  func presentError(_ message: String, isCustomServerUnauthorized: Bool = false) {
    lastErrorMessage = message
    isCustomServerUnauthorizedError = isCustomServerUnauthorized
    isShowingErrorAlert = true
  }

  func handleErrorStateChange(
    oldError: ChatManager.ChatError?,
    newError: ChatManager.ChatError?
  ) {
    _ = oldError
    if let error = newError, !isShowingErrorAlert {
      let errorMessage = error.localizedDescription
      let isCustomServerUnauthorized = error == .customServerUnauthorized
      if lastErrorMessage != errorMessage || isCustomServerUnauthorizedError != isCustomServerUnauthorized {
        presentError(errorMessage, isCustomServerUnauthorized: isCustomServerUnauthorized)
      }
    } else if newError == nil {
      isShowingErrorAlert = false
      lastErrorMessage = nil
      isCustomServerUnauthorizedError = false
    }
  }

  func dismissErrorAlert(appState: AppState) {
    appState.chatManager.errorState = nil
    lastErrorMessage = nil
    isCustomServerUnauthorizedError = false
    isShowingErrorAlert = false
  }

  func resolveContactRoute(
    for profile: ChatBskyActorDefs.ProfileViewBasic,
    appState: AppState
  ) async -> ChatContactRouteOutcome {
    guard !isContactChatDisabled(profile) else {
      return .blockedDisabled
    }
    let targetDID = profile.did.didString()
    let viewerDID = appState.userDID
    let recipient = NewConversationRecipient(
      did: targetDID,
      handle: profile.handle.description,
      displayName: profile.displayName,
      avatarURL: profile.finalAvatarURL()
    )

    logger.debug("Routing inbox search tap for user: \(profile.handle.description)")
    let existingBluesky = await appState.chatManager.existingProfileConversation(
      with: targetDID,
      expectedViewerDID: viewerDID
    )
    let existingEncrypted = await ExistingConversationFinder.encryptedDirect(
      with: targetDID,
      appState: appState
    )
    guard appState.userDID == viewerDID else {
      return .ignoredAccountSwitch
    }

    let destination = ChatEntryRouter.destination(
      for: recipient,
      bluesky: ExistingConversationFinder.blueskyDirect(existingBluesky),
      encrypted: existingEncrypted
    )
    searchText = ""
    switch destination {
    case .bluesky(let convoID):
      return .openConversation(convoID)
    case .encrypted(let convoID):
      ExistingConversationFinder.revealIfHidden(convoID, accountDID: viewerDID)
      return .openConversation(convoID)
    case .newConversation(let newRecipient):
      return .startNewConversation(newRecipient)
    }
  }

  // MARK: - Spaces Notice Dismissal

  func spacesNoticeKey(for eligibility: SpacesEligibilityStatus, userDID: String) -> String {
    let reason: String
    switch eligibility.reason {
    case .pdsDoesNotSupportSpaces: reason = "unsupportedPDS"
    case .missingOAuthScopes: reason = "missingScopes"
    case .available: reason = "available"
    }
    return "mls.spacesNoticeDismissed.\(userDID.lowercased()).\(reason)"
  }

  func isSpacesNoticeDismissed(for eligibility: SpacesEligibilityStatus, userDID: String) -> Bool {
    isSpacesNoticeDismissed(forKey: spacesNoticeKey(for: eligibility, userDID: userDID))
  }

  func dismissSpacesNotice(for eligibility: SpacesEligibilityStatus, userDID: String) {
    dismissSpacesNotice(forKey: spacesNoticeKey(for: eligibility, userDID: userDID))
  }

  func isSpacesNoticeDismissed(forKey key: String) -> Bool {
    dismissedSpacesNoticeKey == key || userDefaults.bool(forKey: key)
  }

  func dismissSpacesNotice(forKey key: String) {
    dismissedSpacesNoticeKey = key
    userDefaults.set(true, forKey: key)
  }

  // MARK: - Local Triage (Pins & Manual Unread)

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
    guard coordinator.isManuallyUnread(conversationID)
      || ChatInboxTriageStore.isManuallyUnread(
        accountDID: appState.userDID,
        conversationID: conversationID,
        in: triageDefaults
      )
    else {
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

  // MARK: - MLS Row Actions

  func markMLSConversationAsRead(
    _ conversation: MLSConversationModel,
    appState: AppState
  ) async -> String? {
    let expectedUserDID = appState.userDID
    clearManualUnread(conversationID: conversation.conversationID, appState: appState)
    let errorMessage = await mlsController.markAsRead(
      conversation,
      appState: appState,
      coordinator: coordinator
    )
    guard appState.userDID == expectedUserDID else { return nil }
    return errorMessage
  }

  @discardableResult
  func deleteMLSConversationForMe(
    _ conversation: MLSConversationModel,
    targetDID: String,
    appState: AppState
  ) -> Bool {
    let deleted = mlsController.deleteForMe(
      conversation,
      targetDID: targetDID,
      appState: appState,
      coordinator: coordinator
    )
    if deleted {
      removeConversationTriageState(conversationID: conversation.conversationID, appState: appState)
      if selectedConvoId == conversation.conversationID {
        selectedConvoId = nil
      }
    }
    return deleted
  }

  func leaveMLSConversation(
    _ conversation: MLSConversationModel,
    appState: AppState
  ) async -> MLSActionOutcome {
    let outcome = await mlsController.leave(
      conversation,
      appState: appState,
      coordinator: coordinator
    )
    if outcome == .succeeded {
      removeConversationTriageState(conversationID: conversation.conversationID, appState: appState)
      if selectedConvoId == conversation.conversationID {
        selectedConvoId = nil
      }
    }
    return outcome
  }

  func toggleMLSMute(_ conversation: MLSConversationModel, appState: AppState) {
    mlsController.toggleMute(conversation, appState: appState, coordinator: coordinator)
  }

  @discardableResult
  func leaveBlueskyConversation(
    _ conversation: ChatBskyConvoDefs.ConvoView,
    isOwnedGroup: Bool,
    appState: AppState
  ) async -> Bool {
    let expectedUserDID = appState.userDID
    let didLeave: Bool
    if isOwnedGroup {
      didLeave = await appState.chatManager.lockAndLeaveConversation(convoId: conversation.id)
    } else {
      didLeave = await appState.chatManager.leaveConversation(convoId: conversation.id) == .success
    }
    guard didLeave, appState.userDID == expectedUserDID else { return didLeave }
    removeConversationTriageState(conversationID: conversation.id, appState: appState)
    if selectedConvoId == conversation.id {
      selectedConvoId = nil
    }
    return true
  }
}

// MARK: - Canonical Inbox Prompt

/// Single canonical confirmation/status prompt for inbox-level conversation actions
/// shared by iOS `ChatConversationListView` and macOS `MacOSChatSidebar`.
///
/// Driving one `.alert` layer from a single prompt value keeps the SwiftUI modifier
/// stack flat on iOS so eagerly-built tab trees do not grow main-thread stack depth.
struct ChatInboxPrompt: Identifiable {
  enum Kind {
    case confirmLeaveBluesky(ChatBskyConvoDefs.ConvoView, isOwnedGroup: Bool)
    case confirmDeleteMLSForMe(MLSConversationModel, targetDID: String)
    case confirmLeaveMLS(MLSConversationModel)
    case status
  }

  let id = UUID()
  let kind: Kind
  let title: String
  let message: String
  let confirmButtonTitle: String
  let cancelButtonTitle: String

  static func leaveBluesky(
    _ conversation: ChatBskyConvoDefs.ConvoView,
    isOwnedGroup: Bool
  ) -> Self {
    if isOwnedGroup {
      return .init(
        kind: .confirmLeaveBluesky(conversation, isOwnedGroup: true),
        title: String(
          localized: "Lock & Leave Group?",
          comment: "Alert title confirming a Bluesky group owner locking and leaving a group"
        ),
        message: String(
          localized:
            "As the owner, you must lock this group before leaving. Your messages will be deleted for you, but not for the other participants.",
          comment: "Alert message explaining that a Bluesky group owner must lock before leaving"
        ),
        confirmButtonTitle: String(
          localized: "Lock & Leave",
          comment: "Destructive action locking and leaving a Bluesky group"
        ),
        cancelButtonTitle: String(
          localized: "Cancel",
          comment: "Cancel action dismissing lock and leave group alert"
        )
      )
    }
    return .init(
      kind: .confirmLeaveBluesky(conversation, isOwnedGroup: false),
      title: String(
        localized: "Leave Conversation?",
        comment: "Alert title confirming leaving a Bluesky conversation"
      ),
      message: String(
        localized:
          "The conversation will be removed from your list. Your messages will be deleted for you, but not for the other participants.",
        comment: "Alert message explaining consequences of leaving a Bluesky conversation"
      ),
      confirmButtonTitle: String(
        localized: "Leave",
        comment: "Destructive action leaving a Bluesky conversation"
      ),
      cancelButtonTitle: String(
        localized: "Cancel",
        comment: "Cancel action dismissing leave conversation alert"
      )
    )
  }

  static func deleteMLSForMe(_ conversation: MLSConversationModel, targetDID: String) -> Self {
    .init(
      kind: .confirmDeleteMLSForMe(conversation, targetDID: targetDID),
      title: String(
        localized: "Delete Conversation for Me?",
        comment: "Alert title confirming local deletion of an encrypted conversation"
      ),
      message: String(
        localized:
          "This will remove the conversation and its message history from this device only. You will not leave the conversation, and other participants will not be affected. This cannot be undone.",
        comment: "Alert message explaining local-only deletion of an encrypted conversation"
      ),
      confirmButtonTitle: String(
        localized: "Delete for Me",
        comment: "Destructive action deleting an encrypted conversation locally"
      ),
      cancelButtonTitle: String(
        localized: "Cancel",
        comment: "Cancel action dismissing local deletion alert"
      )
    )
  }

  static func leaveMLS(_ conversation: MLSConversationModel) -> Self {
    .init(
      kind: .confirmLeaveMLS(conversation),
      title: String(
        localized: "Leave Encrypted Conversation?",
        comment: "Alert title confirming leaving an encrypted conversation"
      ),
      message: String(
        localized: "You will stop receiving new encrypted messages in this conversation on this account.",
        comment: "Alert message explaining consequences of leaving an encrypted conversation"
      ),
      confirmButtonTitle: String(
        localized: "Leave",
        comment: "Destructive action leaving an encrypted conversation"
      ),
      cancelButtonTitle: String(
        localized: "Cancel",
        comment: "Cancel action dismissing leave encrypted conversation alert"
      )
    )
  }

  static func pinLimitReached(max: Int = ChatInboxTriageStore.maxPinnedCount) -> Self {
    .status(
      title: String(
        localized: "Pin Limit Reached",
        comment: "Alert title when the user tries to pin more than the maximum allowed chats"
      ),
      message: String(
        localized: "You can pin up to \(max) chats. Unpin one to pin another.",
        comment: "Alert message explaining the maximum number of pinned chats (%lld = max pinned count)"
      )
    )
  }

  static func status(title: String, message: String) -> Self {
    .init(
      kind: .status,
      title: title,
      message: message,
      confirmButtonTitle: String(localized: "OK", comment: "Dismiss button on status alert"),
      cancelButtonTitle: String(localized: "OK", comment: "Dismiss button on status alert")
    )
  }
}
