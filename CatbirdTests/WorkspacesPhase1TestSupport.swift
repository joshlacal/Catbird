import CatbirdMLSCore
import Foundation
import Petrel

@testable import Catbird

@MainActor
enum WorkspacesPhase1TestSupport {
  static let personalDID = "did:plc:alicepersonal00000000000"
  static let groupDID = "did:plc:teamworkspace00000000000"
  static let externalGroupDID = "did:plc:tidderforum0000000000000"
  static let memberOnlyExternalDID = "did:plc:drivevault00000000000000"

  static func makeIsolatedSettings() -> ExperimentalSettings {
    let suiteName = "blue.catbird.tests.workspaces.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return ExperimentalSettings(
      appGroupDefaults: defaults,
      standardDefaults: defaults,
      hashAccountDID: { did in "hash-\(did)" }
    )
  }

  static func makeSampleWorkspace(
    groupDid: String = groupDID,
    viewerRole: MemberRole = .admin,
    postPolicy: ChannelPostPolicy = .allMembers,
    bindingStatus: WorkspaceBindingStatus = .verified
  ) -> WorkspaceSummary {
    let channel = ChannelRecordDto(
      rkey: "general",
      spaceUri: "at:space/\(groupDid)/blue.catbird.chat.channels/default",
      channelMode: "mls",
      conversationId: "convo-general-001",
      sequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
      categoryRkey: "cat-core",
      name: "general",
      topic: "Team chat",
      order: 10,
      historyPolicy: .shared,
      rollingDays: nil,
      postPolicy: postPolicy,
      inviteLinkId: "link-general-1",
      inviteSecret: "secret-general-1",
      inviteMode: "open",
      archived: false,
      createdAt: "2026-12-28T12:00:00Z",
      bindingStatus: bindingStatus
    )
    return WorkspaceSummary(
      groupDid: groupDid,
      handle: "team.groups.catbird.blue",
      displayName: "Core Team",
      description: "Core workspace",
      hostOrigin: CatbirdWorkspaceDefaults.defaultGroupHostOrigin,
      hostDid: CatbirdWorkspaceDefaults.defaultGroupHostDID,
      memberCount: 12,
      viewerRoles: [viewerRole == .admin ? "admin" : "member"],
      viewerMlsRole: viewerRole,
      config: WorkspaceConfigDto(
        defaultSequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
        archiveIndexerDid: nil,
        defaultChannelSpace: "at:space/\(groupDid)/blue.catbird.chat.channels/default",
        defaultChannelId: channel.conversationId,
        defaultHistoryVisibility: "shared",
        createdAt: "2026-12-28T12:00:00Z"
      ),
      categories: [
        CategoryRecordDto(
          rkey: "cat-core",
          name: "Core",
          order: 100,
          collapsedByDefault: false,
          createdAt: "2026-12-28T12:00:00Z"
        )
      ],
      channels: [channel]
    )
  }

  struct GroupSessionAccountsFixture {
    let personal: AuthenticationManager.AccountInfo
    let group: AuthenticationManager.AccountInfo
    let input: WorkspaceIdentityInput
  }

  static func makeGroupSessionAccounts() -> GroupSessionAccountsFixture {
    let personal = AuthenticationManager.AccountInfo(
      did: personalDID,
      handle: "alice.bsky.social",
      isActive: false,
      cachedHandle: "alice.bsky.social",
      cachedDisplayName: "Alice"
    )
    let group = AuthenticationManager.AccountInfo(
      did: groupDID,
      handle: "team.groups.catbird.blue",
      isActive: true,
      cachedHandle: "team.groups.catbird.blue",
      cachedDisplayName: "Core Team",
      approvingMemberDID: personalDID,
      approvingMemberHandle: "alice.bsky.social"
    )
    let input = WorkspaceIdentityInput(
      sessionDID: group.did,
      sessionHandle: group.handle,
      sessionDisplayName: group.cachedDisplayName,
      approvingMemberDID: group.approvingMemberDID,
      approvingMemberHandle: group.approvingMemberHandle
    )
    return GroupSessionAccountsFixture(personal: personal, group: group, input: input)
  }

  static func makeSecondWorkspace(conversationID: String = "convo-eng-999") -> WorkspaceSummary {
    let base = makeSampleWorkspace()
    let groupDid = "did:plc:secondws00000000000000"
    let channel = ChannelRecordDto(
      rkey: "ch-eng",
      spaceUri: "at:space/\(groupDid)/blue.catbird.chat.channels/default",
      channelMode: "mls",
      conversationId: conversationID,
      sequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
      categoryRkey: nil,
      name: "engineering",
      topic: nil,
      order: 10,
      historyPolicy: .shared,
      rollingDays: nil,
      postPolicy: .allMembers,
      inviteLinkId: nil,
      inviteSecret: nil,
      inviteMode: "open",
      archived: false,
      createdAt: "2026-12-28T12:00:00Z",
      bindingStatus: .verified
    )
    return WorkspaceSummary(
      groupDid: groupDid,
      handle: "eng.groups.catbird.blue",
      displayName: "Engineering",
      description: nil,
      hostOrigin: CatbirdWorkspaceDefaults.defaultGroupHostOrigin,
      hostDid: CatbirdWorkspaceDefaults.defaultGroupHostDID,
      memberCount: 5,
      viewerRoles: ["member"],
      viewerMlsRole: .member,
      config: base.config,
      categories: [],
      channels: [channel]
    )
  }

  static func makeUnenabledGroup(
    groupDID: String = externalGroupDID,
    handle: String = "community.tidder.social",
    displayName: String = "Tidder Community",
    viewerIsAdmin: Bool = false
  ) -> JoinedGroupWithoutChannels {
    JoinedGroupWithoutChannels(
      groupDid: groupDID,
      handle: handle,
      displayName: displayName,
      description: nil,
      hostOrigin: "https://groups.catbird.blue",
      hostDid: "did:web:groups.catbird.blue",
      memberCount: 12,
      viewerRoles: viewerIsAdmin ? ["admin"] : ["member"],
      viewerIsAdmin: viewerIsAdmin
    )
  }

  static func makeTrackingOperations(
    onNetworkCall: @escaping @MainActor @Sendable () -> Void,
    discoveryResult: WorkspaceDiscoveryResult = WorkspaceDiscoveryResult(workspaces: [], withoutChannels: []),
    locallyJoinedConversationIDs: Set<String> = [],
    joinWorkspaceOutcome: WorkspaceJoinOutcome? = nil,
    onJoinChannel: (@MainActor @Sendable (JoinChannelInput) -> Void)? = nil
  ) -> WorkspaceOperations {
    func trackAndFail<T>() throws -> T {
      onNetworkCall()
      throw MlsError.InvalidInput(message: "stub")
    }
    var operations = WorkspaceOperations(
      discoverJoinedGroupsPartitioned: { _ in
        onNetworkCall()
        return discoveryResult
      },
      requestWorkspaceAdmission: { _, _ in
        onNetworkCall()
        return "jwt-admission-token"
      },
      createWorkspace: { _, _ in try trackAndFail() },
      enableChannelsForGroup: { _, _ in try trackAndFail() },
      joinWorkspace: { _, _, _ in
        onNetworkCall()
        return joinWorkspaceOutcome ?? WorkspaceJoinOutcome(joinedWorkspace: nil, discovery: discoveryResult)
      },
      createCategory: { _, _ in try trackAndFail() },
      createChannel: { _, _ in try trackAndFail() },
      isLocallyJoinedConversation: { _, convoID in locallyJoinedConversationIDs.contains(convoID) },
      joinChannel: { _, input in
        onNetworkCall()
        onJoinChannel?(input)
        return makeRedeemResult(for: input)
      },
      updateChannelCategory: { _, _ in try trackAndFail() },
      inspectWorkspaceChannelDrift: { _, _ in try trackAndFail() },
      reconcileWorkspaceChannel: { _, target in
        onNetworkCall()
        return makeReconcileOutcome(for: target)
      },
      reconcileWorkspaceEjection: { _, _ in
        onNetworkCall()
        return []
      },
      syncLocalBlockedDids: { _, _ in onNetworkCall() },
      listChannelMessagesWithBlockFlags: { _, _, _, _ in
        onNetworkCall()
        return []
      }
    )
    operations.setOd1cEnforcementEnabled = { _, _ in }
    return operations
  }

  private static func makeRedeemResult(for input: JoinChannelInput) -> RedeemInviteLinkResult {
    RedeemInviteLinkResult(
      outcome: .joinedAwaitingLeaf,
      conversationId: input.conversationId,
      sequencerDid: input.sequencerDid,
      inviteLinkId: input.inviteLinkId,
      recoveryRequestId: nil,
      joinRequest: nil
    )
  }

  private static func makeReconcileOutcome(for target: WorkspaceChannelTarget) -> ChannelReconciliationOutcome {
    ChannelReconciliationOutcome(
      conversationId: target.conversationId,
      channelSpaceUri: target.channelSpaceUri,
      channelRkey: target.channelRkey,
      removedDids: ["did:plc:ejected000000000000000"],
      updatedRoles: [],
      rotatedInviteLinkId: "link-rotated-1",
      updatedChannelSpaceRecord: true
    )
  }
}
