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
      inviteLinkId: nil,
      inviteSecret: nil,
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

  static func makeTrackingOperations(
    onNetworkCall: @escaping @MainActor @Sendable () -> Void,
    discoveryResult: WorkspaceDiscoveryResult = WorkspaceDiscoveryResult(workspaces: [], withoutChannels: [])
  ) -> WorkspaceOperations {
    func trackAndFail<T>() throws -> T {
      onNetworkCall()
      throw MlsError.InvalidInput(message: "stub")
    }
    return WorkspaceOperations(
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
        return nil
      },
      createCategory: { _, _ in try trackAndFail() },
      createChannel: { _, _ in try trackAndFail() },
      joinChannel: { _, _ in try trackAndFail() },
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
