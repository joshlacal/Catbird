import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

/// A channel gets the server's membership check only if the account's setting was on when it was created.
@MainActor
@Suite("Workspace membership check")
struct WorkspaceMembershipCheckTests {
  private typealias Fixtures = WorkspacesPhase1TestSupport

  @Test("Creating a workspace, enabling channels and creating a channel each turn the check on first")
  func checkIsOnBeforeAnythingIsCreated() async {
    for path in CreationPath.allCases {
      let log = CallLog()
      let store = makeStore(log: log)

      await path.run(on: store, appState: await makeAppState())

      #expect(log.calls == ["enable", path.operationName])
      #expect(store.od1cEnforcementEnabled)
    }
  }

  @Test("Nothing is created when the check can't be turned on")
  func failingToTurnTheCheckOnStopsCreation() async {
    for path in CreationPath.allCases {
      let log = CallLog()
      log.failsToEnable = true
      let store = makeStore(log: log)

      await path.run(on: store, appState: await makeAppState())

      #expect(log.calls == ["enable"])
      #expect(!store.od1cEnforcementEnabled)
      #expect(store.statusBannerError != nil)
    }
  }

  @Test("With the check on, a channel that has an invite link is joined by link and one without is not")
  func joinPathFollowsTheChannelRecord() async throws {
    let log = CallLog()
    let store = makeStore(log: log)
    store.od1cEnforcementEnabled = true
    let workspace = Fixtures.makeSampleWorkspace()
    store.workspaces = [workspace]
    let appState = await makeAppState()
    let linked = try #require(workspace.channels.first { $0.inviteSecret != nil && $0.inviteLinkId != nil })
    var linkless = linked
    linkless.inviteSecret = nil

    #expect(await store.joinChannelIfNeeded(appState: appState, workspace: workspace, channel: linked))
    #expect(log.calls == ["joinByLink"])

    log.calls = []
    #expect(await store.joinChannelIfNeeded(appState: appState, workspace: workspace, channel: linkless))
    #expect(log.calls == ["joinWithToken"])
  }

  private func makeAppState() async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: Fixtures.personalDID, client: client)
  }

  private func makeStore(log: CallLog) -> WorkspaceStore {
    var operations = Fixtures.makeTrackingOperations(
      onNetworkCall: {},
      onJoinChannel: { _ in log.calls.append("joinByLink") }
    )
    operations.setOd1cEnforcementEnabled = { _, enabled in
      #expect(enabled)
      log.calls.append("enable")
      if log.failsToEnable { throw MlsError.InvalidInput(message: "stub") }
    }
    operations.createWorkspace = { _, _ in
      log.calls.append("createWorkspace")
      throw MlsError.InvalidInput(message: "stub")
    }
    operations.enableChannelsForGroup = { _, _ in
      log.calls.append("enableChannels")
      throw MlsError.InvalidInput(message: "stub")
    }
    operations.createChannel = { _, _ in
      log.calls.append("createChannel")
      throw MlsError.InvalidInput(message: "stub")
    }
    operations.joinChannelWithDelegation = { _, input in
      log.calls.append("joinWithToken")
      return RedeemInviteLinkResult(
        outcome: .joinedAwaitingLeaf,
        conversationId: input.conversationId,
        sequencerDid: input.sequencerDid,
        inviteLinkId: "",
        recoveryRequestId: nil,
        joinRequest: nil
      )
    }
    return WorkspaceStore(operations: operations, settings: Fixtures.makeIsolatedSettings())
  }
}

@MainActor
private final class CallLog {
  var calls: [String] = []
  var failsToEnable = false
}

private enum CreationPath: CaseIterable {
  case workspace
  case enableChannels
  case channel

  var operationName: String {
    switch self {
    case .workspace: "createWorkspace"
    case .enableChannels: "enableChannels"
    case .channel: "createChannel"
    }
  }

  @MainActor
  func run(on store: WorkspaceStore, appState: AppState) async {
    switch self {
    case .workspace:
      await store.createWorkspace(
        appState: appState,
        draft: WorkspaceCreationDraft(
          displayName: "Birders",
          handle: "birders",
          description: nil,
          joinPolicy: "approval",
          historyVisibility: .rollingDays(rollingDays: 7),
          useCustomHost: false,
          customHostOrigin: ""
        )
      )
    case .enableChannels:
      await store.enableChannels(
        appState: appState,
        for: JoinedGroupWithoutChannels(
          groupDid: WorkspacesPhase1TestSupport.externalGroupDID,
          handle: "forum.groups.tidder.online",
          displayName: "Tidder Forum",
          description: nil,
          hostOrigin: "https://groups.tidder.online",
          hostDid: "did:web:groups.tidder.online",
          memberCount: 42,
          viewerRoles: ["admin"],
          viewerIsAdmin: true
        )
      )
    case .channel:
      await store.createChannel(
        appState: appState,
        workspace: WorkspacesPhase1TestSupport.makeSampleWorkspace(),
        draft: WorkspaceChannelDraft(
          name: "release-notes",
          topic: nil,
          categoryRkey: nil,
          postPolicy: .allMembers,
          historyPolicy: .shared,
          rollingDays: nil,
          isPrivateRoleGated: false,
          allowedRoles: []
        )
      )
    }
  }
}
