import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Wave 3 Partridge v2 Scrollback & History Visibility (W3-3)")
@MainActor
struct WorkspacesPhase3Tests {
  private typealias Fixtures = WorkspacesPhase1TestSupport
  private static let accountDID = Fixtures.personalDID
  private static let channelConvoID = "convo-general-001"
  private static let channelSpaceURI = "at:space/\(Fixtures.groupDID)/blue.catbird.chat.channels/default"

  @Test("Wave 3 1-request scrollback merges chronologically, dedups, and falls back transparently to owner shards")
  func test_wave3_1request_scrollback_and_transparent_shard_fallback() async {
    var cursors: [UInt64?] = []
    let localRow = Self.makeMessageRow(id: "msg-10", seq: 10, text: "Latest local", timestampMs: 1_735_400_010_000)
    let performer = Self.makeTwoPageScrollbackPerformer(localRow: localRow, cursors: { cursors.append($0) })

    let dataSource = MLSConversationDataSource(
      conversationId: Self.channelConvoID,
      currentUserDID: Self.accountDID,
      appState: nil,
      actionPerformer: performer,
      pendingSendStore: nil,
      isWorkspaceChannel: true
    )

    await dataSource.loadMessages()
    #expect(dataSource.messages.map(\.id) == ["msg-10"] && dataSource.hasMoreMessages)

    await dataSource.loadMoreMessages()
    #expect(cursors == [10] && dataSource.messages.map(\.id) == ["msg-8", "msg-9", "msg-10"])
    #expect(dataSource.channelScrollbackState.lastSource == .archiveIndexer)
    #expect(dataSource.channelScrollbackState.presentation?.badgeText == "Archive Indexer")
    #expect(dataSource.channelScrollbackState.presentation?.didFallbackToShards == false)
    #expect(dataSource.hasMoreMessages)

    await dataSource.loadMoreMessages()
    #expect(cursors == [10, 8] && dataSource.messages.map(\.id) == ["msg-5", "msg-8", "msg-9", "msg-10"])
    #expect(dataSource.channelScrollbackState.lastSource == .indexerWithShardFallback)
    #expect(dataSource.channelScrollbackState.presentation?.badgeText == "Archive + Shards")
    #expect(dataSource.channelScrollbackState.presentation?.didFallbackToShards == true)
    #expect(dataSource.channelScrollbackState.witnessRecoveredCount == 1)
    #expect(dataSource.channelScrollbackState.rejectedItemCount == 1)
    #expect(!dataSource.hasMoreMessages)
  }

  @Test("Wave 3 historyVisibility supports shared, rollingDays (clamped), and fromJoin in create & settings")
  func test_wave3_history_visibility_creation_and_settings_update() async throws {
    #expect(WorkspaceHistoryVisibilityPresentation.clampedRollingDays(0) == 1)
    #expect(WorkspaceHistoryVisibilityPresentation.clampedRollingDays(500) == 365)
    #expect(WorkspaceHistoryVisibilityPresentation.label(for: .rollingDays(rollingDays: 30)) == "Last 30 Days")
    #expect(WorkspaceHistoryVisibilityPresentation.label(for: .fromJoin) == "From Join Only")

    var capturedInput: CreateChannelInput?
    var recordedVisibilities: [ChannelHistoryVisibilityDto] = []
    let ops = Self.makeHistoryVisibilityOps(
      onCreate: { capturedInput = $0 },
      onSetVisibility: { recordedVisibilities.append($0) }
    )
    let store = WorkspaceStore(operations: ops, settings: Fixtures.makeIsolatedSettings())
    let workspace = Fixtures.makeSampleWorkspace()
    store.workspaces = [workspace]
    let appState = await Self.makeAppState()

    let draft = WorkspaceChannelDraft(
      name: "release-notes",
      topic: "Rolling 30d history",
      categoryRkey: "cat-core",
      postPolicy: .adminsOnly,
      historyPolicy: .shared,
      rollingDays: 30,
      isPrivateRoleGated: false,
      allowedRoles: []
    )
    #expect(draft.historyVisibility == .rollingDays(rollingDays: 30))
    let targetChannel = try #require(
      await store.createChannel(appState: appState, workspace: workspace, draft: draft)
    )
    #expect(capturedInput?.historyPolicy == .shared && capturedInput?.rollingDays == 30)

    let updatedRolling = await store.updateChannelHistoryVisibility(
      appState: appState,
      workspace: workspace,
      channel: targetChannel,
      visibility: .rollingDays(rollingDays: 14)
    )
    #expect(updatedRolling?.historyVisibility == ChannelHistoryVisibilityDto.rollingDays(rollingDays: 14))
    #expect(store.effectiveHistoryVisibility(for: targetChannel) == .rollingDays(rollingDays: 14))

    let updatedFromJoin = await store.updateChannelHistoryVisibility(
      appState: appState,
      workspace: workspace,
      channel: targetChannel,
      visibility: .fromJoin
    )
    #expect(updatedFromJoin?.historyVisibility == ChannelHistoryVisibilityDto.fromJoin)
    #expect(recordedVisibilities == [.rollingDays(rollingDays: 14), .fromJoin])
  }

  private static func makeAppState() async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: Self.accountDID, client: client)
  }

  private static func makeTwoPageScrollbackPerformer(
    localRow: MLSMessageRow,
    cursors: @escaping @MainActor (UInt64?) -> Void
  ) -> MLSMessageActionPerformer {
    var callIndex = 0
    return MLSMessageActionPerformer(
      edit: { _, _, _ in },
      unsend: { _, _ in },
      listMessages: { _, _, _ in [localRow] },
      fetchChannelScrollback: { convoId, beforeSeq, _ in
        cursors(beforeSeq)
        callIndex += 1
        if callIndex == 1 {
          return ChannelScrollbackPage(
            conversationId: convoId,
            generation: 1,
            messages: [
              Self.makeArchiveMessage(id: "msg-8", seq: 8, text: "Archive p1 old", timestampMs: 1_735_400_008_000),
              Self.makeArchiveMessage(id: "msg-9", seq: 9, text: "Archive p1 new", timestampMs: 1_735_400_009_000)
            ],
            source: .archiveIndexer,
            nextBeforeSeq: 8,
            nextAfterSeq: nil,
            hasMore: true,
            rejectedItemCount: 0,
            fallbackReason: nil,
            recoveredEraLinks: 1,
            witnessRecoveredCount: 0
          )
        }
        return ChannelScrollbackPage(
          conversationId: convoId,
          generation: 1,
          messages: [
            Self.makeArchiveMessage(
              id: "msg-5",
              seq: 5,
              text: "Owner shard recovery",
              timestampMs: 1_735_400_005_000,
              isWitness: true
            ),
            Self.makeArchiveMessage(id: "msg-8", seq: 8, text: "Duplicate", timestampMs: 1_735_400_008_000)
          ],
          source: .indexerWithShardFallback,
          nextBeforeSeq: nil,
          nextAfterSeq: nil,
          hasMore: false,
          rejectedItemCount: 1,
          fallbackReason: "Indexer 503 gap filled from per-era owner shards",
          recoveredEraLinks: 2,
          witnessRecoveredCount: 1
        )
      }
    )
  }

  private static func makeHistoryVisibilityOps(
    onCreate: @escaping @MainActor (CreateChannelInput) -> Void,
    onSetVisibility: @escaping @MainActor (ChannelHistoryVisibilityDto) -> Void
  ) -> WorkspaceOperations {
    var updateCount: UInt64 = 0
    var ops = Fixtures.makeTrackingOperations(onNetworkCall: {})
    ops.createChannel = { _, input in
      onCreate(input)
      return ChannelRecordDto(
        rkey: "release-notes",
        spaceUri: Self.channelSpaceURI,
        channelMode: "mls",
        conversationId: "convo-release-notes",
        sequencerDid: CatbirdWorkspaceDefaults.defaultSequencerDID,
        categoryRkey: input.categoryRkey,
        name: input.name,
        topic: input.topic,
        order: input.order,
        historyPolicy: input.historyPolicy,
        rollingDays: input.rollingDays,
        postPolicy: input.postPolicy,
        inviteLinkId: nil,
        inviteSecret: nil,
        inviteMode: "open",
        archived: false,
        createdAt: "2026-12-29T00:00:00Z",
        bindingStatus: .verified
      )
    }
    ops.setChannelHistoryVisibility = { _, convoId, visibility in
      onSetVisibility(visibility)
      updateCount += 1
      return ChannelEraStateDto(
        conversationId: convoId,
        generation: 1,
        eraId: updateCount + 1,
        openingEpoch: 10,
        historyVisibility: visibility,
        knownEraCount: UInt32(updateCount + 1),
        knownModeAEpochCount: 0,
        eraArchiveUnavailable: false
      )
    }
    return ops
  }

  private static func makeMessageRow(id: String, seq: Int64, text: String, timestampMs: Int64) -> MLSMessageRow {
    MLSMessageRow(
      messageId: id,
      conversationId: Self.channelConvoID,
      groupId: Data([0x01, 0x02]),
      epoch: 3,
      seq: seq,
      senderDid: "did:plc:sender00000000000000000",
      senderDeviceId: "dev-1",
      plaintextJson: #"{"text":"\#(text)"}"#,
      createdAtMs: timestampMs,
      isOwn: false
    )
  }

  private static func makeArchiveMessage(
    id: String,
    seq: UInt64,
    text: String,
    timestampMs: UInt64,
    isWitness: Bool = false
  ) -> VerifiedChannelArchiveMessage {
    VerifiedChannelArchiveMessage(
      messageId: id,
      conversationId: Self.channelConvoID,
      generation: 1,
      eraId: 2,
      epoch: 2,
      seq: seq,
      timestampMs: timestampMs,
      senderDid: "did:plc:archiveauthor0000000000",
      senderDeviceId: "dev-archive",
      writerDid: isWitness ? "did:plc:witness0000000000000000" : "did:plc:archiveauthor0000000000",
      isWitness: isWitness,
      plaintextJson: #"{"text":"\#(text)"}"#
    )
  }
}
