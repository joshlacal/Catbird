import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Messages held while someone who left can still read a channel")
@MainActor
struct WorkspaceSendHoldTests {
  private typealias Fixtures = WorkspacesPhase1TestSupport
  private static let departed = "did:plc:ejected000000000000000"

  private struct Setup {
    let store: WorkspaceStore
    let appState: AppState
    let host: Host
    let channel: String
  }

  /// A fake workspace host whose answers change between sends.
  @MainActor
  private final class Host {
    var departed: [String] = []
    var reachable = true
    var binding: WorkspaceBindingStatus = .verified
    var removalWorks = true
    var checks = 0
    var removals = 0
  }

  @Test("A member's message is held until the departed person is out of the channel")
  func holdsForMember() async throws {
    let setup = await makeStore(role: .member)
    setup.host.departed = [Self.departed]
    await #expect(throws: ChannelSendHold.departedMemberPresent) {
      try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
    }
    #expect(setup.host.removals == 0)
    setup.host.departed = []
    try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
  }

  @Test("An admin's app removes the person first, then lets the message go", arguments: [true, false])
  func adminRemovesFirst(removalWorks: Bool) async throws {
    let setup = await makeStore(role: .admin)
    setup.host.departed = [Self.departed]
    setup.host.removalWorks = removalWorks
    if removalWorks {
      try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
    } else {
      await #expect(throws: ChannelSendHold.departedMemberPresent) {
        try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
      }
    }
    #expect(setup.host.removals == 1)
  }

  @Test("Nobody is removed on a list that leaves out the admin, and the message is held")
  func brokenRosterHolds() async {
    let setup = await makeStore(role: .admin)
    setup.host.departed = [Self.departed, Fixtures.personalDID]
    await #expect(throws: ChannelSendHold.departedMemberPresent) {
      try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
    }
    #expect(setup.host.removals == 0)
  }

  @Test("A burst of messages makes one check, and a later message checks again")
  func reusesRecentCheck() async throws {
    let setup = await makeStore(role: .member)
    let start = Date()
    try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel, now: start)
    try await setup.store.requireNoDepartedMembers(
      appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(29))
    #expect(setup.host.checks == 1)
    setup.host.departed = [Self.departed]
    await #expect(throws: ChannelSendHold.departedMemberPresent) {
      try await setup.store.requireNoDepartedMembers(
        appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(31))
    }
  }

  @Test("During an outage, sending continues for 15 minutes after a clean check")
  func outage() async throws {
    let setup = await makeStore(role: .member)
    setup.host.reachable = false
    await #expect(throws: ChannelSendHold.membershipUnchecked) {
      try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
    }
    setup.host.reachable = true
    let start = Date()
    try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel, now: start)
    setup.host.reachable = false
    try await setup.store.requireNoDepartedMembers(
      appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(14 * 60))
    await #expect(throws: ChannelSendHold.membershipUnchecked) {
      try await setup.store.requireNoDepartedMembers(
        appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(16 * 60))
    }
  }

  @Test("An outage doesn't release a message when someone is known to have left")
  func outageAfterDeparture() async throws {
    let setup = await makeStore(role: .member)
    let start = Date()
    try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel, now: start)
    setup.host.departed = [Self.departed]
    await #expect(throws: ChannelSendHold.departedMemberPresent) {
      try await setup.store.requireNoDepartedMembers(
        appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(60))
    }
    setup.host.reachable = false
    await #expect(throws: ChannelSendHold.departedMemberPresent) {
      try await setup.store.requireNoDepartedMembers(
        appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(61))
    }
  }

  @Test("Other chats are never checked, but a known channel whose workspace didn't load is held")
  func unknownConversations() async throws {
    let setup = await makeStore(role: .member)
    try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: "direct-chat")
    #expect(setup.host.checks == 0)
    setup.store.workspaces = []
    setup.store.lastDiscoveredAt = Date()
    await #expect(throws: ChannelSendHold.membershipUnchecked) {
      try await setup.store.requireNoDepartedMembers(appState: setup.appState, conversationID: setup.channel)
    }
  }

  @Test("A channel its workspace stops listing is held at once, even after a clean check")
  func unlistedChannel() async throws {
    let setup = await makeStore(role: .member)
    let start = Date()
    try await setup.store.requireNoDepartedMembers(
      appState: setup.appState, conversationID: setup.channel, now: start)
    setup.host.binding = .channelUnlinked
    for delay in [31.0, 32.0] {
      await #expect(throws: ChannelSendHold.membershipUnchecked) {
        try await setup.store.requireNoDepartedMembers(
          appState: setup.appState, conversationID: setup.channel, now: start.addingTimeInterval(delay))
      }
    }
  }

  @Test("A channel is remembered as soon as it is added, not only after the next refresh")
  func remembersAddedChannel() async {
    let setup = await makeStore(role: .admin)
    let workspace = setup.store.workspaces[0]
    setup.store.workspaces = []
    #expect(!setup.store.settings.isKnownWorkspaceChannel("new-channel", for: Fixtures.personalDID))
    var channel = workspace.channels[0]
    channel.conversationId = "new-channel"
    setup.store.upsertWorkspace(workspace)
    setup.store.appendChannel(channel, toWorkspace: workspace.groupDid)
    #expect(setup.store.settings.isKnownWorkspaceChannel("new-channel", for: Fixtures.personalDID))
  }

  private func makeStore(role: MemberRole) async -> Setup {
    let host = Host()
    let workspace = Fixtures.makeSampleWorkspace(viewerRole: role)
    let channel = workspace.channels[0].conversationId
    var operations = Fixtures.makeTrackingOperations(onNetworkCall: {}, locallyJoinedConversationIDs: [channel])
    operations.inspectWorkspaceChannelDrift = { _, target in
      host.checks += 1
      guard host.reachable else { throw URLError(.cannotConnectToHost) }
      return WorkspaceDriftReport(
        groupDid: target.groupDid,
        conversationId: target.conversationId,
        channelSpaceUri: target.channelSpaceUri,
        channelRkey: target.channelRkey,
        bindingStatus: host.binding,
        membersToRemove: host.departed,
        roleUpdates: [],
        inviteLinkRotationNeeded: !host.departed.isEmpty,
        affectedUnjoinedChannels: []
      )
    }
    let reconcile = operations.reconcileWorkspaceChannel
    operations.reconcileWorkspaceChannel = { appState, target in
      host.removals += 1
      guard host.removalWorks else { throw MlsError.InvalidState(message: "StaleCoordinates") }
      host.departed = []
      return try await reconcile(appState, target)
    }
    let store = WorkspaceStore(operations: operations, settings: Fixtures.makeIsolatedSettings())
    let appState = AppState(
      userDID: Fixtures.personalDID, client: await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL))
    store.syncAccountContext(
      accountDID: Fixtures.personalDID, resolution: appState.workspaceSessionIdentityResolution())
    store.workspaces = [workspace]
    return Setup(store: store, appState: appState, host: host, channel: channel)
  }
}
