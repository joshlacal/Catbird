import Foundation
import OSLog
import Observation
import Petrel

/// Shared `@MainActor @Observable` controller for Bluesky DM conversation detail views
/// across iOS and macOS. Owns data-source initialization, deleted-account detection
/// via `isDeletedBlueskyChatAccount`, `conversationViewAppeared` + `ChatReadGate`
/// read tracking, transcript error overlay state, and delete-message confirmation.
@MainActor
@Observable
final class BlueskyConversationDetailController {
  enum TranscriptOverlayState: Equatable, Sendable {
    case none
    case loading
    case empty
    case interrupted
    case failed(message: String)
  }

  let convoId: String

  var dataSource: BlueskyConversationDataSource?
  var isInitialized: Bool = false
  var showingDeleteAlert: Bool = false
  var messageToDelete: String?
  var showingReportSheet: Bool = false
  var messageToReport: String?
  var shareAwaitingReplacement: PendingChatShare?
  var showingShareReplacementAlert: Bool = false

  private var readGate = ChatReadGate()
  private var readSettleTask: Task<Void, Never>?
  private(set) var boundAccountDID: String?
  private let settleDelay: Duration
  private let logger = Logger(subsystem: "blue.catbird", category: "BlueskyConversationDetail")

  init(convoId: String, settleDelay: Duration = ChatReadGate.settleDelay) {
    self.convoId = convoId
    self.settleDelay = settleDelay
  }

  var isReadEligible: Bool {
    readGate.isEligible
  }

  var transcriptOverlayState: TranscriptOverlayState {
    guard let dataSource else { return .loading }
    guard dataSource.messages.isEmpty else { return .none }
    switch dataSource.messageLoadState {
    case .idle, .loading:
      return .loading
    case .loaded:
      return .empty
    case .interrupted:
      return .interrupted
    case .failed(let error):
      return .failed(message: ChatFailureMessage.text(for: error, context: .loadMessages))
    }
  }

  // MARK: - Data Source & Lifecycle

  func ensureDataSource(appState: AppState) {
    let currentDID = appState.userDID
    if dataSource != nil, boundAccountDID == currentDID {
      return
    }
    cancelReadGate()
    cancelDeleteMessage()
    dismissReportMessage()
    clearShareReplacementPrompt()
    boundAccountDID = currentDID
    isInitialized = false
    dataSource = BlueskyConversationDataSource(
      chatManager: appState.chatManager,
      convoID: convoId,
      currentUserDID: currentDID,
      appState: appState,
      pendingSendStore: .shared
    )
  }

  func loadInitialMessages(appState: AppState) async {
    let expectedUserDID = appState.userDID
    ensureDataSource(appState: appState)
    if let dataSource {
      await dataSource.loadMessages()
    }
    guard appState.userDID == expectedUserDID else { return }
    isInitialized = true
  }

  func reloadMessages(appState: AppState) async {
    let expectedUserDID = appState.userDID
    guard let dataSource else { return }
    await dataSource.loadMessages()
    guard appState.userDID == expectedUserDID else { return }
  }

  func handleOnAppear(appState: AppState, isChatTabSelection: Bool) {
    ensureDataSource(appState: appState)
    appState.chatManager.conversationViewAppeared(convoId, isChatTabSelection: isChatTabSelection)
    appState.chatHeartbeatManager.viewAppeared()
  }

  func handleOnDisappear(appState: AppState) {
    updateReadGate(isOnScreen: false, isAtBottom: false, isSceneActive: false)
    appState.chatManager.conversationViewDisappeared(convoId)
    appState.chatHeartbeatManager.viewDisappeared()
  }

  // MARK: - ChatReadGate Lifecycle

  func updateReadGate(isOnScreen: Bool, isAtBottom: Bool, isSceneActive: Bool) {
    var conditions = readGate.conditions
    conditions.isOnScreen = isOnScreen
    conditions.isAtBottom = isAtBottom
    conditions.isSceneActive = isSceneActive
    performReadGateEffects(readGate.update(conditions))
  }

  func notifyIncomingMessageArrived() {
    performReadGateEffects(readGate.incomingMessageArrived())
  }

  func cancelReadGate() {
    readSettleTask?.cancel()
    readSettleTask = nil
    let effects = readGate.update(ChatReadGate.Conditions())
    performReadGateEffects(effects)
  }

  private func performReadGateEffects(_ effects: [ChatReadGate.Effect]) {
    for effect in effects {
      switch effect {
      case .scheduleSettle:
        readSettleTask?.cancel()
        let delay = settleDelay
        readSettleTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: delay)
          guard !Task.isCancelled, let self else { return }
          self.readSettleTask = nil
          self.performReadGateEffects(self.readGate.settleElapsed())
        }
      case .cancelSettle:
        readSettleTask?.cancel()
        readSettleTask = nil
      case .setEligible(let eligible):
        dataSource?.setTranscriptReadEligible(eligible)
      case .markRead:
        let activeSource = dataSource
        Task { @MainActor in
          await activeSource?.markTranscriptRead()
        }
      }
    }
  }

  // MARK: - Delete Message Alert

  struct DeleteMessagePrompt: Equatable, Sendable {
    let title: String
    let message: String
    let confirmButtonTitle: String
    let cancelButtonTitle: String
  }

  var deleteMessagePrompt: DeleteMessagePrompt {
    DeleteMessagePrompt(
      title: String(
        localized: "Delete for Me?",
        comment: "Alert title confirming local message delete"
      ),
      message: String(
        localized: "The message will be removed for you. Others in the conversation will still see it.",
        comment: "Alert message explaining local DM deletion"
      ),
      confirmButtonTitle: String(
        localized: "Delete",
        comment: "Destructive action confirming local message deletion"
      ),
      cancelButtonTitle: String(
        localized: "Cancel",
        comment: "Cancel action dismissing local message deletion alert"
      )
    )
  }

  func requestDeleteMessage(id: String) {
    messageToDelete = id
    showingDeleteAlert = true
  }

  func cancelDeleteMessage() {
    messageToDelete = nil
    showingDeleteAlert = false
  }

  func confirmDeleteMessage(appState: AppState) async {
    guard let messageId = messageToDelete else {
      showingDeleteAlert = false
      return
    }
    let expectedUserDID = appState.userDID
    messageToDelete = nil
    showingDeleteAlert = false
    guard appState.userDID == expectedUserDID else { return }
    await dataSource?.deleteMessage(messageID: messageId)
  }
}

// MARK: - Conversation Inspection

extension BlueskyConversationDetailController {
  func currentConversation(in chatManager: ChatManager) -> ChatBskyConvoDefs.ConvoView? {
    chatManager.conversations.first(where: { $0.id == convoId })
  }

  func conversationBlockState(
    in chatManager: ChatManager,
    currentUserDID: String
  ) -> BlueskyConversationBlockState {
    currentConversation(in: chatManager)?.moderationBlockState(currentUserDID: currentUserDID)
      ?? .none
  }

  func isOtherMemberDeleted(in chatManager: ChatManager, currentUserDID: String) -> Bool {
    guard let convo = currentConversation(in: chatManager), !convo.isGroupConversation else {
      return false
    }
    guard let otherMember = convo.directDisplayMember(currentUserDID: currentUserDID) else {
      return false
    }
    return otherMember.isDeletedBlueskyChatAccount
  }

  func isConversationLocked(in chatManager: ChatManager) -> Bool {
    currentConversation(in: chatManager)?.isLockedForSending ?? false
  }

  func showsComposer(in chatManager: ChatManager, currentUserDID: String) -> Bool {
    !conversationBlockState(in: chatManager, currentUserDID: currentUserDID).isBlocked
      && !isConversationLocked(in: chatManager)
      && !isOtherMemberDeleted(in: chatManager, currentUserDID: currentUserDID)
  }

  func unavailableComposerReason(in chatManager: ChatManager, currentUserDID: String) -> String? {
    let blockState = conversationBlockState(in: chatManager, currentUserDID: currentUserDID)
    if blockState.isBlocked {
      switch blockState {
      case .directBlock, .listBlock:
        return String(
          localized: "You blocked this account. Unblock to send messages.",
          comment: "Footer notice in Bluesky DM when viewer blocked the peer"
        )
      case .blockedBy:
        return String(
          localized: "You can’t message this account.",
          comment: "Footer notice in Bluesky DM when peer blocked the viewer"
        )
      case .none:
        return nil
      }
    }
    if isConversationLocked(in: chatManager) {
      return String(
        localized: "This group chat is locked",
        comment: "Footer notice in Bluesky DM when group is locked"
      )
    }
    if isOtherMemberDeleted(in: chatManager, currentUserDID: currentUserDID) {
      return String(
        localized: "This account has been deleted",
        comment: "Footer notice in Bluesky DM when account is deleted"
      )
    }
    return nil
  }

  func conversationTitle(
    in chatManager: ChatManager,
    currentUserDID: String,
    fallback: String
  ) -> String {
    currentConversation(in: chatManager)?.displayTitle(currentUserDID: currentUserDID) ?? fallback
  }

  func conversationBadgeKind(
    in chatManager: ChatManager,
    currentUserDID: String
  ) -> VerificationBadgeKind? {
    guard let convo = currentConversation(in: chatManager), !convo.isGroupConversation else {
      return nil
    }
    guard let peer = convo.directDisplayMember(currentUserDID: currentUserDID) else { return nil }
    return VerificationBadge.kind(for: peer.verification, did: peer.did)
  }

  /// Consumes a pending cross-inbox message jump only after the first transcript page has
  /// finished loading for the current scene and account. Leaves the jump pending otherwise.
  func consumePendingMessageJumpIfNeeded(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: ChatMessageJumpTargetStore = .shared
  ) -> ChatPendingMessageJump? {
    guard
      !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      isInitialized,
      let dataSource,
      dataSource.currentUserDID == currentUserDID,
      dataSource.messageLoadState == .loaded
    else {
      return nil
    }
    let scope = ChatMessageJumpScope(
      sceneID: sceneContext.sceneID,
      accountDID: currentUserDID,
      transport: .bluesky,
      conversationID: convoId
    )
    return store.consumePendingJump(for: scope)
  }
}
