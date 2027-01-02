//
//  MLSConversationDataSource.swift
//  Catbird
//
//  Spaces-only clean-slate UnifiedChatDataSource backed directly by MLSClientCoordinator
//  (CatbirdMlsClient). Zero Swift-side SQLite/GRDB queries.
//

import CatbirdMLSCore
import Foundation
import Observation
import OSLog
import Petrel
import SwiftUI
import UserNotifications

/// A locally-originated outgoing message that has no server row yet.
struct PendingMLSSend: Identifiable, Equatable, Sendable {
  let id: String
  let clientMessageID: String
  let text: String
  let embed: MLSEmbedData?
  let replyToMessageID: String?
  let createdAt: Date
  var state: MessageSendState
  var confirmedMessageID: String?

  static let idPrefix = "pending:"

  init(
    id: String,
    clientMessageID: String,
    text: String,
    embed: MLSEmbedData?,
    replyToMessageID: String? = nil,
    createdAt: Date,
    state: MessageSendState,
    confirmedMessageID: String? = nil
  ) {
    self.id = id
    self.clientMessageID = clientMessageID
    self.text = text
    self.embed = embed
    self.replyToMessageID = replyToMessageID
    self.createdAt = createdAt
    self.state = state
    self.confirmedMessageID = confirmedMessageID
  }

  init(
    text: String,
    embed: MLSEmbedData?,
    replyToMessageID: String? = nil,
    clientMessageID: String = UUID().uuidString.lowercased(),
    state: MessageSendState = .sending
  ) {
    self.id = Self.idPrefix + UUID().uuidString
    self.clientMessageID = clientMessageID
    self.text = text
    self.embed = embed
    self.replyToMessageID = replyToMessageID
    self.createdAt = Date()
    self.state = state
  }
}

/// The delivery acknowledgment and the durable read-state write can succeed independently.
struct MLSRemoteReadProgress {
  private(set) var acknowledgedThrough: Int64 = 0
  private(set) var readThrough: Int64 = 0

  mutating func recordAcknowledgment(through sequence: Int64) {
    acknowledgedThrough = max(acknowledgedThrough, sequence)
  }

  mutating func recordReadAdvance(through sequence: Int64) {
    readThrough = max(readThrough, sequence)
  }
}

struct MLSMessageActionPerformer {
  let edit: @MainActor (_ conversationID: String, _ messageID: String, _ text: String) async throws -> Void
  let unsend: @MainActor (_ conversationID: String, _ messageID: String) async throws -> Void
  var react: (@MainActor (_ conversationID: String, _ messageID: String, _ emoji: String, _ action: MLSReactionPayload.ReactionAction) async throws -> Void)? = nil
  var deleteForMe: (@MainActor (_ conversationID: String, _ messageID: String) async throws -> Void)? = nil
  var warmSendServiceAuth: (@MainActor (_ conversationID: String) -> Void)? = nil
  var listMessages:
    (
      @MainActor (_ conversationID: String, _ beforeSeq: Int64?, _ limit: Int) async throws -> [MLSMessageRow]
    )?
  var fetchChannelScrollback:
    (
      @MainActor (
        _ conversationID: String, _ beforeSeq: UInt64?, _ limit: UInt32?
      ) async throws -> ChannelScrollbackPage
    )?
}

private enum DecodedMLSRowEvent {
  /// `isStatus` marks fixed wording that is shown with the sender's name.
  case display(text: String, isStatus: Bool, embed: MLSEmbedData?, replyToMessageID: String?)
  case edit(MLSEditPayload)
  case reaction(MLSReactionPayload)
}

private struct CachedDecodedRow {
  let row: MLSMessageRow
  let event: DecodedMLSRowEvent?
  let canonicalSenderDID: String
  let senderRootDID: String
  let isCurrentUser: Bool
  let sentAt: Date
}

private struct OptimisticReactionMutation {
  let emoji: String
  let action: MLSReactionPayload.ReactionAction
  let reactedAt: Date
}

private struct SimpleTextEnvelope: Decodable {
  let text: String?
}

/// A read acknowledgment waiting for its debounce timer.
private struct QueuedRemoteReadAck {
  var maxSeq: Int64
  let coordinator: MLSClientCoordinator
}

/// The conversations holding a queued read acknowledgment, so the background transition can send
/// them before the MLS SQLite handle closes (I9).
@MainActor
final class MLSReadAckFlushRegistry {
  static let shared = MLSReadAckFlushRegistry()

  private struct WeakSource {
    weak var source: MLSConversationDataSource?
  }

  private var sources: [ObjectIdentifier: WeakSource] = [:]

  var hasQueuedAcknowledgments: Bool {
    sources.values.contains { $0.source != nil }
  }

  func register(_ source: MLSConversationDataSource) {
    sources[ObjectIdentifier(source)] = WeakSource(source: source)
  }

  func unregister(_ source: MLSConversationDataSource) {
    sources[ObjectIdentifier(source)] = nil
  }

  /// Sends every queued acknowledgment now, ignoring in-flight sends.
  func flushAll() async {
    let pending = sources.values.compactMap(\.source)
    sources.removeAll()
    for source in pending {
      await source.flushQueuedRemoteReadAck(force: true)
    }
  }
}

@MainActor
@Observable
final class MLSConversationDataSource: UnifiedChatDataSource {
  typealias Message = MLSMessageAdapter

  // MARK: - Properties

  let conversationId: String
  let currentUserDID: String
  @ObservationIgnored private let currentUserRootDID: String
  private weak var appState: AppState?
  private weak var injectedCoordinator: MLSClientCoordinator?
  private let actionPerformer: MLSMessageActionPerformer?
  @ObservationIgnored private let pendingSendStore: ChatPendingSendStore?

  private var pendingSendKey: ChatPendingSendKey {
    ChatPendingSendKey(accountDID: currentUserDID, conversationID: conversationId)
  }

  private var profileCache: [String: MLSProfileEnricher.ProfileData] = [:]
  private var hasLoadedInitialProfiles = false
  @ObservationIgnored private var profileRetryTask: Task<Void, Never>?
  @ObservationIgnored private var profileRetryAttempt = 0
  private static let profileRetryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(45)]
  private static let fallbackDecoder = JSONDecoder()

  @ObservationIgnored private var confirmedMessages: [MLSMessageAdapter] = []
  /// Inline non-blocking security notices injected from `PlatformChangeEvent` (`P0 S4`).
  @ObservationIgnored private var securitySystemMessages: [MLSMessageAdapter] = []
  @ObservationIgnored private var appliedSecurityEventIDs: Set<UInt64> = []
  @ObservationIgnored private var lastObservedSecurityEventRevision: UInt64 = 0
  @ObservationIgnored private var confirmedIndexByID: [String: Int] = [:]
  private(set) var pendingSends: [PendingMLSSend] = []
  @ObservationIgnored private var pendingIDAliases: [String: String] = [:]
  /// Message IDs flagged `collapsedByLocalBlock` by `catbird-mls` `listChannelMessagesWithBlockFlags`
  /// (or local Bluesky block cache fallback). Zero pairwise `getRelationships` calls.
  @ObservationIgnored private var collapsedBlockedMessageIDs: Set<String> = []
  @ObservationIgnored private var localBlockedSenderDIDs: Set<String> = []
  @ObservationIgnored private var isWorkspaceChannelFlag: Bool
  @ObservationIgnored private var nextBlockListAttempt = Date.distantPast
  @ObservationIgnored private var archiveScrollbackRowsByID: [String: MLSMessageRow] = [:]
  @ObservationIgnored private var hasExhaustedLocalWindow = false
  private(set) var channelScrollbackState = WorkspaceChannelScrollbackState()
  @ObservationIgnored nonisolated(unsafe) private var graphChangedObserver: NSObjectProtocol?

  /// Stored snapshot of visible messages (`confirmedMessages` + unsuperseded `pendingSends`)
  /// backed by an O(1) Int-index dictionary so cell dequeues never copy 400B structs or scan O(N).
  private(set) var messages: [MLSMessageAdapter] = []
  @ObservationIgnored private var messagesIndexByID: [String: Int] = [:]

  private(set) var conversationRecoveryState: ConversationRecoveryState = .healthy
  private(set) var leavePresentation: MLSConversationLeavePresentation = .none
  private(set) var isRemovedFromGroup = false
  private(set) var isPendingRequest = false
  private(set) var hasResolvedConsent = false
  private(set) var directRequestCapabilities: RequestCapabilities?
  private(set) var hasLoadedMemberRoster = false
  private(set) var otherActiveMemberCount = 0
  private(set) var activeMemberDIDs: [String] = []

  /// True once the member roster has loaded and no other active member is in the
  /// conversation yet (e.g., a newly created solo group or a group whose invitees
  /// still need to join via invite link). `mls-ds` rejects sends with `RecipientNotReady`
  /// until at least one other active member leaf exists.
  var isWaitingForGroupMembers: Bool {
    hasResolvedConsent
      && !isPendingRequest
      && !isRemovedFromGroup
      && hasLoadedMemberRoster
      && otherActiveMemberCount == 0
      && conversationRecoveryState == .healthy
      && leavePresentation == .none
  }

  var composerPlaceholder: String {
    if isRemovedFromGroup {
      return MLSRemovedFromConversationCopy.composer(isChannel: resolvedIsWorkspaceChannel)
    }
    if isWaitingForGroupMembers {
      return String(
        localized: "Waiting for someone to join…",
        comment: "Composer placeholder in an encrypted group before any other member has joined"
      )
    }
    return SendBlockedNotice.composerPlaceholder(for: conversationRecoveryState, leave: leavePresentation)
  }

  var isSendBlockedByRecovery: Bool {
    !hasResolvedConsent
      || isPendingRequest
      || isRemovedFromGroup
      || directRequestCapabilities?.canSend == false
      || conversationRecoveryState.blocksSending
  }

  var canRetryFailedSends: Bool {
    !isRemovedFromGroup
      && leavePresentation != .left
      && conversationRecoveryState != .closed
  }

  private(set) var isLoading = false
  private(set) var hasMoreMessages = false
  private(set) var error: Error?
  private(set) var transcriptLoadState: ChatTranscriptLoadState = .idle
  private(set) var actionStatus: ChatActionStatus?
  private(set) var showsTypingIndicator = false
  private(set) var typingParticipantAvatarURL: URL?
  private(set) var scrollToBottomTrigger = 0
  /// True when the chat has more than one other member. Seeded from the cached
  /// conversation list, then set from the member list by `updateMembers(_:)`.
  private(set) var isGroupConversation = false

  var draftText = ""
  var attachedEmbed: MLSEmbedData?
  var replyTarget: MLSMessageAdapter?
  @ObservationIgnored private var deletedMessageIDs: Set<String> = []

  @ObservationIgnored private var loadedRowsByID: [String: MLSMessageRow] = [:]
  @ObservationIgnored private var sortedLoadedRows: [MLSMessageRow] = []
  @ObservationIgnored private var decodedRowCache: [String: CachedDecodedRow] = [:]
  @ObservationIgnored private var senderIdentityCache: [String: (canonicalDID: String, rootDID: String, isCurrentUser: Bool)] = [:]
  @ObservationIgnored private var maxLoadedSeq: Int64 = 0
  @ObservationIgnored private var unresolvedTargetIDs: Set<String> = []
  @ObservationIgnored private var optimisticReactionsByMessageID: [String: [OptimisticReactionMutation]] = [:]

  private static let pageSize = 50
  @ObservationIgnored private var requestedRowCount = MLSConversationDataSource.pageSize
  @ObservationIgnored private var refreshRequest: UUID?
  @ObservationIgnored private var oldestLoadedSeq: Int64?
  @ObservationIgnored private var remoteReadCutoff: (epoch: Int64, sequenceNumber: Int64)?
  @ObservationIgnored private var lastMarkedReadSeq: Int64 = 0
  @ObservationIgnored private var remoteReadProgress = MLSRemoteReadProgress()
  @ObservationIgnored private var queuedRemoteReadAck: QueuedRemoteReadAck?
  @ObservationIgnored private var remoteReadAckTimer: Task<Void, Never>?
  @ObservationIgnored private var remoteReadAckSendDeferrals = 0
  @ObservationIgnored private var hasFetchedInitialReadState = false
  /// Who decides when this conversation is read. See `MLSReadStatePolicy`.
  @ObservationIgnored var readStatePolicy = MLSReadStatePolicy.platformDefault
  /// Set by the transcript's read gate while it may mark arrivals read.
  @ObservationIgnored private var transcriptReadEligible = false
  /// Newest sequence loaded, for the read gate's next trigger.
  @ObservationIgnored private var pendingReadSeq: Int64 = 0

  @ObservationIgnored private var observationID = UUID()
  @ObservationIgnored private var isObservingCoordinator = false
  @ObservationIgnored private var lastObservedChangeRevision: UInt64 = 0
  @ObservationIgnored private var lastObservedDarwinWakeupCount: Int = 0
  private(set) var hasReceivedInitialMessages = false
  /// Gives new-message feedback only for live arrivals, never for load or backfill.
  @ObservationIgnored private var arrivalFeedback = ChatArrivalFeedbackGate()
  @ObservationIgnored private var inFlightLoadTask: Task<Void, Never>?
  @ObservationIgnored private var inFlightLoadID: UUID?
  @ObservationIgnored private var activeConversationSyncTask: Task<Void, Never>?
  @ObservationIgnored private var isForegroundActive = true
  @ObservationIgnored private var lastSendAuthWarmAttemptAt: ContinuousClock.Instant?

  var enrichedProfilesSnapshot: [String: MLSProfileEnricher.ProfileData] {
    profileCache
  }

  /// Local-only mention candidates for this encrypted MLS conversation.
  /// Strictly reads the in-memory member roster and cached profiles — zero network calls.
  func localMentionCandidates(additionalMemberDIDs: [String] = []) -> [ChatMentionCandidate] {
    var seenRoots = Set<String>()
    var candidates: [ChatMentionCandidate] = []
    let rawDIDs = activeMemberDIDs + additionalMemberDIDs + participantDIDs

    for rawDID in rawDIDs {
      let root = MLSCredentialBinding.credentialRootDID(rawDID)
      let candidateDID = root.isEmpty ? rawDID : root
      let canonical = MLSProfileEnricher.canonicalDID(candidateDID)
      let normalizedRoot = ChatMentionDetector.canonicalRootDID(canonical)
      guard !normalizedRoot.isEmpty,
        !MLSCredentialBinding.isSameAccount(candidateDID, as: currentUserDID),
        seenRoots.insert(normalizedRoot).inserted
      else {
        continue
      }

      guard let profile = profileCache[canonical],
        let candidate = ChatMentionCandidate.validated(
          did: canonical,
          handle: profile.handle,
          displayName: profile.displayName,
          avatarURL: profile.avatarURL,
          isLocalMember: true
        )
      else {
        continue
      }
      candidates.append(candidate)
    }

    return candidates
  }

  /// Builds the strictly local encrypted-chat mention source (no network hooks by construction).
  func makeEncryptedMentionSource(
    additionalMemberDIDs: @escaping @MainActor @Sendable () -> [String] = { [] }
  ) -> ChatMentionSource {
    .encryptedLocalOnly(
      currentUserDID: currentUserDID,
      members: { [weak self] in
        self?.localMentionCandidates(additionalMemberDIDs: additionalMemberDIDs()) ?? []
      }
    )
  }

  /// Canonical DIDs of non-self participants observed in the conversation.
  var participantDIDs: [String] {
    _ = messages.count
    var seen = Set<String>()
    var result: [String] = []
    for message in confirmedMessages where !message.isSystemMessage {
      let rootDID = MLSCredentialBinding.credentialRootDID(message.senderID)
      guard !rootDID.isEmpty,
            rootDID != currentUserRootDID,
            seen.insert(rootDID).inserted else {
        continue
      }
      result.append(rootDID)
    }
    return result
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSConversationDataSource")

  // MARK: - Init

  init(
    conversationId: String,
    currentUserDID: String,
    appState: AppState?,
    mlsCoordinator: MLSClientCoordinator? = nil,
    actionPerformer: MLSMessageActionPerformer? = nil,
    pendingSendStore: ChatPendingSendStore? = nil,
    isWorkspaceChannel: Bool = false
  ) {
    self.conversationId = conversationId
    let canonicalAccount = (try? MLSAppGroupStorage.canonicalizeAccountDid(currentUserDID)) ?? currentUserDID
    self.currentUserDID = canonicalAccount
    self.currentUserRootDID = MLSCredentialBinding.credentialRootDID(canonicalAccount)
    self.appState = appState
    self.injectedCoordinator = mlsCoordinator
    self.actionPerformer = actionPerformer
    self.isWorkspaceChannelFlag = isWorkspaceChannel
    let resolvedStore = pendingSendStore ?? (appState != nil ? .shared : nil)
    self.pendingSendStore = resolvedStore
    self.isGroupConversation = appState?.mlsConversations
      .first { $0.id == conversationId }?.isGroupChat ?? false
    if let resolvedStore {
      let key = ChatPendingSendKey(accountDID: canonicalAccount, conversationID: conversationId)
      let restored = resolvedStore.mlsPendingSends(for: key).map { $0.toPendingMLSSend() }
      if !restored.isEmpty {
        self.pendingSends = restored
        rebuildVisibleMessages()
      }
    }
    self.graphChangedObserver = NotificationCenter.default.addObserver(
      forName: NSNotification.Name("UserGraphChanged"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        await self?.handleUserGraphChanged()
      }
    }
  }

  deinit {
    if let graphChangedObserver {
      NotificationCenter.default.removeObserver(graphChangedObserver)
    }
  }

  var resolvedIsWorkspaceChannel: Bool {
    if isWorkspaceChannelFlag { return true }
    if appState?.workspaceStore.channelContext(for: conversationId) != nil { return true }
    return AppStateManager.shared.lifecycle.appState?.workspaceStore.channelContext(for: conversationId) != nil
  }

  private var owningWorkspaceStore: WorkspaceStore? {
    if appState?.workspaceStore.channelContext(for: conversationId) != nil {
      return appState?.workspaceStore
    }
    if let sharedState = AppStateManager.shared.lifecycle.appState,
      sharedState.workspaceStore.channelContext(for: conversationId) != nil
    {
      return sharedState.workspaceStore
    }
    return appState?.workspaceStore
  }

  /// An archived channel is read-only: no reactions or edits from anyone.
  private var isInArchivedChannel: Bool {
    owningWorkspaceStore?.channelContext(for: conversationId)?.channel.archived == true
  }

  private var canChangeMessagesHere: Bool { directRequestCapabilities?.canSend != false && !isInArchivedChannel }

  private func mergedRowsWithArchiveScrollback(_ localRows: [MLSMessageRow]) -> [MLSMessageRow] {
    guard !archiveScrollbackRowsByID.isEmpty else { return localRows }
    var merged = localRows
    var localIDs = Set(localRows.map(\.messageId))
    merged.reserveCapacity(localRows.count + archiveScrollbackRowsByID.count)
    for (id, row) in archiveScrollbackRowsByID
    where !deletedMessageIDs.contains(id) && localIDs.insert(id).inserted {
      merged.append(row)
    }
    return merged
  }

  private func computedHasMoreMessages(localHasMore: Bool) -> Bool {
    if localHasMore { return true }
    guard resolvedIsWorkspaceChannel else { return false }
    if owningWorkspaceStore?.channelHistoryVisibilityByConversationID[conversationId] == .fromJoin {
      return false
    }
    return channelScrollbackState.hasMoreArchivePages
  }

  private func handleUserGraphChanged() async {
    guard resolvedIsWorkspaceChannel, let appState else { return }
    nextBlockListAttempt = .distantPast
    await applyBlockList(from: appState.graphManager, using: activeCoordinator)
    await loadMessages()
  }

  /// Hides messages from blocked accounts. When the block list cannot be loaded, the last known one
  /// stays in place, because an empty list would show every blocked account's messages again.
  private func applyBlockList(from graphManager: GraphManager, using coordinator: MLSClientCoordinator?) async {
    guard Date() >= nextBlockListAttempt else { return }
    guard let blocks = await graphManager.loadedBlockList() else {
      nextBlockListAttempt = Date().addingTimeInterval(30)
      return
    }
    localBlockedSenderDIDs = Set(blocks.map { MLSProfileEnricher.canonicalDID($0) })
    try? await coordinator?.setLocalBlockedDids(Array(blocks))
  }

  /// Returns `true` when an authoritative, non-empty member roster excludes the local account.
  /// An empty or unavailable roster never proves removal.
  nonisolated static func isLocalAccountRemoved(members: [String]?, currentUserDID: String) -> Bool {
    guard let members, !members.isEmpty else { return false }
    let selfRoot = MLSCredentialBinding.credentialRootDID(currentUserDID)
    let target = selfRoot.isEmpty ? currentUserDID : selfRoot
    guard !target.isEmpty else { return false }
    return !members.contains { memberDID in
      let root = MLSCredentialBinding.credentialRootDID(memberDID)
      let candidate = root.isEmpty ? memberDID : root
      return candidate.caseInsensitiveCompare(target) == .orderedSame
        || MLSCredentialBinding.isSameAccount(memberDID, as: currentUserDID)
    }
  }

  /// Identifies send failures that indicate our local coordinates or membership may have shifted
  /// on the delivery service (such as `StaleCoordinates` after an admin removal or epoch advance).
  nonisolated static func isStaleCoordinatesOrRemovalError(_ error: Error) -> Bool {
    if case let MlsError.InvalidState(message) = error {
      if let code = ChatFailureMessage.serviceRefusalCode(in: message),
         code == "StaleCoordinates" || code == "NotAMember" || code == "MemberRemoved" || code == "DeviceRemoved"
      {
        return true
      }
      let lower = message.lowercased()
      return lower.contains("stalecoordinates") || lower.contains("not a member") || lower.contains("memberremoved")
    }
    let desc = String(describing: error).lowercased()
    return desc.contains("stalecoordinates") || desc.contains("memberremoved")
  }

  /// Records the conversation's members (any DID form, this account included),
  /// which decides whether message runs show sender names/avatars and detects live removal.
  func updateMembers(_ memberDIDs: [String]) {
    var others = Set<String>()
    for did in memberDIDs {
      let root = MLSCredentialBinding.credentialRootDID(did)
      let candidate = root.isEmpty ? did : root
      guard !candidate.isEmpty, candidate != currentUserRootDID else { continue }
      others.insert(candidate)
    }
    if !memberDIDs.isEmpty {
      hasLoadedMemberRoster = true
      otherActiveMemberCount = others.count
      activeMemberDIDs = Array(others)
    }
    let isGroup = others.count > 1
    if isGroupConversation != isGroup { isGroupConversation = isGroup }

    if hasResolvedConsent, !isPendingRequest, !memberDIDs.isEmpty {
      let removed = Self.isLocalAccountRemoved(members: memberDIDs, currentUserDID: currentUserDID)
      if isRemovedFromGroup != removed {
        isRemovedFromGroup = removed
      }
      if removed {
        if conversationRecoveryState != .closed {
          conversationRecoveryState = .deviceRemoved
        }
      } else if conversationRecoveryState == .deviceRemoved, leavePresentation != .left {
        conversationRecoveryState = .healthy
      }
    }
  }

  private var activeCoordinator: MLSClientCoordinator? {
    if let injectedCoordinator, !injectedCoordinator.isHandleClosed {
      return injectedCoordinator
    }
    guard let appState,
          let coordinator = appState.mlsCoordinator,
          coordinator.accountDid == currentUserDID,
          !coordinator.isHandleClosed
    else {
      return nil
    }
    return coordinator
  }

  func setForegroundActive(_ active: Bool) {
    isForegroundActive = active
  }

  func stopObserving() {
    if queuedRemoteReadAck != nil {
      Task { @MainActor [self] in await self.flushQueuedRemoteReadAck(force: true) }
    }
    observationID = UUID()
    arrivalFeedback.reset()
    isObservingCoordinator = false
    activeConversationSyncTask?.cancel()
    activeConversationSyncTask = nil
    inFlightLoadTask?.cancel()
    inFlightLoadTask = nil
    inFlightLoadID = nil
    profileRetryTask?.cancel()
    profileRetryTask = nil
    profileRetryAttempt = 0
    if let graphChangedObserver {
      NotificationCenter.default.removeObserver(graphChangedObserver)
      self.graphChangedObserver = nil
    }
  }

  // MARK: - Visible Snapshot & O(1) Lookup Maintenance

  private func rebuildVisibleMessages() {
    var byConfirmedIndex: [String: Int] = [:]
    byConfirmedIndex.reserveCapacity(confirmedMessages.count)
    var hasAliasedDiffableID = false
    for (idx, adapter) in confirmedMessages.enumerated() {
      byConfirmedIndex[adapter.id] = idx
      if adapter.diffableID != adapter.id {
        hasAliasedDiffableID = true
      }
    }
    confirmedIndexByID = byConfirmedIndex

    if pendingSends.isEmpty && securitySystemMessages.isEmpty && !hasAliasedDiffableID {
      messagesIndexByID = byConfirmedIndex
      messages = linkingMentions(confirmedMessages)
      return
    }

    let baseMessages = mergedConfirmedAndSecurityMessages()
    let visible = appendPendingAdapters(to: baseMessages, confirmedIndexByID: byConfirmedIndex)

    var index: [String: Int] = [:]
    index.reserveCapacity(visible.count + pendingIDAliases.count)
    for (idx, adapter) in visible.enumerated() {
      index[adapter.diffableID] = idx
      if adapter.id != adapter.diffableID {
        index[adapter.id] = idx
      }
    }
    messagesIndexByID = index
    messages = linkingMentions(visible)
  }

  private func mergedConfirmedAndSecurityMessages() -> [MLSMessageAdapter] {
    var baseMessages = confirmedMessages
    guard !securitySystemMessages.isEmpty else { return baseMessages }
    var existingIDs = Set(baseMessages.map(\.id))
    var appended = false
    for secMsg in securitySystemMessages where existingIDs.insert(secMsg.id).inserted {
      baseMessages.append(secMsg)
      appended = true
    }
    return appended ? MLSMessageAdapter.sortedForDisplay(baseMessages) : baseMessages
  }

  private func appendPendingAdapters(
    to baseMessages: [MLSMessageAdapter],
    confirmedIndexByID: [String: Int]
  ) -> [MLSMessageAdapter] {
    guard !pendingSends.isEmpty else { return baseMessages }
    let pending = pendingAdapters(confirmedIndexByID: confirmedIndexByID)
    guard !pending.isEmpty else { return baseMessages }
    var combined = baseMessages
    combined.reserveCapacity(baseMessages.count + pending.count)
    combined.append(contentsOf: pending)
    return combined
  }

  /// Fast O(1) incremental append when a single display adapter is appended and no pending sends exist.
  private func appendConfirmedDisplayAdapterIncrementally(_ adapter: MLSMessageAdapter) {
    confirmedIndexByID[adapter.id] = confirmedMessages.count
    confirmedMessages.append(adapter)

    if !pendingSends.isEmpty {
      let before = pendingSends.count
      pendingSends.removeAll { $0.confirmedMessageID == adapter.id || $0.clientMessageID == adapter.id }
      if pendingSends.count != before {
        syncPendingSendsToStore()
      }
    }

    if pendingSends.isEmpty {
      let visibleIdx = messages.count
      messagesIndexByID[adapter.diffableID] = visibleIdx
      if adapter.id != adapter.diffableID {
        messagesIndexByID[adapter.id] = visibleIdx
      }
      messages.append(linkingMentions(adapter))
    } else {
      rebuildVisibleMessages()
    }
  }

  /// Fast O(1) in-place update when an appended reaction or edit modifies an existing confirmed message.
  private func replaceConfirmedAdapterInPlace(at idx: Int, with updated: MLSMessageAdapter) {
    confirmedMessages[idx] = updated
    if pendingSends.isEmpty, idx < messages.count, messages[idx].id == updated.id {
      messages[idx] = linkingMentions(updated)
    } else {
      rebuildVisibleMessages()
    }
  }

  // MARK: - Pending Sends (WS-6.5)

  private func makePendingAdapter(for pending: PendingMLSSend) -> MLSMessageAdapter {
    let profile = profileCache[MLSProfileEnricher.canonicalDID(currentUserDID)]
    return MLSMessageAdapter(
      id: pending.id,
      convoID: conversationId,
      text: pending.text,
      senderDID: currentUserDID,
      currentUserDID: currentUserDID,
      sentAt: pending.createdAt,
      senderProfile: profile.map {
        .init(displayName: $0.displayName, avatarURL: $0.avatarURL, handle: $0.handle)
      },
      reactions: [],
      embed: pending.embed,
      replyToMessageID: pending.replyToMessageID,
      replyContext: hydrateReplyContext(for: pending.replyToMessageID),
      sendState: pending.state,
      precomputedIsFromCurrentUser: !currentUserRootDID.isEmpty
    )
  }

  private func pendingAdapters(confirmedIndexByID: [String: Int]) -> [MLSMessageAdapter] {
    pendingSends.compactMap { pending in
      if let real = pending.confirmedMessageID, confirmedIndexByID[real] != nil {
        return nil
      }
      return makePendingAdapter(for: pending)
    }
  }

  @discardableResult
  func beginPendingSend(
    text: String,
    embed: MLSEmbedData?,
    replyToMessageID: String? = nil,
    clientMessageID: String = UUID().uuidString.lowercased()
  ) -> String {
    let pending = PendingMLSSend(
      text: text,
      embed: embed,
      replyToMessageID: replyToMessageID,
      clientMessageID: clientMessageID
    )
    pendingSends.append(pending)
    syncPendingSendsToStore()
    let adapter = makePendingAdapter(for: pending)
    let visibleIdx = messages.count
    messagesIndexByID[adapter.diffableID] = visibleIdx
    messages.append(linkingMentions(adapter))
    scrollToBottomTrigger += 1
    return pending.id
  }

  func completePendingSend(id: String, realMessageID: String) {
    guard let index = pendingSends.firstIndex(where: { $0.id == id }) else { return }
    if confirmedIndexByID[realMessageID] != nil {
      pendingSends.remove(at: index)
      syncPendingSendsToStore()
      rebuildVisibleMessages()
      return
    }
    pendingIDAliases[realMessageID] = id
    pendingSends[index].confirmedMessageID = realMessageID
    pendingSends[index].state = .sent
    syncPendingSendsToStore()
    rebuildVisibleMessages()
  }

  @discardableResult
  private func prunePendingSendsSupersededByConfirmed() -> Bool {
    guard !pendingSends.isEmpty else { return false }
    let before = pendingSends.count
    pendingSends.removeAll { entry in
      if let real = entry.confirmedMessageID, confirmedIndexByID[real] != nil {
        return true
      }
      return confirmedIndexByID[entry.clientMessageID] != nil
    }
    let changed = pendingSends.count != before
    if changed {
      syncPendingSendsToStore()
    }
    return changed
  }

  private func syncPendingSendsToStore() {
    guard let pendingSendStore else { return }
    let persisted = pendingSends.compactMap(PersistedMLSPendingSend.init(from:))
    pendingSendStore.replaceMLSPendingSends(persisted, for: pendingSendKey)
  }

  #if DEBUG
  func setActionConsentForTesting(resolved: Bool, pending: Bool) {
    precondition(appState == nil && injectedCoordinator == nil && actionPerformer != nil)
    hasResolvedConsent = resolved
    isPendingRequest = pending
  }
  #endif

  func ingestConfirmedMessageForTesting(_ adapter: MLSMessageAdapter) {
    confirmedMessages.append(adapter)
    confirmedMessages = MLSMessageAdapter.sortedForDisplay(confirmedMessages)
    rebuildVisibleMessages()
    if prunePendingSendsSupersededByConfirmed() {
      rebuildVisibleMessages()
    }
  }

  func ingestRowsForTesting(_ rows: [MLSMessageRow]) {
    guard !rows.isEmpty else { return }

    // O(1) fast path: small delta of strictly newer message(s) appended onto an already-loaded window.
    if !loadedRowsByID.isEmpty,
       rows.count <= 8,
       optimisticReactionsByMessageID.isEmpty,
       tryApplyStrictlyNewerRowsIncrementally(rows)
    {
      return
    }

    loadedRowsByID.reserveCapacity(loadedRowsByID.count + rows.count)
    decodedRowCache.reserveCapacity(decodedRowCache.count + rows.count)
    for row in rows {
      loadedRowsByID[row.messageId] = row
      if row.seq > maxLoadedSeq {
        maxLoadedSeq = row.seq
      }
    }
    sortedLoadedRows = Self.sortRowsChronologically(
      loadedRowsByID.count == rows.count ? rows : Array(loadedRowsByID.values)
    )
    confirmedMessages = MLSMessageAdapter.sortedForDisplay(
      buildAdapters(fromChronologicalRows: sortedLoadedRows)
    )
    rebuildVisibleMessages()
    if prunePendingSendsSupersededByConfirmed() {
      rebuildVisibleMessages()
    }
  }

  /// Exercises full window reload reconciliation (including empty transient reloads) in unit tests.
  func applyWindowReloadForTesting(_ rows: [MLSMessageRow]) {
    var nextRowsByID: [String: MLSMessageRow] = [:]
    nextRowsByID.reserveCapacity(rows.count)
    for row in rows {
      nextRowsByID[row.messageId] = row
    }
    let nextOldestSeq = rows.lazy.map(\.seq).filter { $0 > 0 }.min()
    reconcileDeletedMessageIDs(
      forWindowRows: rows,
      nextRowsByID: nextRowsByID,
      nextOldestSeq: nextOldestSeq
    )
    loadedRowsByID = nextRowsByID
    let combinedRows = mergedRowsWithArchiveScrollback(rows)
    sortedLoadedRows = Self.sortRowsChronologically(combinedRows)
    oldestLoadedSeq = combinedRows.lazy.map(\.seq).filter { $0 > 0 }.min()
    maxLoadedSeq = combinedRows.lazy.map(\.seq).max() ?? 0
    confirmedMessages = MLSMessageAdapter.sortedForDisplay(
      buildAdapters(fromChronologicalRows: sortedLoadedRows)
    )
    rebuildVisibleMessages()
  }

  /// Applies strictly newer rows (`seq > maxLoadedSeq`) in O(1) per row without scanning or
  /// reconstructing the rest of the thread. Returns `false` if any row is out-of-order,
  /// overwrites an existing row, or matches a previously unresolved edit/reaction target.
  private func tryApplyStrictlyNewerRowsIncrementally(_ rows: [MLSMessageRow]) -> Bool {
    var cursorSeq = maxLoadedSeq
    for row in rows {
      guard row.seq > 0,
            row.seq > cursorSeq,
            loadedRowsByID[row.messageId] == nil,
            !unresolvedTargetIDs.contains(row.messageId)
      else {
        return false
      }
      cursorSeq = row.seq
    }

    for row in rows {
      loadedRowsByID[row.messageId] = row
      sortedLoadedRows.append(row)
      maxLoadedSeq = max(maxLoadedSeq, row.seq)
      if row.seq > 0 {
        oldestLoadedSeq = oldestLoadedSeq.map { min($0, row.seq) } ?? row.seq
      }
      let cached = decodeRowCached(row)
      guard let event = cached.event else { continue }

      switch event {
      case .display(let text, let isStatus, let embed, let replyToMessageID):
        let profile = profileCache[cached.canonicalSenderDID]
        let adapter = MLSMessageAdapter(
          id: row.messageId,
          convoID: row.conversationId,
          text: text,
          senderDID: row.senderDid,
          currentUserDID: currentUserDID,
          sentAt: cached.sentAt,
          isSystemMessage: isStatus,
          namesSender: isStatus,
          senderProfile: profile.map {
            .init(displayName: $0.displayName, avatarURL: $0.avatarURL, handle: $0.handle)
          },
          reactions: [],
          embed: embed,
          replyToMessageID: replyToMessageID,
          replyContext: hydrateReplyContext(for: replyToMessageID),
          sendState: .sent,
          epoch: Int(row.epoch),
          sequence: Int(row.seq),
          diffableID: pendingIDAliases[row.messageId],
          precomputedIsFromCurrentUser: cached.isCurrentUser
        )
        appendConfirmedDisplayAdapterIncrementally(adapter)

      case let .reaction(reactionPayload):
        let targetID = reactionPayload.messageId
        let emoji = reactionPayload.emoji
        guard !targetID.isEmpty, !emoji.isEmpty else { continue }
        if let idx = confirmedIndexByID[targetID] {
          let existing = confirmedMessages[idx]
          var list = existing.mlsReactions
          let senderIdentity = cached.senderRootDID.isEmpty ? row.senderDid : cached.senderRootDID
          switch reactionPayload.action {
          case .add:
            if !list.contains(where: {
              $0.reaction == emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: senderIdentity)
            }) {
              list.append(
                MLSMessageReaction(
                  messageId: targetID,
                  reaction: emoji,
                  senderDID: senderIdentity,
                  reactedAt: cached.sentAt
                )
              )
            }
          case .remove:
            list.removeAll {
              $0.reaction == emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: senderIdentity)
            }
          }
          replaceConfirmedAdapterInPlace(at: idx, with: existing.withUpdatedReactions(list))
        } else if loadedRowsByID[targetID] == nil {
          unresolvedTargetIDs.insert(targetID)
        }

      case let .edit(editPayload):
        let targetID = editPayload.targetMessageId
        let trimmedNewText = editPayload.newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNewText.isEmpty else { continue }
        if let idx = confirmedIndexByID[targetID] {
          let existing = confirmedMessages[idx]
          guard !existing.isSystemMessage,
                MLSCredentialBinding.isSameAccount(row.senderDid, as: existing.senderID)
          else {
            continue
          }
          replaceConfirmedAdapterInPlace(
            at: idx,
            with: existing.withEditedText(trimmedNewText, editedAt: cached.sentAt)
          )
          refreshReplyContexts(referencing: targetID)
        } else if loadedRowsByID[targetID] == nil {
          unresolvedTargetIDs.insert(targetID)
        }
      }
    }
    return true
  }

  private func resolveRealMessageID(_ id: String) -> String {
    guard id.hasPrefix(PendingMLSSend.idPrefix) else { return id }
    guard let idx = messagesIndexByID[id], idx < messages.count else { return id }
    return messages[idx].id
  }

  func updatePendingSendRetrying(id: String, attempt: Int, nextAttemptAt: Date, reason: String) {
    guard let index = pendingSends.firstIndex(where: { $0.id == id }) else { return }
    pendingSends[index].state = .retrying(attempt: attempt, nextAttemptAt: nextAttemptAt, reason: reason)
    syncPendingSendsToStore()
    rebuildVisibleMessages()
  }

  func setPendingSendWaiting(id: String, reason: String) {
    guard let index = pendingSends.firstIndex(where: { $0.id == id }) else { return }
    pendingSends[index].state = .waitingForPeer(reason: reason)
    syncPendingSendsToStore()
    rebuildVisibleMessages()
  }

  func failPendingSend(id: String, reason: String) {
    guard let index = pendingSends.firstIndex(where: { $0.id == id }) else { return }
    pendingSends[index].state = .failed(reason)
    syncPendingSendsToStore()
    rebuildVisibleMessages()
  }

  func takeFailedPendingSend(id: String) -> PendingMLSSend? {
    guard let index = pendingSends.firstIndex(where: { $0.id == id }) else { return nil }
    switch pendingSends[index].state {
    case .failed, .waitingForPeer:
      let removed = pendingSends.remove(at: index)
      syncPendingSendsToStore()
      rebuildVisibleMessages()
      return removed
    default:
      return nil
    }
  }

  // MARK: - UnifiedChatDataSource

  func message(for id: String) -> MLSMessageAdapter? {
    let currentMessages = messages
    guard let idx = messagesIndexByID[id], idx < currentMessages.count else { return nil }
    return currentMessages[idx]
  }

  func loadMessages() async {
    await hydratePendingSendsIfNeeded()
    if let existingTask = inFlightLoadTask {
      await existingTask.value
      return
    }
    let loadID = UUID()
    inFlightLoadID = loadID
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.performLoadMessages()
    }
    inFlightLoadTask = task
    defer {
      if inFlightLoadID == loadID {
        inFlightLoadTask = nil
        inFlightLoadID = nil
      }
    }
    await task.value
  }

  private func hydratePendingSendsIfNeeded() async {
    guard let pendingSendStore else { return }
    await pendingSendStore.ensureHydrated(accountDID: currentUserDID)
    let restored = pendingSendStore.mlsPendingSends(for: pendingSendKey).map { $0.toPendingMLSSend() }
    guard !restored.isEmpty else { return }
    let existingIDs = Set(pendingSends.map(\.id))
    let existingClientIDs = Set(pendingSends.map(\.clientMessageID))
    let newItems = restored.filter { item in
      !existingIDs.contains(item.id)
        && !existingClientIDs.contains(item.clientMessageID)
        && confirmedIndexByID[item.clientMessageID] == nil
    }
    guard !newItems.isEmpty else { return }
    pendingSends.insert(contentsOf: newItems, at: 0)
    rebuildVisibleMessages()
  }

  private func loadFromActionPerformer(
    _ listMessages:
      @escaping @MainActor (
        _ conversationID: String,
        _ beforeSeq: Int64?,
        _ limit: Int
      ) async throws -> [MLSMessageRow]
  ) async {
    if !hasReceivedInitialMessages && messages.isEmpty {
      transcriptLoadState = .loading
    }
    do {
      let window = try await Self.readMessageWindow(
        minimumCount: requestedRowCount,
        through: oldestLoadedSeq
      ) { cursor, limit in
        try await listMessages(self.conversationId, cursor, Int(limit))
      }
      if Task.isCancelled {
        if !hasReceivedInitialMessages && messages.isEmpty {
          transcriptLoadState = .interrupted
        }
        return
      }
      self.error = nil
      self.transcriptLoadState = .loaded
      applyWindowReloadForTesting(window.rows)
      hasExhaustedLocalWindow = !window.hasMore
      hasMoreMessages = computedHasMoreMessages(localHasMore: window.hasMore)
      hasReceivedInitialMessages = true
    } catch {
      if error is CancellationError || Task.isCancelled {
        if !hasReceivedInitialMessages && messages.isEmpty {
          transcriptLoadState = .interrupted
        }
        return
      }
      self.error = error
      transcriptLoadState = .failed(message: ChatFailureMessage.text(for: error, context: .loadMessages))
      logger.error("Failed to load MLS messages: \(error.localizedDescription)")
    }
  }

  private func performLoadMessages() async {
    if let listMessages = actionPerformer?.listMessages {
      await loadFromActionPerformer(listMessages)
      return
    }
    if !hasReceivedInitialMessages && messages.isEmpty {
      transcriptLoadState = .loading
    }
    let currentObservation = observationID
    let coordinator: MLSClientCoordinator?
    if let existing = activeCoordinator {
      coordinator = existing
    } else if let opened = await appState?.getOrOpenMLSCoordinator(), opened.accountDid == currentUserDID {
      coordinator = opened
    } else {
      coordinator = nil
    }
    guard observationID == currentObservation else { return }
    if Task.isCancelled {
      finishEarlyLoadExit(
        observationID: currentObservation,
        isCancelled: true,
        isHandleClosed: false
      )
      return
    }
    guard let coordinator else {
      if appState != nil {
        transcriptLoadState = .failed(message: ChatFailureMessage.genericText(for: .loadMessages))
      } else if transcriptLoadState == .loading {
        transcriptLoadState = .idle
      }
      return
    }

    startObservingCoordinatorIfNeeded(coordinator, observationID: currentObservation)

    // Paint cached local SQLite messages immediately before blocking on remote network sync.
    let performedPreSyncPaint: Bool
    if !hasReceivedInitialMessages {
      await refreshFromCoordinator(
        coordinator,
        observationID: currentObservation,
        needsConsentCheck: true,
        allowRemoteReadAck: false
      )
      performedPreSyncPaint = true
      warmSendServiceAuthIfNeeded()
    } else {
      performedPreSyncPaint = false
    }

    guard self.observationID == currentObservation, !Task.isCancelled, !coordinator.isHandleClosed else {
      finishEarlyLoadExit(
        observationID: currentObservation,
        isCancelled: Task.isCancelled,
        isHandleClosed: coordinator.isHandleClosed
      )
      return
    }

    let revBeforeSync = coordinator.changeRevision
    let darwinBeforeSync = coordinator.darwinWakeupCount

    // Use 1-RTT per-conversation `getEntries?includeState=true` (zero `inventory_sessions`)
    // instead of burning a full `getConversations` inventory session on every thread open.
    // Rust automatically falls back to `sync()` only if this conversation isn't locally tracked yet.
    if let appState {
      coordinator.startRealtimeStream()
      await appState.syncMLSConversation(conversationId, using: coordinator)
    } else {
      do {
        _ = try await coordinator.syncConversation(conversationId: conversationId)
      } catch {
        logger.error("MLS conversation sync did not complete: \(error.localizedDescription)")
      }
    }

    guard self.observationID == currentObservation, !Task.isCancelled, !coordinator.isHandleClosed else {
      finishEarlyLoadExit(
        observationID: currentObservation,
        isCancelled: Task.isCancelled,
        isHandleClosed: coordinator.isHandleClosed
      )
      return
    }

    // If we already painted local rows right before sync and sync produced zero state changes,
    // skip re-reading SQLite and only run any deferred remote read acknowledgment.
    if performedPreSyncPaint,
       hasReceivedInitialMessages,
       coordinator.changeRevision == revBeforeSync,
       coordinator.darwinWakeupCount == darwinBeforeSync
    {
      arrivalFeedback.markInitialLoadComplete()
      if mayMarkReadNow(maxSeq: maxLoadedSeq) {
        await performRemoteReadAckIfNeeded(
          maxSeq: maxLoadedSeq,
          using: coordinator,
          observationID: currentObservation
        )
      }
      return
    }

    await refreshFromCoordinator(
      coordinator,
      observationID: currentObservation,
      needsConsentCheck: true,
      allowRemoteReadAck: true
    )
    // History the sync just pulled in has been painted; only later arrivals are live.
    if self.observationID == currentObservation, !Task.isCancelled {
      arrivalFeedback.markInitialLoadComplete()
    }
    warmSendServiceAuthIfNeeded()
  }

  func loadMoreMessages() async {
    guard !isLoading, hasMoreMessages else { return }
    isLoading = true
    defer { isLoading = false }

    if resolvedIsWorkspaceChannel && hasExhaustedLocalWindow && channelScrollbackState.hasMoreArchivePages {
      await loadMoreChannelArchiveScrollback()
      return
    }

    if let listMessages = actionPerformer?.listMessages {
      requestedRowCount = max(loadedRowsByID.count, requestedRowCount) + Self.pageSize
      await loadFromActionPerformer(listMessages)
      if resolvedIsWorkspaceChannel && hasExhaustedLocalWindow && channelScrollbackState.hasMoreArchivePages {
        await loadMoreChannelArchiveScrollback()
      }
      return
    }

    guard let coordinator = activeCoordinator else { return }
    requestedRowCount = max(loadedRowsByID.count, requestedRowCount) + Self.pageSize
    await refreshFromCoordinator(
      coordinator,
      observationID: observationID,
      needsConsentCheck: false,
      allowRemoteReadAck: false
    )
  }

  /// Wave 3 1-request archive scrollback loader with transparent per-era owner-shard fallback.
  /// Preserves chronological ordering, deduplicates against local rows, and updates source badges.
  func loadMoreChannelArchiveScrollback() async {
    guard resolvedIsWorkspaceChannel, channelScrollbackState.hasMoreArchivePages else { return }
    channelScrollbackState.isLoading = true
    let cursorBeforeSeq = channelScrollbackState.nextBeforeSeq ?? oldestLoadedSeq.flatMap { $0 > 0 ? UInt64($0) : nil }
    let pageLimit = UInt32(Self.pageSize)

    do {
      let page: ChannelScrollbackPage
      if let customFetch = actionPerformer?.fetchChannelScrollback {
        page = try await customFetch(conversationId, cursorBeforeSeq, pageLimit)
      } else if let appState, let owningStore = owningWorkspaceStore {
        let workspace = owningStore.channelContext(for: conversationId)?.workspace
        let query = WorkspaceScrollbackQuery(
          conversationId: conversationId,
          beforeSeq: cursorBeforeSeq,
          limit: pageLimit
        )
        page = try await owningStore.fetchChannelScrollbackPage(
          appState: appState,
          workspace: workspace,
          query: query
        )
      } else if let coordinator = activeCoordinator {
        page = try await coordinator.fetchChannelScrollbackPage(
          conversationId: conversationId,
          beforeSeq: cursorBeforeSeq,
          afterSeq: nil,
          eraId: nil,
          limit: pageLimit
        )
      } else {
        channelScrollbackState.isLoading = false
        channelScrollbackState.hasMoreArchivePages = false
        hasMoreMessages = !hasExhaustedLocalWindow
        return
      }

      applyChannelScrollbackPage(page)
      if appState != nil {
        await enrichMissingProfilesIfNeeded(observationID: observationID)
      }
    } catch {
      channelScrollbackState.isLoading = false
      if let owningStore = owningWorkspaceStore {
        owningStore.channelScrollbackStateByConversationID[conversationId] = channelScrollbackState
      }
      logger.error(
        "Failed to fetch channel archive scrollback for \(self.conversationId, privacy: .public): \(error.localizedDescription)"
      )
    }
  }

  func applyChannelScrollbackPage(_ page: ChannelScrollbackPage) {
    channelScrollbackState.apply(page)
    if let owningStore = owningWorkspaceStore {
      owningStore.channelScrollbackStateByConversationID[conversationId] = channelScrollbackState
    }

    var insertedAny = false
    for item in page.messages {
      guard !deletedMessageIDs.contains(item.messageId),
        loadedRowsByID[item.messageId] == nil
      else {
        continue
      }
      let row = MLSMessageRow(
        messageId: item.messageId,
        conversationId: item.conversationId,
        groupId: Data(),
        epoch: Int64(clamping: item.epoch),
        seq: Int64(clamping: item.seq),
        senderDid: item.senderDid,
        senderDeviceId: item.senderDeviceId,
        plaintextJson: item.plaintextJson,
        createdAtMs: Int64(clamping: item.timestampMs),
        isOwn: MLSCredentialBinding.isSameAccount(item.senderDid, as: currentUserDID)
      )
      archiveScrollbackRowsByID[item.messageId] = row
      insertedAny = true
    }

    if insertedAny {
      let combinedRows = mergedRowsWithArchiveScrollback(Array(loadedRowsByID.values))
      sortedLoadedRows = Self.sortRowsChronologically(combinedRows)
      oldestLoadedSeq = combinedRows.lazy.map(\.seq).filter { $0 > 0 }.min()
      maxLoadedSeq = combinedRows.lazy.map(\.seq).max() ?? maxLoadedSeq
      confirmedMessages = MLSMessageAdapter.sortedForDisplay(
        buildAdapters(fromChronologicalRows: sortedLoadedRows)
      )
      rebuildVisibleMessages()
    }
    hasMoreMessages = computedHasMoreMessages(localHasMore: !hasExhaustedLocalWindow)
  }

  func refreshRecoveryState() async {
    guard let coordinator = activeCoordinator else { return }
    await resolveConsentAndRecovery(using: coordinator)
  }

  private func startObservingCoordinatorIfNeeded(
    _ coordinator: MLSClientCoordinator,
    observationID: UUID
  ) {
    guard !isObservingCoordinator else { return }
    isObservingCoordinator = true
    lastObservedChangeRevision = coordinator.changeRevision
    lastObservedSecurityEventRevision = coordinator.securityEventRevision
    lastObservedDarwinWakeupCount = coordinator.darwinWakeupCount
    syncSecurityEventsFromCoordinator(coordinator)
    observeNextCoordinatorChange(coordinator, observationID: observationID)
    startActiveConversationLiveSyncIfNeeded(coordinator, observationID: observationID)
  }

  /// Keeps an open thread up to date while in the foreground without minting inventory sessions.
  /// When the `subscribeEvents` WebSocket is connected, frames arrive immediately and this runs a
  /// light 20s safety-net `getEntries`; if the stream is disconnected/reconnecting, it polls
  /// `syncConversation` (`getEntries`, 0 inventory sessions) every 4s until the stream recovers.
  private func startActiveConversationLiveSyncIfNeeded(
    _ coordinator: MLSClientCoordinator,
    observationID: UUID
  ) {
    guard appState != nil else { return }
    activeConversationSyncTask?.cancel()
    activeConversationSyncTask = Task { @MainActor [weak self, weak coordinator] in
      while !Task.isCancelled {
        guard let self, let coordinator,
              self.observationID == observationID,
              !coordinator.isHandleClosed
        else {
          break
        }
        let interval: Duration = coordinator.isRealtimeStreamConnected ? .seconds(20) : .seconds(4)
        do {
          try await Task.sleep(for: interval)
        } catch {
          break
        }
        guard !Task.isCancelled,
              self.observationID == observationID,
              !coordinator.isHandleClosed
        else {
          break
        }
        guard self.isForegroundActive else { continue }
        if !coordinator.isRealtimeStreamConnected {
          coordinator.startRealtimeStream()
        }
        _ = try? await coordinator.syncConversation(conversationId: self.conversationId)
      }
    }
  }

  private func observeNextCoordinatorChange(
    _ coordinator: MLSClientCoordinator,
    observationID: UUID
  ) {
    guard self.observationID == observationID, !coordinator.isHandleClosed else {
      isObservingCoordinator = false
      return
    }
    withObservationTracking {
      _ = coordinator.changeRevision
      _ = coordinator.securityEventRevision
      _ = coordinator.darwinWakeupCount
    } onChange: { [weak self, weak coordinator] in
      Task { @MainActor [weak self, weak coordinator] in
        guard let self, let coordinator, self.observationID == observationID else { return }
        await self.handleObservedCoordinatorChange(coordinator, observationID: observationID)
      }
    }
  }

  private func handleObservedCoordinatorChange(
    _ coordinator: MLSClientCoordinator,
    observationID: UUID
  ) async {
    let currentRev = coordinator.changeRevision
    let currentSecRev = coordinator.securityEventRevision
    let currentDarwin = coordinator.darwinWakeupCount
    let revDelta = currentRev &- lastObservedChangeRevision
    let secDelta = currentSecRev &- lastObservedSecurityEventRevision
    let darwinDelta = currentDarwin - lastObservedDarwinWakeupCount
    lastObservedChangeRevision = currentRev
    lastObservedSecurityEventRevision = currentSecRev
    lastObservedDarwinWakeupCount = currentDarwin
    observeNextCoordinatorChange(coordinator, observationID: observationID)

    if secDelta > 0 {
      syncSecurityEventsFromCoordinator(coordinator)
    }
    guard darwinDelta != 0 || revDelta != 0 else { return }

    let needsConsentCheck: Bool
    if darwinDelta == 0 && revDelta == 1, let event = coordinator.lastChangeEvent {
      guard let consentCheck = consentCheckRequirement(forSingleChangeEvent: event) else {
        return
      }
      needsConsentCheck = consentCheck
    } else {
      needsConsentCheck = true
    }

    await refreshFromCoordinator(
      coordinator,
      observationID: observationID,
      needsConsentCheck: needsConsentCheck,
      allowRemoteReadAck: true
    )
  }

  /// Returns `nil` when `event` does not require reloading this conversation's messages, or a
  /// `Bool` indicating whether consent state should also be re-checked during the refresh.
  private func consentCheckRequirement(forSingleChangeEvent event: PlatformChangeEvent) -> Bool? {
    switch event {
    case .messagesUpdated(let updatedConvoId):
      guard updatedConvoId == conversationId else { return nil }
      return !(hasResolvedConsent && !isPendingRequest && conversationRecoveryState == .healthy)
    case .groupMetadataUpdated, .labyrinthStatusChanged, .spacesEligibilityChanged, .backgrounded,
      .inviteLinksUpdated, .joinRequestsUpdated, .unrecognizedOwnDeviceDetected,
      .unexpectedOwnLeafAdded, .peerDeviceAdded, .peerIdentityKeyChanged, .ownDeviceAddedWithRecoveryCode:
      return nil
    case .conversationsUpdated, .requestsUpdated, .resumed:
      return true
    }
  }

  /// Translates `PlatformChangeEvent` security notices recorded on `coordinator` into
  /// non-blocking inline system messages for this conversation (`P0 S4`).
  func syncSecurityEventsFromCoordinator(_ coordinator: MLSClientCoordinator) {
    applySecurityEvents(coordinator.recentSecurityEvents)
  }

  func applySecurityEvents(_ events: [MLSSecurityChangeEvent]) {
    let participantSet = Set(participantDIDs.map { MLSProfileEnricher.canonicalDID($0) })
    var didAppend = false
    for entry in events where !appliedSecurityEventIDs.contains(entry.id) {
      guard let systemMessage = makeSecuritySystemMessage(for: entry, participantSet: participantSet) else {
        continue
      }
      appliedSecurityEventIDs.insert(entry.id)
      securitySystemMessages.append(makeSecuritySystemAdapter(for: systemMessage))
      didAppend = true
    }
    if didAppend {
      rebuildVisibleMessages()
    }
  }

  private func makeSecuritySystemMessage(
    for entry: MLSSecurityChangeEvent,
    participantSet: Set<String>
  ) -> MLSSystemMessage? {
    switch entry.event {
    case .peerDeviceAdded(let cid, let peerDid, let deviceId) where cid == conversationId:
      return MLSSystemMessage(
        id: "mls-sec-\(entry.id)",
        conversationId: conversationId,
        type: .deviceAdded,
        timestamp: entry.occurredAt,
        actorDID: nil,
        targetDID: MLSProfileEnricher.canonicalDID(peerDid),
        infoText: String(deviceId.prefix(8))
      )
    case .unexpectedOwnLeafAdded(let cid, let deviceId) where cid == conversationId:
      return MLSSystemMessage(
        id: "mls-sec-\(entry.id)",
        conversationId: conversationId,
        type: .unexpectedOwnLeafAdded,
        timestamp: entry.occurredAt,
        actorDID: nil,
        targetDID: currentUserRootDID,
        infoText: String(deviceId.prefix(8))
      )
    case .peerIdentityKeyChanged(let peerDid):
      let canonicalPeer = MLSProfileEnricher.canonicalDID(peerDid)
      guard !canonicalPeer.isEmpty, participantSet.contains(canonicalPeer) else { return nil }
      return MLSSystemMessage(
        id: "mls-sec-\(entry.id)",
        conversationId: conversationId,
        type: .peerIdentityKeyChanged,
        timestamp: entry.occurredAt,
        actorDID: nil,
        targetDID: canonicalPeer,
        infoText: nil
      )
    default:
      return nil
    }
  }

  private func makeSecuritySystemAdapter(for systemMessage: MLSSystemMessage) -> MLSMessageAdapter {
    let displayText = systemMessage.displayText(
      profiles: profileCache,
      currentUserDID: currentUserRootDID
    )
    return MLSMessageAdapter(
      id: systemMessage.id,
      convoID: conversationId,
      text: displayText,
      senderDID: systemMessage.targetDID ?? currentUserRootDID,
      currentUserDID: currentUserDID,
      sentAt: systemMessage.timestamp,
      isSystemMessage: true,
      isEdited: false,
      editedAt: nil,
      senderProfile: nil,
      reactions: [],
      embed: nil,
      replyToMessageID: nil,
      replyContext: nil,
      sendState: .sent,
      epoch: 0,
      sequence: 0,
      diffableID: nil,
      precomputedIsFromCurrentUser: false
    )
  }

  private func refreshFromCoordinator(
    _ coordinator: MLSClientCoordinator,
    observationID: UUID,
    needsConsentCheck: Bool = true,
    allowRemoteReadAck: Bool = true
  ) async {
    guard self.observationID == observationID, !coordinator.isHandleClosed else {
      finishEarlyLoadExit(
        observationID: observationID,
        isCancelled: Task.isCancelled,
        isHandleClosed: coordinator.isHandleClosed
      )
      return
    }
    let request = UUID()
    refreshRequest = request
    if needsConsentCheck || !hasResolvedConsent {
      await resolveConsentAndRecovery(using: coordinator, request: request)
      guard self.observationID == observationID, refreshRequest == request else { return }
      if coordinator.isHandleClosed {
        finishEarlyLoadExit(
          observationID: observationID,
          isCancelled: Task.isCancelled,
          isHandleClosed: true
        )
        return
      }
    } else if hasResolvedConsent, !isPendingRequest {
      // Cheap local SQLite roster check so a live removal commit arriving via `.messagesUpdated`
      // immediately disables the composer and displays the removal banner.
      if let members = try? await coordinator.listMembers(conversationId: conversationId),
         self.observationID == observationID, refreshRequest == request
      {
        updateMembers(members)
      }
    }
    if !hasReceivedInitialMessages && messages.isEmpty {
      transcriptLoadState = .loading
    }
    do {
      let isWorkspaceChannel = resolvedIsWorkspaceChannel
      if isWorkspaceChannel, let appState {
        await applyBlockList(from: appState.graphManager, using: coordinator)
      }
      var blockedFlaggedIDs = Set<String>()
      let count = requestedRowCount
      let window = try await Self.readMessageWindow(minimumCount: count, through: oldestLoadedSeq) { cursor, limit in
        if isWorkspaceChannel {
          let flagged = try await coordinator.listChannelMessagesWithBlockFlags(
            conversationId: self.conversationId,
            beforeSeq: cursor,
            limit: limit
          )
          for item in flagged where item.collapsedByLocalBlock {
            blockedFlaggedIDs.insert(item.message.messageId)
          }
          return flagged.map(\.message)
        }
        return try await coordinator.listMessages(conversationId: self.conversationId, beforeSeq: cursor, limit: limit)
      }
      if isWorkspaceChannel {
        collapsedBlockedMessageIDs = blockedFlaggedIDs
      }
      // Another notification or pagination request may have read a newer SQLite state.
      guard self.observationID == observationID, refreshRequest == request else { return }

      self.error = nil
      self.transcriptLoadState = .loaded
      let maxSeq = window.rows.lazy.map(\.seq).max() ?? 0
      pendingReadSeq = max(pendingReadSeq, maxSeq)

      // Fast no-op check: when a self-send or duplicate wake already updated in-memory rows
      // identically, skip rebuilding adapters and avoid redundant @Observable churn.
      if hasReceivedInitialMessages,
        optimisticReactionsByMessageID.isEmpty,
        computedHasMoreMessages(localHasMore: window.hasMore) == hasMoreMessages,
        rowsMatchLoadedSnapshot(window.rows)
      {
        if maxSeq > lastMarkedReadSeq, mayMarkReadNow(maxSeq: maxSeq) {
          await markReadLocally(through: maxSeq, using: coordinator)
        }
        await enrichMissingProfilesIfNeeded(observationID: observationID)
        if allowRemoteReadAck, mayMarkReadNow(maxSeq: maxSeq) {
          await performRemoteReadAckIfNeeded(maxSeq: maxSeq, using: coordinator, observationID: observationID)
        }
        return
      }

      var nextRowsByID: [String: MLSMessageRow] = [:]
      nextRowsByID.reserveCapacity(window.rows.count)
      for row in window.rows {
        nextRowsByID[row.messageId] = row
      }

      // O(1) live arrival fast path: if every previously loaded row is still present and unchanged,
      // and all newly arrived rows have strictly higher sequence numbers, apply only the delta!
      if hasReceivedInitialMessages,
         optimisticReactionsByMessageID.isEmpty,
         nextRowsByID.count > loadedRowsByID.count,
         existingRowsUnchanged(in: nextRowsByID)
      {
        let addedRows = Self.sortRowsChronologically(
          window.rows.filter { loadedRowsByID[$0.messageId] == nil }
        )
        let maxExistingTime = confirmedMessages.last?.sentAt ?? .distantPast
        if tryApplyStrictlyNewerRowsIncrementally(addedRows) {
          hasExhaustedLocalWindow = !window.hasMore
          hasMoreMessages = computedHasMoreMessages(localHasMore: window.hasMore)
          let incomingSentAt = addedRows.compactMap { row -> Date? in
            let cached = decodeRowCached(row)
            if case .display? = cached.event, !cached.isCurrentUser, cached.sentAt > maxExistingTime {
              return cached.sentAt
            }
            return nil
          }
          if arrivalFeedback.shouldSignal(incomingSentAt: incomingSentAt) {
            CatbirdFeedback.play(.messageReceived)
          }
          if maxSeq > lastMarkedReadSeq, mayMarkReadNow(maxSeq: maxSeq) {
            await markReadLocally(through: maxSeq, using: coordinator)
          }
          await enrichMissingProfilesIfNeeded(observationID: observationID)
          if allowRemoteReadAck, mayMarkReadNow(maxSeq: maxSeq) {
            await performRemoteReadAckIfNeeded(maxSeq: maxSeq, using: coordinator, observationID: observationID)
          }
          return
        }
      }

      // Prune decoded cache entries for evicted/deleted rows so memory stays bounded to window.
      let nextOldestSeq = window.rows.lazy.map(\.seq).filter { $0 > 0 }.min()
      reconcileDeletedMessageIDs(
        forWindowRows: window.rows,
        nextRowsByID: nextRowsByID,
        nextOldestSeq: nextOldestSeq
      )
      if decodedRowCache.count > nextRowsByID.count + 32 {
        decodedRowCache = decodedRowCache.filter { nextRowsByID[$0.key] != nil }
      }

      loadedRowsByID = nextRowsByID
      decodedRowCache.reserveCapacity(nextRowsByID.count + archiveScrollbackRowsByID.count)
      let baseRows = window.rows.count == nextRowsByID.count ? window.rows : Array(nextRowsByID.values)
      let combinedRows = mergedRowsWithArchiveScrollback(baseRows)
      sortedLoadedRows = Self.sortRowsChronologically(combinedRows)
      oldestLoadedSeq = combinedRows.lazy.map(\.seq).filter { $0 > 0 }.min()
      maxLoadedSeq = max(maxSeq, combinedRows.lazy.map(\.seq).max() ?? 0)
      optimisticReactionsByMessageID.removeAll()

      var adapters = buildAdapters(fromChronologicalRows: sortedLoadedRows)
      adapters = MLSMessageAdapter.sortedForDisplay(adapters)

      if hasReceivedInitialMessages {
        let maxExistingTime = confirmedMessages.last?.sentAt ?? .distantPast
        let incomingSentAt = adapters.lazy
          .filter { self.confirmedIndexByID[$0.id] == nil && !$0.isFromCurrentUser && $0.sentAt > maxExistingTime }
          .map(\.sentAt)
        if arrivalFeedback.shouldSignal(incomingSentAt: incomingSentAt) {
          CatbirdFeedback.play(.messageReceived)
        }
      }

      confirmedMessages = adapters
      rebuildVisibleMessages()
      if prunePendingSendsSupersededByConfirmed() {
        rebuildVisibleMessages()
      }
      hasExhaustedLocalWindow = !window.hasMore
      hasMoreMessages = computedHasMoreMessages(localHasMore: window.hasMore)
      hasReceivedInitialMessages = true

      // Clear the unread count before anything slow below, so leaving the conversation
      // quickly still leaves it read.
      if maxSeq > lastMarkedReadSeq, mayMarkReadNow(maxSeq: maxSeq) {
        await markReadLocally(through: maxSeq, using: coordinator)
      }

      // Hydrate sender names/avatars before the read-state round trips below,
      // which can take seconds on a slow delivery service.
      await enrichMissingProfilesIfNeeded(observationID: observationID)

      if allowRemoteReadAck, mayMarkReadNow(maxSeq: maxSeq) {
        await performRemoteReadAckIfNeeded(maxSeq: maxSeq, using: coordinator, observationID: observationID)
      }
    } catch {
      guard self.observationID == observationID, refreshRequest == request else { return }
      if error is CancellationError || Task.isCancelled || coordinator.isHandleClosed {
        if !hasReceivedInitialMessages && messages.isEmpty {
          transcriptLoadState = .interrupted
        }
        return
      }
      self.error = error
      transcriptLoadState = .failed(message: ChatFailureMessage.text(for: error, context: .loadMessages))
      logger.error("Failed to load MLS messages from SDK: \(error.localizedDescription)")
    }
  }

  private func rowsMatchLoadedSnapshot(_ rows: [MLSMessageRow]) -> Bool {
    guard rows.count == loadedRowsByID.count else { return false }
    for row in rows {
      guard loadedRowsByID[row.messageId] == row else {
        return false
      }
    }
    return true
  }

  private func existingRowsUnchanged(in nextRowsByID: [String: MLSMessageRow]) -> Bool {
    for (id, existing) in loadedRowsByID {
      guard nextRowsByID[id] == existing else {
        return false
      }
    }
    return true
  }

  // MARK: - Read State

  /// Whether a load or refresh may mark rows through `maxSeq` read and acknowledge
  /// them. With an empty window (`maxSeq == 0`) the remote step only fetches the
  /// stored read state, which marks nothing, so it always runs.
  private func mayMarkReadNow(maxSeq: Int64) -> Bool {
    switch readStatePolicy {
    case .automatic: return true
    case .transcriptDriven: return transcriptReadEligible || maxSeq == 0
    }
  }

  func setTranscriptReadEligible(_ eligible: Bool) {
    transcriptReadEligible = eligible
  }

  /// The same local mark and remote acknowledgement a refresh performs, run when
  /// the transcript's read gate fires instead of whenever rows load.
  func markTranscriptRead() async {
    guard readStatePolicy == .transcriptDriven, let coordinator = activeCoordinator else { return }
    let seq = max(pendingReadSeq, maxLoadedSeq)
    guard seq > 0 else { return }
    let currentObservation = observationID
    if seq > lastMarkedReadSeq {
      await markReadLocally(through: seq, using: coordinator)
    }
    guard observationID == currentObservation else { return }
    await performRemoteReadAckIfNeeded(maxSeq: seq, using: coordinator, observationID: currentObservation)
  }

  /// Queues the remote read acknowledgment for `maxSeq`. With `maxSeq == 0` it instead fetches
  /// the stored read state once, which marks nothing and so runs at once.
  ///
  /// Acknowledgments are coalesced: the first call arms a `remoteReadAckDelay` timer and later
  /// calls only raise the queued sequence number, so a burst of arrivals costs one
  /// `acknowledgeEntries` and one `advanceReadState` round trip instead of one each per arrival.
  /// The queue is flushed early when the conversation stops being observed (the view
  /// disappears) and when the app moves to the background, before the SQLite handle closes (I9).
  private func performRemoteReadAckIfNeeded(
    maxSeq: Int64,
    using coordinator: MLSClientCoordinator,
    observationID: UUID
  ) async {
    guard self.observationID == observationID, !coordinator.isHandleClosed else { return }
    if maxSeq > 0 {
      guard maxSeq > remoteReadProgress.acknowledgedThrough || maxSeq > remoteReadProgress.readThrough else {
        return
      }
      enqueueRemoteReadAck(maxSeq: maxSeq, using: coordinator)
    } else if !hasFetchedInitialReadState {
      hasFetchedInitialReadState = true
      if let readState = try? await coordinator.getReadState(conversationId: conversationId) {
        guard self.observationID == observationID, !coordinator.isHandleClosed else { return }
        remoteReadProgress.recordReadAdvance(through: Int64(clamping: readState.readThroughSeq))
        remoteReadCutoff = (epoch: 0, sequenceNumber: remoteReadProgress.readThrough)
      }
    }
  }

  /// Trailing delay before a queued read acknowledgment is sent.
  static let remoteReadAckDelay: Duration = .seconds(2)
  /// How many times a flush may wait for an in-flight send to carry the acknowledgment before it
  /// sends its own anyway (about 10 s at the default delay).
  static let remoteReadAckMaxSendDeferrals = 5

  private func enqueueRemoteReadAck(maxSeq: Int64, using coordinator: MLSClientCoordinator) {
    if let queued = queuedRemoteReadAck, queued.coordinator === coordinator {
      queuedRemoteReadAck?.maxSeq = max(queued.maxSeq, maxSeq)
    } else {
      queuedRemoteReadAck = QueuedRemoteReadAck(maxSeq: maxSeq, coordinator: coordinator)
    }
    MLSReadAckFlushRegistry.shared.register(self)
    armRemoteReadAckTimer()
  }

  private func armRemoteReadAckTimer() {
    guard remoteReadAckTimer == nil else { return }
    remoteReadAckTimer = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.remoteReadAckDelay)
      guard let self, !Task.isCancelled else { return }
      self.remoteReadAckTimer = nil
      await self.flushQueuedRemoteReadAck(force: false)
    }
  }

  /// True while a send for this conversation is queued or on the wire. `sendMessage` carries a
  /// piggybacked acknowledgment up to the conversation's durable `last_seq` (catbird-mls
  /// `live_plane.rs`, `piggybacked_ack`), so a standalone `acknowledgeEntries` would be redundant.
  private var hasSendInFlight: Bool {
    pendingSends.contains { pending in
      switch pending.state {
      case .sending, .retrying: return true
      default: return false
      }
    }
  }

  /// Sends the queued acknowledgment now. Without `force`, a send in flight defers it (up to
  /// `remoteReadAckMaxSendDeferrals` times) so the send's piggybacked acknowledgment can cover it;
  /// the native client then skips the standalone call locally once `acked_seq` has advanced.
  func flushQueuedRemoteReadAck(force: Bool) async {
    guard let queued = queuedRemoteReadAck else {
      MLSReadAckFlushRegistry.shared.unregister(self)
      return
    }
    if !force, hasSendInFlight, remoteReadAckSendDeferrals < Self.remoteReadAckMaxSendDeferrals {
      remoteReadAckSendDeferrals += 1
      armRemoteReadAckTimer()
      return
    }
    remoteReadAckTimer?.cancel()
    remoteReadAckTimer = nil
    remoteReadAckSendDeferrals = 0
    queuedRemoteReadAck = nil
    MLSReadAckFlushRegistry.shared.unregister(self)
    await sendRemoteReadAck(maxSeq: queued.maxSeq, using: queued.coordinator)
  }

  /// One `acknowledgeEntries` and one `advanceReadState` for this conversation through `maxSeq`.
  /// Not tied to the current observation: the rows through `maxSeq` were shown while observed,
  /// so the acknowledgment stays valid after the view goes away. The coordinator it was queued
  /// on is used, so an account switch cannot redirect it.
  private func sendRemoteReadAck(maxSeq: Int64, using coordinator: MLSClientCoordinator) async {
    guard !coordinator.isHandleClosed else { return }
    if maxSeq > remoteReadProgress.acknowledgedThrough {
      do {
        try await coordinator.acknowledgeEntriesUpTo(conversationId: conversationId, upToSeq: maxSeq)
        remoteReadProgress.recordAcknowledgment(through: maxSeq)
      } catch {
        logger.debug("Deferred MLS entry acknowledgment at seq \(maxSeq): \(error.localizedDescription)")
      }
    }
    guard !coordinator.isHandleClosed, maxSeq > remoteReadProgress.readThrough else { return }
    if let advanced = try? await coordinator.advanceReadState(
      conversationId: conversationId,
      candidateSeq: UInt64(maxSeq)
    ) {
      remoteReadProgress.recordReadAdvance(through: Int64(clamping: advanced.readThroughSeq))
      remoteReadCutoff = (epoch: 0, sequenceNumber: remoteReadProgress.readThrough)
    }
  }

  /// Lowers the conversation's stored unread count to what arrived after `seq`, then refreshes
  /// the conversation list and tab badge when the count they show is stale.
  private func markReadLocally(through seq: Int64, using coordinator: MLSClientCoordinator) async {
    let remaining: Int64
    do {
      remaining = try await coordinator.markConversationRead(conversationId: conversationId, readThroughSeq: seq)
      lastMarkedReadSeq = max(lastMarkedReadSeq, seq)
    } catch {
      logger.error("Failed to mark MLS conversation read: \(error.localizedDescription)")
      return
    }
    guard let appState else { return }
    let shown = appState.mlsConversations
      .first { $0.id.caseInsensitiveCompare(conversationId) == .orderedSame }?
      .unreadCount
    let isStale = shown.map { Int64($0) != remaining } ?? (appState.mlsUnreadCount > 0)
    if isStale {
      await appState.loadMLSConversations()
    }
  }

  /// Read through the oldest already displayed sequence, even if newer arrivals pushed it
  /// onto another page. The resulting window is authoritative for edits, reactions and erasures.
  static func readMessageWindow(
    minimumCount: Int, through oldestSequence: Int64?,
    list: @MainActor (Int64?, UInt32) async throws -> [MLSMessageRow]
  ) async throws -> (rows: [MLSMessageRow], hasMore: Bool) {
    var rows: [MLSMessageRow] = []
    var before: Int64?
    while true {
      // Native caps a single listMessages call at 500 rows.
      let limit = min(500, max(pageSize, minimumCount - rows.count))
      let page = try await list(before, UInt32(limit))
      rows.append(contentsOf: page)
      guard page.count == limit,
            let next = page.lazy.map(\.seq).filter({ $0 > 0 }).min(),
            before.map({ next < $0 }) ?? true else {
        return (rows, false)
      }
      if rows.count >= minimumCount && (oldestSequence.map { next <= $0 } ?? true) {
        return (rows, true)
      }
      before = next
    }
  }

  private func resolveConsentAndRecovery(using coordinator: MLSClientCoordinator, request: UUID? = nil) async {
    async let conversationsTask = coordinator.listConversations(limit: 200)
    async let requestsTask = coordinator.listRequests()
    async let membersTask = coordinator.listMembers(conversationId: conversationId)
    let conversations = (try? await conversationsTask) ?? []
    let loadedRequests = try? await requestsTask
    let loadedMembers = try? await membersTask
    let requests = loadedRequests ?? []
    guard !coordinator.isHandleClosed, request == nil || refreshRequest == request else { return }
    let matchingRequest = requests.first {
      $0.conversationId == conversationId || $0.requestId == conversationId
    }
    let hasConvo = conversations.contains { $0.conversationId == conversationId }

    if let matchingRequest {
      let isIncoming = matchingRequest.consent == "incomingPending" || matchingRequest.consent == "incoming_pending"
      let isOutgoing = matchingRequest.consent == "outgoingPending" || matchingRequest.consent == "outgoing_pending"
      let pending = isIncoming || isOutgoing
      if isIncoming {
        MLSRequestClassificationStore.shared.recordIncomingRequest(conversationId, accountDID: currentUserDID)
      } else {
        MLSRequestClassificationStore.shared.recordNotIncomingRequest(conversationId, accountDID: currentUserDID)
      }
      isRemovedFromGroup = false
      isPendingRequest = pending
      hasResolvedConsent = !pending
      directRequestCapabilities = RequestCapabilities(
        canPreview: true,
        canAccept: isIncoming,
        canClose: true,
        canSend: !pending,
        canEmitReceipts: !pending,
        canAdminister: false
      )
      let isClosed = matchingRequest.consent == "declined" || matchingRequest.consent == "closed"
      let mustPurge = isClosed && conversationRecoveryState != .closed
      conversationRecoveryState = isClosed ? .closed : .healthy
      if mustPurge {
        await MLSImageCache.shared.purge(for: coordinator.accountDid)
      }
    } else if hasConvo {
      if MLSRequestClassificationStore.provesNotIncoming(
        requestsLoaded: loadedRequests != nil, hasMatchingRequest: false, hasConvo: true
      ) {
        MLSRequestClassificationStore.shared.recordNotIncomingRequest(conversationId, accountDID: currentUserDID)
      }
      let removed = Self.isLocalAccountRemoved(members: loadedMembers, currentUserDID: currentUserDID)
      isPendingRequest = false
      hasResolvedConsent = true
      isRemovedFromGroup = removed
      directRequestCapabilities = nil
      conversationRecoveryState = removed ? .deviceRemoved : .healthy
      if let loadedMembers, !loadedMembers.isEmpty {
        updateMembers(loadedMembers)
      }
    } else {
      isRemovedFromGroup = false
      isPendingRequest = false
      hasResolvedConsent = false
      directRequestCapabilities = nil
      conversationRecoveryState = .healthy
    }
  }

  private static func precedesChronologically(_ lhs: MLSMessageRow, _ rhs: MLSMessageRow) -> Bool {
    let lhsHasSeq = lhs.seq > 0
    let rhsHasSeq = rhs.seq > 0
    if lhsHasSeq && rhsHasSeq {
      if lhs.seq != rhs.seq { return lhs.seq < rhs.seq }
      return lhs.messageId < rhs.messageId
    }
    if lhsHasSeq != rhsHasSeq {
      return lhsHasSeq
    }
    if lhs.createdAtMs != rhs.createdAtMs {
      return lhs.createdAtMs < rhs.createdAtMs
    }
    return lhs.messageId < rhs.messageId
  }

  private static func sortRowsChronologically(_ rows: [MLSMessageRow]) -> [MLSMessageRow] {
    guard rows.count > 1 else { return rows }

    var isAscending = true
    var isDescending = true
    for i in 1..<rows.count {
      let prev = rows[i - 1]
      let curr = rows[i]
      if precedesChronologically(curr, prev) {
        isAscending = false
      } else if precedesChronologically(prev, curr) {
        isDescending = false
      }
      if !isAscending && !isDescending {
        break
      }
    }
    if isAscending {
      return rows
    }
    if isDescending {
      return Array(rows.reversed())
    }
    return rows.sorted(by: precedesChronologically)
  }

  private func buildAdapters(fromChronologicalRows chronologicalRows: [MLSMessageRow]) -> [MLSMessageAdapter] {
    struct BaseDisplayEntry {
      let row: MLSMessageRow
      let cached: CachedDecodedRow
      var text: String
      let isStatus: Bool
      let embed: MLSEmbedData?
      let replyToMessageID: String?
      var isEdited: Bool
      var editedAt: Date?
    }

    var baseByID: [String: BaseDisplayEntry] = [:]
    baseByID.reserveCapacity(chronologicalRows.count)
    var orderedIDs: [String] = []
    orderedIDs.reserveCapacity(chronologicalRows.count)
    var pendingEdits: [(row: MLSMessageRow, cached: CachedDecodedRow, payload: MLSEditPayload)] = []
    var foldedReactions: [String: [MLSMessageReaction]] = [:]
    var missingTargetIDs = Set<String>()

    for row in chronologicalRows {
      let cached = decodeRowCached(row)
      guard let event = cached.event else { continue }
      switch event {
      case .display(let text, let isStatus, let embed, let replyToMessageID):
        baseByID[row.messageId] = BaseDisplayEntry(
          row: row,
          cached: cached,
          text: text,
          isStatus: isStatus,
          embed: embed,
          replyToMessageID: replyToMessageID,
          isEdited: false,
          editedAt: nil
        )
        orderedIDs.append(row.messageId)
      case let .edit(editPayload):
        pendingEdits.append((row, cached, editPayload))
      case let .reaction(reactionPayload):
        let targetID = reactionPayload.messageId
        let emoji = reactionPayload.emoji
        guard !targetID.isEmpty, !emoji.isEmpty else { continue }
        if baseByID[targetID] == nil && loadedRowsByID[targetID] == nil {
          missingTargetIDs.insert(targetID)
        }
        var list = foldedReactions[targetID] ?? []
        let senderIdentity = cached.senderRootDID.isEmpty ? row.senderDid : cached.senderRootDID
        switch reactionPayload.action {
        case .add:
          if !list.contains(where: {
            $0.reaction == emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: senderIdentity)
          }) {
            list.append(
              MLSMessageReaction(
                messageId: targetID,
                reaction: emoji,
                senderDID: senderIdentity,
                reactedAt: cached.sentAt
              )
            )
          }
        case .remove:
          list.removeAll {
            $0.reaction == emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: senderIdentity)
          }
        }
        foldedReactions[targetID] = list.isEmpty ? nil : list
      }
    }

    // Apply edits in chronological order, enforcing same-account authorship.
    for (editRow, editCached, editPayload) in pendingEdits {
      let targetID = editPayload.targetMessageId
      let trimmedNewText = editPayload.newText.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedNewText.isEmpty else { continue }
      guard var target = baseByID[targetID] else {
        if loadedRowsByID[targetID] == nil {
          missingTargetIDs.insert(targetID)
        }
        continue
      }
      guard !target.isStatus else { continue }
      let sameAuthor: Bool
      if !editCached.senderRootDID.isEmpty && !target.cached.senderRootDID.isEmpty {
        sameAuthor = editCached.senderRootDID == target.cached.senderRootDID
      } else {
        sameAuthor = MLSCredentialBinding.isSameAccount(editRow.senderDid, as: target.row.senderDid)
      }
      guard sameAuthor else { continue }
      target.text = trimmedNewText
      target.isEdited = true
      target.editedAt = editCached.sentAt
      baseByID[targetID] = target
    }

    unresolvedTargetIDs = missingTargetIDs

    return orderedIDs.compactMap { id -> MLSMessageAdapter? in
      guard let entry = baseByID[id] else { return nil }
      let row = entry.row
      let cached = entry.cached
      let profile = profileCache[cached.canonicalSenderDID]
      let effectiveReactions = mergedReactions(
        base: foldedReactions[id] ?? [],
        messageID: id
      )
      let targetDiffableID = pendingIDAliases[row.messageId] ?? row.messageId
      let hydratedReplyContext: UnifiedMessageReplyContext? = entry.replyToMessageID.flatMap { targetID -> UnifiedMessageReplyContext? in
        guard !targetID.isEmpty else { return nil }
        if let targetEntry = baseByID[targetID] {
          return makeHydratedReplyContext(
            ReplyTargetSnapshot(
              targetID: targetID,
              senderDID: targetEntry.row.senderDid,
              canonicalSenderDID: targetEntry.cached.canonicalSenderDID,
              text: targetEntry.text,
              embed: targetEntry.embed,
              isSystemMessage: targetEntry.isStatus,
              isTombstone: false,
              isReadable: !targetEntry.text.isEmpty || targetEntry.embed != nil
            )
          )
        }
        return hydrateReplyContext(for: targetID)
      }

      let isLocallyBlocked =
        !cached.isCurrentUser
        && isHiddenByLocalBlock(messageID: row.messageId, canonicalSenderDID: cached.canonicalSenderDID)

      // Reuse existing adapter in O(1) when row content, profile, reactions, reply, and diffableID are unchanged.
      if let existingIdx = confirmedIndexByID[row.messageId] {
        let existing = confirmedMessages[existingIdx]
        if existing.storedText == entry.text,
           existing.senderID == row.senderDid,
           existing.sentAt == cached.sentAt,
           existing.mlsConversationID == row.conversationId,
           existing.mlsEmbed == entry.embed,
           existing.replyToMessageID == entry.replyToMessageID,
           existing.replyContext == hydratedReplyContext,
          existing.isSystemMessage == entry.isStatus,
           existing.isEdited == entry.isEdited,
           existing.editedAt == entry.editedAt,
           existing.mlsEpoch == Int(row.epoch),
           existing.mlsSequence == Int(row.seq),
           existing.diffableID == targetDiffableID,
           existing.mlsReactions == effectiveReactions,
          existing.isCollapsedByLocalBlock == isLocallyBlocked,
           existing.mlsProfile?.displayName == profile?.displayName,
           existing.mlsProfile?.handle == profile?.handle,
           existing.mlsProfile?.avatarURL == profile?.avatarURL
        {
          return existing
        }
      }

      return MLSMessageAdapter(
        id: row.messageId,
        convoID: row.conversationId,
        text: entry.text,
        senderDID: row.senderDid,
        currentUserDID: currentUserDID,
        sentAt: cached.sentAt,
        isSystemMessage: entry.isStatus,
        namesSender: entry.isStatus,
        isEdited: entry.isEdited,
        editedAt: entry.editedAt,
        senderProfile: profile.map {
          .init(displayName: $0.displayName, avatarURL: $0.avatarURL, handle: $0.handle)
        },
        reactions: effectiveReactions,
        embed: entry.embed,
        replyToMessageID: entry.replyToMessageID,
        replyContext: hydratedReplyContext,
        sendState: .sent,
        epoch: Int(row.epoch),
        sequence: Int(row.seq),
        diffableID: pendingIDAliases[row.messageId],
        precomputedIsFromCurrentUser: cached.isCurrentUser,
        isCollapsedByLocalBlock: isLocallyBlocked
      )
    }
  }

  private func mergedReactions(
    base: [MLSMessageReaction],
    messageID: String
  ) -> [MLSMessageReaction] {
    guard let mutations = optimisticReactionsByMessageID[messageID], !mutations.isEmpty else {
      return base
    }
    var result = base
    for mutation in mutations {
      switch mutation.action {
      case .add:
        if !result.contains(where: {
          $0.reaction == mutation.emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: currentUserDID)
        }) {
          result.append(
            MLSMessageReaction(
              messageId: messageID,
              reaction: mutation.emoji,
              senderDID: currentUserDID,
              reactedAt: mutation.reactedAt
            )
          )
        }
      case .remove:
        result.removeAll {
          $0.reaction == mutation.emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: currentUserDID)
        }
      }
    }
    return result
  }

  private func decodeRowCached(_ row: MLSMessageRow) -> CachedDecodedRow {
    if let existing = decodedRowCache[row.messageId], existing.row == row {
      return existing
    }
    let event = decodeRowEvent(row)
    let identity: (canonicalDID: String, rootDID: String, isCurrentUser: Bool)
    if let cachedIdentity = senderIdentityCache[row.senderDid] {
      identity = cachedIdentity
    } else {
      let canonicalSender = MLSProfileEnricher.canonicalDID(row.senderDid)
      let senderRoot = MLSCredentialBinding.credentialRootDID(row.senderDid)
      let isOwn = !senderRoot.isEmpty && !currentUserRootDID.isEmpty && senderRoot == currentUserRootDID
      let resolved = (canonicalDID: canonicalSender, rootDID: senderRoot, isCurrentUser: isOwn)
      senderIdentityCache[row.senderDid] = resolved
      identity = resolved
    }
    let cached = CachedDecodedRow(
      row: row,
      event: event,
      canonicalSenderDID: identity.canonicalDID,
      senderRootDID: identity.rootDID,
      isCurrentUser: identity.isCurrentUser,
      sentAt: Date(timeIntervalSince1970: Double(row.createdAtMs) / 1_000.0)
    )
    decodedRowCache[row.messageId] = cached
    return cached
  }

  private func decodeRowEvent(_ row: MLSMessageRow) -> DecodedMLSRowEvent? {
    let rawData = Data(row.plaintextJson.utf8)
    if let payload = try? MLSMessagePayload.decodeFromJSON(rawData) {
      return classifyPayload(payload, json: rawData)
    }

    if let simple = try? Self.fallbackDecoder.decode(SimpleTextEnvelope.self, from: rawData),
       let text = simple.text
    {
      let nestedData = Data(text.utf8)
      if let nestedPayload = try? MLSMessagePayload.decodeFromJSON(nestedData) {
        return classifyPayload(nestedPayload, json: nestedData)
      }
      return .display(text: text, isStatus: false, embed: nil, replyToMessageID: nil)
    }

    guard !row.plaintextJson.hasPrefix("[control:") else { return nil }
    return .display(text: row.plaintextJson, isStatus: false, embed: nil, replyToMessageID: nil)
  }

  private func classifyPayload(_ payload: MLSMessagePayload, json: Data) -> DecodedMLSRowEvent? {
    switch payload.messageType {
    case .text, .system:
      if payload.messageType == .system, let status = MLSStoredStatusLine(payloadJSON: json) {
        return .display(text: status.text, isStatus: true, embed: nil, replyToMessageID: nil)
      }
      return .display(
        text: payload.text ?? "",
        isStatus: false,
        embed: payload.embed,
        replyToMessageID: payload.replyTo?.messageId
      )
    case .edit:
      guard let edit = payload.edit else { return nil }
      return .edit(edit)
    case .reaction:
      guard let reaction = payload.reaction else { return nil }
      return .reaction(reaction)
    case .readReceipt, .typing, .deliveryAck, .recoveryRequest,
         .adminRoster, .adminAction, .unknown:
      return nil
    }
  }

  // MARK: - Sending, Reactions, Edit, Unsend

  func warmSendServiceAuthIfNeeded() {
    guard !isSendBlockedByRecovery else { return }
    let now = ContinuousClock.now
    if let last = lastSendAuthWarmAttemptAt, now - last < .seconds(2) {
      return
    }
    guard let warm = actionPerformer?.warmSendServiceAuth ?? activeCoordinator?.warmSendServiceAuthIfNeeded(conversationId:) else { return }
    lastSendAuthWarmAttemptAt = now
    warm(conversationId)
  }

  func sendMessage(text: String) async {
    guard hasResolvedConsent, !isPendingRequest, directRequestCapabilities?.canSend != false else { return }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || attachedEmbed != nil else { return }

    let embed = attachedEmbed
    let replyToMessageID = replyTarget?.id
    draftText = ""
    attachedEmbed = nil
    replyTarget = nil
    CatbirdFeedback.play(.messageSent)
    await submitMessage(text: trimmed, embed: embed, replyToMessageID: replyToMessageID)
  }

  func sendVoiceMessage(_ audioEmbed: MLSAudioEmbed) async {
    guard hasResolvedConsent, !isPendingRequest, directRequestCapabilities?.canSend != false else { return }
    let replyToMessageID = replyTarget?.id
    replyTarget = nil
    CatbirdFeedback.play(.messageSent)
    await submitMessage(text: "", embed: .audio(audioEmbed), replyToMessageID: replyToMessageID)
  }

  func retryFailedSend(pendingID: String) async {
    guard canRetryFailedSends else { return }
    guard let pending = takeFailedPendingSend(id: pendingID) else { return }
    if let coordinator = activeCoordinator {
      // Catch up read-only conversation entries and roster before retrying so that
      // newly joined members or epoch advances are reflected prior to re-encrypting
      // (never calls force_rejoin).
      await syncCurrentConversationAfterSendFailure(using: coordinator)
      if let members = try? await coordinator.listMembers(conversationId: conversationId), !members.isEmpty {
        updateMembers(members)
      }
    }
    await submitMessage(
      text: pending.text,
      embed: pending.embed,
      replyToMessageID: pending.replyToMessageID,
      clientMessageID: pending.clientMessageID
    )
  }

  private func submitMessage(
    text trimmedText: String,
    embed: MLSEmbedData?,
    replyToMessageID: String? = nil,
    clientMessageID: String = UUID().uuidString.lowercased()
  ) async {
    if isSendBlockedByRecovery || isWaitingForGroupMembers {
      let pendingID = beginPendingSend(
        text: trimmedText,
        embed: embed,
        replyToMessageID: replyToMessageID,
        clientMessageID: clientMessageID
      )
      let blockedReason: String
      if isRemovedFromGroup {
        blockedReason = String(
          localized: "You were removed from this group and can no longer send messages.",
          comment: "Failed message status when attempting to send after being removed from a group"
        )
      } else if isWaitingForGroupMembers {
        blockedReason = ChatFailureMessage.text(forServiceCode: "RecipientNotReady")
          ?? String(
            localized: "Waiting for another member to join before messages can be sent.",
            comment: "Failed message status when sending before any other member has joined an encrypted group"
          )
      } else {
        blockedReason = String(
          localized: "Sending is paused while this conversation's secure session is restored.",
          comment: "Error status when sending an encrypted message is paused during MLS session recovery"
        )
      }
      failPendingSend(id: pendingID, reason: blockedReason)
      return
    }

    let pendingID = beginPendingSend(
      text: trimmedText,
      embed: embed,
      replyToMessageID: replyToMessageID,
      clientMessageID: clientMessageID
    )
    guard let coordinator = activeCoordinator else {
      let unavailableMessage = String(
        localized: "MLS service not available",
        comment: "Error message when the encrypted messaging service is unavailable"
      )
      failPendingSend(id: pendingID, reason: unavailableMessage)
      error = NSError(
        domain: "MLS",
        code: -1,
        userInfo: [NSLocalizedDescriptionKey: unavailableMessage]
      )
      return
    }

    do {
      let wireText: String
      let replyRef = replyToMessageID.map { MLSReplyReference(messageId: $0) }
      if embed != nil || replyRef != nil,
         let encoded = try? MLSMessagePayload.text(
           trimmedText,
           embed: embed,
           replyTo: replyRef
         ).encodeToJSON(),
         let jsonString = String(data: encoded, encoding: .utf8)
      {
        wireText = jsonString
      } else {
        wireText = trimmedText
      }

      let sentRow = try await coordinator.sendChecked(
        appState: appState, conversationId: conversationId,
        messageId: clientMessageID,
        text: wireText
      )

      // Reconcile pending -> confirmed in a single coalesced snapshot pass using stable diffableID
      // so the bubble reconfigures in place without an extra delete/insert or scroll jump.
      loadedRowsByID[sentRow.messageId] = sentRow
      _ = decodeRowCached(sentRow)
      if sentRow.seq > maxLoadedSeq {
        sortedLoadedRows.append(sentRow)
        maxLoadedSeq = sentRow.seq
      } else {
        sortedLoadedRows = Self.sortRowsChronologically(Array(loadedRowsByID.values))
      }
      if sentRow.seq > 0 {
        oldestLoadedSeq = oldestLoadedSeq.map { min($0, sentRow.seq) } ?? sentRow.seq
      }
      pendingIDAliases[sentRow.messageId] = pendingID
      pendingSends.removeAll { $0.id == pendingID }
      syncPendingSendsToStore()

      let profile = profileCache[MLSProfileEnricher.canonicalDID(currentUserDID)]
      let adapter = MLSMessageAdapter(
        id: sentRow.messageId,
        convoID: conversationId,
        text: trimmedText,
        senderDID: currentUserDID,
        currentUserDID: currentUserDID,
        sentAt: Date(timeIntervalSince1970: Double(sentRow.createdAtMs) / 1_000.0),
        senderProfile: profile.map {
          .init(displayName: $0.displayName, avatarURL: $0.avatarURL, handle: $0.handle)
        },
        reactions: [],
        embed: embed,
        replyToMessageID: replyToMessageID,
        replyContext: hydrateReplyContext(for: replyToMessageID),
        sendState: .sent,
        epoch: Int(sentRow.epoch),
        sequence: Int(sentRow.seq),
        diffableID: pendingID,
        precomputedIsFromCurrentUser: !currentUserRootDID.isEmpty
      )
      if let idx = confirmedMessages.firstIndex(where: { $0.id == sentRow.messageId }) {
        confirmedMessages[idx] = adapter
      } else {
        confirmedMessages.append(adapter)
      }
      confirmedMessages = MLSMessageAdapter.sortedForDisplay(confirmedMessages)
      _ = prunePendingSendsSupersededByConfirmed()
      rebuildVisibleMessages()
      if appState?.isCatbirdAccountRestricted == true {
        appState?.isCatbirdAccountRestricted = false
      }
      if resolvedIsWorkspaceChannel, let appState, let owningStore = owningWorkspaceStore {
        await owningStore.refreshChannelAuthOutageState(appState: appState, conversationId: conversationId)
      }
    } catch {
      self.error = error
      logger.error(
        "MLS send failed conversation=\(self.conversationId, privacy: .public) error=\(String(describing: error), privacy: .public)"
      )
      if CatbirdModeration.isAccountRestricted(error) {
        appState?.isCatbirdAccountRestricted = true
      }
      var reason = ChatFailureMessage.text(for: error, context: .sendMessage)
      if Self.isStaleCoordinatesOrRemovalError(error) || ChatFailureMessage.isRecipientNotReady(error) {
        await syncCurrentConversationAfterSendFailure(using: coordinator)
        if let members = try? await coordinator.listMembers(conversationId: conversationId), !members.isEmpty {
          updateMembers(members)
        }
      }
      await refreshRecoveryState()
      if resolvedIsWorkspaceChannel, let appState, let owningStore = owningWorkspaceStore {
        await owningStore.refreshChannelAuthOutageState(appState: appState, conversationId: conversationId)
      }
      if isRemovedFromGroup {
        reason = String(
          localized: "You were removed from this group and can no longer send messages.",
          comment: "Failed message status when a send fails because the user was removed from the group"
        )
      }
      failPendingSend(id: pendingID, reason: reason)
    }
  }

  /// Pulls the latest server entries for this conversation after a `StaleCoordinates` or
  /// membership-change send failure so local removal commits are merged before re-checking roster.
  private func syncCurrentConversationAfterSendFailure(using coordinator: MLSClientCoordinator) async {
    guard !coordinator.isHandleClosed else { return }
    _ = try? await coordinator.syncConversation(conversationId: conversationId)
  }

  func toggleReaction(messageID: String, emoji: String) {
    guard hasResolvedConsent, !isPendingRequest, directRequestCapabilities?.canSend != false,
      !isSendBlockedByRecovery, !isInArchivedChannel
    else { return }
    let resolvedID = resolveRealMessageID(messageID)
    guard !resolvedID.hasPrefix(PendingMLSSend.idPrefix),
          let targetIdx = confirmedIndexByID[resolvedID]
    else { return }
    let target = confirmedMessages[targetIdx]

    let hasExisting = target.mlsReactions.contains {
      $0.reaction == emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: currentUserDID)
    }
    let action: MLSReactionPayload.ReactionAction = hasExisting ? .remove : .add
    applyAndSendReaction(messageID: resolvedID, emoji: emoji, action: action)
  }

  func addReaction(messageID: String, emoji: String) {
    guard hasResolvedConsent, !isPendingRequest, directRequestCapabilities?.canSend != false,
      !isSendBlockedByRecovery, !isInArchivedChannel
    else { return }
    let resolvedID = resolveRealMessageID(messageID)
    guard !resolvedID.hasPrefix(PendingMLSSend.idPrefix),
          let targetIdx = confirmedIndexByID[resolvedID]
    else { return }
    let target = confirmedMessages[targetIdx]

    let hasExisting = target.mlsReactions.contains {
      $0.reaction == emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: currentUserDID)
    }
    guard !hasExisting else { return }
    applyAndSendReaction(messageID: resolvedID, emoji: emoji, action: .add)
  }

  private func applyAndSendReaction(
    messageID: String,
    emoji: String,
    action: MLSReactionPayload.ReactionAction
  ) {
    let mutation = OptimisticReactionMutation(emoji: emoji, action: action, reactedAt: Date())
    var list = optimisticReactionsByMessageID[messageID] ?? []
    list.append(mutation)
    optimisticReactionsByMessageID[messageID] = list
    applyOptimisticReactionToConfirmedAdapter(messageID: messageID, mutation: mutation)

    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        if let reactPerformer = self.actionPerformer?.react {
          try await reactPerformer(self.conversationId, messageID, emoji, action)
        } else if let coordinator = self.activeCoordinator {
          let payloadData = try MLSMessagePayload.reaction(
            messageId: messageID,
            emoji: emoji,
            action: action
          ).encodeToJSON()
          if let json = String(data: payloadData, encoding: .utf8) {
            let sentRow = try await coordinator.sendChecked(
              appState: self.appState, conversationId: self.conversationId,
              text: json
            )
            self.loadedRowsByID[sentRow.messageId] = sentRow
            _ = self.decodeRowCached(sentRow)
            if sentRow.seq > self.maxLoadedSeq {
              self.sortedLoadedRows.append(sentRow)
              self.maxLoadedSeq = sentRow.seq
            } else {
              self.sortedLoadedRows = Self.sortRowsChronologically(Array(self.loadedRowsByID.values))
            }
            self.optimisticReactionsByMessageID[messageID] = nil
            self.confirmedMessages = MLSMessageAdapter.sortedForDisplay(
              self.buildAdapters(fromChronologicalRows: self.sortedLoadedRows)
            )
            self.rebuildVisibleMessages()
          }
        }
      } catch {
        self.error = error
        self.actionStatus = ChatActionStatus(
          message: ChatFailureMessage.text(for: error, context: .reactToMessage),
          tone: .failure
        )
        self.logger.error("Failed to send MLS reaction: \(error.localizedDescription)")
        self.optimisticReactionsByMessageID[messageID] = nil
        if !self.sortedLoadedRows.isEmpty {
          self.confirmedMessages = MLSMessageAdapter.sortedForDisplay(
            self.buildAdapters(fromChronologicalRows: self.sortedLoadedRows)
          )
          self.rebuildVisibleMessages()
        } else {
          let inverseAction: MLSReactionPayload.ReactionAction = action == .add ? .remove : .add
          self.applyOptimisticReactionToConfirmedAdapter(
            messageID: messageID,
            mutation: OptimisticReactionMutation(emoji: emoji, action: inverseAction, reactedAt: Date())
          )
        }
        await self.refreshRecoveryState()
      }
    }
  }

  private func applyOptimisticReactionToConfirmedAdapter(
    messageID: String,
    mutation: OptimisticReactionMutation
  ) {
    guard let idx = confirmedMessages.firstIndex(where: { $0.id == messageID }) else { return }
    let existing = confirmedMessages[idx]
    var updatedReactions = existing.mlsReactions
    switch mutation.action {
    case .add:
      if !updatedReactions.contains(where: {
        $0.reaction == mutation.emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: currentUserDID)
      }) {
        updatedReactions.append(
          MLSMessageReaction(
            messageId: messageID,
            reaction: mutation.emoji,
            senderDID: currentUserDID,
            reactedAt: mutation.reactedAt
          )
        )
      }
    case .remove:
      updatedReactions.removeAll {
        $0.reaction == mutation.emoji && MLSCredentialBinding.isSameAccount($0.senderDID, as: currentUserDID)
      }
    }
    confirmedMessages[idx] = existing.withUpdatedReactions(updatedReactions)
    rebuildVisibleMessages()
  }

  @discardableResult
  func editMessage(messageID: String, newText: String) async -> Bool {
    guard hasResolvedConsent, !isPendingRequest, canChangeMessagesHere else { return false }
    let trimmedText = newText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedText.isEmpty, let target = message(for: messageID), target.canEdit else {
      return false
    }
    let resolvedMessageID = target.id

    do {
      if let actionPerformer {
        try await actionPerformer.edit(conversationId, resolvedMessageID, trimmedText)
      } else {
        guard let coordinator = activeCoordinator else {
          throw NSError(
            domain: "MLS",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "MLS service not available")]
          )
        }
        let payload = try MLSMessagePayload.edit(targetMessageId: resolvedMessageID, newText: trimmedText).encodeToJSON()
        if let json = String(data: payload, encoding: .utf8) {
          let row = try await coordinator.sendChecked(appState: appState, conversationId: conversationId, text: json)
          loadedRowsByID[row.messageId] = row
          _ = decodeRowCached(row)
          if row.seq > maxLoadedSeq {
            sortedLoadedRows.append(row)
            maxLoadedSeq = row.seq
          } else {
            sortedLoadedRows = Self.sortRowsChronologically(Array(loadedRowsByID.values))
          }
        }
      }
      if let index = confirmedMessages.firstIndex(where: { $0.id == resolvedMessageID }) {
        let old = confirmedMessages[index]
        confirmedMessages[index] = old.withEditedText(trimmedText, editedAt: Date())
        refreshReplyContexts(referencing: resolvedMessageID, rebuildVisible: false)
        rebuildVisibleMessages()
      }
      if actionStatus?.tone == .failure {
        actionStatus = nil
      }
      return true
    } catch {
      self.error = error
      actionStatus = ChatActionStatus(
        message: ChatFailureMessage.text(for: error, context: .editMessage),
        tone: .failure
      )
      logger.error("Failed to edit MLS message: \(error.localizedDescription)")
      await refreshRecoveryState()
      return false
    }
  }

  @discardableResult
  func unsendMessage(messageID: String) async -> Bool {
    guard hasResolvedConsent, !isPendingRequest, directRequestCapabilities?.canSend != false,
      let target = message(for: messageID), target.canUnsend
    else {
      actionStatus = ChatActionStatus(message: ChatFailureMessage.genericText(for: .unsendMessage), tone: .failure)
      return false
    }
    let resolvedMessageID = target.id

    do {
      if let actionPerformer {
        try await actionPerformer.unsend(conversationId, resolvedMessageID)
      } else {
        guard let coordinator = activeCoordinator else {
          throw NSError(
            domain: "MLS",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "MLS service not available")]
          )
        }
        _ = try await coordinator.unsendMessage(
          conversationId: conversationId,
          messageId: resolvedMessageID
        )
      }

      purgeErasedMessage(resolvedMessageID, blobIDs: Self.attachmentBlobIDs(for: target.mlsEmbed))
      actionStatus = ChatActionStatus(
        message: String(
          localized: "Message unsent for everyone.",
          comment: "Status banner when an encrypted message is successfully unsent"
        ),
        tone: .success
      )
      return true
    } catch {
      self.error = error
      actionStatus = ChatActionStatus(
        message: ChatFailureMessage.text(for: error, context: .unsendMessage),
        tone: .failure
      )
      logger.error("Failed to unsend MLS message: \(error.localizedDescription)")
      await refreshRecoveryState()
      return false
    }
  }

  func deleteMessage(messageID: String) async {
    if takeFailedPendingSend(id: messageID) != nil {
      return
    }
    _ = await unsendMessage(messageID: messageID)
  }

  /// Erases one confirmed message (from any sender) for this account only. Native code
  /// deletes the local copy and records a durable marker, then files an owner tombstone so the
  /// account's other devices erase it too; other members keep their copies. Unlike sending,
  /// this works while the conversation cannot send (a pending request, a blocked recovery).
  func deleteMessageForMe(messageID: String) async {
    if takeFailedPendingSend(id: messageID) != nil {
      return
    }
    guard let target = message(for: messageID), target.canDeleteForMe else { return }
    let resolvedMessageID = target.id
    let blobIDs = Self.attachmentBlobIDs(for: target.mlsEmbed)

    do {
      if let actionPerformer {
        guard let deleteForMe = actionPerformer.deleteForMe else {
          throw NSError(
            domain: "MLS",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "MLS service not available")]
          )
        }
        try await deleteForMe(conversationId, resolvedMessageID)
      } else {
        guard let coordinator = activeCoordinator else {
          throw NSError(
            domain: "MLS",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "MLS service not available")]
          )
        }
        try await coordinator.deleteMessageForMe(
          conversationId: conversationId,
          messageId: resolvedMessageID
        )
      }
      purgeErasedMessage(resolvedMessageID, blobIDs: blobIDs)
    } catch {
      self.error = error
      actionStatus = ChatActionStatus(
        message: ChatFailureMessage.text(for: error, context: .deleteMessageForMe),
        tone: .failure
      )
      logger.error("Failed to delete MLS message for me: \(error.localizedDescription)")
    }
  }

  func dismissActionStatus() {
    actionStatus = nil
  }

  /// Blob IDs of the decrypted attachments a message references, for the local cache purge.
  static func attachmentBlobIDs(for embed: MLSEmbedData?) -> [String] {
    switch embed {
    case .image(let image): [image.blobId]
    case .audio(let audio): [audio.blobId]
    default: []
    }
  }

  /// Drops every copy of an erased message that this process holds: the row and its reaction
  /// overlay, decrypted attachment bytes in the image cache, and any delivered notification
  /// that still shows its text. The native store has already erased the durable copy.
  private func purgeErasedMessage(_ messageID: String, blobIDs: [String]) {
    deletedMessageIDs.insert(messageID)
    if replyTarget?.id == messageID {
      replyTarget = nil
    }
    confirmedMessages.removeAll { $0.id == messageID }
    confirmedIndexByID.removeValue(forKey: messageID)
    sortedLoadedRows.removeAll { $0.messageId == messageID }
    loadedRowsByID.removeValue(forKey: messageID)
    archiveScrollbackRowsByID.removeValue(forKey: messageID)
    decodedRowCache.removeValue(forKey: messageID)
    pendingIDAliases.removeValue(forKey: messageID)
    optimisticReactionsByMessageID.removeValue(forKey: messageID)
    maxLoadedSeq = sortedLoadedRows.lazy.map(\.seq).max() ?? 0
    oldestLoadedSeq = sortedLoadedRows.lazy.map(\.seq).filter { $0 > 0 }.min()
    refreshReplyContexts(referencing: messageID, rebuildVisible: false)
    rebuildVisibleMessages()

    let userDID = currentUserDID
    if !blobIDs.isEmpty {
      Task { await MLSImageCache.shared.remove(blobIds: blobIDs, userDID: userDID) }
    }
    guard appState != nil || injectedCoordinator != nil else { return }
    let conversationID = conversationId
    Task { await Self.removeDeliveredNotifications(conversationID: conversationID, messageID: messageID) }
  }

  /// Delivered MLS notifications carry `convo_id` and `message_id` (set by the notification
  /// service extension), so the one showing an erased message's preview can be withdrawn.
  private static func removeDeliveredNotifications(conversationID: String, messageID: String) async {
    let center = UNUserNotificationCenter.current()
    let delivered = await center.deliveredNotifications()
    let identifiers = delivered.compactMap { notification -> String? in
      let info = notification.request.content.userInfo
      guard info["message_id"] as? String == messageID,
            info["convo_id"] as? String == conversationID else { return nil }
      return notification.request.identifier
    }
    guard !identifiers.isEmpty else { return }
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  // MARK: - Profile Enrichment

  func preloadProfiles(_ profiles: [String: MLSProfileEnricher.ProfileData]) {
    var changed = false
    for (did, profile) in profiles {
      let canonical = MLSProfileEnricher.canonicalDID(did)
      if MLSProfileEnricher.ProfileData.shouldReplace(profileCache[canonical], with: profile) {
        profileCache[canonical] = profile
        changed = true
      }
    }
    if !profiles.isEmpty {
      hasLoadedInitialProfiles = true
      if changed && (!confirmedMessages.isEmpty || !pendingSends.isEmpty) {
        rebuildMessagesWithProfiles()
      }
    }
  }

  /// Fetches current Bluesky profiles for the conversation's members and senders
  /// whose cached copy is missing or old, so a rename shows up in the header and on
  /// message names while the chat is open. Names already shown stay until a newer
  /// profile arrives.
  func refreshParticipantProfiles(memberDIDs: [String]) async {
    guard let appState, let client = appState.atProtoClient else { return }
    let observationID = self.observationID
    var dids = Set<String>()
    for did in memberDIDs {
      let root = MLSCredentialBinding.credentialRootDID(did)
      let candidate = root.isEmpty ? did : root
      guard !candidate.isEmpty, candidate != currentUserRootDID else { continue }
      dids.insert(MLSProfileEnricher.canonicalDID(candidate))
    }
    for adapter in confirmedMessages where !adapter.isSystemMessage {
      let root = MLSCredentialBinding.credentialRootDID(adapter.senderID)
      guard !root.isEmpty, root != currentUserRootDID else { continue }
      dids.insert(MLSProfileEnricher.canonicalDID(root))
    }
    guard !dids.isEmpty else { return }

    let enricher = appState.mlsProfileEnricher
    let stale = await enricher.didsNeedingRefresh(Array(dids))
    guard !stale.isEmpty else { return }
    let profiles = await enricher.refreshProfiles(
      for: stale,
      using: client,
      currentUserDID: currentUserDID
    )
    guard self.observationID == observationID, !profiles.isEmpty else { return }
    preloadProfiles(profiles)
  }

  private func enrichMissingProfilesIfNeeded(observationID: UUID) async {
    guard self.observationID == observationID else { return }
    let missingDIDs = missingSenderProfileDIDs()
    guard !missingDIDs.isEmpty else {
      profileRetryTask?.cancel()
      profileRetryTask = nil
      profileRetryAttempt = 0
      return
    }

    if let appState {
      // Seed immediately from in-memory enricher cache before any network hop.
      let cached = await appState.mlsProfileEnricher.getCachedProfiles(for: Array(missingDIDs))
      guard self.observationID == observationID else { return }
      if !cached.isEmpty {
        for (did, profile) in cached {
          profileCache[MLSProfileEnricher.canonicalDID(did)] = profile
        }
        rebuildMessagesWithProfiles()
      }

      let stillMissing = missingSenderProfileDIDs()
      guard !stillMissing.isEmpty else {
        profileRetryTask?.cancel()
        profileRetryTask = nil
        profileRetryAttempt = 0
        return
      }

      // The client can be briefly unavailable (session restore, account switch);
      // treat that like a failed fetch and retry rather than giving up.
      if let client = appState.atProtoClient {
        let profiles = await appState.mlsProfileEnricher.ensureProfiles(
          for: Array(stillMissing),
          using: client,
          currentUserDID: currentUserDID
        )
        guard self.observationID == observationID else { return }
        var updatedAny = false
        for (did, profile) in profiles {
          let canonical = MLSProfileEnricher.canonicalDID(did)
          if MLSProfileEnricher.ProfileData.shouldReplace(profileCache[canonical], with: profile) {
            profileCache[canonical] = profile
            updatedAny = true
          }
        }
        if updatedAny {
          rebuildMessagesWithProfiles()
        }
      }
    }
    scheduleProfileRetryIfNeeded(observationID: observationID)
  }

  private func missingSenderProfileDIDs() -> Set<String> {
    var missing = Set<String>()
    for adapter in confirmedMessages {
      let canonical = MLSProfileEnricher.canonicalDID(adapter.senderID)
      if profileCache[canonical] == nil {
        missing.insert(canonical)
      }
    }
    return missing
  }

  /// A failed or partial profile fetch used to wait for the next incoming
  /// message to retry, so a quiet conversation could stay nameless for good.
  /// Retry with backoff while the conversation stays open.
  private func scheduleProfileRetryIfNeeded(observationID: UUID) {
    guard !missingSenderProfileDIDs().isEmpty,
          profileRetryTask == nil,
          profileRetryAttempt < Self.profileRetryDelays.count
    else { return }
    let delay = Self.profileRetryDelays[profileRetryAttempt]
    profileRetryAttempt += 1
    profileRetryTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, !Task.isCancelled else { return }
      self.profileRetryTask = nil
      await self.enrichMissingProfilesIfNeeded(observationID: observationID)
    }
  }

  // MARK: - Reply Context Hydration

  func replyPreviewText(for message: MLSMessageAdapter) -> String {
    Self.replyPreviewText(text: message.text, embed: message.mlsEmbed)
  }

  private static func replyPreviewText(text: String, embed: MLSEmbedData?) -> String {
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return text
    }
    switch embed {
    case .image:
      return String(localized: "Photo", comment: "Reply preview label for a photo message without caption")
    case .gif:
      return String(localized: "GIF", comment: "Reply preview label for a GIF message without caption")
    case .audio:
      return String(localized: "Voice message", comment: "Reply preview label for a voice message")
    case .post:
      return String(localized: "Shared post", comment: "Reply preview label for a shared post without caption")
    case .link:
      return String(localized: "Link", comment: "Reply preview label for a link message without caption")
    case .groupInvitation:
      return String(localized: "Group invite", comment: "Reply preview label for a group invitation message")
    case .unknown, nil:
      return ""
    }
  }

  private func profileDisplayName(forCanonicalDID canonicalDID: String) -> String? {
    guard let profile = profileCache[canonicalDID] else { return nil }
    if let name = profile.displayName, !name.isEmpty {
      return name
    }
    if !profile.handle.isEmpty {
      return profile.handle
    }
    return nil
  }

  private func makeDeletedReplyContext() -> UnifiedMessageReplyContext {
    UnifiedMessageReplyContext(
      kind: .deleted,
      referencedMessageID: nil,
      senderDisplayName: nil,
      previewText: String(
        localized: "Deleted message",
        comment: "Reply preview placeholder when the referenced message was deleted"
      ),
      isTappable: false
    )
  }

  private func makeUnavailableReplyContext() -> UnifiedMessageReplyContext {
    UnifiedMessageReplyContext(
      kind: .beforeUserJoined,
      referencedMessageID: nil,
      senderDisplayName: nil,
      previewText: String(
        localized: "Original message unavailable",
        comment: "Reply preview placeholder when the referenced encrypted message is unavailable locally"
      ),
      isTappable: false
    )
  }

  private struct ReplyTargetSnapshot {
    let targetID: String
    let senderDID: String
    let canonicalSenderDID: String
    let text: String
    let embed: MLSEmbedData?
    let isSystemMessage: Bool
    let isTombstone: Bool
    let isReadable: Bool
  }

  /// Reconciles `deletedMessageIDs` against a newly loaded message window.
  ///
  /// Only infers deletions from missing window rows when the window is non-empty and has a
  /// positive sequence lower bound (`nextOldestSeq != nil`), so an empty transient reload never
  /// falsely marks previously loaded messages as deleted.
  private func reconcileDeletedMessageIDs(
    forWindowRows rows: [MLSMessageRow],
    nextRowsByID: [String: MLSMessageRow],
    nextOldestSeq: Int64?
  ) {
    for row in rows {
      deletedMessageIDs.remove(row.messageId)
    }
    guard !rows.isEmpty, let nextOldestSeq else { return }
    for (oldID, oldRow) in loadedRowsByID where nextRowsByID[oldID] == nil && oldRow.seq >= nextOldestSeq {
      deletedMessageIDs.insert(oldID)
    }
  }

  private func isHiddenByLocalBlock(messageID: String, canonicalSenderDID: String) -> Bool {
    !MLSCredentialBinding.isSameAccount(canonicalSenderDID, as: currentUserDID)
      && (collapsedBlockedMessageIDs.contains(messageID) || localBlockedSenderDIDs.contains(canonicalSenderDID))
  }

  private func makeHydratedReplyContext(_ target: ReplyTargetSnapshot) -> UnifiedMessageReplyContext {
    if target.isTombstone {
      return makeDeletedReplyContext()
    }
    guard !target.isSystemMessage, target.isReadable else {
      return makeUnavailableReplyContext()
    }
    let senderDisplayName = profileDisplayName(forCanonicalDID: target.canonicalSenderDID)
    let previewText =
      isHiddenByLocalBlock(messageID: target.targetID, canonicalSenderDID: target.canonicalSenderDID)
      ? String(
        localized: "Message from a blocked account",
        comment: "Collapsed placeholder shown for a locally blocked sender in a workspace channel."
      )
      : Self.replyPreviewText(text: target.text, embed: target.embed)
    return UnifiedMessageReplyContext(
      kind: .message(
        id: target.targetID,
        senderDID: target.senderDID,
        senderDisplayName: senderDisplayName,
        text: previewText
      ),
      referencedMessageID: target.targetID,
      senderDisplayName: senderDisplayName,
      previewText: previewText,
      isTappable: true
    )
  }

  private func hydrateReplyContext(for targetMessageID: String?) -> UnifiedMessageReplyContext? {
    guard let targetID = targetMessageID, !targetID.isEmpty else { return nil }

    if let idx = confirmedIndexByID[targetID],
       idx < confirmedMessages.count,
       confirmedMessages[idx].id == targetID
    {
      let target = confirmedMessages[idx]
      let canonicalSender = MLSProfileEnricher.canonicalDID(target.senderID)
      return makeHydratedReplyContext(
        ReplyTargetSnapshot(
          targetID: targetID,
          senderDID: target.senderID,
          canonicalSenderDID: canonicalSender,
          text: target.text,
          embed: target.mlsEmbed,
          isSystemMessage: target.isSystemMessage,
          isTombstone: target.isTombstone,
          isReadable: target.isDecryptedAndValid
        )
      )
    }

    if let row = loadedRowsByID[targetID] {
      let cached = decodeRowCached(row)
      if case .display(let text, let isStatus, let embed, _)? = cached.event {
        return makeHydratedReplyContext(
          ReplyTargetSnapshot(
            targetID: targetID,
            senderDID: row.senderDid,
            canonicalSenderDID: cached.canonicalSenderDID,
            text: text,
            embed: embed,
            isSystemMessage: isStatus,
            isTombstone: false,
            isReadable: !text.isEmpty || embed != nil
          )
        )
      }
      return makeUnavailableReplyContext()
    }

    if deletedMessageIDs.contains(targetID) {
      return makeDeletedReplyContext()
    }

    return makeUnavailableReplyContext()
  }

  private func refreshReplyContexts(referencing targetID: String, rebuildVisible: Bool = true) {
    let updatedContext = hydrateReplyContext(for: targetID)
    var updatedAny = false
    for idx in confirmedMessages.indices where confirmedMessages[idx].replyToMessageID == targetID {
      let existing = confirmedMessages[idx]
      if existing.replyContext != updatedContext {
        if rebuildVisible {
          replaceConfirmedAdapterInPlace(at: idx, with: existing.withUpdatedReplyContext(updatedContext))
        } else {
          confirmedMessages[idx] = existing.withUpdatedReplyContext(updatedContext)
        }
        updatedAny = true
      }
    }
    if rebuildVisible && !updatedAny && pendingSends.contains(where: { $0.replyToMessageID == targetID }) {
      rebuildVisibleMessages()
    }
  }

  private func rebuildMessagesWithProfiles() {
    confirmedMessages = confirmedMessages.map { adapter in
      let canonicalSender = MLSProfileEnricher.canonicalDID(adapter.senderID)
      let profile = profileCache[canonicalSender]
      let profileChanged: Bool
      let nextSenderProfile: MLSMessageAdapter.MLSProfileData?
      if let profile,
         adapter.mlsProfile?.displayName != profile.displayName
         || adapter.mlsProfile?.avatarURL != profile.avatarURL
         || adapter.mlsProfile?.handle != profile.handle
      {
        profileChanged = true
        nextSenderProfile = MLSMessageAdapter.MLSProfileData(
          displayName: profile.displayName,
          avatarURL: profile.avatarURL,
          handle: profile.handle
        )
      } else {
        profileChanged = false
        nextSenderProfile = adapter.mlsProfile
      }

      let updatedReplyContext = adapter.replyToMessageID != nil
        ? hydrateReplyContext(for: adapter.replyToMessageID)
        : adapter.replyContext
      let replyChanged = updatedReplyContext != adapter.replyContext

      guard profileChanged || replyChanged else {
        return adapter
      }
      return adapter.withUpdatedProfile(
        nextSenderProfile,
        reactions: adapter.isDecryptedAndValid ? nil : [],
        replyContext: replyChanged ? .some(updatedReplyContext) : nil
      )
    }
    rebuildVisibleMessages()
  }
}

extension MLSConversationDataSource {
  func finishEarlyLoadExit(
    observationID: UUID,
    isCancelled: Bool,
    isHandleClosed: Bool
  ) {
    guard self.observationID == observationID, isCancelled || isHandleClosed else { return }
    if !hasReceivedInitialMessages && messages.isEmpty && transcriptLoadState == .loading {
      transcriptLoadState = .interrupted
    }
  }

  #if DEBUG
    // periphery:ignore - MLSChatFailureChannelsTests.swift:140 simulates a pending initial load.
    func setTranscriptLoadStateForTesting(_ state: ChatTranscriptLoadState) {
      transcriptLoadState = state
    }

    // periphery:ignore - MLSChatFailureChannelsTests.swift:138,163 distinguish current and stale observers.
    func currentObservationIDForTesting() -> UUID { observationID }
  #endif
}
