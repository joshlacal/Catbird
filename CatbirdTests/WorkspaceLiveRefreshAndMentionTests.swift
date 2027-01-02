import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

private let viewerDID = "did:plc:viewer00000000000000000"
private let viewerHandle = "viewer.bsky.social"

private func row(_ seq: Int64, _ text: String, isOwn: Bool = false) -> MLSMessageRow {
  payloadRow(seq, MLSMessagePayload.text(text), isOwn: isOwn)
}

private func payloadRow(_ seq: Int64, _ payload: MLSMessagePayload, isOwn: Bool = false) -> MLSMessageRow {
  let json = (try? payload.encodeToJSON()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
  return MLSMessageRow(
    messageId: "msg-\(seq)",
    conversationId: "channel",
    groupId: Data([1]),
    epoch: 1,
    seq: seq,
    senderDid: "did:plc:peer0000000000000000000#device",
    senderDeviceId: "device",
    plaintextJson: json,
    createdAtMs: 1_700_000_000_000 + seq,
    isOwn: isOwn
  )
}

@Suite("Workspace mention counts")
@MainActor
struct WorkspaceMentionCountTests {
  private func count(_ rows: [MLSMessageRow], unread: Int) -> Int {
    WorkspaceMentionCounter.mentionCount(in: rows, unread: unread, handle: viewerHandle, did: viewerDID)
  }

  @Test("Only messages that mention the viewer count, once each")
  func countsMessagesNamingViewer() {
    let rows = [
      row(1, "@viewer.bsky.social and again @Viewer.BSky.Social"),
      row(2, "hello @someone.bsky.social"),
      row(3, "mail me@viewer.bsky.social"),
      row(4, "ping @viewer.bsky.social.")
    ]
    #expect(count(rows, unread: 4) == 2)
  }

  @Test("Only the newest unread messages are counted")
  func countsOnlyUnreadMessages() {
    let rows = [row(2, "nothing here"), row(1, "@viewer.bsky.social")]
    #expect(count(rows, unread: 1) == 0)
    #expect(count(rows, unread: 2) == 1)
    #expect(count(rows, unread: 0) == 0)
  }

  @Test("Own messages and reactions don't take up unread places")
  func skipsOwnAndControlRows() {
    let rows = [
      row(1, "@viewer.bsky.social"),
      row(2, "@viewer.bsky.social", isOwn: true),
      payloadRow(3, MLSMessagePayload.reaction(messageId: "msg-1", emoji: "👍", action: .add))
    ]
    #expect(count(rows, unread: 1) == 1)
  }

  @Test("At most the scan limit is counted")
  func countStopsAtScanLimit() {
    let limit = WorkspaceMentionCounter.scanLimit
    let rows = (1...(limit + 5)).map { row(Int64($0), "@viewer.bsky.social") }
    #expect(count(rows, unread: limit + 5) == limit)
  }

  @Test("The tracker stores counts, reads only changed channels and clears read ones")
  func trackerFollowsUnreadCounts() async {
    let store = WorkspaceStore(operations: .live)
    let tracker = WorkspaceMentionTracker()
    var reads = 0
    func update() async {
      tracker.update(
        store: store, handle: viewerHandle, did: viewerDID, lastSeqByConversationID: ["channel": 1]
      ) { _ in
        reads += 1
        return [row(1, "@viewer.bsky.social")]
      }
      await tracker.task?.value
    }

    store.applyChannelUnreadCounts(from: [("channel", 1)])
    await update()
    await update()
    #expect(store.channelMentionCounts == ["channel": 1])
    #expect(reads == 1)

    store.clearChannelUnread(conversationID: "channel")
    await update()
    #expect(store.channelMentionCounts.isEmpty)
    #expect(reads == 1)
  }
}

@Suite("Workspace live refresh")
struct WorkspaceLiveRefreshTests {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  private func needsRefresh(age: TimeInterval?, isRefreshing: Bool = false) -> Bool {
    WorkspaceStore.needsLiveRefresh(
      lastDiscoveredAt: age.map { now.addingTimeInterval(-$0) },
      isRefreshing: isRefreshing,
      maxAge: WorkspaceStore.liveRefreshMaxAge,
      now: now
    )
  }

  @Test("Workspaces are reloaded when never loaded or older than a minute")
  func reloadsWhenStale() {
    #expect(needsRefresh(age: nil))
    #expect(needsRefresh(age: 61))
    #expect(!needsRefresh(age: 59))
  }

  @Test("A reload already running is not doubled")
  func skipsWhileRefreshing() {
    #expect(!needsRefresh(age: nil, isRefreshing: true))
    #expect(!needsRefresh(age: 61, isRefreshing: true))
  }
}
