import CatbirdMLSCore
import Foundation
import Observation
import OSLog

/// Shared `@MainActor @Observable` controller that owns MLS conversation list loading,
/// summary caching, coalesced refreshes, profile enrichment, polling, Spaces notice
/// dismissal, and conversation actions for both iOS (`ChatTabView`) and macOS
/// (`MacOSChatContentView` / `MacOSChatSidebar`).
@MainActor
@Observable
final class MLSConversationListController {
  // MARK: - Types

  struct ConversationBatch: Sendable {
    let conversations: [MLSConversationModel]
    let rawUpdatedAtMsByConvoID: [String: Int64]
    let rawLastSeqByConvoID: [String: Int64]
    let invalidatedConversationID: String?

    init(
      conversations: [MLSConversationModel],
      rawUpdatedAtMsByConvoID: [String: Int64] = [:],
      rawLastSeqByConvoID: [String: Int64] = [:],
      invalidatedConversationID: String? = nil
    ) {
      self.conversations = conversations
      self.rawUpdatedAtMsByConvoID = rawUpdatedAtMsByConvoID
      self.rawLastSeqByConvoID = rawLastSeqByConvoID
      self.invalidatedConversationID = invalidatedConversationID
    }
  }

  @MainActor
  struct Dependencies {
    var currentUserDID: @MainActor () -> String
    var isMLSRuntimeAllowed: @MainActor () -> Bool
    var needsMLSInitialization: @MainActor () -> Bool
    var initializeMLS: @MainActor () async throws -> Void
    var reloadMLSConversations: @MainActor () async -> Void
    var reloadMLSConversationsIfStale: @MainActor (Duration) async -> Void
    var updateMLSUnreadCount: @MainActor () -> Void
    var notifyConversationListChanged: @MainActor () -> Void
    var observeConversationListChanges: @MainActor (@MainActor (AsyncStream<Void>) async -> Void) async -> Void
    var fetchConversations: @MainActor (_ userDID: String, _ limit: UInt32) async throws -> ConversationBatch?
    var listMessages: @MainActor (_ conversationID: String, _ beforeSeq: Int64?, _ limit: UInt32) async throws -> [MLSMessageRow]
    var listMembers: @MainActor (_ conversationID: String) async throws -> [String]
    var fetchLatestSequence: @MainActor (_ conversationID: String) async throws -> Int64?
    var markConversationRead: @MainActor (_ conversationID: String, _ readThroughSeq: Int64) async throws -> Void
    var leaveConversation: @MainActor (_ conversationID: String) async throws -> String?
    var purgeImageCache: @MainActor (_ accountDID: String) async -> Void
    var listIdentityRecords: @MainActor () async -> [MLSConversationIdentityBoundary.Record]?
    var getCachedProfiles: @MainActor (_ dids: [String]) async -> [String: MLSProfileEnricher.ProfileData]
    var didsNeedingRefresh: @MainActor (_ dids: [String]) async -> [String]
    var ensureProfiles: @MainActor (_ dids: [String], _ userDID: String) async -> [String: MLSProfileEnricher.ProfileData]
    var muteDefaults: UserDefaults
    var spacesNoticeDefaults: UserDefaults
    var notificationCenter: NotificationCenter
    var pollingInterval: Duration

    static func live(appState: AppState) -> Dependencies {
      Dependencies(
        currentUserDID: { appState.userDID },
        isMLSRuntimeAllowed: { appState.isMLSRuntimeAllowed },
        needsMLSInitialization: {
          appState.spacesEligibility == nil
            || appState.mlsCoordinator == nil
            || (appState.spacesEligibility?.eligible == true
              && !ExperimentalSettings.shared.hasRecordedMLSEnrollment(for: appState.userDID))
        },
        initializeMLS: {
          try await appState.initializeMLS()
        },
        reloadMLSConversations: {
          await appState.reloadMLSConversations()
        },
        reloadMLSConversationsIfStale: { minimumInterval in
          await appState.reloadMLSConversationsIfStale(minimumInterval: minimumInterval)
        },
        updateMLSUnreadCount: {
          appState.updateMLSUnreadCount()
        },
        notifyConversationListChanged: {
          appState.stateInvalidationBus.notify(.mlsConversationListChanged)
        },
        observeConversationListChanges: { observe in
          await appState.stateInvalidationBus.withMLSConversationListChanges(observe)
        },
        fetchConversations: { userDID, limit in
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
            return nil
          }
          let rows = try await mlsCoordinator.listConversations(limit: limit)
          var rawUpdatedAtMsByConvoID: [String: Int64] = [:]
          rawUpdatedAtMsByConvoID.reserveCapacity(rows.count)
          var rawLastSeqByConvoID: [String: Int64] = [:]
          rawLastSeqByConvoID.reserveCapacity(rows.count)

          let models: [MLSConversationModel] = rows.map { row in
            rawUpdatedAtMsByConvoID[row.conversationId] = row.updatedAtMs
            rawLastSeqByConvoID[row.conversationId] = row.lastSeq
            return MLSConversationModel(row: row, currentUserDID: userDID)
          }

          var invalidatedID: String?
          if let lastEvent = mlsCoordinator.lastChangeEvent {
            switch lastEvent {
            case .messagesUpdated(let changedID), .groupMetadataUpdated(let changedID):
              invalidatedID = changedID
            default:
              break
            }
          }

          return ConversationBatch(
            conversations: models,
            rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
            rawLastSeqByConvoID: rawLastSeqByConvoID,
            invalidatedConversationID: invalidatedID
          )
        },
        listMessages: { conversationID, beforeSeq, limit in
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return [] }
          return try await mlsCoordinator.listMessages(
            conversationId: conversationID,
            beforeSeq: beforeSeq,
            limit: limit
          )
        },
        listMembers: { conversationID in
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return [] }
          return try await mlsCoordinator.listMembers(conversationId: conversationID)
        },
        fetchLatestSequence: { conversationID in
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return nil }
          var targetSeq: Int64 = 0
          if let row = try await mlsCoordinator.listConversations(limit: 200)
            .first(where: { $0.conversationId == conversationID }) {
            targetSeq = row.lastSeq
          }
          if targetSeq <= 0,
             let latest = try? await mlsCoordinator.listMessages(
               conversationId: conversationID,
               beforeSeq: nil,
               limit: 1
             ).first {
            targetSeq = latest.seq
          }
          return targetSeq > 0 ? targetSeq : nil
        },
        markConversationRead: { conversationID, readThroughSeq in
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return }
          try await mlsCoordinator.markConversationRead(conversationId: conversationID, readThroughSeq: readThroughSeq)
          try await mlsCoordinator.acknowledgeEntriesUpTo(conversationId: conversationID, upToSeq: readThroughSeq)
          _ = try? await mlsCoordinator.advanceReadState(conversationId: conversationID, candidateSeq: UInt64(readThroughSeq))
        },
        leaveConversation: { conversationID in
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return nil }
          _ = try await mlsCoordinator.leaveConversation(conversationId: conversationID)
          return mlsCoordinator.accountDid
        },
        purgeImageCache: { accountDID in
          await MLSImageCache.shared.purge(for: accountDID)
        },
        listIdentityRecords: {
          guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator(),
                let rows = try? await mlsCoordinator.listConversations(limit: 100) else {
            return nil
          }
          return rows.map {
            MLSConversationIdentityBoundary.Record(
              conversationID: $0.conversationId,
              groupID: $0.groupId.hexEncodedString()
            )
          }
        },
        getCachedProfiles: { dids in
          await appState.mlsProfileEnricher.getCachedProfiles(for: dids)
        },
        didsNeedingRefresh: { dids in
          await appState.mlsProfileEnricher.didsNeedingRefresh(dids)
        },
        ensureProfiles: { dids, userDID in
          guard let client = appState.atProtoClient else { return [:] }
          return await appState.mlsProfileEnricher.ensureProfiles(
            for: dids,
            using: client,
            currentUserDID: userDID
          )
        },
        muteDefaults: MLSConversationMuteStore.defaults,
        spacesNoticeDefaults: .standard,
        notificationCenter: .default,
        pollingInterval: .seconds(120)
      )
    }
  }

  // MARK: - Observable State

  private(set) var mlsState: MLSConversationListState = .init() {
    didSet {
      guard mlsState != oldValue else { return }
      onStateChange?(mlsState)
    }
  }

  private(set) var dismissedSpacesNoticeKey: String?

  // MARK: - Non-Observed Internals

  @ObservationIgnored private let summaryCache = MLSConversationSummaryCache()
  @ObservationIgnored private var inFlightMLSListTask: Task<Void, Never>?
  @ObservationIgnored private var needsTrailingMLSListLoad = false
  @ObservationIgnored private var mlsPollingTask: Task<Void, Never>?
  @ObservationIgnored private(set) var accountDID: String?
  @ObservationIgnored private var dependencies: Dependencies?
  @ObservationIgnored private weak var attachedAppState: AppState?
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "MLSConversationList")

  /// Single observation sink for feeding `mlsState` into `UnifiedChatCoordinator.mlsState`.
  @ObservationIgnored var onStateChange: (@MainActor (MLSConversationListState) -> Void)?

  /// Invoked after a successful list load with the canonical MLS conversation IDs.
  @ObservationIgnored var onCanonicalIDsLoaded: (@MainActor (Set<String>) -> Void)?

  // MARK: - Initialization

  init() {}

  init(dependencies: Dependencies) {
    self.dependencies = dependencies
  }

  /// Attaches live `AppState` dependencies. Safe to call repeatedly across view appearances.
  func attach(appState: AppState) {
    if attachedAppState !== appState || dependencies == nil {
      attachedAppState = appState
      dependencies = .live(appState: appState)
    }
  }

  // MARK: - Lifecycle & Account Switching

  /// Starts MLS list loading, polling, and on-demand MLS initialization when the chat view appears.
  func handleAppear() {
    guard let dependencies else { return }
    resetForAccountIfNeeded()
    guard dependencies.isMLSRuntimeAllowed() else { return }

    let needsMLSInit = dependencies.needsMLSInitialization()
    Task { @MainActor [weak self] in
      await self?.loadConversations()
    }
    startPolling()

    if needsMLSInit {
      Task { @MainActor [weak self] in
        guard let self, let deps = self.dependencies else { return }
        do {
          try await deps.initializeMLS()
        } catch {
          self.logger.error("MLS init failed on chat appear: \(error.localizedDescription)")
        }
      }
    }
  }

  /// Stops MLS background polling when the chat view disappears.
  func handleDisappear() {
    stopPolling()
  }

  /// Resets cached state and cancels in-flight work if the signed-in account changed.
  func resetForAccountIfNeeded() {
    guard let dependencies else { return }
    let currentUserDID = dependencies.currentUserDID()
    guard accountDID != currentUserDID else { return }
    resetForAccount(currentUserDID)
  }

  /// Unconditionally resets controller state for a newly active account DID.
  func resetForAccount(_ newUserDID: String) {
    stopPolling()
    inFlightMLSListTask?.cancel()
    inFlightMLSListTask = nil
    needsTrailingMLSListLoad = false
    accountDID = newUserDID
    summaryCache.resetIfNeeded(for: newUserDID)
    mlsState = .init()
  }

  /// Performs an explicit remote MLS sync followed by a coalesced local list reload.
  func refresh() async {
    guard let dependencies, dependencies.isMLSRuntimeAllowed() else { return }
    await dependencies.reloadMLSConversations()
    await loadConversations()
  }

  // MARK: - MLS Data Loading

  func loadConversations() async {
    if let existingTask = inFlightMLSListTask {
      needsTrailingMLSListLoad = true
      await existingTask.value
      return
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      repeat {
        self.needsTrailingMLSListLoad = false
        await self.performLoadConversations()
      } while self.needsTrailingMLSListLoad && !Task.isCancelled
    }
    inFlightMLSListTask = task
    await task.value
    if inFlightMLSListTask == task {
      inFlightMLSListTask = nil
    }
  }

  private func performLoadConversations() async {
    guard let dependencies else { return }
    resetForAccountIfNeeded()

    guard dependencies.isMLSRuntimeAllowed() else {
      return
    }

    let userDID = dependencies.currentUserDID()
    do {
      guard let batch = try await dependencies.fetchConversations(userDID, 100) else {
        guard dependencies.currentUserDID() == userDID, accountDID == userDID else { return }
        var idleState = mlsState
        idleState.isLoading = false
        mlsState = idleState
        return
      }

      let muteDefaults = dependencies.muteDefaults
      let deletedForMe = MLSDeletedForMe(accountDID: userDID, defaults: muteDefaults)

      let loadedConversations: [MLSConversationModel] = batch.conversations.map { base in
        let mutedUntil = MLSConversationMuteStore.mutedUntil(
          accountDID: userDID,
          conversationID: base.conversationID,
          in: muteDefaults
        )
        return Self.conversation(base, withMutedUntil: mutedUntil)
      }

      let identityRecords = loadedConversations.map {
        MLSConversationIdentityBoundary.Record(
          conversationID: $0.conversationID,
          groupID: $0.groupID.hexEncodedString()
        )
      }
      guard let canonicalRecords = try? MLSConversationIdentityBoundary.canonicalize(identityRecords) else {
        logger.warning("Refusing live MLS conversations with ambiguous identity rows")
        return
      }
      let canonicalIDs = Set(canonicalRecords.map(\.conversationID))

      for conversation in loadedConversations where !canonicalIDs.contains(conversation.conversationID) {
        let reason = !MLSConversationIdentityBoundary.isCanonicalStableID(conversation.conversationID)
          ? "non-canonical conversation ID"
          : "unresolved or ambiguous identity mapping"
        logger.warning(
          "Excluding non-canonical MLS conversation row from live list: conversationID=\(conversation.conversationID, privacy: .public), groupID=\(conversation.groupID.hexEncodedString(), privacy: .public), reason=\(reason, privacy: .public)"
        )
      }

      guard dependencies.currentUserDID() == userDID, accountDID == userDID else {
        logger.debug("Discarding MLS list load before hydration for stale account \(userDID)")
        return
      }

      let acceptedConversations = loadedConversations.filter {
        canonicalIDs.contains($0.conversationID) && $0.requestState != .pendingInbound
      }

      if let changedID = batch.invalidatedConversationID {
        summaryCache.invalidate(conversationID: changedID)
      }

      let hydrated = await summaryCache.hydrate(
        acceptedConversations: acceptedConversations,
        rawUpdatedAtMsByConvoID: batch.rawUpdatedAtMsByConvoID,
        rawLastSeqByConvoID: batch.rawLastSeqByConvoID,
        userDID: userDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, beforeSeq, limit in
          try await dependencies.listMessages(convoID, beforeSeq, limit)
        },
        listMembers: { convoID in
          try await dependencies.listMembers(convoID)
        }
      )

      guard !Task.isCancelled, accountDID == userDID, dependencies.currentUserDID() == userDID else {
        logger.debug("Discarding MLS list load for stale account \(userDID)")
        return
      }

      var allDIDs = Set<String>()
      for (_, members) in hydrated.membersByConvoID {
        for member in members { allDIDs.insert(member.did) }
      }
      let cachedProfiles = await dependencies.getCachedProfiles(Array(allDIDs))
      // Cached names go stale when someone renames on Bluesky, so refetch old entries too.
      let staleDIDs = await dependencies.didsNeedingRefresh(Array(allDIDs))

      guard !Task.isCancelled, accountDID == userDID, dependencies.currentUserDID() == userDID else {
        logger.debug("Discarding MLS list load after profile cache lookup for stale account \(userDID)")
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

      // Single state assignment to avoid flicker
      var newState = MLSConversationListState()
      newState.conversations = hydrated.conversations
      newState.participants = participants
      newState.unreadCounts = hydrated.unreadCounts
      newState.lastMessages = hydrated.lastMessages
      newState.latestActivity = hydrated.latestActivity
      newState.isLoading = false
      mlsState = newState
      onCanonicalIDsLoaded?(canonicalIDs)

      // Background: enrich any uncached/stale profiles from network
      if needsNetworkEnrichment {
        let membersSnapshot = hydrated.membersByConvoID
        Task { @MainActor [weak self] in
          await self?.enrichMLSParticipantsFromNetwork(
            membersByConvoID: membersSnapshot,
            userDID: userDID
          )
        }
      }
    } catch {
      logger.error("Failed to load MLS conversations: \(error)")
    }
  }

  private func enrichMLSParticipantsFromNetwork(
    membersByConvoID: [String: [MLSMemberModel]],
    userDID: String
  ) async {
    guard let dependencies, accountDID == userDID, dependencies.currentUserDID() == userDID else { return }

    var allDIDs = Set<String>()
    for (_, members) in membersByConvoID {
      for member in members { allDIDs.insert(member.did) }
    }
    guard !allDIDs.isEmpty else { return }

    let profilesByDID = await dependencies.ensureProfiles(Array(allDIDs), userDID)
    guard !profilesByDID.isEmpty else { return }
    guard accountDID == userDID, dependencies.currentUserDID() == userDID else { return }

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

    let existingParticipants = mlsState.participants
    let changed = enrichedParticipants.contains { key, val in
      guard let existing = existingParticipants[key] else { return true }
      return existing != val
    }
    if changed {
      var updatedState = mlsState
      updatedState.participants = enrichedParticipants
      mlsState = updatedState
    }
  }

  // MARK: - MLS Polling

  func startPolling() {
    mlsPollingTask?.cancel()
    guard let dependencies else { return }
    let interval = dependencies.pollingInterval
    mlsPollingTask = Task { @MainActor [weak self] in
      guard let self, let deps = self.dependencies else { return }
      await deps.observeConversationListChanges { changes in
        // Run event-driven refresh and slow fallback poll concurrently
        await withTaskGroup(of: Void.self) { group in
          group.addTask { @MainActor [weak self] in
            for await _ in changes {
              guard !Task.isCancelled else { break }
              await self?.loadConversations()
            }
          }
          group.addTask { @MainActor [weak self] in
            while !Task.isCancelled {
              try? await Task.sleep(for: interval)
              guard !Task.isCancelled else { break }
              await self?.reloadIfStaleAndLoad(minimumInterval: interval)
            }
          }
        }
      }
    }
  }

  func stopPolling() {
    mlsPollingTask?.cancel()
    mlsPollingTask = nil
  }

  private func reloadIfStaleAndLoad(minimumInterval: Duration) async {
    guard let dependencies, dependencies.isMLSRuntimeAllowed() else { return }
    await dependencies.reloadMLSConversationsIfStale(minimumInterval)
    await loadConversations()
  }

  // MARK: - Routing

  func canonicalMLSRoute(for requestedID: String) async -> String? {
    if MLSConversationIdentityBoundary.isCanonicalStableID(requestedID) {
      return requestedID
    }
    guard let dependencies,
          let records = await dependencies.listIdentityRecords() else {
      return nil
    }
    return try? MLSConversationIdentityBoundary.resolve(requestedID, in: records)
  }

  // MARK: - Conversation Actions

  func markAsRead(_ conversation: MLSConversationModel) async {
    guard let dependencies else { return }
    let convoID = conversation.conversationID
    let expectedUserDID = dependencies.currentUserDID()
    do {
      guard let targetSeq = try await dependencies.fetchLatestSequence(convoID), targetSeq > 0 else {
        return
      }
      try await dependencies.markConversationRead(convoID, targetSeq)
      guard dependencies.currentUserDID() == expectedUserDID else { return }
      dependencies.updateMLSUnreadCount()
      dependencies.notifyConversationListChanged()
      await loadConversations()
    } catch {
      logger.error("Failed to mark MLS conversation read: \(error.localizedDescription)")
    }
  }

  func toggleMute(_ conversation: MLSConversationModel) async {
    guard let dependencies else { return }
    let userDID = dependencies.currentUserDID()
    MLSConversationMuteStore.setMuted(
      until: conversation.isMuted ? nil : .distantFuture,
      accountDID: userDID,
      conversationID: conversation.conversationID,
      in: dependencies.muteDefaults
    )
    dependencies.updateMLSUnreadCount()
    dependencies.notifyConversationListChanged()
    await loadConversations()
  }

  @discardableResult
  func leave(_ conversation: MLSConversationModel) async -> Bool {
    guard let dependencies else { return false }
    let convoID = conversation.conversationID
    let expectedUserDID = dependencies.currentUserDID()
    do {
      guard let leftAccountDID = try await dependencies.leaveConversation(convoID) else {
        return false
      }
      await dependencies.purgeImageCache(leftAccountDID)
      guard dependencies.currentUserDID() == expectedUserDID else { return false }

      summaryCache.invalidate(conversationID: convoID)
      removeConversationFromState(convoID)
      dependencies.notificationCenter.post(
        name: Notification.Name("MLSConversationLeft"),
        object: convoID
      )
      dependencies.updateMLSUnreadCount()
      return true
    } catch {
      logger.error("Failed to leave MLS conversation: \(error.localizedDescription)")
      return false
    }
  }

  @discardableResult
  func deleteForMe(_ conversation: MLSConversationModel, targetDID: String) -> Bool {
    guard let dependencies else { return false }
    let convoID = conversation.conversationID
    guard dependencies.currentUserDID() == targetDID else {
      logger.warning("Account switched before deleteForMe confirmed; dropping mutation")
      return false
    }
    MLSDeletedForMe(accountDID: targetDID, defaults: dependencies.muteDefaults).hide(convoID)
    Task { @MainActor [weak self] in
      await self?.dependencies?.purgeImageCache(targetDID)
    }
    summaryCache.invalidate(conversationID: convoID)
    removeConversationFromState(convoID)

    dependencies.notificationCenter.post(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": targetDID]
    )
    dependencies.updateMLSUnreadCount()
    return true
  }

  /// Handles `MLSConversationDeleted` notifications posted from detail/info views or this controller.
  /// Returns the deleted conversation ID if it applied to the current account.
  @discardableResult
  func handleConversationDeletedNotification(_ note: Notification) -> String? {
    guard let convoID = note.object as? String else { return nil }
    let activeUserDID = dependencies?.currentUserDID() ?? accountDID
    if let noteDID = note.userInfo?["userDID"] as? String,
       let activeUserDID,
       noteDID != activeUserDID {
      return nil
    }
    summaryCache.invalidate(conversationID: convoID)
    removeConversationFromState(convoID)
    return convoID
  }

  // MARK: - Spaces Notice Dismissal

  func spacesNoticeKey(for eligibility: SpacesEligibilityStatus, accountDID explicitDID: String? = nil) -> String {
    let reason: String
    switch eligibility.reason {
    case .pdsDoesNotSupportSpaces: reason = "unsupportedPDS"
    case .missingOAuthScopes: reason = "missingScopes"
    case .available: reason = "available"
    }
    let userDID = explicitDID ?? dependencies?.currentUserDID() ?? accountDID ?? ""
    return "mls.spacesNoticeDismissed.\(userDID.lowercased()).\(reason)"
  }

  func isSpacesNoticeDismissed(for eligibility: SpacesEligibilityStatus, accountDID explicitDID: String? = nil) -> Bool {
    let key = spacesNoticeKey(for: eligibility, accountDID: explicitDID)
    let defaults = dependencies?.spacesNoticeDefaults ?? .standard
    return dismissedSpacesNoticeKey == key || defaults.bool(forKey: key)
  }

  func dismissSpacesNotice(for eligibility: SpacesEligibilityStatus, accountDID explicitDID: String? = nil) {
    let key = spacesNoticeKey(for: eligibility, accountDID: explicitDID)
    dismissedSpacesNoticeKey = key
    let defaults = dependencies?.spacesNoticeDefaults ?? .standard
    defaults.set(true, forKey: key)
  }

  // MARK: - Helpers

  private func removeConversationFromState(_ convoID: String) {
    var updatedState = mlsState
    updatedState.conversations.removeAll { $0.conversationID == convoID }
    updatedState.participants.removeValue(forKey: convoID)
    updatedState.unreadCounts.removeValue(forKey: convoID)
    updatedState.lastMessages.removeValue(forKey: convoID)
    updatedState.latestActivity.removeValue(forKey: convoID)
    updatedState.memberChanges.removeValue(forKey: convoID)
    mlsState = updatedState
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
