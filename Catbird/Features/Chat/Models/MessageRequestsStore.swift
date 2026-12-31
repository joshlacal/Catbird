import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

/// What an accepted request should open.
enum MessageRequestAcceptance: Hashable, Sendable {
  case bluesky(convoID: String)
  case encrypted(conversationID: String)
}

/// Retains an accepted request whose initial reply failed to send so the user
/// can retry only the send in the same account and conversation.
struct MessageRequestPendingReplyRetry: Equatable, Identifiable, Sendable {
  let accountDID: String
  let item: MessageRequestItem
  let acceptance: MessageRequestAcceptance
  let unsentText: String
  let messageID: String?
  let failureMessage: String

  var id: String { "\(accountDID):\(item.id)" }
}

/// Outcome of accepting a message request with an optional initial reply,
/// or retrying a failed initial reply for an already-accepted request.
enum MessageRequestAcceptAndReplyResult: Hashable, Sendable {
  /// The request was accepted and (when non-empty) the initial reply was delivered.
  case accepted(MessageRequestAcceptance)
  /// The request was accepted, but the initial reply failed to send. Retry only the send.
  case acceptedReplyFailed(acceptance: MessageRequestAcceptance, unsentText: String, message: String)
  /// Acceptance failed before the request was accepted.
  case acceptFailed
  /// The operation was cancelled or the active account/session changed.
  case cancelled
}

/// Data and actions behind the Message Requests sheet. The live store talks to
/// Bluesky chat and the MLS manager; the DEBUG UI fixture supplies canned data.
@MainActor
protocol MessageRequestsStore: AnyObject, Observable {
  var accountDID: String { get }
  var blueskyRequests: [MessageRequestItem] { get }
  var outgoingJoinRequests: [ChatBskyGroupDefs.JoinRequestConvoView] { get }
  var hasUnreadBlueskyRequests: Bool { get }
  func withdrawJoinRequest(convoID: String) async
  func markBlueskyRequestsRead() async
  var encryptedRequests: [MessageRequestItem] { get }
  var groupInvitationNotes: [MLSGroupInvitationNotes] { get }
  var savedInvitationNotes: [MLSDirectComposeDraft] { get }
  var isLoading: Bool { get }
  var hasLoaded: Bool { get }
  var inFlight: [MessageRequestItem.ID: MessageRequestDecision] { get }
  var pendingReplyRetries: [MessageRequestPendingReplyRetry] { get }
  var errorMessage: String? { get set }
  /// Verified encrypted requests open through `MLSRequestConversationGate`.
  var usesVerifiedEncryptedDetail: Bool { get }

  func refresh() async
  /// Accepts the request. Returns where to go on success, nil on failure.
  func accept(_ item: MessageRequestItem) async -> MessageRequestAcceptance?
  /// Accepts the request and immediately sends a first reply when `text` is non-empty.
  func acceptAndReply(_ item: MessageRequestItem, text: String) async -> MessageRequestAcceptAndReplyResult
  /// Retries sending the initial reply for an already-accepted request without accepting again.
  func retryAcceptedReply(
    for acceptance: MessageRequestAcceptance,
    text: String
  ) async -> MessageRequestAcceptAndReplyResult
  /// Clears any retained failed-reply retry state for one accepted conversation.
  func clearPendingReplyRetry(for acceptance: MessageRequestAcceptance)
  /// Declines the request. Returns true once it has been removed.
  func decline(_ item: MessageRequestItem) async -> Bool
  /// Batch-declines multiple pending Bluesky and/or encrypted requests.
  func decline(_ items: [MessageRequestItem]) async
  /// Blocks the sender and closes the request. Returns true on success.
  func blockAndClose(_ item: MessageRequestItem) async -> Bool
  /// Declines every pending Bluesky request.
  func declineAllBluesky() async
  func blueskyConversation(for item: MessageRequestItem) -> ChatBskyConvoDefs.ConvoView?
  func mlsReportClient() async -> MLSAPIClient?
  /// Stops in-flight loads from publishing; called when the sheet goes away.
  func invalidate()
}

extension MessageRequestsStore {
  var pendingReplyRetries: [MessageRequestPendingReplyRetry] { [] }

  func pendingReplyRetry(for itemID: MessageRequestItem.ID) -> MessageRequestPendingReplyRetry? {
    pendingReplyRetries.first { $0.item.id == itemID && $0.accountDID == accountDID }
  }

  func item(withID id: MessageRequestItem.ID) -> MessageRequestItem? {
    blueskyRequests.first { $0.id == id } ?? encryptedRequests.first { $0.id == id }
  }

  var isEmpty: Bool {
    blueskyRequests.isEmpty && encryptedRequests.isEmpty && outgoingJoinRequests.isEmpty
      && groupInvitationNotes.isEmpty && savedInvitationNotes.isEmpty
  }

  func decline(_ items: [MessageRequestItem]) async {
    for item in items {
      _ = await decline(item)
    }
  }

  func acceptAndReply(_ item: MessageRequestItem, text: String) async -> MessageRequestAcceptAndReplyResult {
    guard let acceptance = await accept(item) else { return .acceptFailed }
    return .accepted(acceptance)
  }

  func retryAcceptedReply(
    for acceptance: MessageRequestAcceptance,
    text: String
  ) async -> MessageRequestAcceptAndReplyResult {
    .cancelled
  }

  func clearPendingReplyRetry(for acceptance: MessageRequestAcceptance) {}
}

// MARK: - Live Store

/// Live requests for one account. Every awaited MLS step re-checks that the
/// account, manager, and load generation are still current, so a switched or
/// signed-out account can never publish into (or act through) this sheet.
@MainActor
@Observable
final class LiveMessageRequestsStore: MessageRequestsStore {
  let accountDID: String

  private(set) var groupInvitationNotes: [MLSGroupInvitationNotes] = []
  private(set) var savedInvitationNotes: [MLSDirectComposeDraft] = []
  private(set) var isLoading = false
  private(set) var hasLoaded = false
  private(set) var inFlight: [MessageRequestItem.ID: MessageRequestDecision] = [:]
  private(set) var pendingReplyRetries: [MessageRequestPendingReplyRetry] = []
  var errorMessage: String?

  let usesVerifiedEncryptedDetail = true

  @ObservationIgnored private let appState: AppState
  @ObservationIgnored private let replyHooks: ReplyDeliveryHooks?
  @ObservationIgnored private var generation = UUID()
  @ObservationIgnored private var isLoadingEncrypted = false
  @ObservationIgnored private var pendingRowsByConvo: [String: CatbirdMLS.RequestRow] = [:]
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "MessageRequests")
  @ObservationIgnored private var cachedSource: [ChatBskyConvoDefs.ConvoView] = []
  @ObservationIgnored private var cachedMappedRequests: [MessageRequestItem] = []
  private var loadedEncryptedRequests: [MessageRequestItem] = []
  private var spamLabelsByDID: [String: [ComAtprotoLabelDefs.Label]] = [:]
  private var refreshes = 0

  init(appState: AppState, replyHooks: ReplyDeliveryHooks? = nil) {
    self.appState = appState
    self.replyHooks = replyHooks
    self.accountDID = appState.userDID
  }

  var blueskyRequests: [MessageRequestItem] { mappedBlueskyRequests.map(labeled) }

  var encryptedRequests: [MessageRequestItem] { loadedEncryptedRequests.map(labeled) }

  private var mappedBlueskyRequests: [MessageRequestItem] {
    guard appState.userDID == accountDID else { return [] }
    let source = appState.chatManager.messageRequests
    if source == cachedSource {
      return cachedMappedRequests
    }
    let now = Date()
    let mapped = source.map { MessageRequestItem(bluesky: $0, currentUserDID: accountDID, now: now) }
    cachedSource = source
    cachedMappedRequests = mapped
    return mapped
  }

  var outgoingJoinRequests: [ChatBskyGroupDefs.JoinRequestConvoView] {
    appState.userDID == accountDID ? appState.chatManager.outgoingJoinRequests : []
  }

  var hasUnreadBlueskyRequests: Bool {
    appState.userDID == accountDID && appState.chatManager.unreadMessageRequestsCount > 0
  }

  func withdrawJoinRequest(convoID: String) async {
    let generation = self.generation
    guard outgoingJoinRequests.contains(where: { $0.convoId == convoID }) else { return }
    let success = await appState.chatManager.withdrawBlueskyJoinRequest(convoId: convoID)
    guard isCurrentAccount(generation: generation), !success else { return }
    errorMessage = String(localized: "Couldn’t withdraw this request. Refresh and try again.")
  }

  func markBlueskyRequestsRead() async {
    let generation = self.generation
    guard hasUnreadBlueskyRequests else { return }
    let success = await appState.chatManager.markBlueskyRequestsRead()
    guard isCurrentAccount(generation: generation), !success else { return }
    errorMessage = String(localized: "Couldn’t update Bluesky requests. Refresh and try again.")
  }

  func invalidate() {
    generation = UUID()
    isLoadingEncrypted = false
    isLoading = false
    pendingReplyRetries.removeAll()
  }

  func clearPendingReplyRetry(for acceptance: MessageRequestAcceptance) {
    removePendingReplyRetry(for: acceptance)
  }

  // MARK: Loading

  func refresh() async {
    guard appState.userDID == accountDID, !isLoading else { return }
    let generation = self.generation
    isLoading = true
    async let bluesky = appState.chatManager.loadMessageRequests()
    async let encrypted: Void = loadEncrypted()
    let (loaded, _) = await (bluesky, encrypted)
    guard isCurrentAccount(generation: generation) else { return }
    if !loaded && !Task.isCancelled && errorMessage == nil {
      errorMessage = String(localized: "Couldn’t load Bluesky requests. Refresh to try again.")
    }
    isLoading = false
    hasLoaded = true
    refreshes += 1
  }

  // MARK: Sender Labels

  /// Changes whenever the senders' labels should be looked up: after a refresh, and when
  /// a request from someone new arrives while the sheet is open.
  struct SenderLabelLookup: Equatable {
    let senders: Set<String>
    // periphery:ignore - compared: each refresh looks the labels up again
    let refreshes: Int
  }

  var senderLabelLookup: SenderLabelLookup {
    let requests = mappedBlueskyRequests + loadedEncryptedRequests
    return SenderLabelLookup(
      senders: Set(requests.compactMap { CatbirdSpamLabelHydrator.canonicalActorDID($0.sender?.did) }),
      refreshes: refreshes
    )
  }

  /// Looks up Catbird's labels for everyone who sent a request. The requests are already on
  /// screen, so a slow label service never holds them back.
  func loadSenderLabels() async {
    let generation = self.generation
    let senders = Array(senderLabelLookup.senders)
    guard !senders.isEmpty else { return }
    let hydrator = CatbirdSpamLabelHydrator.shared
    _ = await hydrator.getSpamLabels(dids: senders, client: appState.client)
    let answers = await hydrator.cachedAnswers(for: senders)
    guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return }
    let updated = CatbirdSpamLabelHydrator.merging(answers, into: spamLabelsByDID)
    if updated != spamLabelsByDID { spamLabelsByDID = updated }
  }

  /// `item` with its sender's current labels and the warning the person's own settings allow.
  private func labeled(_ item: MessageRequestItem) -> MessageRequestItem {
    guard let sender = item.sender else { return item }
    let found = CatbirdSpamLabelHydrator.canonicalActorDID(sender.did).flatMap { spamLabelsByDID[$0] } ?? []
    if sender.labels.isEmpty && found.isEmpty { return item }
    return item.applyingAdditionalSenderLabels(found, prefs: appState.moderationPolicy.prefs)
  }

  private func loadEncrypted() async {
    guard !isLoadingEncrypted else { return }
    let generation = self.generation
    isLoadingEncrypted = true
    defer { if self.generation == generation { isLoadingEncrypted = false } }

    do {
      let coordinator = try await currentCoordinator(generation: generation)
      let notes = MLSDirectComposeDraftStore.savedInvitationNotes(accountDID: accountDID)
      let initialNotes = MLSGroupInvitationNotesStore.list(accountDID: accountDID)
      try ensureCurrent(coordinator, generation: generation)

      let allRequests = try await coordinator.listRequests()
      let incoming = allRequests.filter { Self.isIncomingPending($0.consent) }
      let profileDIDs = Set(incoming.map(\.senderDid)).subtracting([accountDID, ""])
      let profiles = await appState.mlsProfileEnricher.ensureProfiles(
        for: Array(profileDIDs),
        using: appState.client,
        currentUserDID: accountDID
      )
      try ensureCurrent(coordinator, generation: generation)

      let items = incoming.map { row in
        Self.item(row: row, profiles: profiles)
      }

      savedInvitationNotes = notes
      groupInvitationNotes = initialNotes
      pendingRowsByConvo = Dictionary(
        incoming.map { ($0.conversationId, $0) },
        uniquingKeysWith: { _, latest in latest }
      )
      Motion.withAnimation(.enter, reduceMotion: CatbirdAccessibilityRuntime.isReduceMotionEnabled) {
        loadedEncryptedRequests = items.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
      }
    } catch is CancellationError {
    } catch {
      guard isCurrentAccount(generation: generation) else { return }
      logger.error("Failed to load encrypted chat requests: \(error.localizedDescription, privacy: .public)")
      errorMessage = String(
        localized: "Could not load encrypted chat requests. Please try again.",
        comment: "Error message when loading encrypted chat requests fails"
      )
    }
  }

  // MARK: Actions

  func accept(_ item: MessageRequestItem) async -> MessageRequestAcceptance? {
    guard begin(.accept, on: item) else { return nil }
    defer { end(item) }
    switch item.origin {
    case .bluesky(let convoID):
      guard await appState.chatManager.acceptMessageRequest(convoId: convoID) else {
        // Show the failure in the sheet, not as a Messages alert after it closes
        appState.chatManager.errorState = nil
        errorMessage = String(
          localized: "Couldn’t accept this request. It’s been kept so you can try again.",
          comment: "Error message when accepting a Bluesky message request fails"
        )
        return nil
      }
      return appState.userDID == accountDID ? .bluesky(convoID: convoID) : nil
    case .encryptedDirect(let conversationID), .encryptedLegacy(let conversationID):
      let generation = self.generation
      do {
        let coordinator = try await currentCoordinator(generation: generation)
        let row = try await validateStillPending(conversationID: conversationID, coordinator: coordinator)
        try ensureCurrent(coordinator, generation: generation)
        try await coordinator.acceptDirectRequest(requestId: row.requestId)
        try ensureCurrent(coordinator, generation: generation)
        Motion.withAnimation(.exit, reduceMotion: CatbirdAccessibilityRuntime.isReduceMotionEnabled) {
          loadedEncryptedRequests.removeAll { $0.id == item.id }
        }
        await appState.loadMLSConversations()
        return .encrypted(conversationID: conversationID)
      } catch is CancellationError {
        return nil
      } catch let error as MessageRequestStoreError {
        await loadEncrypted()
        errorMessage = error.message
        return nil
      } catch {
        guard isCurrentAccount(generation: generation) else { return nil }
        logger.error("Failed to accept encrypted request: \(error.localizedDescription, privacy: .public)")
        errorMessage = String(
          localized: "Could not accept this chat request. It has been kept so you can try again.",
          comment: "Error message when accepting an encrypted chat request fails"
        )
        return nil
      }
    }
  }

  func acceptAndReply(_ item: MessageRequestItem, text: String) async -> MessageRequestAcceptAndReplyResult {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let generation = self.generation
    guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return .cancelled }
    guard let acceptance = await performAcceptForReply(item) else {
      return (!Task.isCancelled && isCurrentAccount(generation: generation)) ? .acceptFailed : .cancelled
    }
    guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return .cancelled }
    guard !trimmed.isEmpty else {
      removePendingReplyRetry(for: acceptance)
      return .accepted(acceptance)
    }
    guard begin(.accept, on: item) else { return .cancelled }
    defer { end(item) }
    return await sendAcceptedReply(
      acceptance: acceptance,
      item: item,
      text: trimmed,
      messageID: nil,
      generation: generation
    )
  }

  func retryAcceptedReply(
    for acceptance: MessageRequestAcceptance,
    text: String
  ) async -> MessageRequestAcceptAndReplyResult {
    let generation = self.generation
    guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return .cancelled }
    guard let pending = pendingReplyRetry(for: acceptance) else { return .cancelled }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      removePendingReplyRetry(for: acceptance)
      return .accepted(acceptance)
    }
    guard begin(.accept, on: pending.item) else { return .cancelled }
    defer { end(pending.item) }
    let messageID = trimmed == pending.unsentText ? pending.messageID : nil
    return await sendAcceptedReply(
      acceptance: acceptance,
      item: pending.item,
      text: trimmed,
      messageID: messageID,
      generation: generation
    )
  }

  func decline(_ item: MessageRequestItem) async -> Bool {
    guard begin(.decline, on: item) else { return false }
    defer { end(item) }
    switch item.origin {
    case .bluesky(let convoID):
      guard await appState.chatManager.declineMessageRequest(convoId: convoID) else {
        // Show the failure in the sheet, not as a Messages alert after it closes
        appState.chatManager.errorState = nil
        errorMessage = String(
          localized: "Couldn’t decline this request. Please try again.",
          comment: "Error message when declining a Bluesky message request fails"
        )
        return false
      }
      return true
    case .encryptedDirect(let conversationID), .encryptedLegacy(let conversationID):
      let generation = self.generation
      do {
        let coordinator = try await currentCoordinator(generation: generation)
        let row = try await validateStillPending(conversationID: conversationID, coordinator: coordinator)
        try ensureCurrent(coordinator, generation: generation)
        try await coordinator.declineDirectRequest(requestId: row.requestId)
        try ensureCurrent(coordinator, generation: generation)
        Motion.withAnimation(.exit, reduceMotion: CatbirdAccessibilityRuntime.isReduceMotionEnabled) {
          loadedEncryptedRequests.removeAll { $0.id == item.id }
        }
        await reconcileEncrypted()
        return true
      } catch is CancellationError {
        return false
      } catch let error as MessageRequestStoreError {
        await loadEncrypted()
        errorMessage = error.message
        return false
      } catch {
        guard isCurrentAccount(generation: generation) else { return false }
        logger.error("Failed to decline encrypted request: \(error.localizedDescription, privacy: .public)")
        errorMessage = String(
          localized: "Could not decline this chat request. Please try again.",
          comment: "Error message when declining an encrypted chat request fails"
        )
        return false
      }
    }
  }

  func blockAndClose(_ item: MessageRequestItem) async -> Bool {
    guard let senderDID = item.sender?.did, senderDID != accountDID,
          begin(.block, on: item) else { return false }
    defer { end(item) }
    let generation = self.generation
    do {
      switch item.origin {
      case .bluesky(let convoID):
        if !(await appState.graphManager.isBlocking(did: senderDID)) {
          guard try await appState.graphManager.block(did: senderDID) else {
            throw MessageRequestStoreError.blockFailed
          }
        }
        guard appState.userDID == accountDID else { return false }
        _ = await appState.chatManager.declineMessageRequest(convoId: convoID)
        return true
      case .encryptedDirect(let conversationID), .encryptedLegacy(let conversationID):
        let coordinator = try await currentCoordinator(generation: generation)
        let row = try await validateStillPending(conversationID: conversationID, coordinator: coordinator)
        guard row.senderDid == senderDID else {
          throw MessageRequestStoreError.senderUnverified
        }
        if !(await appState.graphManager.isBlocking(did: senderDID)) {
          guard try await appState.graphManager.block(did: senderDID) else {
            throw MessageRequestStoreError.blockFailed
          }
        }
        try ensureCurrent(coordinator, generation: generation)
        try await coordinator.declineDirectRequest(requestId: row.requestId)
        try ensureCurrent(coordinator, generation: generation)
        Motion.withAnimation(.exit, reduceMotion: CatbirdAccessibilityRuntime.isReduceMotionEnabled) {
          loadedEncryptedRequests.removeAll { $0.id == item.id }
        }
        await reconcileEncrypted()
        return true
      }
    } catch is CancellationError {
      return false
    } catch let error as MessageRequestStoreError {
      errorMessage = error.message
      return false
    } catch {
      guard isCurrentAccount(generation: generation) else { return false }
      logger.error("Failed to block request sender: \(error.localizedDescription, privacy: .public)")
      errorMessage = MessageRequestStoreError.blockFailed.message
      return false
    }
  }

  func declineAllBluesky() async {
    for item in blueskyRequests {
      _ = await decline(item)
    }
  }

  func blueskyConversation(for item: MessageRequestItem) -> ChatBskyConvoDefs.ConvoView? {
    guard case .bluesky(let convoID) = item.origin else { return nil }
    return appState.chatManager.messageRequests.first { $0.id == convoID }
  }

  func mlsReportClient() async -> MLSAPIClient? {
    guard appState.userDID == accountDID else { return nil }
    return await appState.getMLSAPIClient()
  }

  func reconcileEncrypted() async {
    await loadEncrypted()
  }

  // MARK: Fencing

  private func begin(_ decision: MessageRequestDecision, on item: MessageRequestItem) -> Bool {
    guard currentAccountDID() == accountDID, inFlight[item.id] == nil else { return false }
    inFlight[item.id] = decision
    return true
  }

  private func end(_ item: MessageRequestItem) {
    inFlight[item.id] = nil
  }

  private func currentCoordinator(generation: UUID) async throws -> MLSClientCoordinator {
    let candidate = await appState.getOrOpenMLSCoordinator()
    guard !Task.isCancelled, isCurrentAccount(generation: generation) else { throw CancellationError() }
    guard let coordinator = candidate else {
      throw CatbirdMLS.MlsError.Internal(message: "MLS coordinator unavailable")
    }
    try ensureCurrent(coordinator, generation: generation)
    return coordinator
  }

  private func validateStillPending(
    conversationID: String,
    coordinator: MLSClientCoordinator
  ) async throws -> CatbirdMLS.RequestRow {
    let latest = try await coordinator.listRequests()
    guard let row = latest.first(where: {
      ($0.conversationId == conversationID || $0.requestId == conversationID)
        && Self.isIncomingPending($0.consent)
    }) else {
      throw MessageRequestStoreError.noLongerPending
    }
    pendingRowsByConvo[conversationID] = row
    return row
  }

  private func ensureCurrent(_ coordinator: MLSClientCoordinator, generation: UUID) throws {
    guard isCurrent(coordinator, generation: generation) else { throw CancellationError() }
  }

  private func isCurrent(_ coordinator: MLSClientCoordinator, generation: UUID) -> Bool {
    !Task.isCancelled && isCurrentAccount(generation: generation)
      && coordinator.accountDid.lowercased() == accountDID.lowercased()
      && !coordinator.isClosedForSession
      && appState.mlsCoordinator === coordinator
  }

  private func isCurrentAccount(generation: UUID) -> Bool {
    currentAccountDID() == accountDID && self.generation == generation
  }

  private func currentAccountDID() -> String {
    replyHooks?.currentAccountDID() ?? appState.userDID
  }

  private static func isIncomingPending(_ consent: String) -> Bool {
    let normalized = consent.lowercased()
    return normalized == "incoming_pending" || normalized == "incomingpending" || normalized == "pending"
  }

  // MARK: Item Mapping

  private static func item(
    row: CatbirdMLS.RequestRow,
    profiles: [String: MLSProfileEnricher.ProfileData]
  ) -> MessageRequestItem {
    let sender = row.senderDid.isEmpty ? nil : participant(did: row.senderDid, profiles: profiles)
    let parsedText = parsePreviewText(from: row.payloadJson)
    let preview: MessageRequestPreview
    if let parsedText, !parsedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      preview = .message(parsedText)
    } else {
      preview = .description(MessageRequestPresentation.encryptedDirectDescription)
    }
    let date = row.updatedAtMs > 0
      ? Date(timeIntervalSince1970: TimeInterval(row.updatedAtMs) / 1000.0)
      : nil
    return MessageRequestItem(
      id: "mls:\(row.conversationId)",
      origin: .encryptedDirect(conversationID: row.conversationId),
      sender: sender,
      participants: sender.map { [$0] } ?? [],
      groupTitle: nil,
      memberCount: nil,
      date: date,
      context: nil,
      preview: preview,
      isUnread: false
    )
  }

  private static func parsePreviewText(from payloadJson: String) -> String? {
    MLSChatPayloadPreview.requestPreviewText(payloadJSON: payloadJson)
  }

  private static func participant(did: String, profiles: [String: MLSProfileEnricher.ProfileData]) -> RequestParticipant {
    let profile = profiles[did]
    return RequestParticipant(
      did: did,
      handle: profile?.handle,
      displayName: profile?.displayName,
      avatarURL: profile?.avatarURL,
      labels: profile?.labels ?? []
    )
  }
}

extension LiveMessageRequestsStore {
  struct ReplyDeliveryHooks {
    var currentAccountDID: @MainActor () -> String
    var acceptItem: (@MainActor (MessageRequestItem) async -> MessageRequestAcceptance?)?
    var sendBlueskyReply: (@MainActor (String, String) async -> Bool)?
    var sendEncryptedReply: (@MainActor (String, String, String, UUID) async throws -> Void)?
  }

  fileprivate func pendingReplyRetry(for acceptance: MessageRequestAcceptance) -> MessageRequestPendingReplyRetry? {
    pendingReplyRetries.first {
      $0.accountDID == accountDID && $0.acceptance == acceptance
    }
  }

  fileprivate func upsertPendingReplyRetry(_ retry: MessageRequestPendingReplyRetry) {
    if let index = pendingReplyRetries.firstIndex(where: {
      $0.accountDID == retry.accountDID && $0.acceptance == retry.acceptance
    }) {
      pendingReplyRetries[index] = retry
    } else {
      pendingReplyRetries.append(retry)
    }
  }

  fileprivate func removePendingReplyRetry(for acceptance: MessageRequestAcceptance) {
    pendingReplyRetries.removeAll {
      $0.accountDID == accountDID && $0.acceptance == acceptance
    }
  }

  fileprivate func performAcceptForReply(_ item: MessageRequestItem) async -> MessageRequestAcceptance? {
    if let acceptOverride = replyHooks?.acceptItem {
      return await acceptOverride(item)
    }
    return await accept(item)
  }

  fileprivate func sendAcceptedReply(
    acceptance: MessageRequestAcceptance,
    item: MessageRequestItem,
    text: String,
    messageID: String?,
    generation: UUID
  ) async -> MessageRequestAcceptAndReplyResult {
    switch acceptance {
    case .bluesky(let convoID):
      return await sendAcceptedBlueskyReply(
        convoID: convoID,
        acceptance: acceptance,
        item: item,
        text: text,
        generation: generation
      )
    case .encrypted(let conversationID):
      return await sendAcceptedEncryptedReply(
        conversationID: conversationID,
        item: item,
        text: text,
        messageID: messageID,
        generation: generation
      )
    }
  }

  private func sendAcceptedBlueskyReply(
    convoID: String,
    acceptance: MessageRequestAcceptance,
    item: MessageRequestItem,
    text: String,
    generation: UUID
  ) async -> MessageRequestAcceptAndReplyResult {
    let priorError = appState.chatManager.errorState
    let sent: Bool
    if let sendOverride = replyHooks?.sendBlueskyReply {
      sent = await sendOverride(convoID, text)
    } else {
      sent = await appState.chatManager.sendMessage(convoId: convoID, text: text)
    }
    guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return .cancelled }
    if sent {
      removePendingReplyRetry(for: acceptance)
      return .accepted(acceptance)
    }
    let currentError = appState.chatManager.errorState
    let failureMessage = Self.replyFailureMessage(for: currentError, priorError: priorError)
    if let currentError, currentError != priorError, Self.isOwnedReplySendError(currentError) {
      appState.chatManager.errorState = priorError
    }
    logger.error("Accepted Bluesky request \(convoID, privacy: .public) but failed to send initial reply")
    upsertPendingReplyRetry(
      MessageRequestPendingReplyRetry(
        accountDID: accountDID,
        item: item,
        acceptance: acceptance,
        unsentText: text,
        messageID: nil,
        failureMessage: failureMessage
      )
    )
    return .acceptedReplyFailed(acceptance: acceptance, unsentText: text, message: failureMessage)
  }

  private func sendAcceptedEncryptedReply(
    conversationID: String,
    item: MessageRequestItem,
    text: String,
    messageID: String?,
    generation: UUID
  ) async -> MessageRequestAcceptAndReplyResult {
    let acceptance: MessageRequestAcceptance = .encrypted(conversationID: conversationID)
    let resolvedMessageID = messageID ?? UUID().uuidString.lowercased()
    do {
      if let sendOverride = replyHooks?.sendEncryptedReply {
        try await sendOverride(conversationID, resolvedMessageID, text, generation)
      } else {
        let coordinator = try await currentCoordinator(generation: generation)
        try ensureCurrent(coordinator, generation: generation)
        _ = try await coordinator.sendMessage(
          conversationId: conversationID,
          messageId: resolvedMessageID,
          text: text
        )
        try ensureCurrent(coordinator, generation: generation)
      }
      guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return .cancelled }
      removePendingReplyRetry(for: acceptance)
      return .accepted(acceptance)
    } catch is CancellationError {
      return .cancelled
    } catch {
      guard !Task.isCancelled, isCurrentAccount(generation: generation) else { return .cancelled }
      logger.error(
        """
        Accepted encrypted request \(conversationID, privacy: .public) \
        but failed to send initial reply: \(error.localizedDescription, privacy: .public)
        """
      )
      let failureMessage = Self.defaultReplyFailureMessage
      upsertPendingReplyRetry(
        MessageRequestPendingReplyRetry(
          accountDID: accountDID,
          item: item,
          acceptance: acceptance,
          unsentText: text,
          messageID: resolvedMessageID,
          failureMessage: failureMessage
        )
      )
      return .acceptedReplyFailed(acceptance: acceptance, unsentText: text, message: failureMessage)
    }
  }

  private static var defaultReplyFailureMessage: String {
    String(
      localized: "Request accepted, but your reply couldn’t be sent. Try sending it again.",
      comment: "Message shown when a message request is accepted but the initial reply fails to send"
    )
  }

  private static func isOwnedReplySendError(_ error: ChatManager.ChatError) -> Bool {
    switch error {
    case .noClient, .messageTooLong, .conversationLocked, .emptyResponse:
      return true
    case .operationFailed(let operation):
      return operation == "send this message"
    default:
      return false
    }
  }

  private static func replyFailureMessage(
    for currentError: ChatManager.ChatError?,
    priorError: ChatManager.ChatError?
  ) -> String {
    guard let currentError, currentError != priorError, isOwnedReplySendError(currentError) else {
      return defaultReplyFailureMessage
    }
    switch currentError {
    case .messageTooLong:
      return String(
        localized: "Request accepted, but your reply is too long. Shorten it and try sending again.",
        comment: "Message shown when an initial reply fails because it exceeds the message length limit"
      )
    case .conversationLocked:
      return String(
        localized: "Request accepted, but this conversation is currently locked for sending.",
        comment: "Message shown when an initial reply fails because the conversation is locked"
      )
    default:
      return defaultReplyFailureMessage
    }
  }
}

/// Failures the store explains to the user in its own words.
enum MessageRequestStoreError: Error {
  case noLongerPending
  case senderUnverified
  case blockFailed

  var message: String {
    switch self {
    case .noLongerPending:
      String(
        localized: "This request was already handled, possibly on another device. The list has been refreshed.",
        comment: "Error message when a chat request was already accepted or declined elsewhere"
      )
    case .senderUnverified:
      String(
        localized: "The verified sender identity is unavailable. Refresh this request and try again.",
        comment: "Error message when the sender of an encrypted request cannot be verified"
      )
    case .blockFailed:
      String(
        localized: "The sender could not be blocked. Please try again.",
        comment: "Error message when blocking a chat request sender fails"
      )
    }
  }
}
