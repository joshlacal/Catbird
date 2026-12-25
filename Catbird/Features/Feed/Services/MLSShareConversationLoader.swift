import CatbirdMLSCore
import Foundation
import OSLog
import Observation

/// Shared `@MainActor` loader for MLS encrypted share targets in the post share sheet.
///
/// Reuses `MLSClientCoordinator.cachedOrFetchMembers(for:)` and `MLSProfileEnricher`
/// so the share sheet renders immediately from local caches and progressively update
/// participant profiles in a cancellable background task.
@MainActor
@Observable
final class MLSShareConversationLoader {
  struct Dependencies: Sendable {
    var listConversations: @MainActor @Sendable (UInt32) async throws -> [MLSConversationRow]
    var cachedOrFetchMembers: @MainActor @Sendable ([MLSConversationRow]) async -> [String: [String]]
    var getCachedProfiles: @MainActor @Sendable ([String]) async -> [String: MLSProfileEnricher.ProfileData]
    var didsNeedingRefresh: @MainActor @Sendable ([String]) async -> [String]
    var ensureProfiles: @MainActor @Sendable ([String], String) async -> [String: MLSProfileEnricher.ProfileData]
    var makeDeletedForMe: @MainActor @Sendable (String) -> MLSDeletedForMe
    /// Chats still waiting on a request, in either direction. Nothing can be sent there yet.
    var pendingRequestConversationIDs: @MainActor @Sendable () async throws -> Set<String> = { [] }
  }

  private struct LoadContext {
    let generation: UInt64
    let expectedUserDID: String
    let currentUserDID: @MainActor @Sendable () -> String
    let isValidOrigin: @MainActor @Sendable () -> Bool
  }

  private static let conversationLimit: UInt32 = 100
  private let logger = Logger(subsystem: "blue.catbird", category: "MLSShareConversationLoader")

  private(set) var conversations: [MLSConversationModel] = []
  private(set) var participants: [String: [MLSParticipantViewModel]] = [:]
  private(set) var isLoading: Bool
  /// The last load failed, as opposed to finding no chats.
  private(set) var didFail = false
  private(set) var enrichmentTask: Task<Void, Never>?

  private var loadGeneration: UInt64 = 0

  init(initiallyLoading: Bool = false) {
    self.isLoading = initiallyLoading
  }

  /// Cancels any in-flight load continuation and background profile enrichment task.
  func cancel() {
    loadGeneration &+= 1
    enrichmentTask?.cancel()
    enrichmentTask = nil
  }

  /// Loads from a session that is already open. It never opens one.
  func load(
    appState: AppState,
    coordinator: MLSClientCoordinator,
    isValidOrigin: @escaping @MainActor @Sendable () -> Bool
  ) async {
    await load(
      expectedUserDID: appState.userDID,
      currentUserDID: { appState.userDID },
      isValidOrigin: isValidOrigin,
      dependencies: Self.liveDependencies(
        appState: appState,
        coordinator: coordinator,
        isValidOrigin: isValidOrigin
      )
    )
  }

  /// Loads MLS conversations using injected dependencies.
  func load(
    expectedUserDID: String,
    currentUserDID: @escaping @MainActor @Sendable () -> String,
    isValidOrigin: @escaping @MainActor @Sendable () -> Bool,
    dependencies: Dependencies
  ) async {
    let context = LoadContext(
      generation: beginLoad(),
      expectedUserDID: expectedUserDID,
      currentUserDID: currentUserDID,
      isValidOrigin: isValidOrigin
    )
    guard isValid(context) else { return }

    isLoading = true
    didFail = false
    await performLoad(context: context, dependencies: dependencies)
  }

  // MARK: - Private Loading Pipeline

  private func beginLoad() -> UInt64 {
    loadGeneration &+= 1
    enrichmentTask?.cancel()
    enrichmentTask = nil
    return loadGeneration
  }

  private func isValid(_ context: LoadContext) -> Bool {
    !Task.isCancelled
      && context.generation == loadGeneration
      && context.isValidOrigin()
      && context.currentUserDID() == context.expectedUserDID
  }

  private func performLoad(context: LoadContext, dependencies: Dependencies) async {
    defer {
      if isValid(context) {
        isLoading = false
      }
    }

    do {
      let rows = try await Self.acceptedRows(dependencies)
      guard isValid(context) else { return }

      guard
        let filtered = filterCanonicalRows(
          rows,
          userDID: context.expectedUserDID,
          deletedForMe: dependencies.makeDeletedForMe(context.expectedUserDID)
        )
      else {
        conversations = []
        participants = [:]
        return
      }

      let filteredRows = filtered.map(\.row)
      let membersByConvoID =
        filteredRows.isEmpty ? [:] : await dependencies.cachedOrFetchMembers(filteredRows)
      guard isValid(context) else { return }

      let allDIDs = Self.collectUniqueDIDs(from: membersByConvoID)
      let cachedProfiles = allDIDs.isEmpty ? [:] : await dependencies.getCachedProfiles(allDIDs)
      guard isValid(context) else { return }

      conversations = filtered.map(\.model)
      participants = Self.resolveParticipants(
        membersByConvoID: membersByConvoID,
        profiles: cachedProfiles
      )
      isLoading = false
      logger.info("Loaded \(filtered.count) MLS conversations for sharing")

      guard !allDIDs.isEmpty else { return }
      let staleDIDs = await dependencies.didsNeedingRefresh(allDIDs)
      guard isValid(context), !staleDIDs.isEmpty else { return }

      startBackgroundEnrichment(
        context: context,
        staleDIDs: staleDIDs,
        membersByConvoID: membersByConvoID,
        cachedProfiles: cachedProfiles,
        ensureProfiles: dependencies.ensureProfiles
      )
    } catch {
      guard isValid(context) else { return }
      logger.error("Failed to load MLS conversations for sharing: \(error.localizedDescription)")
      conversations = []
      participants = [:]
      didFail = true
    }
  }

  /// Leaves out chats still waiting on a request, which can't receive a post yet. When the requests
  /// can't be read the load fails, because any chat could then be one of them.
  private static func acceptedRows(_ dependencies: Dependencies) async throws -> [MLSConversationRow] {
    // In this order, a request that arrives in between is still seen as one.
    let listed = try await dependencies.listConversations(conversationLimit)
    let pending = try await dependencies.pendingRequestConversationIDs()
    return listed.filter { !pending.contains($0.conversationId) }
  }

  private func startBackgroundEnrichment(
    context: LoadContext,
    staleDIDs: [String],
    membersByConvoID: [String: [String]],
    cachedProfiles: [String: MLSProfileEnricher.ProfileData],
    ensureProfiles: @escaping @MainActor @Sendable ([String], String) async -> [String: MLSProfileEnricher.ProfileData]
  ) {
    enrichmentTask = Task { @MainActor [weak self] in
      guard let self, self.isValid(context) else { return }
      let enriched = await ensureProfiles(staleDIDs, context.expectedUserDID)
      guard !enriched.isEmpty, self.isValid(context) else { return }

      let mergedProfiles = Self.mergeProfiles(cached: cachedProfiles, enriched: enriched)
      let updatedParticipants = Self.resolveParticipants(
        membersByConvoID: membersByConvoID,
        profiles: mergedProfiles
      )
      if updatedParticipants != self.participants {
        self.participants = updatedParticipants
      }
    }
  }

  private func filterCanonicalRows(
    _ rows: [MLSConversationRow],
    userDID: String,
    deletedForMe: MLSDeletedForMe
  ) -> [(row: MLSConversationRow, model: MLSConversationModel)]? {
    let pairs = rows.map { row in
      (row: row, model: MLSConversationModel(row: row, currentUserDID: userDID))
    }
    let identityRecords = pairs.map {
      MLSConversationIdentityBoundary.Record(
        conversationID: $0.model.conversationID,
        groupID: $0.model.groupID.hexEncodedString()
      )
    }

    guard let canonicalRecords = try? MLSConversationIdentityBoundary.canonicalize(identityRecords) else {
      logger.warning("Refusing live MLS conversations with ambiguous identity rows")
      return nil
    }

    let canonicalIDs = Set(canonicalRecords.map(\.conversationID))
    for pair in pairs where !canonicalIDs.contains(pair.model.conversationID) {
      let reason =
        !MLSConversationIdentityBoundary.isCanonicalStableID(pair.model.conversationID)
        ? "non-canonical conversation ID"
        : "unresolved or ambiguous identity mapping"
      logger.warning(
        "Excluding non-canonical MLS conversation row from share list: conversationID=\(pair.model.conversationID, privacy: .public), groupID=\(pair.model.groupID.hexEncodedString(), privacy: .public), reason=\(reason, privacy: .public)"
      )
    }

    var seenConvoIDs = Set<String>()
    return pairs.filter { pair in
      let convoID = pair.model.conversationID
      return canonicalIDs.contains(convoID)
        && seenConvoIDs.insert(convoID).inserted
        && !deletedForMe.isHidden(convoID, latestMessageAt: pair.model.lastMessageAt)
    }
  }
}

// MARK: - Helpers

extension MLSShareConversationLoader {
  private static func liveDependencies(
    appState: AppState,
    coordinator: MLSClientCoordinator,
    isValidOrigin: @escaping @MainActor @Sendable () -> Bool
  ) -> Dependencies {
    Dependencies(
      listConversations: { limit in
        try await coordinator.listConversations(limit: limit)
      },
      cachedOrFetchMembers: { rows in
        await coordinator.cachedOrFetchMembers(for: rows)
      },
      getCachedProfiles: { dids in
        await appState.mlsProfileEnricher.getCachedProfiles(for: dids)
      },
      didsNeedingRefresh: { dids in
        await appState.mlsProfileEnricher.didsNeedingRefresh(dids)
      },
      ensureProfiles: { dids, expectedUserDID in
        guard !Task.isCancelled,
          isValidOrigin(),
          appState.userDID == expectedUserDID,
          let client = appState.atProtoClient
        else {
          return [:]
        }
        return await appState.mlsProfileEnricher.ensureProfiles(
          for: dids,
          using: client,
          currentUserDID: expectedUserDID
        )
      },
      makeDeletedForMe: { userDID in
        let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
        return MLSDeletedForMe(accountDID: userDID, defaults: defaults)
      },
      pendingRequestConversationIDs: { try await pendingRequestIDs(coordinator) }
    )
  }

  /// The chats that are still waiting on a request, or whose request was turned down.
  static func pendingRequestIDs(_ coordinator: MLSClientCoordinator) async throws -> Set<String> {
    let requests = try await coordinator.listRequests()
    return Set(requests.filter { blocksSending($0.consent) }.flatMap { [$0.requestId, $0.conversationId] })
  }

  /// Whether a message request in this state keeps messages from being sent.
  static func blocksSending(_ consent: String) -> Bool {
    switch consent.replacingOccurrences(of: "_", with: "").lowercased() {
    case "pending", "incomingpending", "outgoingpending", "declined", "closed": true
    default: false
    }
  }

  private static func collectUniqueDIDs(from membersByConvoID: [String: [String]]) -> [String] {
    var seen = Set<String>()
    var dids: [String] = []
    for members in membersByConvoID.values {
      for did in members where seen.insert(did).inserted {
        dids.append(did)
      }
    }
    return dids
  }

  private static func mergeProfiles(
    cached: [String: MLSProfileEnricher.ProfileData],
    enriched: [String: MLSProfileEnricher.ProfileData]
  ) -> [String: MLSProfileEnricher.ProfileData] {
    var merged: [String: MLSProfileEnricher.ProfileData] = [:]
    merged.reserveCapacity(cached.count + enriched.count)
    for (did, profile) in cached {
      merged[MLSProfileEnricher.canonicalDID(did)] = profile
    }
    for (did, profile) in enriched {
      let canonical = MLSProfileEnricher.canonicalDID(did)
      let existing = merged[canonical]
      if MLSProfileEnricher.ProfileData.shouldReplace(existing, with: profile) {
        merged[canonical] = MLSProfileEnricher.ProfileData(
          did: profile.did,
          handle: profile.handle,
          displayName: profile.displayName,
          avatarURL: profile.avatarURL ?? existing?.avatarURL
        )
      }
    }
    return merged
  }

  static func resolveParticipants(
    membersByConvoID: [String: [String]],
    profiles: [String: MLSProfileEnricher.ProfileData]
  ) -> [String: [MLSParticipantViewModel]] {
    var resolved: [String: [MLSParticipantViewModel]] = [:]
    resolved.reserveCapacity(membersByConvoID.count)
    for (convoID, dids) in membersByConvoID {
      resolved[convoID] = dids.map { did in
        let canonical = MLSProfileEnricher.canonicalDID(did)
        let profile = profiles[canonical] ?? profiles[did]
        return MLSParticipantViewModel(
          id: did,
          handle: profile?.handle ?? did.split(separator: ":").last.map(String.init) ?? did,
          displayName: profile?.displayName,
          avatarURL: profile?.avatarURL
        )
      }
    }
    return resolved
  }
}
