import CatbirdMLSCore
import Foundation
import Petrel
import Testing
import UserNotifications

@testable import Catbird

@Suite("Wave 2 Scalable Channels UI & NSE (Task W2-4)")
@MainActor
struct WorkspacesPhase2Tests {
  private typealias Fixtures = WorkspacesPhase1TestSupport
  private static let accountDID = "did:plc:alicepersonal00000000000"
  private static let channelConvoID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"

  @Test("Paginated Member Drawer walks cursor pages, tracks counts, and marks dormant leaves")
  func test_paginated_member_drawer_cursor_and_dormant_badges() async {
    var requestedCursors: [String?] = []
    var requestedVersions: [Int64?] = []
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.getConversationRosterPage = { _, convoId, cursor, _, version in
      requestedCursors.append(cursor)
      requestedVersions.append(version)
      return Self.makeTwoPageRoster(conversationId: convoId, cursor: cursor, version: 4)
    }

    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let appState = await Self.makeAppState()
    let roster = WorkspaceChannelRosterState(conversationId: Self.channelConvoID)

    await roster.loadInitial(appState: appState, store: store, pageSize: 2)
    #expect(roster.participants.count == 2 && roster.hasMore && roster.rosterVersion == 4)
    #expect(roster.memberCount == 120 && roster.leafCount == 240)
    #expect(roster.rows.first?.roleDisplayName == "Admin" && roster.rows.first?.hasDormantLeaves == false)

    await roster.loadNextPage(appState: appState, store: store, pageSize: 2)
    #expect(roster.participants.count == 3 && !roster.hasMore)
    #expect(requestedCursors == [nil, "cursor-page-2"])
    #expect(requestedVersions == [nil, 4])

    let dormantRow = roster.rows.first { $0.id == "did:plc:dormantpeer00000000000" }
    #expect(dormantRow?.hasDormantLeaves == true && dormantRow?.allLeavesDormant == true)
    #expect(dormantRow?.dormantLeafCount == 1 && roster.totalDormantLeafCount == 1)
  }

  @Test("Paginated Member Drawer restarts cleanly from cursor nil on 409 SnapshotChanged")
  func test_paginated_member_drawer_restarts_on_snapshot_changed() async {
    var calls: [(cursor: String?, version: Int64?)] = []
    var injectedConflict = false
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.getConversationRosterPage = { _, convoId, cursor, _, version in
      calls.append((cursor: cursor, version: version))
      if cursor == "cursor-page-2" && !injectedConflict {
        injectedConflict = true
        throw MlsFfiError.Internal(message: "SnapshotChanged")
      }
      return Self.makeTwoPageRoster(conversationId: convoId, cursor: cursor, version: injectedConflict ? 5 : 4)
    }

    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let appState = await Self.makeAppState()
    let roster = WorkspaceChannelRosterState(conversationId: Self.channelConvoID)

    await roster.loadInitial(appState: appState, store: store, pageSize: 2)
    await roster.loadNextPage(appState: appState, store: store, pageSize: 2)

    #expect(injectedConflict && roster.snapshotRestartCount == 1 && roster.rosterVersion == 5)
    #expect(roster.errorMessage == nil && calls.count == 3)
    #expect(calls[1].cursor == "cursor-page-2" && calls[1].version == 4)
    #expect(calls[2].cursor == nil && calls[2].version == nil)
  }

  @Test("Non-blocking D-1 verification status transitions from pending to verified and surfaces O12 warnings")
  func test_d1_verification_progress_badge_states_and_backlog_advance() async {
    let pending = Self.makeProgress(verified: 140, pending: 60, failed: 0, full: false)
    let verified = Self.makeProgress(verified: 200, pending: 0, failed: 0, full: true)
    let quarantined = Self.makeProgress(
      verified: 198,
      pending: 0,
      failed: 2,
      full: false,
      quarantined: ["did:plc:spoof1#dev1", "did:plc:spoof2#dev2"]
    )

    let pendingUI = WorkspaceChannelVerificationPresentation(progress: pending)
    #expect(pendingUI.isVerifying && !pendingUI.hasWarnings && pendingUI.tone == .info)
    #expect(pendingUI.badgeText.contains("140/200"))

    let verifiedUI = WorkspaceChannelVerificationPresentation(progress: verified)
    #expect(!verifiedUI.isVerifying && !verifiedUI.hasWarnings && verifiedUI.tone == .success)

    let warnedUI = WorkspaceChannelVerificationPresentation(progress: quarantined)
    #expect(!warnedUI.isVerifying && warnedUI.hasWarnings && warnedUI.tone == .warning)

    var advanceCalls = 0
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.getChannelVerificationProgress = { _, _ in pending }
    ops.advanceChannelD1VerificationBacklog = { _, _, _ in
      advanceCalls += 1
      return verified
    }
    ops.getChannelNotificationMode = { _, _ in .mentions }

    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let appState = await Self.makeAppState()
    await store.loadChannelScalingState(appState: appState, conversationId: Self.channelConvoID, memberCount: 120)
    #expect(advanceCalls == 1)
    #expect(store.channelVerificationByConversationID[Self.channelConvoID]?.fullyVerified == true)
  }

  @Test("Per-channel notification mode defaults to mentions >50 members and syncs mutedChannelIDs")
  func test_channel_notification_mode_defaults_and_updates() async {
    #expect(WorkspaceChannelNotificationPresentation.defaultMode(forMemberCount: 50) == .all)
    #expect(WorkspaceChannelNotificationPresentation.defaultMode(forMemberCount: 51) == .mentions)

    var savedModes: [ChannelNotificationMode] = []
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.setChannelNotificationMode = { _, _, mode in
      savedModes.append(mode)
      return mode
    }

    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let appState = await Self.makeAppState()
    #expect(store.effectiveNotificationMode(for: Self.channelConvoID, memberCount: 12) == .all)
    #expect(store.effectiveNotificationMode(for: Self.channelConvoID, memberCount: 80) == .mentions)

    #expect(
      await store.setChannelNotificationMode(appState: appState, conversationId: Self.channelConvoID, mode: .muted)
        == .muted)
    #expect(store.mutedChannelIDs.contains(Self.channelConvoID))

    #expect(
      await store.setChannelNotificationMode(appState: appState, conversationId: Self.channelConvoID, mode: .all)
        == .all)
    #expect(!store.mutedChannelIDs.contains(Self.channelConvoID))
    #expect(savedModes == [.muted, .all])
  }
}

extension WorkspacesPhase2Tests {
  @Test("NSE handles content-free >100-leaf channel wakes cleanly")
  func test_nse_content_free_large_channel_wake() throws {
    let wake = try Self.makeContentFreeChannelWake()
    #expect(wake.inlineCiphertext == nil && wake.fetchRequired && MLSPushExtensionProcessor.isContentFreeWake(wake))

    let preview = Self.makeChannelPreview(
      wake: wake,
      body: MLSPushExtensionProcessor.contentFreeChannelFallbackBody,
      isDisplayable: true
    )
    #expect(
      !NotificationService.presentsAsIncomingMessage(preview: preview, wake: wake, recipientAccountDID: Self.accountDID)
    )

    let rendered = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: preview,
      wake: wake,
      recipientAccountDID: Self.accountDID
    )
    #expect(rendered.title == "#engineering")
    #expect(rendered.body == "New channel message")
    #expect(rendered.userInfo["content_free_wake"] as? Bool == true)
    #expect(rendered.userInfo["convo_id"] as? String == Self.channelConvoID)
    #expect(rendered.sound == PushNotificationSound.message.notificationSound)
  }

  @Test("NSE quiets suppressed channel notification modes and suppresses foreground banner")
  func test_nse_suppressed_channel_notification_mode_is_quiet() throws {
    let wake = try Self.makeContentFreeChannelWake()
    let suppressed = Self.makeChannelPreview(
      wake: wake,
      body: MLSPushExtensionProcessor.genericFallbackBody,
      isDisplayable: false
    )
    let quieted = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: suppressed,
      wake: wake,
      recipientAccountDID: Self.accountDID
    )
    #expect(quieted.sound == nil && quieted.interruptionLevel == .passive)
    #expect(quieted.userInfo["suppressedForChannelNotificationMode"] as? Bool == true)

    let foregroundOptions = NotificationManager.foregroundPresentationOptions(
      userInfo: quieted.userInfo,
      recipientDID: Self.accountDID,
      presence: .signedIn(accountDID: Self.accountDID),
      sessionEndedAccountDIDs: [],
      openConversationID: nil
    )
    #expect(foregroundOptions.isEmpty)

    let dropped = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: suppressed,
      wake: wake,
      recipientAccountDID: Self.accountDID,
      hasFilteringEntitlement: true
    )
    #expect(dropped.title.isEmpty && dropped.body.isEmpty)
  }

  private static func makeAppState() async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: Self.accountDID, client: client)
  }

  private static func makeProgress(
    verified: UInt32,
    pending: UInt32,
    failed: UInt32,
    full: Bool,
    quarantined: [String] = []
  ) -> ChannelVerificationProgress {
    ChannelVerificationProgress(
      conversationId: Self.channelConvoID,
      totalLeaves: 200,
      verifiedLeaves: verified,
      pendingLeaves: pending,
      failedLeaves: failed,
      fullyVerified: full,
      quarantinedLeafIdentities: quarantined
    )
  }

  private static func makeContentFreeChannelWake() throws -> PushWakePayload {
    let accountHash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let rawPayload: [AnyHashable: Any] = [
      "catbird": [
        "wakeKind": "applicationMessage",
        "conversationId": Self.channelConvoID,
        "generation": 2,
        "seq": 99,
        "epoch": 15,
        "recipientAccountHash": accountHash
      ]
    ]
    return try #require(MLSPushExtensionProcessor.decodePushWakePayload(from: rawPayload))
  }

  private static func makeChannelPreview(
    wake: PushWakePayload,
    body: String,
    isDisplayable: Bool
  ) -> NotificationPreview {
    NotificationPreview(
      messageId: wake.messageId,
      conversationId: Self.channelConvoID,
      senderDid: "",
      senderDisplayName: nil,
      groupTitle: "#engineering",
      body: body,
      epoch: 15,
      seq: 99,
      fromCache: false,
      fallbackGeneric: true,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: false,
      isOwnSiblingSender: false,
      isDisplayable: isDisplayable
    )
  }

  private static func makeTwoPageRoster(
    conversationId: String,
    cursor: String?,
    version: Int64
  ) -> PaginatedRosterPage {
    cursor == "cursor-page-2"
      ? makeSecondRosterPage(conversationId: conversationId, version: version)
      : makeFirstRosterPage(conversationId: conversationId, version: version)
  }

  private static func makeFirstRosterPage(conversationId: String, version: Int64) -> PaginatedRosterPage {
    PaginatedRosterPage(
      conversationId: conversationId,
      rosterVersion: version,
      rosterHash: Data(repeating: 0x33, count: 32),
      memberCount: 120,
      leafCount: 240,
      participants: [
        ChannelRosterParticipant(
          userDid: "did:plc:admin0000000000000000000",
          role: "admin",
          status: "active",
          leafCount: 2,
          invitationTransitionId: nil,
          invitedByDid: nil,
          invitedByDeviceId: nil
        ),
        ChannelRosterParticipant(
          userDid: "did:plc:member000000000000000000",
          role: "member",
          status: "active",
          leafCount: 1,
          invitationTransitionId: nil,
          invitedByDid: nil,
          invitedByDeviceId: nil
        )
      ],
      leaves: [
        ChannelRosterLeaf(
          userDid: "did:plc:admin0000000000000000000",
          deviceId: "dev-admin-1",
          leafOrigin: "member",
          keyId: "key-a1",
          deviceStatus: "active",
          isDormant: false
        )
      ],
      nextCursor: "cursor-page-2"
    )
  }

  private static func makeSecondRosterPage(conversationId: String, version: Int64) -> PaginatedRosterPage {
    PaginatedRosterPage(
      conversationId: conversationId,
      rosterVersion: version,
      rosterHash: Data(repeating: 0x33, count: 32),
      memberCount: 120,
      leafCount: 240,
      participants: [
        ChannelRosterParticipant(
          userDid: "did:plc:dormantpeer00000000000",
          role: "member",
          status: "active",
          leafCount: 1,
          invitationTransitionId: nil,
          invitedByDid: nil,
          invitedByDeviceId: nil
        )
      ],
      leaves: [
        ChannelRosterLeaf(
          userDid: "did:plc:dormantpeer00000000000",
          deviceId: "dev-dormant-1",
          leafOrigin: "member",
          keyId: "key-dormant",
          deviceStatus: "dormant",
          isDormant: true
        )
      ],
      nextCursor: nil
    )
  }
}
