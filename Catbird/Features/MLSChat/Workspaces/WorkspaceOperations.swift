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

/// Dependency-injected operations backing `WorkspaceStore` so unit tests can assert zero
/// network calls on fresh sign-in (`ctl #2`), external group partitioning, and drift reconciliation.
struct WorkspaceOperations: Sendable {
  var discoverJoinedGroupsPartitioned: @MainActor @Sendable (AppState) async throws -> WorkspaceDiscoveryResult
  var requestWorkspaceAdmission: @MainActor @Sendable (AppState, String) async throws -> String?
  var createWorkspace: @MainActor @Sendable (AppState, CreateWorkspaceInput) async throws -> WorkspaceSummary
  var enableChannelsForGroup: @MainActor @Sendable (AppState, EnableChannelsInput) async throws -> WorkspaceSummary
  var joinWorkspace: @MainActor @Sendable (AppState, String, String?) async throws -> WorkspaceSummary?
  var createCategory: @MainActor @Sendable (AppState, WorkspaceCategoryCreateParams) async throws -> CategoryRecordDto
  var createChannel: @MainActor @Sendable (AppState, CreateChannelInput) async throws -> ChannelRecordDto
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
    }
  )

  @MainActor
  private static func performJoinWorkspace(
    appState: AppState,
    rawIdentifier: String,
    inviteCode: String?
  ) async throws -> WorkspaceSummary? {
    let coordinator = try await requireCoordinator(for: appState)
    let trimmed = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw MlsError.InvalidInput(message: "Enter a workspace handle, DID, or invite link.")
    }

    if trimmed.hasPrefix("https://") || trimmed.hasPrefix("catbird://") {
      _ = try await coordinator.redeemInviteLink(trimmed)
      return try await coordinator.discoverJoinedGroupsPartitioned().workspaces.first
    }

    let personalClient = personalATProtoClient(for: appState)
    let resolvedDID = try await resolveGroupDID(identifier: trimmed, client: personalClient)
    let groupHost = await resolveGroupHostEndpoint(groupDID: resolvedDID, client: personalClient)
    try await coordinator.cacheWorkspaceHostHint(
      groupDid: resolvedDID,
      hostOrigin: groupHost.origin,
      hostDid: groupHost.did
    )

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
        client: personalClient
      )
      _ = try? await hostClient.redeemAdmission(token: code)
    }

    let joinInput = OrgAtgrpRequestJoin.Input(group: did, invite: inviteURI, message: nil)
    let joinResponse = try await personalClient.procedure(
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

    let discovery = try await coordinator.discoverJoinedGroupsPartitioned()
    return discovery.workspaces.first { $0.groupDid == resolvedDID }
  }

  private static func resolveGroupDID(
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

  @MainActor
  private static func requireCoordinator(for appState: AppState) async throws -> MLSClientCoordinator {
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
  private static func personalATProtoClient(for appState: AppState) -> ATProtoClient {
    appState.routedPersonalAppStateForGroupSession()?.client ?? appState.client
  }

  private static func resolveGroupHostEndpoint(
    groupDID: String,
    client: ATProtoClient
  ) async -> (origin: String, did: String) {
    if groupDID.hasPrefix("did:web:") {
      let host = String(groupDID.dropFirst("did:web:".count))
      if !host.isEmpty {
        return ("https://\(host)", "did:web:\(host)")
      }
    }
    if let pdsURL = try? await client.resolveDIDToPDSURL(did: groupDID, forceRefresh: false),
      let host = pdsURL.host?.lowercased(),
      !host.isEmpty
    {
      return ("\(pdsURL.scheme ?? "https")://\(host)", "did:web:\(host)")
    }
    return (
      CatbirdWorkspaceDefaults.defaultGroupHostOrigin,
      CatbirdWorkspaceDefaults.defaultGroupHostDID
    )
  }
}
