import CatbirdMLSCore
import Foundation
import Petrel

/// The live side of the share sheet: sends through the chat services of the account and window it opened from.
@MainActor
struct PostShareLiveServices {
  let postBox: EquatableBox<AppBskyFeedDefs.PostView>
  let appState: AppState
  let sceneContext: SceneNavigationContext

  private let accountDID: String
  private let settingsRevision: UInt64

  init(postBox: EquatableBox<AppBskyFeedDefs.PostView>, appState: AppState, sceneContext: SceneNavigationContext) {
    self.postBox = postBox
    self.appState = appState
    self.sceneContext = sceneContext
    accountDID = sceneContext.accountDID
    settingsRevision = AppStateManager.shared.settingsAccountContextRevision
  }

  var isOriginValid: Bool {
    !appState.isAccountSwitchSuspended && !sceneContext.isInvalidated
      && sceneContext.accountDID == accountDID && appState.userDID == accountDID
      && SettingsAccountBoundary.isCurrent(accountDID, revision: settingsRevision)
  }

  func makeModel() -> PostShareModel {
    PostShareModel(
      services: .init(
        isOriginValid: { isOriginValid },
        isOnline: { NetworkMonitor.shared.isConnected },
        prepare: { target in
          guard case .encrypted(let conversationID) = target.route else { return }
          appState.mlsCoordinator?.warmSendServiceAuthIfNeeded(conversationId: conversationID)
        },
        sendBluesky: { conversationID, note in try await sendBluesky(to: conversationID, note: note) },
        encryptedBody: { note in Self.encryptedBody(for: postBox.value, note: note) },
        sendEncrypted: { conversationID, messageID, body in
          try await sendEncrypted(to: conversationID, messageID: messageID, body: body)
        },
        resolvePerson: { did in try await resolvePerson(did: did) },
        failureMessage: { Self.failureMessage(for: $0) },
        announce: { announce($0) },
        refreshEncrypted: { conversationID in
          _ = try? await appState.mlsCoordinator?.syncConversation(conversationId: conversationID)
        },
        prepareEncryptedBatch: { conversationIDs in
          try await prepareEncryptedBatch(conversationIDs: conversationIDs)
        }
      ),
      attempts: .shared,
      attemptScope: "\(accountDID) \(postBox.value.uri.uriString())"
    )
  }

  // MARK: - Sending

  struct EncryptedBatchSnapshot: Sendable {
    let pendingRequestIDs: Set<String>
    let membersByConversationID: [String: [String]]
  }

  private func resolvePerson(did: String) async throws -> String {
    do {
      return try await ShareRecipientSelectionModel.resolveConversation(
        recipientDID: did,
        accountDID: accountDID,
        appState: appState,
        isOriginValid: { isOriginValid }
      )
    } catch let error as ShareRecipientError {
      throw error
    } catch is CancellationError {
      throw isOriginValid ? CancellationError() : ShareRecipientError.accountChanged
    } catch {
      throw PostShareSendError(message: ShareRecipientError.message(for: error))
    }
  }

  private func sendBluesky(to conversationID: String, note: String) async throws {
    let post = postBox.value
    try Self.checkShareable(post)
    let chats = appState.chatManager
    var wasDelivered = false
    let result = await chats.sendMessageResult(
      convoId: conversationID,
      text: note,
      embed: .appBskyEmbedRecord(
        AppBskyEmbedRecord(record: ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid))),
      onConfirmedMessage: { _ in wasDelivered = true }
    )
    // The server can accept a message and the send still be cut short, and trying again would send it twice.
    if case .success = result { return }
    guard !wasDelivered else { return }
    guard case .failure(let error) = result else {
      throw PostShareSendError(message: ChatFailureMessage.genericText(for: .sendMessage))
    }
    throw PostShareSendError(message: error.errorDescription ?? ChatFailureMessage.genericText(for: .sendMessage))
  }

  private func prepareEncryptedBatch(
    conversationIDs: [String]
  ) async throws -> PostShareEncryptedSender {
    try Self.checkShareable(postBox.value)
    guard isOriginValid else { throw ShareRecipientError.accountChanged }
    guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
      throw PostShareSendError(message: ChatFailureMessage.genericText(for: .sendMessage))
    }
    guard isOriginValid else { throw ShareRecipientError.accountChanged }
    // The list can be minutes old, so fetch pending requests and members once for the whole batch.
    let pendingRequestIDs = try await MLSShareConversationLoader.pendingRequestIDs(coordinator)
    guard isOriginValid else { throw ShareRecipientError.accountChanged }
    let membersByConversationID = await coordinator.listMembersBatch(conversationIds: conversationIDs)
    guard isOriginValid else { throw ShareRecipientError.accountChanged }
    let snapshot = EncryptedBatchSnapshot(
      pendingRequestIDs: pendingRequestIDs,
      membersByConversationID: membersByConversationID
    )
    return Self.makeEncryptedBatchSender(
      snapshot: snapshot,
      accountDID: accountDID,
      isOriginValid: { isOriginValid },
      sendMessage: { conversationID, messageID, body in
        _ = try await coordinator.sendChecked(
          appState: appState, conversationId: conversationID, messageId: messageID, text: body)
      }
    )
  }

  static func makeEncryptedBatchSender(
    snapshot: EncryptedBatchSnapshot,
    accountDID: String,
    isOriginValid: @escaping @MainActor () -> Bool,
    sendMessage: @escaping PostShareEncryptedSender
  ) -> PostShareEncryptedSender {
    { conversationID, messageID, body in
      guard isOriginValid() else { throw ShareRecipientError.accountChanged }
      guard !snapshot.pendingRequestIDs.contains(conversationID) else {
        throw PostShareSendError(message: PostShareTarget.cannotMessageReason)
      }
      let members = snapshot.membersByConversationID[conversationID]
      guard !MLSConversationDataSource.isLocalAccountRemoved(members: members, currentUserDID: accountDID) else {
        throw PostShareSendError(message: PostShareTarget.removedReason)
      }
      guard isOriginValid() else { throw ShareRecipientError.accountChanged }
      try await sendMessage(conversationID, messageID, body)
    }
  }

  private func sendEncrypted(to conversationID: String, messageID: String, body: String) async throws {
    let sender = try await prepareEncryptedBatch(conversationIDs: [conversationID])
    try await sender(conversationID, messageID, body)
  }

  /// Recheck the record at send time even if the sheet hid its share controls.
  static func checkShareable(_ post: AppBskyFeedDefs.PostView) throws {
    guard PostSharePolicy.isPublicPost(post) else {
      throw PostShareSendError(message: ChatFailureMessage.genericText(for: .sendMessage))
    }
  }

  /// The encrypted message for a shared post. Falls back to its address if the preview can't be encoded.
  static func encryptedBody(for post: AppBskyFeedDefs.PostView, note: String) -> String {
    let payload = MLSMessagePayload.text(note, embed: .post(PendingChatShare.makeMLSPostEmbed(from: post)))
    if let encoded = try? payload.encodeToJSON(), let body = String(data: encoded, encoding: .utf8) {
      return body
    }
    let address = post.uri.uriString()
    return note.isEmpty ? address : "\(note)\n\(address)"
  }

  private static func failureMessage(for error: Error) -> String {
    switch error {
    case let error as PostShareSendError: error.message
    case is ShareRecipientError: ShareRecipientError.message(for: error)
    default: ChatFailureMessage.text(for: error, context: .sendMessage)
    }
  }
}

// MARK: - After the sheet

extension PostShareLiveServices {
  private func announce(_ announcement: PostShareAnnouncement) {
    switch announcement {
    case .sent(let target, let conversation):
      CatbirdFeedback.play(.messageSent)
      appState.toastManager.show(
        ToastItem(
          message: String(
            localized: "Sent to \(target.title)",
            comment: "Toast after sharing a post to a chat (%@ = person or group name)"),
          icon: "checkmark.circle.fill",
          actionTitle: String(localized: "Open Chat", comment: "Toast action: opens the chat a post was sent to"),
          action: { openChat(conversation) }
        ))
    case .sentBatch(let targets):
      CatbirdFeedback.play(.messageSent)
      appState.toastManager.show(
        ToastItem(
          message: String(
            localized: "Sent to \(targets.count) chats",
            comment: "Toast after sharing a post to multiple chats (%lld = number of chats)"),
          icon: "checkmark.circle.fill"
        ))
    case .failed(let target, let message, let retry):
      appState.toastManager.show(
        ToastItem(
          message: String(
            localized: "Not sent to \(target.title). \(message)",
            comment: "Toast when sharing a post to a chat failed (%1$@ = person or group name, %2$@ = reason)"),
          icon: "exclamationmark.triangle.fill",
          duration: 6,
          actionTitle: String(localized: "Try Again", comment: "Toast action: sends the post again"),
          action: retry
        ))
    case .failedBatch(let failedTargets, let sentCount, let message, let retry):
      appState.toastManager.show(
        ToastItem(
          message: Self.batchFailureToastMessage(failedTargets: failedTargets, sentCount: sentCount, message: message),
          icon: "exclamationmark.triangle.fill",
          duration: 6,
          actionTitle: String(localized: "Try Again", comment: "Toast action: sends the post again"),
          action: retry
        ))
    }
  }

  private static func batchFailureToastMessage(
    failedTargets: [PostShareTarget],
    sentCount: Int,
    message: String
  ) -> String {
    if failedTargets.count == 1, let target = failedTargets.first {
      if sentCount == 1 {
        return String(
          localized: "Sent to 1 chat. Not sent to \(target.title). \(message)",
          comment: "Toast when 1 chat succeeded and 1 failed (%1$@ = failed chat name, %2$@ = reason)")
      }
      if sentCount > 1 {
        return String(
          localized: "Sent to \(sentCount) chats. Not sent to \(target.title). \(message)",
          comment: "Toast when multiple chats succeeded and 1 failed")
      }
      return String(
        localized: "Not sent to \(target.title). \(message)",
        comment: "Toast when sharing a post to a chat failed (%1$@ = person or group name, %2$@ = reason)")
    }
    if sentCount == 1 {
      return String(
        localized: "Sent to 1 chat. Not sent to \(failedTargets.count) chats.",
        comment: "Toast when 1 chat succeeded and multiple failed (%lld = failed count)")
    }
    if sentCount > 1 {
      return String(
        localized: "Sent to \(sentCount) chats. Not sent to \(failedTargets.count) chats.",
        comment: "Toast when multiple chats succeeded and multiple failed (%1$lld = sent count, %2$lld = failed count)")
    }
    return String(
      localized: "Not sent to \(failedTargets.count) chats. \(message)",
      comment: "Toast when sharing a post to multiple chats failed (%1$lld = failed count, %2$@ = reason)")
  }

  private func openChat(_ conversation: PostShareTarget.Route) {
    Self.openChat(conversation, sceneContext: sceneContext, accountDID: accountDID) { isOriginValid }
  }

  static func openChat(
    _ conversation: PostShareTarget.Route,
    sceneContext: SceneNavigationContext,
    accountDID: String,
    isOriginValid: () -> Bool
  ) {
    guard isOriginValid() else { return }
    let navigation = sceneContext.navigationManager
    let chatTab = AppNavigationManager.chatTabIndex
    navigation.updateCurrentTab(chatTab)
    navigation.tabSelection?(chatTab)
    // A tab-selection callback can synchronously invalidate its context.
    guard isOriginValid() else { return }
    switch conversation {
    case .bluesky(let conversationID):
      navigation.navigate(to: .conversation(conversationID), in: chatTab)
    case .encrypted(let conversationID):
      ExistingConversationFinder.revealIfHidden(conversationID, accountDID: accountDID)
      navigation.navigate(to: .mlsConversation(conversationID), in: chatTab)
    case .person:
      break
    }
  }
}
