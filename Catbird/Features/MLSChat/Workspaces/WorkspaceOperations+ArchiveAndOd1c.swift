import CatbirdMLSCore
import Foundation
import Petrel

// MARK: - Group Host Resolution Helpers

extension WorkspaceOperations {
  static func resolveGroupDID(
    identifier: String,
    client: ATProtoClient
  ) async throws -> String {
    let normalized = identifier.hasPrefix("@") ? String(identifier.dropFirst()) : identifier
    if normalized.hasPrefix("did:") {
      return normalized
    }
    let handle = try Handle(handleString: normalized)
    let (_, output) = try await client.com.atproto.identity.resolveHandle(input: .init(handle: handle))
    guard let didString = output?.did.didString() else {
      throw MlsError.InvalidInput(message: "Could not resolve workspace handle.")
    }
    return didString
  }

  static func resolveGroupHostEndpoint(
    groupDID: String,
    client: ATProtoClient
  ) async -> (origin: String, did: String) {
    let pdsURL = try? await client.resolveDIDToPDSURL(did: groupDID, forceRefresh: false)
    return resolveHostEndpoint(groupDID: groupDID, resolvedPDSURL: pdsURL)
  }
}

// MARK: - Wave 3 & Wave 4 Live WorkspaceOperations

extension WorkspaceOperations {
  @MainActor
  static func liveGetChannelEraState(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelEraStateDto {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.getChannelEraState(conversationId: conversationId)
  }

  @MainActor
  static func liveSetChannelHistoryVisibility(
    appState: AppState,
    conversationId: String,
    visibility: ChannelHistoryVisibilityDto
  ) async throws -> ChannelEraStateDto {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.setChannelHistoryVisibility(
      conversationId: conversationId,
      visibility: visibility
    )
  }

  @MainActor
  static func liveGetChannelHistoryVisibility(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelHistoryVisibilityDto {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.getChannelHistoryVisibility(conversationId: conversationId)
  }

  @MainActor
  static func liveSetChannelArchiveIndexerConfig(
    appState: AppState,
    conversationId: String,
    archiveIndexerDid: String?,
    archiveIndexerEndpoint: String?
  ) async throws {
    let coordinator = try await requireCoordinator(for: appState)
    try await coordinator.setChannelArchiveIndexerConfig(
      conversationId: conversationId,
      archiveIndexerDid: archiveIndexerDid,
      archiveIndexerEndpoint: archiveIndexerEndpoint
    )
  }

  @MainActor
  static func liveFetchChannelScrollbackPage(
    appState: AppState,
    query: WorkspaceScrollbackQuery
  ) async throws -> ChannelScrollbackPage {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.fetchChannelScrollbackPage(
      conversationId: query.conversationId,
      beforeSeq: query.beforeSeq,
      afterSeq: query.afterSeq,
      eraId: query.eraId,
      limit: query.limit
    )
  }

  @MainActor
  static func liveFlushChannelArchiveV2(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelArchiveFlushReport {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.flushChannelArchiveV2(conversationId: conversationId)
  }

  @MainActor
  static func liveRequestChannelEraRoll(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelEraStateDto {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.requestChannelEraRoll(conversationId: conversationId)
  }

  @MainActor
  static func liveSetOd1cEnforcementEnabled(
    appState: AppState,
    enabled: Bool
  ) async throws {
    let coordinator = try await requireCoordinator(for: appState)
    try await coordinator.setOd1cEnforcementEnabled(enabled)
  }

  @MainActor
  static func liveIsOd1cEnforcementEnabled(appState: AppState) async throws -> Bool {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.isOd1cEnforcementEnabled()
  }

  @MainActor
  static func liveSetChannelOd1cEnabled(
    appState: AppState,
    conversationId: String,
    enabled: Bool
  ) async throws {
    let coordinator = try await requireCoordinator(for: appState)
    try await coordinator.setChannelOd1cEnabled(conversationId: conversationId, enabled: enabled)
  }

  @MainActor
  static func liveIsChannelOd1cEnabled(
    appState: AppState,
    conversationId: String
  ) async throws -> Bool {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.isChannelOd1cEnabled(conversationId: conversationId)
  }

  @MainActor
  static func liveSetWorkspaceBinding(
    appState: AppState,
    conversationId: String,
    binding: WorkspaceBinding
  ) async throws -> SetWorkspaceBindingResult {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.setWorkspaceBinding(conversationId: conversationId, binding: binding)
  }

  @MainActor
  static func liveStripChannelInviteSecret(
    appState: AppState,
    target: WorkspaceChannelTarget
  ) async throws -> ChannelRecordDto {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.stripChannelInviteSecret(
      groupDid: target.groupDid,
      hostOrigin: target.hostOrigin,
      hostDid: target.hostDid,
      channelSpaceUri: target.channelSpaceUri,
      channelRkey: target.channelRkey
    )
  }

  @MainActor
  static func liveJoinChannelWithDelegation(
    appState: AppState,
    input: JoinChannelOd1cInput
  ) async throws -> RedeemInviteLinkResult {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.joinChannelWithDelegation(input)
  }

  @MainActor
  static func liveMintChannelDelegationToken(
    appState: AppState,
    channelSpaceUri: String,
    groupDid: String
  ) async throws -> String {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.mintChannelDelegationToken(
      channelSpaceUri: channelSpaceUri,
      groupDid: groupDid
    )
  }

  @MainActor
  static func liveTryAcquireDelegationRefreshSlot(
    appState: AppState,
    channelSpaceUri: String,
    groupDid: String,
    holderId: String,
    slotTtlMs: Int64?
  ) async throws -> DelegationRefreshSlotAcquisition {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.tryAcquireDelegationRefreshSlot(
      channelSpaceUri: channelSpaceUri,
      groupDid: groupDid,
      holderId: holderId,
      slotTtlMs: slotTtlMs
    )
  }

  @MainActor
  static func liveReleaseDelegationRefreshSlot(
    appState: AppState,
    channelSpaceUri: String,
    holderId: String
  ) async throws {
    let coordinator = try await requireCoordinator(for: appState)
    try await coordinator.releaseDelegationRefreshSlot(
      channelSpaceUri: channelSpaceUri,
      holderId: holderId
    )
  }

  @MainActor
  static func liveRecordDelegationLease(
    appState: AppState,
    channelSpaceUri: String,
    groupDid: String,
    leaseTtlMs: Int64?
  ) async throws -> ChannelDelegationLeaseRecord {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.recordDelegationLease(
      channelSpaceUri: channelSpaceUri,
      groupDid: groupDid,
      leaseTtlMs: leaseTtlMs
    )
  }

  @MainActor
  static func liveGetChannelAuthOutageState(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelAuthOutageState {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.getChannelAuthOutageState(conversationId: conversationId)
  }

  @MainActor
  static func liveListActiveChannelAuthOutages(
    appState: AppState
  ) async throws -> [ChannelAuthOutageState] {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.listActiveChannelAuthOutages()
  }
}
