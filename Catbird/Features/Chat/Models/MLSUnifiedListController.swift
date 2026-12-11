import CatbirdMLSCore
import Foundation
import OSLog

/// Shared `@MainActor` controller that owns MLS unified list loading, polling,
/// initialization error capture, and MLS conversation row actions for both iOS and macOS.
@MainActor
final class MLSUnifiedListController {
  enum ActionError: Error {
    case invalidReadSequence
  }

  struct LeaveResult: Sendable {
    let succeeded: Bool
    let errorMessage: String?
  }

  /// Tracks a pending Chat Info request across conversation selection transitions
  /// so macOS/iOS detail views that mount after the notification still open info.
  private static var pendingOpenInfoConversationID: String?

  private let summaryCache = MLSConversationSummaryCache()
  private var inFlightListTask: Task<Void, Never>?
  private var needsTrailingListLoad = false
  private var pollingTask: Task<Void, Never>?
  private(set) var accountDID: String?
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSUnifiedList")

  // MARK: - Conversation Info Routing

  static func requestOpenConversationInfo(_ conversationID: String) {
    pendingOpenInfoConversationID = conversationID
    NotificationCenter.default.post(
      name: Notification.Name("MLSOpenConversationInfo"),
      object: conversationID
    )
  }

  static func consumePendingOpenInfo(for conversationID: String) -> Bool {
    guard pendingOpenInfoConversationID == conversationID else { return false }
    pendingOpenInfoConversationID = nil
    return true
  }

  // MARK: - Account Context

  /// Resets the unified coordinator when the active account DID changes.
  /// Returns `true` when an account switch reset was performed.
  @discardableResult
  func resetForAccountIfNeeded(
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) -> Bool {
    let currentUserDID = appState.userDID
    guard accountDID != currentUserDID else { return false }

    accountDID = currentUserDID
    inFlightListTask?.cancel()
    inFlightListTask = nil
    needsTrailingListLoad = false
    summaryCache.resetIfNeeded(for: currentUserDID)

    coordinator.reset()
    coordinator.mlsEnabled = appState.isMLSRuntimeAllowed
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    coordinator.updateBlueskyLoadState(
      isLoading: appState.chatManager.loadingConversations,
      hasAttemptedLoad: appState.chatManager.hasAttemptedConversationsLoad,
      lastLoadFailed: appState.chatManager.lastConversationsLoadFailed
    )
    return true
  }

  // MARK: - MLS Initialization

  /// Runs `appState.initializeMLS()` and captures any failure into `coordinator.mlsState`
  /// with plain-language copy via `ChatFailureMessage`.
  /// Returns a plain-language error message if initialization failed for the active account.
  func initializeMLS(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    onCanonicalIDsResolved: (@MainActor @Sendable (Set<String>) -> Void)? = nil
  ) async -> String? {
    resetForAccountIfNeeded(appState: appState, coordinator: coordinator)

    guard appState.isMLSRuntimeAllowed else {
      coordinator.mlsEnabled = false
      return nil
    }
    coordinator.mlsEnabled = true

    let expectedUserDID = appState.userDID
    setLoadingIfNeeded(coordinator: coordinator)

    do {
      try await appState.initializeMLS()
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return nil
      }
      await loadConversations(
        appState: appState,
        coordinator: coordinator,
        onCanonicalIDsResolved: onCanonicalIDsResolved
      )
      return nil
    } catch {
      logger.error("MLS initialization failed: \(error.localizedDescription)")
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return nil
      }
      let message = ChatFailureMessage.text(for: error, context: .turnOnEncryptedChat)
      recordLoadFailure(message: message, coordinator: coordinator)
      return message
    }
  }

  // MARK: - Coalesced MLS List Loading

  func loadConversations(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    onCanonicalIDsResolved: (@MainActor @Sendable (Set<String>) -> Void)? = nil
  ) async {
    if let existingTask = inFlightListTask {
      needsTrailingListLoad = true
      await existingTask.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      repeat {
        self.needsTrailingListLoad = false
        await self.performLoadConversations(
          appState: appState,
          coordinator: coordinator,
          onCanonicalIDsResolved: onCanonicalIDsResolved
        )
      } while self.needsTrailingListLoad && !Task.isCancelled
    }
    inFlightListTask = task
    await task.value
    inFlightListTask = nil
  }

  private func performLoadConversations(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    onCanonicalIDsResolved: (@MainActor @Sendable (Set<String>) -> Void)?
  ) async {
    resetForAccountIfNeeded(appState: appState, coordinator: coordinator)

    guard appState.isMLSRuntimeAllowed else {
      coordinator.mlsEnabled = false
      return
    }
    coordinator.mlsEnabled = true

    let expectedUserDID = appState.userDID
    setLoadingIfNeeded(coordinator: coordinator)

    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      logger.error("MLS coordinator unavailable while loading conversations")
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return
      }
      let message = ChatFailureMessage.text(
        for: MlsError.ContextNotInitialized,
        context: .loadEncryptedChats
      )
      recordLoadFailure(message: message, coordinator: coordinator)
      return
    }

    guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
      return
    }

    do {
      let rows = try await mlsCoordinator.listConversations(limit: 100)
      let defaults = MLSConversationMuteStore.defaults
      let deletedForMe = MLSDeletedForMe(accountDID: expectedUserDID, defaults: defaults)

      var rawUpdatedAtMsByConvoID: [String: Int64] = [:]
      rawUpdatedAtMsByConvoID.reserveCapacity(rows.count)
      var rawLastSeqByConvoID: [String: Int64] = [:]
      rawLastSeqByConvoID.reserveCapacity(rows.count)

      let loadedConversations: [MLSConversationModel] = rows.map { row in
        rawUpdatedAtMsByConvoID[row.conversationId] = row.updatedAtMs
        rawLastSeqByConvoID[row.conversationId] = row.lastSeq
        let mutedUntil = MLSConversationMuteStore.mutedUntil(
          accountDID: expectedUserDID,
          conversationID: row.conversationId,
          in: defaults
        )
        let base = MLSConversationModel(row: row, currentUserDID: expectedUserDID)
        return MLSConversationModel(
          conversationID: base.conversationID,
          currentUserDID: base.currentUserDID,
          groupID: base.groupID,
          epoch: base.epoch,
          generation: base.generation,
          sequencerDID: base.sequencerDID,
          spaceURI: base.spaceURI,
          joinMethod: base.joinMethod,
          joinEpoch: base.joinEpoch,
          title: base.title,
          description: base.description,
          createdAt: base.createdAt,
          updatedAt: base.updatedAt,
          lastMessageAt: base.lastMessageAt,
          unreadCount: base.unreadCount,
          mutedUntil: mutedUntil
        )
      }

      let identityRecords = loadedConversations.map {
        MLSConversationIdentityBoundary.Record(
          conversationID: $0.conversationID,
          groupID: $0.groupID.hexEncodedString()
        )
      }
      let canonicalRecords = try MLSConversationIdentityBoundary.canonicalize(identityRecords)
      let canonicalIDs = Set(canonicalRecords.map(\.conversationID))

      for conversation in loadedConversations {
        if !canonicalIDs.contains(conversation.conversationID) {
          let reason = !MLSConversationIdentityBoundary.isCanonicalStableID(conversation.conversationID)
            ? "non-canonical conversation ID"
            : "unresolved or ambiguous identity mapping"
          logger.warning(
            "Excluding non-canonical MLS conversation row from live list: conversationID=\(conversation.conversationID, privacy: .public), groupID=\(conversation.groupID.hexEncodedString(), privacy: .public), reason=\(reason, privacy: .public)"
          )
        }
      }

      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }
      let acceptedConversations = loadedConversations.filter {
        canonicalIDs.contains($0.conversationID) && $0.requestState != .pendingInbound
      }

      if let lastEvent = mlsCoordinator.lastChangeEvent {
        switch lastEvent {
        case .messagesUpdated(let changedID), .groupMetadataUpdated(let changedID):
          summaryCache.invalidate(conversationID: changedID)
        default:
          break
        }
      }

      let hydrated = await summaryCache.hydrate(
        acceptedConversations: acceptedConversations,
        rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
        rawLastSeqByConvoID: rawLastSeqByConvoID,
        userDID: expectedUserDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, beforeSeq, limit in
          try await mlsCoordinator.listMessages(
            conversationId: convoID,
            beforeSeq: beforeSeq,
            limit: limit
          )
        },
        listMembers: { convoID in
          try await mlsCoordinator.listMembers(conversationId: convoID)
        }
      )

      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        logger.debug("Discarding MLS list load for stale account \(expectedUserDID)")
        return
      }

      var allDIDs = Set<String>()
      for (_, members) in hydrated.membersByConvoID {
        for member in members { allDIDs.insert(member.did) }
      }
      let cachedProfiles = await appState.mlsProfileEnricher.getCachedProfiles(for: Array(allDIDs))
      // Cached names go stale when someone renames on Bluesky, so refetch old entries too.
      let staleDIDs = await appState.mlsProfileEnricher.didsNeedingRefresh(Array(allDIDs))

      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return
      }

      var participants: [String: [MLSParticipantViewModel]] = [:]
      participants.reserveCapacity(hydrated.membersByConvoID.count)
      var needsNetworkEnrichment = !staleDIDs.isEmpty
      for (convoID, members) in hydrated.membersByConvoID {
        participants[convoID] = members.map { member in
          let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
          let cachedProfile = cachedProfiles[canonicalDID]
          if cachedProfile == nil {
            needsNetworkEnrichment = true
          }
          return MLSParticipantViewModel(
            id: member.did,
            handle: cachedProfile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
            displayName: cachedProfile?.displayName ?? member.displayName,
            avatarURL: cachedProfile?.avatarURL
          )
        }
      }

      // Single state assignment to prevent SwiftUI list flicker.
      var newState = MLSConversationListState()
      newState.conversations = hydrated.conversations
      newState.participants = participants
      newState.unreadCounts = hydrated.unreadCounts
      newState.lastMessages = hydrated.lastMessages
      newState.latestActivity = hydrated.latestActivity
      newState.isLoading = false
      newState.hasAttemptedLoad = true
      newState.lastLoadFailed = false
      newState.loadErrorMessage = nil
      coordinator.mlsState = newState

      onCanonicalIDsResolved?(canonicalIDs)

      // Background: enrich any uncached or stale profiles from network.
      if needsNetworkEnrichment {
        let membersSnapshot = hydrated.membersByConvoID
        Task { [weak self] in
          await self?.enrichParticipantsFromNetwork(
            membersByConvoID: membersSnapshot,
            expectedUserDID: expectedUserDID,
            appState: appState,
            coordinator: coordinator
          )
        }
      }
    } catch {
      logger.error("Failed to load MLS conversations: \(error)")
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return
      }
      let message = ChatFailureMessage.text(for: error, context: .loadEncryptedChats)
      recordLoadFailure(message: message, coordinator: coordinator)
    }
  }

  private func enrichParticipantsFromNetwork(
    membersByConvoID: [String: [MLSMemberModel]],
    expectedUserDID: String,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) async {
    guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }

    var allDIDs = Set<String>()
    for (_, members) in membersByConvoID {
      for member in members { allDIDs.insert(member.did) }
    }

    guard let client = appState.atProtoClient else { return }
    let profilesByDID = await appState.mlsProfileEnricher.ensureProfiles(
      for: Array(allDIDs),
      using: client,
      currentUserDID: expectedUserDID
    )
    guard !profilesByDID.isEmpty else { return }
    guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }

    var enrichedParticipants: [String: [MLSParticipantViewModel]] = [:]
    for (convoID, members) in membersByConvoID {
      enrichedParticipants[convoID] = members.map { member in
        let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
        let profile = profilesByDID[canonicalDID] ?? profilesByDID[member.did]
        return MLSParticipantViewModel(
          id: member.did,
          handle: profile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
          displayName: profile?.displayName ?? member.displayName,
          avatarURL: profile?.avatarURL
        )
      }
    }

    let existingParticipants = coordinator.mlsState.participants
    let changed = enrichedParticipants.contains { key, val in
      guard let existing = existingParticipants[key] else { return true }
      return existing != val
    }
    if changed {
      var updatedState = coordinator.mlsState
      updatedState.participants = enrichedParticipants
      coordinator.mlsState = updatedState
    }
  }

  // MARK: - Polling

  func startPolling(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    reloadNetworkOnTimer: Bool = false,
    onCanonicalIDsResolved: (@MainActor @Sendable (Set<String>) -> Void)? = nil
  ) {
    pollingTask?.cancel()
    pollingTask = Task { [weak self] in
      await appState.stateInvalidationBus.withMLSConversationListChanges { changes in
        await withTaskGroup(of: Void.self) { group in
          group.addTask { [weak self] in
            for await _ in changes {
              guard !Task.isCancelled, let self else { break }
              await self.loadConversations(
                appState: appState,
                coordinator: coordinator,
                onCanonicalIDsResolved: onCanonicalIDsResolved
              )
            }
          }
          group.addTask { [weak self] in
            while !Task.isCancelled {
              try? await Task.sleep(for: .seconds(120))
              guard !Task.isCancelled, let self else { break }
              if reloadNetworkOnTimer {
                await appState.reloadMLSConversations()
              }
              await self.loadConversations(
                appState: appState,
                coordinator: coordinator,
                onCanonicalIDsResolved: onCanonicalIDsResolved
              )
            }
          }
        }
      }
    }
  }

  func stopPolling() {
    pollingTask?.cancel()
    pollingTask = nil
  }

  // MARK: - Row Actions

  /// Marks an MLS conversation as read through its latest sequence number.
  /// Returns a plain-language failure message on error, or `nil` on success (or account switch).
  func markAsRead(
    _ conversation: MLSConversationModel,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) async -> String? {
    let convoID = conversation.conversationID
    let expectedUserDID = appState.userDID

    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      logger.error("Failed to mark MLS conversation read: coordinator unavailable")
      guard appState.userDID == expectedUserDID else { return nil }
      return ChatFailureMessage.text(
        for: MlsError.ContextNotInitialized,
        context: .markAsRead
      )
    }

    do {
      var targetSeq: Int64 = 0
      if let row = try await mlsCoordinator.listConversations(limit: 200)
        .first(where: { $0.conversationId == convoID }) {
        targetSeq = row.lastSeq
      }
      if targetSeq <= 0,
         let latest = try? await mlsCoordinator.listMessages(
           conversationId: convoID,
           beforeSeq: nil,
           limit: 1
         ).first {
        targetSeq = latest.seq
      }
      guard targetSeq > 0 else {
        logger.error("Failed to mark MLS conversation read: invalid targetSeq (\(targetSeq)) for \(convoID, privacy: .public)")
        guard appState.userDID == expectedUserDID else { return nil }
        return ChatFailureMessage.text(
          for: ActionError.invalidReadSequence,
          context: .markAsRead
        )
      }

      try await mlsCoordinator.markConversationRead(conversationId: convoID, readThroughSeq: targetSeq)
      try await mlsCoordinator.acknowledgeEntriesUpTo(conversationId: convoID, upToSeq: targetSeq)
      _ = try? await mlsCoordinator.advanceReadState(
        conversationId: convoID,
        candidateSeq: UInt64(targetSeq)
      )

      guard appState.userDID == expectedUserDID else { return nil }
      appState.updateMLSUnreadCount()
      appState.stateInvalidationBus.notify(.mlsConversationListChanged)
      await loadConversations(appState: appState, coordinator: coordinator)
      return nil
    } catch {
      logger.error("Failed to mark MLS conversation read: \(error.localizedDescription)")
      guard appState.userDID == expectedUserDID else { return nil }
      return ChatFailureMessage.text(for: error, context: .markAsRead)
    }
  }

  /// Leaves an MLS conversation. Keeps local conversation state unchanged on failure
  /// and returns a plain-language failure message via `ChatFailureMessage`.
  func leave(
    _ conversation: MLSConversationModel,
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    postLeftNotification: Bool = false
  ) async -> LeaveResult {
    let convoID = conversation.conversationID
    let expectedUserDID = appState.userDID

    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      logger.error("Failed to leave MLS conversation: coordinator unavailable")
      guard appState.userDID == expectedUserDID else {
        return LeaveResult(succeeded: false, errorMessage: nil)
      }
      return LeaveResult(
        succeeded: false,
        errorMessage: ChatFailureMessage.text(
          for: MlsError.ContextNotInitialized,
          context: .leaveChat
        )
      )
    }

    do {
      _ = try await mlsCoordinator.leaveConversation(conversationId: convoID)
      await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
      guard appState.userDID == expectedUserDID else {
        return LeaveResult(succeeded: false, errorMessage: nil)
      }

      removeConversationLocally(convoID, coordinator: coordinator)
      if postLeftNotification {
        NotificationCenter.default.post(
          name: Notification.Name("MLSConversationLeft"),
          object: convoID
        )
      }
      appState.updateMLSUnreadCount()
      return LeaveResult(succeeded: true, errorMessage: nil)
    } catch {
      logger.error("Failed to leave MLS conversation: \(error.localizedDescription)")
      guard appState.userDID == expectedUserDID else {
        return LeaveResult(succeeded: false, errorMessage: nil)
      }
      return LeaveResult(
        succeeded: false,
        errorMessage: ChatFailureMessage.text(for: error, context: .leaveChat)
      )
    }
  }

  /// Hides an MLS conversation locally on this device for the confirmed account DID.
  /// Returns `true` if the deletion was applied.
  @discardableResult
  func deleteForMe(
    _ conversation: MLSConversationModel,
    targetDID: String,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) -> Bool {
    let convoID = conversation.conversationID
    guard appState.userDID == targetDID else {
      logger.warning("Account switched before deleteForMe confirmed; dropping mutation")
      return false
    }

    MLSDeletedForMe(accountDID: targetDID).hide(convoID)
    Task { await MLSImageCache.shared.purge(for: targetDID) }
    removeConversationLocally(convoID, coordinator: coordinator)

    NotificationCenter.default.post(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": targetDID]
    )
    appState.updateMLSUnreadCount()
    return true
  }

  /// Toggles mute state for an MLS conversation via the shared mute store and reloads the list.
  func toggleMute(
    _ conversation: MLSConversationModel,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) {
    MLSConversationMuteStore.setMuted(
      until: conversation.isMuted ? nil : .distantFuture,
      accountDID: appState.userDID,
      conversationID: conversation.conversationID
    )
    appState.updateMLSUnreadCount()
    appState.stateInvalidationBus.notify(.mlsConversationListChanged)
    Task { [weak self] in
      await self?.loadConversations(appState: appState, coordinator: coordinator)
    }
  }

  /// Removes a conversation from the summary cache and `coordinator.mlsState` in one assignment.
  func removeConversationLocally(
    _ conversationID: String,
    coordinator: UnifiedChatCoordinator
  ) {
    summaryCache.invalidate(conversationID: conversationID)
    var updatedState = coordinator.mlsState
    updatedState.conversations.removeAll { $0.conversationID == conversationID }
    updatedState.participants.removeValue(forKey: conversationID)
    updatedState.unreadCounts.removeValue(forKey: conversationID)
    updatedState.lastMessages.removeValue(forKey: conversationID)
    updatedState.latestActivity.removeValue(forKey: conversationID)
    updatedState.memberChanges.removeValue(forKey: conversationID)
    coordinator.mlsState = updatedState
  }

  // MARK: - Helpers

  private func setLoadingIfNeeded(coordinator: UnifiedChatCoordinator) {
    guard !coordinator.mlsState.isLoading else { return }
    var loadingState = coordinator.mlsState
    loadingState.isLoading = true
    coordinator.mlsState = loadingState
  }

  private func recordLoadFailure(
    message: String,
    coordinator: UnifiedChatCoordinator
  ) {
    var failedState = coordinator.mlsState
    failedState.isLoading = false
    failedState.hasAttemptedLoad = true
    failedState.lastLoadFailed = true
    failedState.loadErrorMessage = message
    coordinator.mlsState = failedState
  }
}
