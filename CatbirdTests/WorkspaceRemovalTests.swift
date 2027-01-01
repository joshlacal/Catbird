import CatbirdMLSCore
import Petrel
import Testing

@testable import Catbird

@Suite("Workspace removal")
@MainActor
struct WorkspaceRemovalTests {
  private typealias Fixtures = WorkspacesPhase1TestSupport

  @Test("Someone removed from the workspace is removed from its channels without a tap")
  func removesDepartedMember() async {
    #expect(await reconciledChannels(role: .admin, departed: ["did:plc:ejected000000000000000"]) == 1)
    #expect(await reconciledChannels(role: .moderator, departed: ["did:plc:ejected000000000000000"]) == 1)
  }

  @Test("Nobody is removed when the roster is unchanged or leaves out the admin reading it")
  func ignoresUnchangedOrBrokenRoster() async {
    #expect(await reconciledChannels(role: .admin, departed: []) == 0)
    #expect(
      await reconciledChannels(
        role: .admin, departed: ["did:plc:ejected000000000000000", Fixtures.personalDID]) == 0)
  }

  @Test("Members who can't remove people, unjoined channels and unverified channels are left alone")
  func skipsChannelsTheViewerCannotModerate() async {
    let departed = ["did:plc:ejected000000000000000"]
    #expect(await reconciledChannels(role: .member, departed: departed) == 0)
    #expect(await reconciledChannels(role: .admin, departed: departed, joined: false) == 0)
    #expect(
      await reconciledChannels(
        role: .admin, departed: departed, binding: .unverifiedWorkspaceBinding(reason: "mismatch")) == 0)
  }

  private func reconciledChannels(
    role: MemberRole,
    departed: [String],
    joined: Bool = true,
    binding: WorkspaceBindingStatus = .verified
  ) async -> Int {
    let workspace = Fixtures.makeSampleWorkspace(viewerRole: role, bindingStatus: binding)
    let channel = workspace.channels[0]
    var operations = Fixtures.makeTrackingOperations(
      onNetworkCall: {},
      locallyJoinedConversationIDs: joined ? [channel.conversationId] : []
    )
    operations.inspectWorkspaceChannelDrift = { _, target in
      WorkspaceDriftReport(
        groupDid: target.groupDid,
        conversationId: target.conversationId,
        channelSpaceUri: target.channelSpaceUri,
        channelRkey: target.channelRkey,
        bindingStatus: binding,
        membersToRemove: departed,
        roleUpdates: [],
        inviteLinkRotationNeeded: !departed.isEmpty,
        affectedUnjoinedChannels: []
      )
    }
    var reconciled = 0
    let reconcile = operations.reconcileWorkspaceChannel
    operations.reconcileWorkspaceChannel = { appState, target in
      reconciled += 1
      return try await reconcile(appState, target)
    }
    let store = WorkspaceStore(operations: operations, settings: Fixtures.makeIsolatedSettings())
    let appState = AppState(
      userDID: Fixtures.personalDID, client: await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL))
    store.syncAccountContext(
      accountDID: Fixtures.personalDID, resolution: appState.workspaceSessionIdentityResolution())
    store.workspaces = [workspace]
    await store.removeDepartedMembersFromAllChannels(appState: appState)
    return reconciled
  }
}
