import CatbirdMLS
import CatbirdMLSCore
import Foundation
import OSLog
import Petrel

/// Outcome of an asynchronous MLS conversation row action.
enum MLSActionOutcome: Equatable, Sendable {
  case succeeded
  case ignoredAccountSwitch
  case failed(String)
}

/// Shared `@MainActor` controller that owns MLS conversation list loading,
/// polling, profile enrichment, setup failure capture, and row mutations
/// (`markAsRead`, `leave`, `deleteForMe`, `toggleMute`) for both iOS and macOS.
@MainActor
final class MLSUnifiedListController {
  private weak var boundSummaryCache: MLSConversationSummaryCache?
  private var inFlightLoadTask: Task<Void, Never>?
  private var needsTrailingLoad = false
  private var pollingTask: Task<Void, Never>?
  private let mentionTracker = WorkspaceMentionTracker()
  private(set) var accountDID: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSUnifiedList")

  // MARK: - Account Switching

  /// Resets the unified coordinator and summary cache when the active account changes.
  /// Returns `true` if the account changed and a reset was performed.
  @discardableResult
  func resetForAccountIfNeeded(
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) -> Bool {
    let currentUserDID = appState.userDID
    guard accountDID != currentUserDID else { return false }

    accountDID = currentUserDID
    inFlightLoadTask?.cancel()
    inFlightLoadTask = nil
    needsTrailingLoad = false
    boundSummaryCache = appState.mlsSummaryCache
    appState.mlsSummaryCache.resetIfNeeded(for: currentUserDID)
    coordinator.reset()
    coordinator.mlsEnabled = appState.isMLSRuntimeAllowed
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    coordinator.syncBlueskyLoadState(
      isLoading: appState.chatManager.loadingConversations,
      hasAttemptedLoad: appState.chatManager.hasAttemptedConversationsLoad,
      lastLoadFailed: appState.chatManager.lastConversationsLoadFailed
    )
    return true
  }

  /// Removes a single conversation from local state and invalidates its cached summary.
  func removeConversationLocally(
    _ conversationID: String,
    appState: AppState? = nil,
    from coordinator: UnifiedChatCoordinator
  ) {
    (appState?.mlsSummaryCache ?? boundSummaryCache)?.invalidate(conversationID: conversationID)
    var updatedState = coordinator.mlsState
    updatedState.conversations.removeAll { $0.conversationID == conversationID }
    updatedState.participants.removeValue(forKey: conversationID)
    updatedState.unreadCounts.removeValue(forKey: conversationID)
    updatedState.lastMessages.removeValue(forKey: conversationID)
    updatedState.latestActivity.removeValue(forKey: conversationID)
    updatedState.memberChanges.removeValue(forKey: conversationID)
    coordinator.mlsState = updatedState
  }

  // MARK: - Setup & Initialization

  /// Runs `appState.initializeMLS()` when enrollment or coordinator setup is still needed.
  /// Captures failures into `coordinator.mlsState` and returns plain-language text via
  /// `ChatFailureMessage` for user-facing alerts.
  func initializeMLSIfNeeded(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    onCanonicalIDsLoaded: (@MainActor @Sendable (Set<String>) -> Void)? = nil
  ) async -> String? {
    guard appState.isMLSRuntimeAllowed else { return nil }

    let expectedUserDID = appState.userDID
    let needsMLSInit = appState.spacesEligibility == nil
      || appState.mlsCoordinator == nil
      || (appState.spacesEligibility?.eligible == true
        && !ExperimentalSettings.shared.hasRecordedMLSEnrollment(for: expectedUserDID))
    guard needsMLSInit else { return nil }

    do {
      try await appState.initializeMLS()
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return nil
      }
      await loadConversations(
        appState: appState,
        coordinator: coordinator,
        onCanonicalIDsLoaded: onCanonicalIDsLoaded
      )
      return nil
    } catch {
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        return nil
      }
      logger.error("MLS initialization failed: \(error.localizedDescription)")
      if CatbirdModeration.isAccountRestricted(error) {
        appState.isCatbirdAccountRestricted = true
      }
      let message = ChatFailureMessage.text(for: error, context: .turnOnEncryptedChat)
      recordLoadFailure(message: message, in: coordinator)
      return message
    }
  }

  // MARK: - Coalesced List Loading

  /// Coalesces concurrent MLS conversation list loads so rapid invalidation bursts
  /// run at most one in-flight load plus one trailing pass.
  /// The Perch: the Labyrinth backup nudge stays dormant until the account has some encrypted
  /// activity, then shows once until backup is configured or the nudge is dismissed. Main's list
  /// is served by the Rust orchestrator, so activity is measured as encrypted conversations that
  /// have at least one message, not a raw message count.
  private func refreshLabyrinthBackupBannerState(
    userDID: String,
    activeConversationCount: Int,
    coordinator: UnifiedChatCoordinator
  ) {
    LabyrinthBackupJITCoordinator.recordEncryptedMessageCount(activeConversationCount, for: userDID)
    coordinator.localEncryptedMessageCount = max(
      activeConversationCount,
      LabyrinthBackupJITCoordinator.localEncryptedMessageCount(for: userDID)
    )
    coordinator.isLabyrinthBackupConfiguredOrDismissed =
      LabyrinthBackupJITCoordinator.isConfigured(for: userDID)
      || LabyrinthBackupJITCoordinator.isBannerDismissed(for: userDID)
  }

  func loadConversations(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    onCanonicalIDsLoaded: (@MainActor @Sendable (Set<String>) -> Void)? = nil
  ) async {
    if let existingTask = inFlightLoadTask {
      needsTrailingLoad = true
      await existingTask.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      repeat {
        self.needsTrailingLoad = false
        await self.performLoadConversations(
          appState: appState,
          coordinator: coordinator,
          onCanonicalIDsLoaded: onCanonicalIDsLoaded
        )
      } while self.needsTrailingLoad && !Task.isCancelled
    }
    inFlightLoadTask = task
    await task.value
    if inFlightLoadTask == task {
      inFlightLoadTask = nil
    }
  }

  private func performLoadConversations(
    appState: AppState,
    coordinator: UnifiedChatCoordinator,
    onCanonicalIDsLoaded: (@MainActor @Sendable (Set<String>) -> Void)?
  ) async {
    resetForAccountIfNeeded(appState: appState, coordinator: coordinator)

    let effectiveState = appState.effectiveMLSAppState
    let mlsActorDID = effectiveState.userDID
    guard effectiveState.isMLSRuntimeAllowed,
      appState.workspaceSessionIdentityResolution().allowsMLSRuntime
    else {
      coordinator.mlsEnabled = false
      return
    }
    coordinator.mlsEnabled = true

    let expectedUserDID = appState.userDID
    if !coordinator.mlsState.isLoading {
      var loadingState = coordinator.mlsState
      loadingState.isLoading = true
      coordinator.mlsState = loadingState
    }

    guard let mlsCoordinator = await appState.resolvedMLSCoordinatorForCurrentSession() else {
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }
      logger.warning("MLS coordinator unavailable while loading conversation list")
      let message = ChatFailureMessage.text(
        for: MlsError.ContextNotInitialized(message: ""),
        context: .loadEncryptedChats
      )
      recordLoadFailure(message: message, in: coordinator)
      return
    }

    do {
      let rows = try await mlsCoordinator.listConversations(limit: 100)
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }

      let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
      let deletedForMe = MLSDeletedForMe(accountDID: mlsActorDID, defaults: defaults)

      var rawUpdatedAtMsByConvoID: [String: Int64] = [:]
      rawUpdatedAtMsByConvoID.reserveCapacity(rows.count)
      var rawLastSeqByConvoID: [String: Int64] = [:]
      rawLastSeqByConvoID.reserveCapacity(rows.count)

      let loadedConversations: [MLSConversationModel] = rows.map { row in
        rawUpdatedAtMsByConvoID[row.conversationId] = row.updatedAtMs
        rawLastSeqByConvoID[row.conversationId] = row.lastSeq
        let mutedUntil = MLSConversationMuteStore.mutedUntil(
          accountDID: mlsActorDID,
          conversationID: row.conversationId,
          in: defaults
        )
        let base = MLSConversationModel(row: row, currentUserDID: mlsActorDID)
        return Self.conversation(base, withMutedUntil: mutedUntil)
      }

      let identityRecords = loadedConversations.map {
        MLSConversationIdentityBoundary.Record(
          conversationID: $0.conversationID,
          groupID: $0.groupID.hexEncodedString()
        )
      }
      let canonicalRecords = try MLSConversationIdentityBoundary.canonicalize(identityRecords)
      let canonicalIDs = Set(canonicalRecords.map(\.conversationID))

      for conversation in loadedConversations where !canonicalIDs.contains(conversation.conversationID) {
        let reason = !MLSConversationIdentityBoundary.isCanonicalStableID(conversation.conversationID)
          ? "non-canonical conversation ID"
          : "unresolved or ambiguous identity mapping"
        logger.warning(
          "Excluding non-canonical MLS conversation row from live list: conversationID=\(conversation.conversationID, privacy: .public), groupID=\(conversation.groupID.hexEncodedString(), privacy: .public), reason=\(reason, privacy: .public)"
        )
      }

      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }
      let workspaceChannelIDs = appState.workspaceStore.channelIDs(feedingUnreadFrom: loadedConversations)
        .union(effectiveState.workspaceStore.allChannelConversationIDs)
      mentionTracker.update(
        store: appState.workspaceStore, reader: effectiveState, coordinator: mlsCoordinator,
        lastSeqByConversationID: rawLastSeqByConvoID)
      let acceptedConversations = loadedConversations.filter {
        canonicalIDs.contains($0.conversationID)
          && $0.requestState != .pendingInbound
          && !workspaceChannelIDs.contains($0.conversationID)
      }

      boundSummaryCache = effectiveState.mlsSummaryCache
      let hydrated = await effectiveState.mlsSummaryCache.hydrate(
        acceptedConversations: acceptedConversations,
        rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
        rawLastSeqByConvoID: rawLastSeqByConvoID,
        userDID: mlsActorDID,
        deletedForMe: deletedForMe,
        coordinator: mlsCoordinator
      )

      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else {
        logger.debug("Discarding MLS list load for stale account \(expectedUserDID)")
        return
      }

      var allDIDs = Set<String>()
      for (_, members) in hydrated.membersByConvoID {
        for member in members { allDIDs.insert(member.did) }
      }
      let cachedProfiles = await effectiveState.mlsProfileEnricher.getCachedProfiles(for: Array(allDIDs))
      // Cached names go stale when someone renames on Bluesky, so refetch old entries too.
      let staleDIDs = await effectiveState.mlsProfileEnricher.didsNeedingRefresh(Array(allDIDs))

      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }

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
      refreshLabyrinthBackupBannerState(
        userDID: expectedUserDID,
        activeConversationCount: hydrated.lastMessages.count,
        coordinator: coordinator
      )

      onCanonicalIDsLoaded?(canonicalIDs)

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
      guard appState.userDID == expectedUserDID, accountDID == expectedUserDID else { return }
      logger.error("Failed to load MLS conversations: \(error.localizedDescription)")
      let message = ChatFailureMessage.text(for: error, context: .loadEncryptedChats)
      recordLoadFailure(message: message, in: coordinator)
    }
  }

  private func recordLoadFailure(
    message: String,
    in coordinator: UnifiedChatCoordinator
  ) {
    var failedState = coordinator.mlsState
    failedState.isLoading = false
    failedState.hasAttemptedLoad = true
    failedState.lastLoadFailed = true
    failedState.loadErrorMessage = message
    coordinator.mlsState = failedState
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
    reloadBeforeFallbackPoll: Bool = false,
    onCanonicalIDsLoaded: (@MainActor @Sendable (Set<String>) -> Void)? = nil
  ) {
    pollingTask?.cancel()
    pollingTask = Task { [weak self] in
      await appState.stateInvalidationBus.withMLSConversationListChanges { changes in
        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            for await _ in changes {
              guard !Task.isCancelled else { break }
              await self?.loadConversations(
                appState: appState,
                coordinator: coordinator,
                onCanonicalIDsLoaded: onCanonicalIDsLoaded
              )
            }
          }
          group.addTask {
            while !Task.isCancelled {
              try? await Task.sleep(for: .seconds(120))
              guard !Task.isCancelled else { break }
              if reloadBeforeFallbackPoll {
                await appState.reloadMLSConversations()
              }
              await appState.workspaceStore.refreshIfStale(appState: appState)
              await self?.loadConversations(
                appState: appState,
                coordinator: coordinator,
                onCanonicalIDsLoaded: onCanonicalIDsLoaded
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

  /// Marks an MLS conversation as read. Returns plain-language error text on failure, or `nil` on success / stale account.
  func markAsRead(
    _ conversation: MLSConversationModel,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) async -> String? {
    let convoID = conversation.conversationID
    let expectedUserDID = appState.userDID

    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      guard appState.userDID == expectedUserDID else { return nil }
      logger.error("Failed to mark MLS conversation read: coordinator unavailable")
      return ChatFailureMessage.text(
        for: MlsError.ContextNotInitialized(message: ""),
        context: .markAsRead
      )
    }

    do {
      var targetSeq: Int64 = 0
      if let row = try await mlsCoordinator.listConversations(limit: 200)
        .first(where: { $0.conversationId == convoID })
      {
        targetSeq = row.lastSeq
      }
      if targetSeq <= 0,
         let latest = try? await mlsCoordinator.listMessages(
           conversationId: convoID,
           beforeSeq: nil,
           limit: 1
         ).first
      {
        targetSeq = latest.seq
      }

      guard targetSeq > 0 else {
        guard appState.userDID == expectedUserDID else { return nil }
        logger.error("Failed to mark MLS conversation read: invalid targetSeq (\(targetSeq)) for \(convoID)")
        return ChatFailureMessage.genericText(for: .markAsRead)
      }

      try await mlsCoordinator.markConversationRead(conversationId: convoID, readThroughSeq: targetSeq)
      try await mlsCoordinator.acknowledgeEntriesUpTo(conversationId: convoID, upToSeq: targetSeq)
      _ = try? await mlsCoordinator.advanceReadState(conversationId: convoID, candidateSeq: UInt64(targetSeq))

      guard appState.userDID == expectedUserDID else { return nil }
      appState.updateMLSUnreadCount()
      appState.stateInvalidationBus.notify(.mlsConversationListChanged)
      await loadConversations(appState: appState, coordinator: coordinator)
      return nil
    } catch {
      guard appState.userDID == expectedUserDID else { return nil }
      logger.error("Failed to mark MLS conversation read: \(error.localizedDescription)")
      return ChatFailureMessage.text(for: error, context: .markAsRead)
    }
  }

  /// Leaves an MLS conversation. On failure, keeps local conversation state unchanged
  /// and returns `.failed` with plain-language copy from `ChatFailureMessage`.
  func leave(
    _ conversation: MLSConversationModel,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) async -> MLSActionOutcome {
    let convoID = conversation.conversationID
    let expectedUserDID = appState.userDID

    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      guard appState.userDID == expectedUserDID else { return .ignoredAccountSwitch }
      logger.error("Failed to leave MLS conversation: coordinator unavailable")
      return .failed(
        ChatFailureMessage.text(
          for: MlsError.ContextNotInitialized(message: ""),
          context: .leaveChat
        )
      )
    }

    do {
      _ = try await mlsCoordinator.leaveConversation(conversationId: convoID)
      await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
      guard appState.userDID == expectedUserDID else { return .ignoredAccountSwitch }

      removeConversationLocally(convoID, appState: appState, from: coordinator)
      NotificationCenter.default.post(name: Notification.Name("MLSConversationLeft"), object: convoID)
      appState.updateMLSUnreadCount()
      return .succeeded
    } catch {
      guard appState.userDID == expectedUserDID else { return .ignoredAccountSwitch }
      logger.error("Failed to leave MLS conversation: \(error.localizedDescription)")
      return .failed(ChatFailureMessage.text(for: error, context: .leaveChat))
    }
  }

  /// Locally hides an MLS conversation for the current account on this device.
  /// Returns `true` if the deletion was applied for the active account.
  @discardableResult
  func deleteForMe(
    _ conversation: MLSConversationModel,
    targetDID: String,
    appState: AppState,
    coordinator: UnifiedChatCoordinator
  ) -> Bool {
    let convoID = conversation.conversationID
    guard appState.userDID == targetDID else {
      logger.warning("Account switched before deleteMLSConversationForMe confirmed; dropping mutation")
      return false
    }

    MLSDeletedForMe(accountDID: targetDID).hide(convoID)
    Task { await MLSImageCache.shared.purge(for: targetDID) }
    removeConversationLocally(convoID, appState: appState, from: coordinator)

    NotificationCenter.default.post(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": targetDID]
    )
    appState.updateMLSUnreadCount()
    return true
  }

  /// Toggles mute state for an MLS conversation and refreshes the list and unread badge.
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

  private static func conversation(
    _ base: MLSConversationModel,
    withMutedUntil mutedUntil: Date?
  ) -> MLSConversationModel {
    MLSConversationModel(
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
      avatarURL: base.avatarURL,
      avatarImageData: base.avatarImageData,
      createdAt: base.createdAt,
      updatedAt: base.updatedAt,
      lastMessageAt: base.lastMessageAt,
      lastMembershipChangeAt: base.lastMembershipChangeAt,
      unacknowledgedMemberChanges: base.unacknowledgedMemberChanges,
      unreadCount: base.unreadCount,
      isActive: base.isActive,
      needsRejoin: base.needsRejoin,
      needsReset: base.needsReset,
      isUnrecoverable: base.isUnrecoverable,
      rejoinRequestedAt: base.rejoinRequestedAt,
      lastRecoveryAttempt: base.lastRecoveryAttempt,
      consecutiveFailures: base.consecutiveFailures,
      isPlaceholder: base.isPlaceholder,
      requestState: base.requestState,
      mutedUntil: mutedUntil,
      pendingNewGroupId: base.pendingNewGroupId,
      pendingResetGeneration: base.pendingResetGeneration
    )
  }
}
