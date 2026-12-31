import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import PetrelGroups

struct WorkspaceChannelTarget: Sendable {
  let groupDid: String
  let hostOrigin: String
  let hostDid: String
  let channelSpaceUri: String
  let channelRkey: String
  let conversationId: String
}

struct WorkspaceCategoryCreateParams: Sendable {
  let groupDid: String
  let hostOrigin: String
  let hostDid: String
  let name: String
  let order: Int64
  let collapsedByDefault: Bool
}

struct WorkspaceEjectionParams: Sendable {
  let groupDid: String
  let hostOrigin: String
  let hostDid: String
  let ejectedDid: String
  let ejectedPriorRoles: [String]?
}

struct WorkspaceJoinOutcome: Sendable {
  let joinedWorkspace: WorkspaceSummary?
  let discovery: WorkspaceDiscoveryResult
}

/// Dependency-injected operations backing `WorkspaceStore` so unit tests can assert zero
/// network calls on fresh sign-in (`ctl #2`), external group partitioning, and drift reconciliation.
struct WorkspaceOperations: Sendable {
  var discoverJoinedGroupsPartitioned: @MainActor @Sendable (AppState) async throws -> WorkspaceDiscoveryResult
  var requestWorkspaceAdmission: @MainActor @Sendable (AppState, String) async throws -> String?
  var createWorkspace: @MainActor @Sendable (AppState, CreateWorkspaceInput) async throws -> WorkspaceSummary
  var enableChannelsForGroup: @MainActor @Sendable (AppState, EnableChannelsInput) async throws -> WorkspaceSummary
  var joinWorkspace: @MainActor @Sendable (AppState, String, String?) async throws -> WorkspaceJoinOutcome
  var createCategory: @MainActor @Sendable (AppState, WorkspaceCategoryCreateParams) async throws -> CategoryRecordDto
  var createChannel: @MainActor @Sendable (AppState, CreateChannelInput) async throws -> ChannelRecordDto
  var isLocallyJoinedConversation: @MainActor @Sendable (AppState, String) async -> Bool
  var joinChannel: @MainActor @Sendable (AppState, JoinChannelInput) async throws -> RedeemInviteLinkResult
  var updateChannelCategory:
    @MainActor @Sendable (AppState, UpdateChannelCategoryInput) async throws -> ChannelRecordDto
  var inspectWorkspaceChannelDrift:
    @MainActor @Sendable (AppState, WorkspaceChannelTarget) async throws -> WorkspaceDriftReport
  var reconcileWorkspaceChannel:
    @MainActor @Sendable (AppState, WorkspaceChannelTarget) async throws -> ChannelReconciliationOutcome
  var reconcileWorkspaceEjection:
    @MainActor @Sendable (AppState, WorkspaceEjectionParams) async throws -> [ChannelReconciliationOutcome]
  var syncLocalBlockedDids: @MainActor @Sendable (AppState, [String]) async throws -> Void
  var listChannelMessagesWithBlockFlags:
    @MainActor @Sendable (AppState, String, Int64?, UInt32) async throws -> [ChannelMessageRow]
  var getConversationRosterPage:
    @MainActor @Sendable (AppState, String, String?, UInt32?, Int64?) async throws -> PaginatedRosterPage =
      WorkspaceOperations.liveGetConversationRosterPage
  var getChannelVerificationProgress:
    @MainActor @Sendable (AppState, String) async throws -> ChannelVerificationProgress =
      WorkspaceOperations.liveGetChannelVerificationProgress
  var advanceChannelD1VerificationBacklog:
    @MainActor @Sendable (AppState, String, UInt32?) async throws -> ChannelVerificationProgress =
      WorkspaceOperations.liveAdvanceChannelD1VerificationBacklog
  var getChannelNotificationMode: @MainActor @Sendable (AppState, String) async throws -> ChannelNotificationMode =
    WorkspaceOperations.liveGetChannelNotificationMode
  var setChannelNotificationMode:
    @MainActor @Sendable (AppState, String, ChannelNotificationMode) async throws -> ChannelNotificationMode =
      WorkspaceOperations.liveSetChannelNotificationMode
  var fetchChannelNotificationMode: @MainActor @Sendable (AppState, String) async throws -> ChannelNotificationMode =
    WorkspaceOperations.liveFetchChannelNotificationMode
  var cleanupDormantChannelLeaves: @MainActor @Sendable (AppState, String, UInt32) async throws -> UInt32 =
    WorkspaceOperations.liveCleanupDormantChannelLeaves
  var getChannelEraState: @MainActor @Sendable (AppState, String) async throws -> ChannelEraStateDto =
    WorkspaceOperations.liveGetChannelEraState
  var setChannelHistoryVisibility:
    @MainActor @Sendable (AppState, String, ChannelHistoryVisibilityDto) async throws -> ChannelEraStateDto =
      WorkspaceOperations.liveSetChannelHistoryVisibility
  var getChannelHistoryVisibility: @MainActor @Sendable (AppState, String) async throws -> ChannelHistoryVisibilityDto =
    WorkspaceOperations.liveGetChannelHistoryVisibility
  var setChannelArchiveIndexerConfig: @MainActor @Sendable (AppState, String, String?, String?) async throws -> Void =
    WorkspaceOperations.liveSetChannelArchiveIndexerConfig
  var fetchChannelScrollbackPage:
    @MainActor @Sendable (AppState, WorkspaceScrollbackQuery) async throws -> ChannelScrollbackPage =
      WorkspaceOperations.liveFetchChannelScrollbackPage
  var flushChannelArchiveV2: @MainActor @Sendable (AppState, String) async throws -> ChannelArchiveFlushReport =
    WorkspaceOperations.liveFlushChannelArchiveV2
  var requestChannelEraRoll: @MainActor @Sendable (AppState, String) async throws -> ChannelEraStateDto =
    WorkspaceOperations.liveRequestChannelEraRoll
  var setOd1cEnforcementEnabled: @MainActor @Sendable (AppState, Bool) async throws -> Void =
    WorkspaceOperations.liveSetOd1cEnforcementEnabled
  var isOd1cEnforcementEnabled: @MainActor @Sendable (AppState) async throws -> Bool =
    WorkspaceOperations.liveIsOd1cEnforcementEnabled
  var setChannelOd1cEnabled: @MainActor @Sendable (AppState, String, Bool) async throws -> Void =
    WorkspaceOperations.liveSetChannelOd1cEnabled
  var isChannelOd1cEnabled: @MainActor @Sendable (AppState, String) async throws -> Bool =
    WorkspaceOperations.liveIsChannelOd1cEnabled
  var setWorkspaceBinding:
    @MainActor @Sendable (AppState, String, WorkspaceBinding) async throws -> SetWorkspaceBindingResult =
      WorkspaceOperations.liveSetWorkspaceBinding
  var stripChannelInviteSecret:
    @MainActor @Sendable (AppState, WorkspaceChannelTarget) async throws -> ChannelRecordDto =
      WorkspaceOperations.liveStripChannelInviteSecret
  var joinChannelWithDelegation:
    @MainActor @Sendable (AppState, JoinChannelOd1cInput) async throws -> RedeemInviteLinkResult =
      WorkspaceOperations.liveJoinChannelWithDelegation
  var mintChannelDelegationToken: @MainActor @Sendable (AppState, String, String) async throws -> String =
    WorkspaceOperations.liveMintChannelDelegationToken
  var tryAcquireDelegationRefreshSlot:
    @MainActor @Sendable (AppState, String, String, String, Int64?) async throws -> DelegationRefreshSlotAcquisition =
      WorkspaceOperations.liveTryAcquireDelegationRefreshSlot
  var releaseDelegationRefreshSlot: @MainActor @Sendable (AppState, String, String) async throws -> Void =
    WorkspaceOperations.liveReleaseDelegationRefreshSlot
  var recordDelegationLease:
    @MainActor @Sendable (AppState, String, String, Int64?) async throws -> ChannelDelegationLeaseRecord =
      WorkspaceOperations.liveRecordDelegationLease
  var getChannelAuthOutageState: @MainActor @Sendable (AppState, String) async throws -> ChannelAuthOutageState =
    WorkspaceOperations.liveGetChannelAuthOutageState
  var listActiveChannelAuthOutages: @MainActor @Sendable (AppState) async throws -> [ChannelAuthOutageState] =
    WorkspaceOperations.liveListActiveChannelAuthOutages
  /// Whether the account already granted what workspaces need. Never starts OAuth.
  var hasPermissions: @MainActor @Sendable (AppState) async -> Bool = { _ in true }
  /// Asks for missing permissions. The second argument shows the server's permission page.
  var ensurePermissions:
    @MainActor @Sendable (AppState, @escaping @MainActor (URL) async throws -> URL) async throws -> Void = { _, _ in }

  static let live = WorkspaceOperations(
    discoverJoinedGroupsPartitioned: { appState in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.discoverJoinedGroupsPartitioned()
    },
    requestWorkspaceAdmission: { appState, groupHostDid in
      let targetClient = Self.personalATProtoClient(for: appState)
      let gatewayServiceRef = "\(CatbirdGatewayConfiguration.current.serviceDID)#atproto_gateway"
      await targetClient.setServiceDID(
        gatewayServiceRef,
        for: "blue.catbird.chat.requestWorkspaceAdmission"
      )
      let parsedDID = try? DID(didString: groupHostDid)
      let (_, output) = try await targetClient.blue.catbird.chat.requestWorkspaceAdmission(
        input: BlueCatbirdChatRequestWorkspaceAdmission.Input(groupHostDid: parsedDID)
      )
      return output?.token
    },
    createWorkspace: { appState, input in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.createWorkspace(input)
    },
    enableChannelsForGroup: { appState, input in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.enableChannelsForGroup(input)
    },
    joinWorkspace: { appState, rawIdentifier, inviteCode in
      try await Self.performJoinWorkspace(
        appState: appState,
        rawIdentifier: rawIdentifier,
        inviteCode: inviteCode
      )
    },
    createCategory: { appState, params in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.createCategory(
        groupDid: params.groupDid,
        hostOrigin: params.hostOrigin,
        hostDid: params.hostDid,
        name: params.name,
        order: params.order,
        collapsedByDefault: params.collapsedByDefault
      )
    },
    createChannel: { appState, input in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.createChannel(input)
    },
    isLocallyJoinedConversation: { appState, conversationId in
      guard let coordinator = await appState.resolvedMLSCoordinatorForCurrentSession() else {
        return false
      }
      if (try? await coordinator.getGroupMetadata(conversationId: conversationId)) != nil {
        return true
      }
      guard let rows = try? await coordinator.listConversations(limit: 200) else {
        return false
      }
      return rows.contains { $0.conversationId == conversationId }
    },
    joinChannel: { appState, input in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.joinChannel(input)
    },
    updateChannelCategory: { appState, input in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.updateChannelCategory(input)
    },
    inspectWorkspaceChannelDrift: { appState, target in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.inspectWorkspaceChannelDrift(
        groupDid: target.groupDid,
        hostOrigin: target.hostOrigin,
        hostDid: target.hostDid,
        channelSpaceUri: target.channelSpaceUri,
        channelRkey: target.channelRkey,
        conversationId: target.conversationId
      )
    },
    reconcileWorkspaceChannel: { appState, target in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.reconcileWorkspaceChannel(
        groupDid: target.groupDid,
        hostOrigin: target.hostOrigin,
        hostDid: target.hostDid,
        channelSpaceUri: target.channelSpaceUri,
        channelRkey: target.channelRkey,
        conversationId: target.conversationId
      )
    },
    reconcileWorkspaceEjection: { appState, params in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.reconcileWorkspaceEjection(
        groupDid: params.groupDid,
        hostOrigin: params.hostOrigin,
        hostDid: params.hostDid,
        ejectedDid: params.ejectedDid,
        ejectedPriorRoles: params.ejectedPriorRoles
      )
    },
    syncLocalBlockedDids: { appState, blockedDids in
      guard let coordinator = await appState.resolvedMLSCoordinatorForCurrentSession() else { return }
      try await coordinator.setLocalBlockedDids(blockedDids)
    },
    listChannelMessagesWithBlockFlags: { appState, conversationId, beforeSeq, limit in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.listChannelMessagesWithBlockFlags(
        conversationId: conversationId,
        beforeSeq: beforeSeq,
        limit: limit
      )
    },
    getConversationRosterPage: WorkspaceOperations.liveGetConversationRosterPage,
    getChannelVerificationProgress: WorkspaceOperations.liveGetChannelVerificationProgress,
    advanceChannelD1VerificationBacklog: WorkspaceOperations.liveAdvanceChannelD1VerificationBacklog,
    getChannelNotificationMode: WorkspaceOperations.liveGetChannelNotificationMode,
    setChannelNotificationMode: WorkspaceOperations.liveSetChannelNotificationMode,
    fetchChannelNotificationMode: WorkspaceOperations.liveFetchChannelNotificationMode,
    cleanupDormantChannelLeaves: WorkspaceOperations.liveCleanupDormantChannelLeaves,
    hasPermissions: { appState in await appState.hasWorkspacePermissions() },
    ensurePermissions: { appState, present in
      try await appState.ensureWorkspacePermissions(present: present)
    }
  )
}

extension WorkspaceOperations {
  @MainActor
  fileprivate static func performJoinWorkspace(
    appState: AppState,
    rawIdentifier: String,
    inviteCode: String?
  ) async throws -> WorkspaceJoinOutcome {
    let coordinator = try await requireCoordinator(for: appState)
    let trimmed = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw MlsError.InvalidInput(message: "Enter a workspace handle, DID, or invite link.")
    }

    if trimmed.hasPrefix("https://") || trimmed.hasPrefix("catbird://") {
      let redeemed = try await coordinator.redeemInviteLink(trimmed)
      let discovery = try await coordinator.discoverJoinedGroupsPartitioned()
      let matched = matchingWorkspace(forConversationID: redeemed.conversationId, in: discovery.workspaces)
      return WorkspaceJoinOutcome(joinedWorkspace: matched, discovery: discovery)
    }

    let personalClient = personalATProtoClient(for: appState)
    let resolvedDID = try await resolveGroupDID(identifier: trimmed, client: personalClient)
    let groupHost = await resolveGroupHostEndpoint(groupDID: resolvedDID, client: personalClient)
    try await coordinator.cacheWorkspaceHostHint(
      groupDid: resolvedDID,
      hostOrigin: groupHost.origin,
      hostDid: groupHost.did
    )
    try await submitAtgrpJoinRequest(
      resolvedDID: resolvedDID,
      groupHost: groupHost,
      inviteCode: inviteCode,
      client: personalClient
    )
    let discovery = try await coordinator.discoverJoinedGroupsPartitioned()
    let matched = discovery.workspaces.first { $0.groupDid == resolvedDID }
    return WorkspaceJoinOutcome(joinedWorkspace: matched, discovery: discovery)
  }

  private static func submitAtgrpJoinRequest(
    resolvedDID: String,
    groupHost: (origin: String, did: String),
    inviteCode: String?,
    client: ATProtoClient
  ) async throws {
    let did = try DID(didString: resolvedDID)
    let trimmedCode = inviteCode?.trimmingCharacters(in: .whitespacesAndNewlines)
    let inviteURI = trimmedCode.flatMap { value -> ATProtocolURI? in
      value.hasPrefix("at://") ? (try? ATProtocolURI(uriString: value)) : nil
    }
    if let code = trimmedCode, !code.isEmpty, inviteURI == nil,
      let hostURL = URL(string: groupHost.origin)
    {
      let hostClient = try GroupSessionPresentation.makeGroupHostClient(
        origin: hostURL,
        serviceDID: groupHost.did,
        client: client
      )
      _ = try? await hostClient.redeemAdmission(token: code)
    }

    let joinInput = OrgAtgrpRequestJoin.Input(group: did, invite: inviteURI, message: nil)
    do {
      let joinResponse = try await client.procedure(
        OrgAtgrpRequestJoin.typeIdentifier,
        body: .json(encoding: joinInput),
        options: XRPCCallOptions(proxy: "\(groupHost.did)#atgrp")
      )
      if let output = try? joinResponse.decode(OrgAtgrpRequestJoin.Output.self),
        output.status.lowercased() == "pending"
      {
        throw MlsError.InvalidInput(
          message: "Join request sent. Waiting for a workspace admin to approve."
        )
      }
    } catch {
      guard isAlreadyMemberJoinError(error) else {
        throw error
      }
    }
  }

  nonisolated static func matchingWorkspace(
    forConversationID conversationID: String,
    in workspaces: [WorkspaceSummary]
  ) -> WorkspaceSummary? {
    workspaces.first { workspace in
      workspace.channels.contains { $0.conversationId == conversationID }
    } ?? workspaces.first
  }

  nonisolated static func isAlreadyMemberJoinError(_ error: Error) -> Bool {
    if let xrpcError = error as? ATProtoXRPCError {
      if xrpcError.statusCode == 409 { return true }
      let name = xrpcError.error.lowercased()
      if name == "alreadymember" || name == "already_member" { return true }
    }
    let lowered = String(describing: error).lowercased()
    return lowered.contains("alreadymember")
      || lowered.contains("already_member")
      || lowered.contains("already a member")
  }

  nonisolated static func resolveHostEndpoint(
    groupDID: String,
    resolvedPDSURL: URL?
  ) -> (origin: String, did: String) {
    if let pdsURL = resolvedPDSURL,
      let host = pdsURL.host?.lowercased(),
      !host.isEmpty
    {
      return ("\(pdsURL.scheme ?? "https")://\(host)", "did:web:\(host)")
    }
    if groupDID.hasPrefix("did:web:") {
      let suffix = String(groupDID.dropFirst("did:web:".count)).lowercased()
      if !suffix.isEmpty, !suffix.contains(":") {
        return ("https://\(suffix)", "did:web:\(suffix)")
      }
    }
    return (
      CatbirdWorkspaceDefaults.defaultGroupHostOrigin,
      CatbirdWorkspaceDefaults.defaultGroupHostDID
    )
  }

  @MainActor
  static func requireCoordinator(for appState: AppState) async throws -> MLSClientCoordinator {
    let resolution = appState.workspaceSessionIdentityResolution()
    switch resolution {
    case .memberSignInRequired(let groupDid, _, _, let memberDid, _):
      throw WorkspaceMLSIdentityError.approvingMemberNotSignedIn(
        groupDid: groupDid,
        memberDid: memberDid,
        memberLabel: resolution.memberDisplayLabel
      )
    case .personal, .routedToSignedInMember:
      guard let coordinator = await appState.resolvedMLSCoordinatorForCurrentSession() else {
        throw MlsError.ContextNotInitialized(message: "Encrypted chat is not initialized yet.")
      }
      return coordinator
    }
  }

  @MainActor
  static func personalATProtoClient(for appState: AppState) -> ATProtoClient {
    appState.routedPersonalAppStateForGroupSession()?.client ?? appState.client
  }
}
