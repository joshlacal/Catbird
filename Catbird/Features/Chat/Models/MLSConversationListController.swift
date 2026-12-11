import CatbirdMLSCore
import Foundation
import Observation
import OSLog
import Petrel

/// Shared `@MainActor @Observable` controller for MLS conversation list loading,
/// canonicalization, profile enrichment, polling, Spaces notice dismissal, and
/// conversation actions across iOS (`ChatTabView`) and macOS (`MacOSChatContentView`
/// and `MacOSChatSidebar`).
@MainActor
@Observable
final class MLSConversationListController {

  // MARK: - Supporting Types

  struct RawConversationItem: Sendable {
    let model: MLSConversationModel
    let updatedAtMs: Int64
    let lastSeq: Int64

    init(row: MLSConversationRow, currentUserDID: String) {
      self.model = MLSConversationModel(row: row, currentUserDID: currentUserDID)
      self.updatedAtMs = row.updatedAtMs
      self.lastSeq = row.lastSeq
    }

    init(model: MLSConversationModel, updatedAtMs: Int64? = nil, lastSeq: Int64 = 0) {
      self.model = model
      self.updatedAtMs = updatedAtMs ?? Int64((model.updatedAt.timeIntervalSince1970 * 1_000.0).rounded())
      self.lastSeq = lastSeq
    }
  }

  struct CoordinatorHandle {
    let accountDid: String
    let lastChangeEvent: PlatformChangeEvent?
    let listConversations: @MainActor (UInt32) async throws -> [RawConversationItem]
    let listMessages: @MainActor (String, Int64?, UInt32) async throws -> [MLSMessageRow]
    let listMembers: @MainActor (String) async throws -> [String]
    let markConversationRead: @MainActor (String, Int64) async throws -> Void
    let acknowledgeEntriesUpTo: @MainActor (String, Int64) async throws -> Void
    let advanceReadState: @MainActor (String, UInt64) async throws -> Void
    let leaveConversation: @MainActor (String) async throws -> Void

    @MainActor
    static func live(_ coordinator: MLSClientCoordinator, userDID: String) -> CoordinatorHandle {
      CoordinatorHandle(
        accountDid: coordinator.accountDid,
        lastChangeEvent: coordinator.lastChangeEvent,
        listConversations: { limit in
          let rows = try await coordinator.listConversations(limit: limit)
          return rows.map { RawConversationItem(row: $0, currentUserDID: userDID) }
        },
        listMessages: { convoID, beforeSeq, limit in
          try await coordinator.listMessages(
            conversationId: convoID,
            beforeSeq: beforeSeq,
            limit: limit
          )
        },
        listMembers: { convoID in
          try await coordinator.listMembers(conversationId: convoID)
        },
        markConversationRead: { convoID, readThroughSeq in
          _ = try await coordinator.markConversationRead(
            conversationId: convoID,
            readThroughSeq: readThroughSeq
          )
        },
        acknowledgeEntriesUpTo: { convoID, upToSeq in
          try await coordinator.acknowledgeEntriesUpTo(
            conversationId: convoID,
            upToSeq: upToSeq
          )
        },
        advanceReadState: { convoID, candidateSeq in
          _ = try await coordinator.advanceReadState(
            conversationId: convoID,
            candidateSeq: candidateSeq
          )
        },
        leaveConversation: { convoID in
          _ = try await coordinator.leaveConversation(conversationId: convoID)
        }
      )
    }
  }

  struct Dependencies {
    let currentUserDID: @MainActor () -> String
    let isMLSRuntimeAllowed: @MainActor () -> Bool
    let spacesEligibility: @MainActor () -> SpacesEligibilityStatus?
    let hasMLSCoordinator: @MainActor () -> Bool
    let hasRecordedMLSEnrollment: @MainActor (String) -> Bool
    let initializeMLS: @MainActor () async throws -> Void
    let reloadMLSConversationsIfStale: @MainActor (Duration) async -> Void
    let updateMLSUnreadCount: @MainActor () -> Void
    let openCoordinator: @MainActor (String) async -> CoordinatorHandle?
    let withMLSConversationListChanges: @MainActor (@MainActor (AsyncStream<Void>) async -> Void) async -> Void
    let getCachedProfiles: @MainActor ([String]) async -> [String: MLSProfileEnricher.ProfileData]
    let didsNeedingRefresh: @MainActor ([String]) async -> [String]
    let ensureProfiles: @MainActor ([String], String) async -> [String: MLSProfileEnricher.ProfileData]
    let purgeImageCache: @MainActor (String) async -> Void
    let mlsDefaults: UserDefaults
    let spacesNoticeDefaults: UserDefaults
    let notificationCenter: NotificationCenter
    let fallbackPollInterval: Duration

    @MainActor
    static func live(appState: AppState) -> Dependencies {
      Dependencies(
        currentUserDID: { appState.userDID },
        isMLSRuntimeAllowed: { appState.isMLSRuntimeAllowed },
        spacesEligibility: { appState.spacesEligibility },
        hasMLSCoordinator: { appState.mlsCoordinator != nil },
        hasRecordedMLSEnrollment: { did in
          ExperimentalSettings.shared.hasRecordedMLSEnrollment(for: did)
        },
        initializeMLS: {
          try await appState.initializeMLS()
        },
        reloadMLSConversationsIfStale: { minimumInterval in
          await appState.reloadMLSConversationsIfStale(minimumInterval: minimumInterval)
        },
        updateMLSUnreadCount: {
          appState.updateMLSUnreadCount()
        },
        openCoordinator: { userDID in
          guard let coordinator = await appState.getOrOpenMLSCoordinator() else { return nil }
          return CoordinatorHandle.live(coordinator, userDID: userDID)
        },
        withMLSConversationListChanges: { observe in
          await appState.stateInvalidationBus.withMLSConversationListChanges(observe)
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
        purgeImageCache: { did in
          await MLSImageCache.shared.purge(for: did)
        },
        mlsDefaults: MLSConversationMuteStore.defaults,
        spacesNoticeDefaults: .standard,
        notificationCenter: .default,
        fallbackPollInterval: .seconds(120)
      )
    }
  }

  // MARK: - Observable State

  private(set) var mlsState: MLSConversationListState = .init()
  private(set) var mlsEnabled: Bool = false
  private(set) var lastCanonicalIDs: Set<String> = []
  private(set) var hasLoadedMLSList: Bool = false
  private(set) var dismissedSpacesNoticeKey: String?

  // MARK: - Internal State

  @ObservationIgnored private var summaryCache = MLSConversationSummaryCache()
  @ObservationIgnored private var inFlightListTask: Task<Void, Never>?
  @ObservationIgnored private var needsTrailingListLoad = false
  @ObservationIgnored private var pollingTask: Task<Void, Never>?
  @ObservationIgnored private var enrichmentTask: Task<Void, Never>?
  @ObservationIgnored private var initTask: Task<Void, Never>?
  @ObservationIgnored private var accountDID: String?
  @ObservationIgnored private var loadGeneration = UUID()
  @ObservationIgnored private var dependencies: Dependencies?
  @ObservationIgnored private weak var attachedAppState: AppState?
  @ObservationIgnored private let logger = Logger(
    subsystem: "blue.catbird",
    category: "MLSConversationListController"
  )

  // MARK: - Initialization

  init() {}

  init(appState: AppState) {
    attach(to: appState)
  }

  init(dependencies: Dependencies) {
    self.dependencies = dependencies
    self.accountDID = dependencies.currentUserDID()
    self.mlsEnabled = dependencies.isMLSRuntimeAllowed()
  }

  func attach(to appState: AppState) {
    guard attachedAppState !== appState else { return }
    attachedAppState = appState
    dependencies = .live(appState: appState)
    resetForCurrentAccountIfNeeded()
  }

  // MARK: - Lifecycle & Polling

  func onAppear() {
    guard let deps = dependencies else { return }
    resetForCurrentAccountIfNeeded()

    let enabled = deps.isMLSRuntimeAllowed()
    mlsEnabled = enabled
    guard enabled else { return }

    let currentUserDID = deps.currentUserDID()
    let eligibility = deps.spacesEligibility()
    let needsMLSInit = eligibility == nil
      || !deps.hasMLSCoordinator()
      || (eligibility?.eligible == true && !deps.hasRecordedMLSEnrollment(currentUserDID))

    Task { @MainActor [weak self] in
      await self?.loadConversations()
    }
    startPolling()

    if needsMLSInit {
      initTask?.cancel()
      let generation = loadGeneration
      initTask = Task { @MainActor [weak self] in
        guard let self, let deps = self.dependencies else { return }
        do {
          try await deps.initializeMLS()
        } catch is CancellationError {
        } catch {
          guard self.loadGeneration == generation, deps.currentUserDID() == currentUserDID else { return }
          self.logger.error("MLS init failed on appear: \(error.localizedDescription)")
        }
      }
    }
  }

  func onDisappear() {
    stopPolling()
  }

  func startPolling() {
    guard let deps = dependencies else { return }
    pollingTask?.cancel()
    let pollInterval = deps.fallbackPollInterval
    let withChanges = deps.withMLSConversationListChanges
    let reloadIfStale = deps.reloadMLSConversationsIfStale
    pollingTask = Task { @MainActor [weak self] in
      guard let self else { return }
      await withChanges { changes in
        await withTaskGroup(of: Void.self) { group in
          group.addTask { [weak self] in
            for await _ in changes {
              guard !Task.isCancelled else { break }
              await self?.loadConversations()
            }
          }
          group.addTask { [weak self] in
            while !Task.isCancelled {
              try? await Task.sleep(for: pollInterval)
              guard !Task.isCancelled else { break }
              await reloadIfStale(pollInterval)
              guard !Task.isCancelled else { break }
              await self?.loadConversations()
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

  @discardableResult
  func resetForCurrentAccountIfNeeded() -> Bool {
    guard let deps = dependencies else { return false }
    let currentUserDID = deps.currentUserDID()
    guard accountDID != currentUserDID else { return false }

    resetState(for: currentUserDID, isEnabled: deps.isMLSRuntimeAllowed())
    return true
  }

  func resetForAccountSwitch() {
    guard let deps = dependencies else { return }
    resetState(for: deps.currentUserDID(), isEnabled: deps.isMLSRuntimeAllowed())
  }

  private func resetState(for newUserDID: String, isEnabled: Bool) {
    loadGeneration = UUID()
    inFlightListTask?.cancel()
    inFlightListTask = nil
    needsTrailingListLoad = false
    pollingTask?.cancel()
    pollingTask = nil
    enrichmentTask?.cancel()
    enrichmentTask = nil
    initTask?.cancel()
    initTask = nil

    accountDID = newUserDID
    summaryCache.resetIfNeeded(for: newUserDID)
    mlsState = .init()
    lastCanonicalIDs = []
    hasLoadedMLSList = false
    mlsEnabled = isEnabled
  }

  // MARK: - MLS Data Loading

  func loadConversations() async {
    guard dependencies != nil else { return }
    resetForCurrentAccountIfNeeded()

    if let existingTask = inFlightListTask {
      needsTrailingListLoad = true
      await existingTask.value
      return
    }

    let generation = loadGeneration
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      repeat {
        self.needsTrailingListLoad = false
        await self.performLoadConversations(generation: generation)
      } while self.needsTrailingListLoad && !Task.isCancelled && self.loadGeneration == generation
    }
    inFlightListTask = task
    await task.value
    if loadGeneration == generation {
      inFlightListTask = nil
    }
  }

  private func performLoadConversations(generation: UUID) async {
    guard let deps = dependencies else { return }
    resetForCurrentAccountIfNeeded()
    guard !Task.isCancelled, loadGeneration == generation else { return }

    guard deps.isMLSRuntimeAllowed() else {
      mlsEnabled = false
      if !mlsState.conversations.isEmpty || mlsState.isLoading {
        mlsState = .init()
      }
      lastCanonicalIDs = []
      return
    }
    mlsEnabled = true

    let userDID = deps.currentUserDID()
    guard let mlsCoordinator = await deps.openCoordinator(userDID) else {
      guard !Task.isCancelled, loadGeneration == generation, deps.currentUserDID() == userDID else { return }
      var idleState = mlsState
      idleState.isLoading = false
      mlsState = idleState
      return
    }

    guard !Task.isCancelled, loadGeneration == generation, deps.currentUserDID() == userDID else {
      logger.debug("Discarding MLS list load before listing for stale account \(userDID)")
      return
    }

    do {
      let rawItems = try await mlsCoordinator.listConversations(100)
      guard !Task.isCancelled, loadGeneration == generation, deps.currentUserDID() == userDID else {
        logger.debug("Discarding MLS list load after listing for stale account \(userDID)")
        return
      }

      let deletedForMe = MLSDeletedForMe(accountDID: userDID, defaults: deps.mlsDefaults)

      var rawUpdatedAtMsByConvoID: [String: Int64] = [:]
      rawUpdatedAtMsByConvoID.reserveCapacity(rawItems.count)
      var rawLastSeqByConvoID: [String: Int64] = [:]
      rawLastSeqByConvoID.reserveCapacity(rawItems.count)

      let loadedConversations: [MLSConversationModel] = rawItems.map { item in
        let base = item.model
        rawUpdatedAtMsByConvoID[base.conversationID] = item.updatedAtMs
        rawLastSeqByConvoID[base.conversationID] = item.lastSeq
        let mutedUntil = MLSConversationMuteStore.mutedUntil(
          accountDID: userDID,
          conversationID: base.conversationID,
          in: deps.mlsDefaults
        )
        return Self.applyingMute(mutedUntil, to: base)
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

      guard !Task.isCancelled, loadGeneration == generation, deps.currentUserDID() == userDID else {
        logger.debug("Discarding MLS list load before hydration for stale account \(userDID)")
        return
      }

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
        userDID: userDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, beforeSeq, limit in
          try await mlsCoordinator.listMessages(convoID, beforeSeq, limit)
        },
        listMembers: { convoID in
          try await mlsCoordinator.listMembers(convoID)
        }
      )

      guard !Task.isCancelled,
            loadGeneration == generation,
            deps.currentUserDID() == userDID,
            accountDID == userDID
      else {
        logger.debug("Discarding MLS list load for stale account \(userDID)")
        return
      }

      var allDIDs = Set<String>()
      for (_, members) in hydrated.membersByConvoID {
        for member in members { allDIDs.insert(member.did) }
      }
      let cachedProfiles = await deps.getCachedProfiles(Array(allDIDs))
      // Cached names go stale when someone renames on Bluesky, so refetch old entries too.
      let staleDIDs = await deps.didsNeedingRefresh(Array(allDIDs))

      guard !Task.isCancelled,
            loadGeneration == generation,
            deps.currentUserDID() == userDID,
            accountDID == userDID
      else {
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
            handle: cachedProfile?.handle
              ?? member.handle
              ?? member.did.split(separator: ":").last.map(String.init)
              ?? member.did,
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
      lastCanonicalIDs = canonicalIDs
      hasLoadedMLSList = true
      mlsState = newState

      // Background: enrich any uncached/stale profiles from network
      if needsNetworkEnrichment {
        let membersSnapshot = hydrated.membersByConvoID
        enrichmentTask?.cancel()
        enrichmentTask = Task { @MainActor [weak self] in
          await self?.enrichParticipantsFromNetwork(
            membersByConvoID: membersSnapshot,
            userDID: userDID,
            generation: generation
          )
        }
      }
    } catch is CancellationError {
    } catch {
      logger.error("Failed to load MLS conversations: \(error)")
    }
  }

  private func enrichParticipantsFromNetwork(
    membersByConvoID: [String: [MLSMemberModel]],
    userDID: String,
    generation: UUID
  ) async {
    guard let deps = dependencies else { return }
    guard !Task.isCancelled,
          loadGeneration == generation,
          deps.currentUserDID() == userDID,
          accountDID == userDID
    else { return }

    var allDIDs = Set<String>()
    for (_, members) in membersByConvoID {
      for member in members { allDIDs.insert(member.did) }
    }

    let profilesByDID = await deps.ensureProfiles(Array(allDIDs), userDID)
    guard !profilesByDID.isEmpty else { return }
    guard !Task.isCancelled,
          loadGeneration == generation,
          deps.currentUserDID() == userDID,
          accountDID == userDID
    else { return }

    var enrichedParticipants: [String: [MLSParticipantViewModel]] = [:]
    for (convoID, members) in membersByConvoID {
      enrichedParticipants[convoID] = members.map { member in
        let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
        let profile = profilesByDID[canonicalDID] ?? profilesByDID[member.did]
        return MLSParticipantViewModel(
          id: member.did,
          handle: profile?.handle
            ?? member.handle
            ?? member.did.split(separator: ":").last.map(String.init)
            ?? member.did,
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

  // MARK: - Canonical Routing

  func canonicalMLSRoute(for requestedID: String) async -> String? {
    if MLSConversationIdentityBoundary.isCanonicalStableID(requestedID) {
      return requestedID
    }
    guard let deps = dependencies else { return nil }
    let userDID = deps.currentUserDID()
    guard let mlsCoordinator = await deps.openCoordinator(userDID),
          let rawItems = try? await mlsCoordinator.listConversations(100)
    else {
      return nil
    }
    let records = rawItems.map {
      MLSConversationIdentityBoundary.Record(
        conversationID: $0.model.conversationID,
        groupID: $0.model.groupID.hexEncodedString()
      )
    }
    return try? MLSConversationIdentityBoundary.resolve(requestedID, in: records)
  }

  // MARK: - Spaces Notice Dismissal

  func spacesNoticeKey(for eligibility: SpacesEligibilityStatus) -> String {
    let reason: String
    switch eligibility.reason {
    case .pdsDoesNotSupportSpaces: reason = "unsupportedPDS"
    case .missingOAuthScopes: reason = "missingScopes"
    case .available: reason = "available"
    }
    let userDID = dependencies?.currentUserDID() ?? accountDID ?? ""
    return "mls.spacesNoticeDismissed.\(userDID.lowercased()).\(reason)"
  }

  func isSpacesNoticeDismissed(for eligibility: SpacesEligibilityStatus) -> Bool {
    let key = spacesNoticeKey(for: eligibility)
    let defaults = dependencies?.spacesNoticeDefaults ?? .standard
    return dismissedSpacesNoticeKey == key || defaults.bool(forKey: key)
  }

  func dismissSpacesNotice(for eligibility: SpacesEligibilityStatus) {
    let key = spacesNoticeKey(for: eligibility)
    dismissedSpacesNoticeKey = key
    let defaults = dependencies?.spacesNoticeDefaults ?? .standard
    defaults.set(true, forKey: key)
  }

  // MARK: - MLS Actions

  func markAsRead(_ conversation: MLSConversationModel) async {
    guard let deps = dependencies else { return }
    let convoID = conversation.conversationID
    let expectedUserDID = deps.currentUserDID()

    guard let mlsCoordinator = await deps.openCoordinator(expectedUserDID) else { return }
    do {
      var targetSeq: Int64 = 0
      if let item = try await mlsCoordinator.listConversations(200)
        .first(where: { $0.model.conversationID == convoID })
      {
        targetSeq = item.lastSeq
      }
      if targetSeq <= 0,
         let latest = try? await mlsCoordinator.listMessages(convoID, nil, 1).first
      {
        targetSeq = latest.seq
      }
      guard targetSeq > 0 else { return }

      try await mlsCoordinator.markConversationRead(convoID, targetSeq)
      try await mlsCoordinator.acknowledgeEntriesUpTo(convoID, targetSeq)
      try? await mlsCoordinator.advanceReadState(convoID, UInt64(targetSeq))

      guard deps.currentUserDID() == expectedUserDID else { return }
      deps.updateMLSUnreadCount()
      await loadConversations()
    } catch {
      logger.error("Failed to mark MLS conversation read: \(error.localizedDescription)")
    }
  }

  func toggleMute(_ conversation: MLSConversationModel) async {
    guard let deps = dependencies else { return }
    let expectedUserDID = deps.currentUserDID()
    MLSConversationMuteStore.setMuted(
      until: conversation.isMuted ? nil : .distantFuture,
      accountDID: expectedUserDID,
      conversationID: conversation.conversationID,
      in: deps.mlsDefaults
    )
    deps.updateMLSUnreadCount()
    await loadConversations()
  }

  func leave(_ conversation: MLSConversationModel) async {
    guard let deps = dependencies else { return }
    let convoID = conversation.conversationID
    let expectedUserDID = deps.currentUserDID()

    guard let mlsCoordinator = await deps.openCoordinator(expectedUserDID) else { return }
    do {
      try await mlsCoordinator.leaveConversation(convoID)
      await deps.purgeImageCache(mlsCoordinator.accountDid)

      guard deps.currentUserDID() == expectedUserDID else {
        logger.debug("Account switched during leave; dropping UI mutation for \(convoID)")
        return
      }
      removeConversationLocally(convoID)
      lastCanonicalIDs.remove(convoID)
      deps.notificationCenter.post(
        name: Notification.Name("MLSConversationLeft"),
        object: convoID,
        userInfo: ["userDID": expectedUserDID]
      )
      deps.updateMLSUnreadCount()
    } catch {
      logger.error("Failed to leave MLS conversation: \(error.localizedDescription)")
    }
  }

  func deleteForMe(_ conversation: MLSConversationModel, targetDID: String) {
    guard let deps = dependencies else { return }
    let convoID = conversation.conversationID
    guard deps.currentUserDID() == targetDID else {
      logger.warning("Account switched before deleteForMe confirmed; dropping mutation")
      return
    }
    MLSDeletedForMe(accountDID: targetDID, defaults: deps.mlsDefaults).hide(convoID)
    let purgeImageCache = deps.purgeImageCache
    Task { @MainActor in
      await purgeImageCache(targetDID)
    }
    removeConversationLocally(convoID)
    deps.notificationCenter.post(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": targetDID]
    )
    deps.updateMLSUnreadCount()
  }

  @discardableResult
  func handleConversationDeletedNotification(_ note: Notification) -> String? {
    guard let convoID = note.object as? String else { return nil }
    if let noteDID = note.userInfo?["userDID"] as? String {
      let currentDID = dependencies?.currentUserDID() ?? accountDID
      guard noteDID == currentDID else { return nil }
    }
    removeConversationLocally(convoID)
    return convoID
  }

  // MARK: - Private Helpers

  private func removeConversationLocally(_ convoID: String) {
    summaryCache.invalidate(conversationID: convoID)
    var updatedState = mlsState
    updatedState.conversations.removeAll { $0.conversationID == convoID }
    updatedState.participants.removeValue(forKey: convoID)
    updatedState.unreadCounts.removeValue(forKey: convoID)
    updatedState.lastMessages.removeValue(forKey: convoID)
    updatedState.latestActivity.removeValue(forKey: convoID)
    updatedState.memberChanges.removeValue(forKey: convoID)
    mlsState = updatedState
  }

  private static func applyingMute(
    _ mutedUntil: Date?,
    to base: MLSConversationModel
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
