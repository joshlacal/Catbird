import Foundation
import Petrel
import Testing
@testable import Catbird
@testable import CatbirdMLSCore

/// Messages that a person erased, or that come from an account they block, stay hidden in a channel.
@MainActor
@Suite("Channel hidden messages")
struct ChannelHiddenMessageTests {
  private static let conversationID = "channel-1"
  private static let blockedDID = "did:plc:blockedauthor00000000000"

  private func archivePage(_ ids: [String]) -> ChannelScrollbackPage {
    ChannelScrollbackPage(
      conversationId: Self.conversationID,
      generation: 1,
      messages: ids.enumerated().map { index, id in
        VerifiedChannelArchiveMessage(
          messageId: id,
          conversationId: Self.conversationID,
          generation: 1,
          eraId: 1,
          epoch: 1,
          seq: UInt64(index + 1),
          timestampMs: 1_735_400_000_000 + UInt64(index),
          senderDid: Self.blockedDID,
          senderDeviceId: "dev-1",
          writerDid: Self.blockedDID,
          isWitness: false,
          plaintextJson: #"{"text":"text of \#(id)"}"#
        )
      },
      source: .archiveIndexer,
      nextBeforeSeq: nil,
      nextAfterSeq: nil,
      hasMore: false,
      rejectedItemCount: 0,
      fallbackReason: nil,
      recoveredEraLinks: 1,
      witnessRecoveredCount: 0
    )
  }

  @Test("A message deleted from older history does not return when another page or a reload arrives")
  func erasedArchiveMessageStaysErased() async {
    let dataSource = MLSConversationDataSource(
      conversationId: Self.conversationID,
      currentUserDID: "did:plc:tester",
      appState: nil,
      actionPerformer: MLSMessageActionPerformer(
        edit: { _, _, _ in }, unsend: { _, _ in }, deleteForMe: { _, _ in }),
      isWorkspaceChannel: true
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    dataSource.applyChannelScrollbackPage(archivePage(["old-1", "old-2"]))
    #expect(dataSource.messages.map(\.id) == ["old-1", "old-2"])

    await dataSource.deleteMessageForMe(messageID: "old-1")
    #expect(dataSource.messages.map(\.id) == ["old-2"])

    dataSource.applyChannelScrollbackPage(archivePage(["old-1", "old-2", "old-3"]))
    #expect(dataSource.messages.map(\.id) == ["old-2", "old-3"])
    dataSource.applyWindowReloadForTesting([])
    #expect(dataSource.messages.map(\.id) == ["old-2", "old-3"])
  }

  @Test("A block list that fails to load is reported as unknown, then loads on a later try")
  func failedBlockListIsNotAnEmptyList() async {
    let manager = GraphManager(atProtoClient: nil)
    manager.fetchBlocksPageOverride = { _ in throw URLError(.notConnectedToInternet) }
    #expect(await manager.loadedBlockList() == nil)

    manager.fetchBlocksPageOverride = { _ in
      GraphManager.PaginatedDIDPage(dids: [Self.blockedDID], cursor: nil)
    }
    #expect(await manager.loadedBlockList() == [Self.blockedDID])

    manager.fetchBlocksPageOverride = { _ in throw URLError(.notConnectedToInternet) }
    #expect(await manager.loadedBlockList() == [Self.blockedDID])
  }

  @Test("VoiceOver does not read a hidden message and can still reach the button that shows it")
  func hiddenBubbleIsNotRead() {
    let text = ChatBubbleAccessibilityText(
      sender: "Ana", text: "secret", time: "4:26 PM", hasEmbed: false, isHidden: true)
    #expect(!text.combinesChildren)
    #expect(!text.combinedLabel.contains("secret"))
    #expect(text.separateTimeLabel == "4:26 PM")
  }
}
