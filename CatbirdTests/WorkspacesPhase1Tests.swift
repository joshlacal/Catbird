import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Wave 1B Workspaces & #channels (Review Focus #3 & #5)")
@MainActor
struct WorkspacesPhase1Tests {
  private typealias Fixtures = WorkspacesPhase1TestSupport

  @Test("Fresh Bluesky sign-in hides Workspace rail and performs ZERO workspace/group-host/mls-ds calls")
  func test_fresh_signin_zero_workspace_network_and_hidden_rail() async {
    let settings = Fixtures.makeIsolatedSettings()
    var networkCallCount = 0
    let ops = Fixtures.makeTrackingOperations(onNetworkCall: { networkCallCount += 1 })
    let store = WorkspaceStore(operations: ops, settings: settings)

    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fixtures.personalDID, client: client)

    #expect(!settings.hasOptedIntoWorkspaces(for: Fixtures.personalDID))
    let didRunNetwork = await store.refreshIfPermitted(appState: appState, forceUserInitiated: false)

    #expect(!didRunNetwork)
    #expect(networkCallCount == 0)
    #expect(!store.shouldShowRail)
    #expect(store.workspaces.isEmpty)
    #expect(store.selection == .directMessages)
  }

  @Test("Acting as @group via @member routes chat to approving member and hard-blocks groupDid enrollDevice")
  func test_group_session_routes_chat_to_approving_member() {
    let store = WorkspaceStore(
      operations: Fixtures.makeTrackingOperations(onNetworkCall: {}),
      settings: Fixtures.makeIsolatedSettings()
    )
    let fixture = Fixtures.makeGroupSessionAccounts()

    let routed = WorkspaceSessionIdentityResolver.resolve(
      input: fixture.input,
      signedInAccounts: [fixture.personal, fixture.group]
    )
    #expect(routed.isGroupSession && routed.allowsMLSRuntime)
    #expect(routed.effectiveMLSActorDID == Fixtures.personalDID)
    #expect(routed.actingGroupDID == Fixtures.groupDID)
    #expect(routed.actingAsBannerLabel == "Acting as @team.groups.catbird.blue via @alice.bsky.social")

    store.syncAccountContext(accountDID: Fixtures.groupDID, resolution: routed)
    #expect(store.shouldShowRail && store.selection == .workspace(Fixtures.groupDID))
    #expect(store.actingGroupPlaceholder?.groupDid == Fixtures.groupDID)

    #expect(
      throws: WorkspaceMLSIdentityError.groupDidCannotEnroll(
        groupDid: Fixtures.groupDID,
        memberDid: Fixtures.personalDID
      )
    ) {
      _ = try WorkspaceSessionIdentityResolver.assertCanEnrollDevice(
        sessionDID: Fixtures.groupDID,
        approvingMemberDID: Fixtures.personalDID
      )
    }

    let missingMember = WorkspaceSessionIdentityResolver.resolve(
      input: fixture.input,
      signedInAccounts: [fixture.group]
    )
    #expect(missingMember.isGroupSession && !missingMember.allowsMLSRuntime)
    #expect(missingMember.effectiveMLSActorDID == nil)
    #expect(missingMember.memberDisplayLabel == "@alice.bsky.social")
    #expect(!missingMember.memberDisplayLabel.contains("did:"))
  }

  @Test("Option A rail auto-hides pre-opt-in and reveals on opt-in, workspace discovery, or active group session")
  func test_rail_auto_hide_and_reveal_transitions() {
    #expect(
      !WorkspaceRailVisibility.shouldShowRail(hasOptedIn: false, chatEnabledWorkspaceCount: 0, isGroupSession: false))
    #expect(
      WorkspaceRailVisibility.shouldShowRail(hasOptedIn: true, chatEnabledWorkspaceCount: 0, isGroupSession: false))
    #expect(
      WorkspaceRailVisibility.shouldShowRail(hasOptedIn: false, chatEnabledWorkspaceCount: 1, isGroupSession: false))
    #expect(
      WorkspaceRailVisibility.shouldShowRail(hasOptedIn: false, chatEnabledWorkspaceCount: 0, isGroupSession: true))
  }

  @Test("External Atmosphere Groups partition into chat-enabled workspaces vs admin/member unenabled groups")
  func test_external_group_partitioning() async {
    let settings = Fixtures.makeIsolatedSettings()
    settings.enableMLSChat(for: Fixtures.personalDID)
    let adminGroup = JoinedGroupWithoutChannels(
      groupDid: Fixtures.externalGroupDID,
      handle: "forum.groups.tidder.online",
      displayName: "Tidder Forum",
      description: nil,
      hostOrigin: "https://groups.tidder.online",
      hostDid: "did:web:groups.tidder.online",
      memberCount: 42,
      viewerRoles: ["admin"],
      viewerIsAdmin: true
    )
    let memberGroup = JoinedGroupWithoutChannels(
      groupDid: Fixtures.memberOnlyExternalDID,
      handle: "vault.drive.example.org",
      displayName: "Team Drive",
      description: nil,
      hostOrigin: "https://groups.example.org",
      hostDid: "did:web:groups.example.org",
      memberCount: 9,
      viewerRoles: ["member"],
      viewerIsAdmin: false
    )
    var calls = 0
    let ops = Fixtures.makeTrackingOperations(
      onNetworkCall: { calls += 1 },
      discoveryResult: WorkspaceDiscoveryResult(
        workspaces: [Fixtures.makeSampleWorkspace()],
        withoutChannels: [adminGroup, memberGroup]
      )
    )
    let store = WorkspaceStore(operations: ops, settings: settings)
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fixtures.personalDID, client: client)

    let refreshed = await store.refreshIfPermitted(appState: appState, forceUserInitiated: true)
    #expect(refreshed)
    #expect(calls >= 1)
    #expect(store.shouldShowRail)
    #expect(store.workspaces.map(\.groupDid) == [Fixtures.groupDID])
    #expect(
      store.groupsWithoutChannels.first(where: { $0.groupDid == Fixtures.externalGroupDID })?.viewerIsAdmin == true)
    #expect(
      store.groupsWithoutChannels.first(where: { $0.groupDid == Fixtures.memberOnlyExternalDID })?.viewerIsAdmin
        == false)
  }

  @Test(
    "Local Bluesky block collapsing flags blocked channel messages and toggles reveal without pairwise network calls")
  func test_local_block_collapse_and_reveal() {
    let blocked = MLSMessageAdapter(
      id: "msg-blocked-42",
      convoID: "convo-general-001",
      text: "Blocked sender message",
      senderDID: "did:plc:blockedpeer000000000000",
      currentUserDID: Fixtures.personalDID,
      sentAt: Date(),
      isCollapsedByLocalBlock: true
    )
    let normal = MLSMessageAdapter(
      id: "msg-normal-43",
      convoID: "convo-general-001",
      text: "Regular message",
      senderDID: "did:plc:friend00000000000000000",
      currentUserDID: Fixtures.personalDID,
      sentAt: Date(),
      isCollapsedByLocalBlock: false
    )
    #expect(blocked.isCollapsedByLocalBlock)
    #expect(!normal.isCollapsedByLocalBlock)
    #expect(blocked.renderSignature != normal.renderSignature)

    let store = WorkspaceStore(
      operations: Fixtures.makeTrackingOperations(onNetworkCall: {}),
      settings: Fixtures.makeIsolatedSettings()
    )
    #expect(!store.isBlockedMessageRevealed(blocked.id))
    store.toggleBlockedMessageReveal(blocked.id)
    #expect(store.isBlockedMessageRevealed(blocked.id))
    store.toggleBlockedMessageReveal(blocked.id)
    #expect(!store.isBlockedMessageRevealed(blocked.id))
  }

  @Test("postPolicy gates composer by role and shows megaphone badge for restricted channels")
  func test_channel_post_policy_gating_and_megaphone_badge() {
    let memberAdminsOnly = WorkspaceChannelPermissions.evaluate(postPolicy: .adminsOnly, viewerRole: .member)
    #expect(
      !memberAdminsOnly.canPost && memberAdminsOnly.showsMegaphoneBadge && memberAdminsOnly.composerBlockedReason != nil
    )

    let adminAdminsOnly = WorkspaceChannelPermissions.evaluate(postPolicy: .adminsOnly, viewerRole: .admin)
    #expect(
      adminAdminsOnly.canPost && adminAdminsOnly.showsMegaphoneBadge && adminAdminsOnly.composerBlockedReason == nil)

    let modModsOnly = WorkspaceChannelPermissions.evaluate(postPolicy: .moderatorsAndAdmins, viewerRole: .moderator)
    #expect(modModsOnly.canPost && modModsOnly.showsMegaphoneBadge)

    let memberModsOnly = WorkspaceChannelPermissions.evaluate(postPolicy: .moderatorsAndAdmins, viewerRole: .member)
    #expect(!memberModsOnly.canPost && memberModsOnly.showsMegaphoneBadge)

    let memberOpen = WorkspaceChannelPermissions.evaluate(postPolicy: .allMembers, viewerRole: .member)
    #expect(memberOpen.canPost && !memberOpen.showsMegaphoneBadge)
  }

  @Test("Drift banner appears for admins/moderators with 1-tap Reconcile and clears upon reconciliation")
  func test_drift_banner_and_non_blocking_status_banners() async {
    var reconcileCalls = 0
    let ops = Fixtures.makeTrackingOperations(onNetworkCall: { reconcileCalls += 1 })
    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fixtures.personalDID, client: client)

    let modWorkspace = Fixtures.makeSampleWorkspace(
      viewerRole: .moderator,
      bindingStatus: .hostUnreachable(reason: "503")
    )
    let channel = modWorkspace.channels[0]
    store.workspaces = [modWorkspace]
    store.driftReportsByConversationID[channel.conversationId] = WorkspaceDriftReport(
      groupDid: modWorkspace.groupDid,
      conversationId: channel.conversationId,
      channelSpaceUri: channel.spaceUri,
      channelRkey: channel.rkey,
      bindingStatus: .verified,
      membersToRemove: ["did:plc:ejected000000000000000"],
      roleUpdates: [],
      inviteLinkRotationNeeded: true,
      affectedUnjoinedChannels: ["convo-eng-002"]
    )

    let banners = store.channelContext(for: channel.conversationId)?.statusBanners ?? []
    #expect(banners.contains(where: { $0.id == "host-unreachable" && $0.tone == .warning }))
    #expect(banners.contains(where: { $0.id == "roster-drift" && $0.tone == .warning }))

    let outcome = await store.reconcileDrift(appState: appState, workspace: modWorkspace, channel: channel)
    #expect(outcome?.rotatedInviteLinkId == "link-rotated-1")
    #expect(reconcileCalls == 1)
    #expect(store.driftReportsByConversationID[channel.conversationId] == nil)

    store.workspaces = [Fixtures.makeSampleWorkspace(viewerRole: .member, bindingStatus: .channelUnlinked)]
    #expect(
      store.channelContext(for: channel.conversationId)?.statusBanners.contains(where: { $0.id == "channel-unlinked" })
        == true)

    store.workspaces = [
      Fixtures.makeSampleWorkspace(
        viewerRole: .member,
        bindingStatus: .unverifiedWorkspaceBinding(reason: "groupDid mismatch")
      )
    ]
    #expect(
      store.channelContext(for: channel.conversationId)?.statusBanners.contains(where: {
        $0.id == "unverified-binding" && $0.tone == .danger
      }) == true)
  }

  @Test("Workspace channels are excluded from DMs inbox IDs and auto-drift respects role and binding")
  func test_channel_dm_partition_and_auto_drift_eligibility() {
    let store = WorkspaceStore(
      operations: Fixtures.makeTrackingOperations(onNetworkCall: {}),
      settings: Fixtures.makeIsolatedSettings()
    )
    let adminWorkspace = Fixtures.makeSampleWorkspace(viewerRole: .admin, bindingStatus: .verified)
    store.workspaces = [adminWorkspace]

    let channelIDs = store.allChannelConversationIDs
    #expect(channelIDs == ["convo-general-001"])
    #expect(!channelIDs.contains("dm-alice-bob-001"))

    let adminVerified = store.channelContext(for: "convo-general-001")
    #expect(adminVerified?.shouldAutoInspectDrift == true)

    store.workspaces = [Fixtures.makeSampleWorkspace(viewerRole: .member, bindingStatus: .verified)]
    #expect(store.channelContext(for: "convo-general-001")?.shouldAutoInspectDrift == false)

    store.workspaces = [
      Fixtures.makeSampleWorkspace(viewerRole: .admin, bindingStatus: .hostUnreachable(reason: "timeout"))
    ]
    #expect(store.channelContext(for: "convo-general-001")?.shouldAutoInspectDrift == false)
  }
}

extension WorkspacesPhase1Tests {
  @Test("Blocking in a workspace channel never auto-leaves; DM blocking honors leave toggle")
  func test_channel_block_never_auto_leaves() {
    #expect(
      !BlockChatSenderSheet.shouldLeaveConversationAfterBlock(
        conversationId: "convo-general-001", isWorkspaceChannel: true, leaveToggleOn: true
      ))
    #expect(
      BlockChatSenderSheet.shouldLeaveConversationAfterBlock(
        conversationId: "dm-001", isWorkspaceChannel: false, leaveToggleOn: true
      ))
    #expect(
      !BlockChatSenderSheet.shouldLeaveConversationAfterBlock(
        conversationId: "dm-001", isWorkspaceChannel: false, leaveToggleOn: false
      ))
  }

  @Test("joinChannelIfNeeded skips invite redemption when already locally joined and redeems when unjoined")
  func test_join_channel_skips_redeem_when_locally_joined() async {
    let workspace = Fixtures.makeSampleWorkspace()
    let channel = workspace.channels[0]
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fixtures.personalDID, client: client)

    var joinedCalls = 0
    let joinedStore = WorkspaceStore(
      operations: Fixtures.makeTrackingOperations(
        onNetworkCall: { joinedCalls += 1 },
        locallyJoinedConversationIDs: [channel.conversationId]
      ),
      settings: Fixtures.makeIsolatedSettings()
    )
    #expect(await joinedStore.joinChannelIfNeeded(appState: appState, workspace: workspace, channel: channel))
    #expect(joinedCalls == 0)

    var unjoinedCalls = 0
    let unjoinedStore = WorkspaceStore(
      operations: Fixtures.makeTrackingOperations(onNetworkCall: { unjoinedCalls += 1 }),
      settings: Fixtures.makeIsolatedSettings()
    )
    #expect(await unjoinedStore.joinChannelIfNeeded(appState: appState, workspace: workspace, channel: channel))
    #expect(unjoinedCalls == 1)
  }

  @Test("Workspace join matching, host endpoint resolution, 409 AlreadyMember, and unverified placeholder role")
  func test_join_matching_host_resolution_and_placeholder_role() async {
    let firstWS = Fixtures.makeSampleWorkspace()
    let secondWS = Fixtures.makeSecondWorkspace(conversationID: "convo-eng-999")
    #expect(
      WorkspaceOperations.matchingWorkspace(forConversationID: "convo-eng-999", in: [firstWS, secondWS])?.groupDid
        == secondWS.groupDid)

    let subdomain = WorkspaceOperations.resolveHostEndpoint(
      groupDID: "did:web:team.groups.catbird.blue",
      resolvedPDSURL: URL(string: "https://groups.catbird.blue")
    )
    #expect(subdomain.origin == "https://groups.catbird.blue" && subdomain.did == "did:web:groups.catbird.blue")

    let pathFallback = WorkspaceOperations.resolveHostEndpoint(
      groupDID: "did:web:example.org:groups:team",
      resolvedPDSURL: nil
    )
    #expect(pathFallback.origin == CatbirdWorkspaceDefaults.defaultGroupHostOrigin)

    let conflict = ATProtoXRPCError(error: "AlreadyMember", message: "Already a member", statusCode: 409)
    #expect(WorkspaceOperations.isAlreadyMemberJoinError(conflict))

    let unenabled = Fixtures.makeUnenabledGroup()
    let ops = Fixtures.makeTrackingOperations(
      onNetworkCall: {},
      joinWorkspaceOutcome: WorkspaceJoinOutcome(
        joinedWorkspace: nil,
        discovery: WorkspaceDiscoveryResult(workspaces: [], withoutChannels: [unenabled])
      )
    )
    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Fixtures.personalDID, client: client)
    #expect(await store.joinWorkspace(appState: appState, identifier: "community.tidder.social") == nil)
    #expect(store.groupsWithoutChannels.map(\.groupDid) == [Fixtures.externalGroupDID])

    let fixture = Fixtures.makeGroupSessionAccounts()
    let resolution = WorkspaceSessionIdentityResolver.resolve(
      input: fixture.input, signedInAccounts: [fixture.personal, fixture.group]
    )
    store.syncAccountContext(accountDID: fixture.group.did, resolution: resolution)
    #expect(store.actingGroupPlaceholder?.viewerIsAdmin == false)
    #expect(store.actingGroupPlaceholder?.hostOrigin.isEmpty == true)
  }

  @Test("MLSConversationDataSource preserves explicit workspace channel flag across group-session routing")
  func test_datasource_preserves_workspace_channel_flag_for_group_session() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let memberAppState = AppState(userDID: Fixtures.personalDID, client: client)
    let source = MLSConversationDataSource(
      conversationId: "convo-general-001",
      currentUserDID: Fixtures.personalDID,
      appState: memberAppState,
      isWorkspaceChannel: true
    )
    #expect(source.isWorkspaceChannelForTesting)
  }
}
