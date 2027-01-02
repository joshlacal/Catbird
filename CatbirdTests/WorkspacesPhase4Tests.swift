import CatbirdMLSCore
import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Wave 4 OD-1C Binding & Outage Banner (W4-2)")
@MainActor
struct WorkspacesPhase4Tests {
  private typealias Fixtures = WorkspacesPhase1TestSupport
  private static let accountDID = Fixtures.personalDID
  private static let channelConvoID = "convo-general-001"
  private static let channelSpaceURI = "at:space/\(Fixtures.groupDID)/blue.catbird.chat.channels/default"

  @Test("Wave 4 SpacesUnsupportedByPds shows clear legacy-PDS error while generic 400 InvalidRequest never does")
  func test_wave4_spaces_unsupported_by_pds_error_mapping() {
    let legacyPdsError = MlsFfiError.SpacesUnsupportedByPds(
      pdsEndpoint: "https://legacy-pds.example",
      reason: "XRPCNotSupported: com.atproto.space.getDelegationToken"
    )
    let copy = WorkspaceOd1cErrorCopy.message(for: legacyPdsError)
    #expect(copy?.contains("Personal Data Server") == true)
    #expect(copy?.contains("Spaces") == true)
    #expect(ChatFailureMessage.text(for: legacyPdsError, context: .sendMessage) == copy)
    #expect(UserFacingError.message(for: legacyPdsError, action: "join channel") == copy)

    let generic400 = MlsFfiError.Internal(message: "HTTP 400 InvalidRequest: missing aud parameter")
    #expect(WorkspaceOd1cErrorCopy.message(for: generic400) == nil)
    #expect(
      !MLSClientCoordinator.isLegacyPdsSpacesUnsupported(
        status: 400,
        body: Data(#"{"error":"InvalidRequest","message":"bad aud"}"#.utf8)
      )
    )
    #expect(
      MLSClientCoordinator.isLegacyPdsSpacesUnsupported(
        status: 404,
        body: Data(#"{"error":"XRPCNotSupported","message":"com.atproto.space.getDelegationToken"}"#.utf8)
      )
    )
  }

  @Test("Wave 4 OD-1C setWorkspaceBinding, strip static inviteSecret, and linkless delegation join")
  func test_wave4_od1c_binding_strip_secret_and_linkless_join() async {
    let probe = Od1cBindingProbe()
    let store = WorkspaceStore(
      operations: Self.makeOd1cBindingOps(probe: probe),
      settings: Fixtures.makeIsolatedSettings()
    )
    let workspace = Fixtures.makeSampleWorkspace()
    store.workspaces = [workspace]
    let channel = workspace.channels[0]
    let appState = await Self.makeAppState()

    probe.failPublicRead = true
    let rejected = await store.setChannelWorkspaceBinding(appState: appState, workspace: workspace, channel: channel)
    #expect(rejected == nil && store.statusBannerError?.contains("private channel Space") == true)

    probe.failPublicRead = false
    let bound = await store.setChannelWorkspaceBinding(appState: appState, workspace: workspace, channel: channel)
    #expect(bound?.stateVersion == 3 && probe.capturedBinding?.groupDid == workspace.groupDid)
    #expect(store.channelOd1cEnabledByConversationID[channel.conversationId] == true)

    let stripped = await store.stripLegacyChannelInviteSecret(
      appState: appState,
      workspace: workspace,
      channel: channel
    )
    #expect(stripped?.inviteSecret == nil && store.workspaces[0].channels[0].inviteSecret == nil)

    let joined = await store.joinChannelIfNeeded(
      appState: appState,
      workspace: store.workspaces[0],
      channel: store.workspaces[0].channels[0]
    )
    #expect(joined && probe.didCallLinklessJoin && !probe.didCallLegacyJoin)
  }

  @Test("Wave 4 Policy B stale-allow banner is non-blocking, auto-clears on recovery, and 429 never grants stale-allow")
  func test_wave4_policy_b_outage_banner_non_blocking_and_429_isolation() async throws {
    let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
    var currentOutage = Self.makeOutageState(active: true, graceExpiresAt: nowMs + 10 * 60 * 1_000, retryAfter: nil)
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.getChannelAuthOutageState = { _, _ in currentOutage }

    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    store.workspaces = [Fixtures.makeSampleWorkspace()]
    let appState = await Self.makeAppState()

    await store.refreshChannelAuthOutageState(appState: appState, conversationId: Self.channelConvoID)
    let context = try #require(store.channelContext(for: Self.channelConvoID))
    #expect(context.statusBanners.contains { $0.id == "od1c-stale-allow" })

    let controller = MLSConversationDetailController(conversationId: Self.channelConvoID)
    let dataSource = MLSConversationDataSource(
      conversationId: Self.channelConvoID,
      currentUserDID: Self.accountDID,
      appState: nil,
      actionPerformer: MLSMessageActionPerformer(edit: { _, _, _ in }, unsend: { _, _ in }),
      pendingSendStore: nil,
      isWorkspaceChannel: true
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    controller.dataSource = dataSource
    controller.workspaceChannelContext = context

    #expect(
      MLSTopBannersView.hasAnyBanner(
        conversationId: Self.channelConvoID,
        controller: controller,
        dataSource: dataSource,
        isUploading: false,
        syncIncomplete: false
      )
    )
    #expect(controller.showsComposer && !controller.isComposerBlockedByPostPolicy)

    let rateLimited = Self.makeOutageState(active: false, graceExpiresAt: nil, retryAfter: 45)
    let ratePresentation = try #require(WorkspaceOd1cOutagePresentation.evaluate(rateLimited, nowMs: nowMs))
    #expect(!ratePresentation.isPolicyBStaleAllow && ratePresentation.message.contains("45"))

    currentOutage = Self.makeOutageState(active: false, graceExpiresAt: nil, retryAfter: nil)
    await store.refreshChannelAuthOutageState(appState: appState, conversationId: Self.channelConvoID)
    #expect(store.channelAuthOutageByConversationID[Self.channelConvoID] == nil)
    #expect(store.channelContext(for: Self.channelConvoID)?.statusBanners.isEmpty == true)
  }
}

extension WorkspacesPhase4Tests {
  private static func makeAppState() async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: Self.accountDID, client: client)
  }

  private static func makeOutageState(
    active: Bool,
    graceExpiresAt: Int64?,
    retryAfter: UInt64?
  ) -> ChannelAuthOutageState {
    ChannelAuthOutageState(
      active: active,
      groupDid: Fixtures.groupDID,
      channelSpaceUri: Self.channelSpaceURI,
      staleGraceExpiresAt: graceExpiresAt,
      retryAfterSeconds: retryAfter,
      message: active ? "HTTP 503" : nil
    )
  }

  private static func makeOd1cBindingOps(probe: Od1cBindingProbe) -> WorkspaceOperations {
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.isLocallyJoinedConversation = { _, _ in false }
    ops.joinChannel = { _, _ in
      probe.didCallLegacyJoin = true
      throw MlsError.InvalidInput(message: "legacy join should not be called")
    }
    ops.joinChannelWithDelegation = { _, input in
      probe.didCallLinklessJoin = true
      return RedeemInviteLinkResult(
        outcome: .joinedAwaitingLeaf,
        conversationId: input.conversationId,
        sequencerDid: input.sequencerDid,
        inviteLinkId: "",
        recoveryRequestId: nil,
        joinRequest: nil
      )
    }
    ops.setWorkspaceBinding = { _, convoId, binding in
      if probe.failPublicRead {
        throw MlsFfiError.PublicReadSpaceForbidden(
          channelSpaceUri: binding.channelSpaceUri,
          reason: "publicRead must be false"
        )
      }
      probe.capturedBinding = binding
      return SetWorkspaceBindingResult(conversationId: convoId, seq: 12, stateVersion: 3, binding: binding)
    }
    ops.stripChannelInviteSecret = { _, target in
      Self.strippedChannelRecord(for: target)
    }
    return ops
  }

  private static func strippedChannelRecord(for target: WorkspaceChannelTarget) -> ChannelRecordDto {
    let sample = Fixtures.makeSampleWorkspace().channels[0]
    return ChannelRecordDto(
      rkey: target.channelRkey,
      spaceUri: target.channelSpaceUri,
      channelMode: sample.channelMode,
      conversationId: target.conversationId,
      sequencerDid: sample.sequencerDid,
      categoryRkey: sample.categoryRkey,
      name: sample.name,
      topic: sample.topic,
      order: sample.order,
      historyPolicy: sample.historyPolicy,
      rollingDays: sample.rollingDays,
      postPolicy: sample.postPolicy,
      inviteLinkId: sample.inviteLinkId,
      inviteSecret: nil,
      inviteMode: sample.inviteMode,
      archived: sample.archived,
      createdAt: sample.createdAt,
      bindingStatus: .verified
    )
  }
}

@MainActor
private final class Od1cBindingProbe {
  var didCallLinklessJoin = false
  var didCallLegacyJoin = false
  var capturedBinding: WorkspaceBinding?
  var failPublicRead = false
}
