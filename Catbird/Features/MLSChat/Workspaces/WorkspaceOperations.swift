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

struct WorkspaceJoinOutcome: Sendable {
  let joinedWorkspace: WorkspaceSummary?
  let discovery: WorkspaceDiscoveryResult
}

/// An invite link that opened a chat which no workspace of this account lists.
enum WorkspaceJoinError: UserFacingLocalizedError, Equatable, Sendable {
  case chatNotInAWorkspace

  var errorDescription: String? {
    String(
      localized: "You joined the chat, but it isn't listed in any of your workspaces. Find it in your messages.",
      comment: "Error after using an invite link whose chat belongs to no workspace of this account."
    )
  }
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
  var isRemovedFromConversation: @MainActor @Sendable (AppState, String) async -> Bool = Self.liveIsRemoved
  var joinChannel: @MainActor @Sendable (AppState, JoinChannelInput) async throws -> RedeemInviteLinkResult
  var inspectWorkspaceChannelDrift:
    @MainActor @Sendable (AppState, WorkspaceChannelTarget) async throws -> WorkspaceDriftReport
  var reconcileWorkspaceChannel:
    @MainActor @Sendable (AppState, WorkspaceChannelTarget) async throws -> ChannelReconciliationOutcome
  var syncLocalBlockedDids: @MainActor @Sendable (AppState, [String]) async throws -> Void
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
  var cleanupDormantChannelLeaves: @MainActor @Sendable (AppState, String, UInt32) async throws -> UInt32 =
    WorkspaceOperations.liveCleanupDormantChannelLeaves
  var getChannelEraState: @MainActor @Sendable (AppState, String) async throws -> ChannelEraStateDto =
    WorkspaceOperations.liveGetChannelEraState
  var getChannelHistoryVisibility: @MainActor @Sendable (AppState, String) async throws -> ChannelHistoryVisibilityDto =
    WorkspaceOperations.liveGetChannelHistoryVisibility
  var setChannelArchiveIndexerConfig: @MainActor @Sendable (AppState, String, String?, String?) async throws -> Void =
    WorkspaceOperations.liveSetChannelArchiveIndexerConfig
  var fetchChannelScrollbackPage:
    @MainActor @Sendable (AppState, WorkspaceScrollbackQuery) async throws -> ChannelScrollbackPage =
      WorkspaceOperations.liveFetchChannelScrollbackPage
  var setOd1cEnforcementEnabled: @MainActor @Sendable (AppState, Bool) async throws -> Void =
    WorkspaceOperations.liveSetOd1cEnforcementEnabled
  var isOd1cEnforcementEnabled: @MainActor @Sendable (AppState) async throws -> Bool =
    WorkspaceOperations.liveIsOd1cEnforcementEnabled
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
  var getChannelAuthOutageState: @MainActor @Sendable (AppState, String) async throws -> ChannelAuthOutageState =
    WorkspaceOperations.liveGetChannelAuthOutageState
  var leaveWorkspace: @MainActor @Sendable (AppState, WorkspaceSummary) async throws -> Void =
    WorkspaceOperations.liveLeaveWorkspace
  var updateChannel:
    @MainActor @Sendable (AppState, WorkspaceSummary, ChannelRecordDto, WorkspaceChannelEdit) async throws -> Void =
      WorkspaceOperations.liveUpdateChannel
  var hasPermissions: @MainActor @Sendable (AppState) async -> Bool = { _ in true }
  var ensurePermissions: @MainActor @Sendable (AppState, @escaping PermissionPage) async throws -> Void = { _, _ in }

  static let live = WorkspaceOperations(
    discoverJoinedGroupsPartitioned: { appState in
      let coordinator = try await Self.requireCoordinator(for: appState)
      return try await coordinator.discoverJoinedGroupsPartitioned()
    },
    requestWorkspaceAdmission: { appState, groupHostDid in
      let targetClient = Self.personalATProtoClient(for: appState)
      if let token = try await Self.passwordSessionAdmission(client: targetClient, groupHostDid: groupHostDid) {
        return token
      }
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
      let created = try await coordinator.createWorkspace(input)
      await Self.confirmEstablishedMembership(groupDID: created.groupDid, appState: appState)
      return created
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
    syncLocalBlockedDids: { appState, blockedDids in
      guard let coordinator = await appState.resolvedMLSCoordinatorForCurrentSession() else { return }
      try await coordinator.setLocalBlockedDids(blockedDids)
    },
    getConversationRosterPage: WorkspaceOperations.liveGetConversationRosterPage,
    getChannelVerificationProgress: WorkspaceOperations.liveGetChannelVerificationProgress,
    advanceChannelD1VerificationBacklog: WorkspaceOperations.liveAdvanceChannelD1VerificationBacklog,
    getChannelNotificationMode: WorkspaceOperations.liveGetChannelNotificationMode,
    setChannelNotificationMode: WorkspaceOperations.liveSetChannelNotificationMode,
    cleanupDormantChannelLeaves: WorkspaceOperations.liveCleanupDormantChannelLeaves,
    hasPermissions: WorkspaceOperations.liveHasPermissions,
    ensurePermissions: WorkspaceOperations.liveEnsurePermissions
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
    let typed = joinIdentifier(rawIdentifier)
    // A pasted workspace invite link stands for the handle or DID it carries.
    let trimmed = WorkspaceInviteLink.identifier(fromText: typed) ?? typed
    guard !trimmed.isEmpty else {
      throw MlsError.InvalidInput(message: "Enter a workspace handle, DID, or invite link.")
    }

    if trimmed.hasPrefix("https://") || trimmed.hasPrefix("catbird://") {
      let redeemed = try await coordinator.redeemInviteLink(trimmed)
      let discovery = try await coordinator.discoverJoinedGroupsPartitioned()
      let matched = matchingWorkspace(forConversationID: redeemed.conversationId, in: discovery.workspaces)
      guard let matched else { throw WorkspaceJoinError.chatNotInAWorkspace }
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
    await confirmEstablishedMembership(groupDID: resolvedDID, appState: appState)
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
        throw WorkspaceMembershipError.awaitingApproval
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
    }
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
