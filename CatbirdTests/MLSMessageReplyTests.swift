import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

private final class InMemoryPendingKeychain: ChatPendingSendKeychain, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String: Data] = [:]

  func read(service: String, account: String) throws -> Data? {
    lock.withLock { storage["\(service)|\(account)"] }
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    lock.withLock { storage["\(service)|\(account)"] = data }
  }

  func delete(service: String, account: String) throws {
    lock.withLock { _ = storage.removeValue(forKey: "\(service)|\(account)") }
  }
}

@MainActor
@Suite("MLS reply capabilities and pending persistence")
struct MLSMessageReplyCapabilityTests {
  private let selfDID = "did:plc:self"
  private let peerDID = "did:plc:maya"
  private let convoID = "convo-mls-replies"

  private func makeAdapter(
    id: String,
    text: String = "Hello",
    senderDID: String? = nil,
    isSystemMessage: Bool = false,
    isTombstone: Bool = false,
    processingError: String? = nil,
    sendState: MessageSendState = .sent
  ) -> MLSMessageAdapter {
    MLSMessageAdapter(
      id: id,
      text: text,
      senderDID: senderDID ?? peerDID,
      currentUserDID: selfDID,
      sentAt: Date(),
      isSystemMessage: isSystemMessage,
      isTombstone: isTombstone,
      sendState: sendState,
      processingError: processingError
    )
  }

  @Test("canReply allows confirmed readable messages and excludes system, tombstone, unreadable, and pending rows")
  func canReplyGating() {
    #expect(makeAdapter(id: "msg-own", senderDID: selfDID).canReply)
    #expect(makeAdapter(id: "msg-remote", senderDID: peerDID).canReply)
    #expect(!makeAdapter(id: "msg-sys", isSystemMessage: true).canReply)
    #expect(!makeAdapter(id: "msg-tombstone", text: "", isTombstone: true).canReply)
    #expect(!makeAdapter(id: "msg-error", processingError: "decryption_failed").canReply)
    #expect(!makeAdapter(id: "msg-empty", text: "").canReply)
    #expect(!makeAdapter(id: PendingMLSSend.idPrefix + "123", senderDID: selfDID, sendState: .sending).canReply)
    #expect(!makeAdapter(id: "msg-failed", senderDID: selfDID, sendState: .failed("Offline")).canReply)
  }

  @Test("PersistedMLSPendingSend preserves replyToMessageID across encrypted store restarts")
  func persistedMLSPendingSendRoundTripsReplyToMessageID() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("mls-reply-pending-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let keychain = InMemoryPendingKeychain()
    let key = ChatPendingSendKey(accountDID: selfDID, conversationID: convoID)
    let pending = PendingMLSSend(
      id: PendingMLSSend.idPrefix + "reply-1",
      clientMessageID: "client-reply-1",
      text: "Count me in!",
      embed: nil,
      replyToMessageID: "msg-original-42",
      createdAt: Date(timeIntervalSince1970: 1_750_000_000),
      state: .failed("Offline")
    )
    let persisted = try #require(PersistedMLSPendingSend(from: pending))
    #expect(persisted.replyToMessageID == "msg-original-42")

    let firstStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    firstStore.replaceMLSPendingSends([persisted], for: key)
    await firstStore.flush(accountDID: selfDID)

    let restartedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restartedStore.ensureHydrated(accountDID: selfDID)
    let restored = try #require(restartedStore.mlsPendingSends(for: key).first)
    #expect(restored.replyToMessageID == "msg-original-42")

    let hydratedPending = restored.toPendingMLSSend()
    #expect(hydratedPending.replyToMessageID == "msg-original-42")
    #expect(hydratedPending.text == "Count me in!")
  }

  @Test("PersistedMLSPendingSend decodes legacy JSON without replyToMessageID")
  func persistedMLSPendingSendDecodesLegacyPayload() throws {
    let legacyJSON = Data(
      """
      {
        "id": "pending:legacy-1",
        "clientMessageID": "client-legacy-1",
        "text": "Legacy offline send",
        "createdAt": 1750000000,
        "state": { "failed": { "_0": "Offline" } }
      }
      """.utf8
    )

    let decoded = try JSONDecoder().decode(PersistedMLSPendingSend.self, from: legacyJSON)
    #expect(decoded.id == "pending:legacy-1")
    #expect(decoded.replyToMessageID == nil)
  }
}

@MainActor
@Suite("MLS reply local hydration")
struct MLSMessageReplyHydrationTests {
  private let selfDID = "did:plc:self"
  private let peerDID = "did:plc:maya"
  private let convoID = "convo-mls-replies"

  private func makeDataSource(
    actionPerformer: MLSMessageActionPerformer? = nil
  ) -> MLSConversationDataSource {
    MLSConversationDataSource(
      conversationId: convoID,
      currentUserDID: selfDID,
      appState: nil,
      actionPerformer: actionPerformer
    )
  }

  private func makeRow(
    id: String,
    seq: Int64,
    senderDID: String,
    payload: MLSMessagePayload,
    createdAtMs: Int64
  ) throws -> MLSMessageRow {
    let json = try #require(String(bytes: payload.encodeToJSON(), encoding: .utf8))
    return MLSMessageRow(
      messageId: id,
      conversationId: convoID,
      groupId: Data([0x01, 0x02, 0x03]),
      epoch: 1,
      seq: seq,
      senderDid: senderDID,
      senderDeviceId: "dev-1",
      plaintextJson: json,
      createdAtMs: createdAtMs,
      isOwn: senderDID == selfDID
    )
  }

  @Test("Reply hydrates sender name, latest text, and tappable target from local rows and profile cache")
  func replyHydratesFromLocalRowsAndProfiles() throws {
    let dataSource = makeDataSource()
    dataSource.preloadProfiles([
      peerDID: MLSProfileEnricher.ProfileData(
        did: peerDID,
        handle: "maya.bsky.social",
        displayName: "Maya Chen",
        avatarURL: nil
      )
    ])

    let parentRow = try makeRow(
      id: "msg-1",
      seq: 1,
      senderDID: peerDID,
      payload: .text("Should we book Saturday morning?"),
      createdAtMs: 1_750_000_001_000
    )
    let replyRow = try makeRow(
      id: "msg-2",
      seq: 2,
      senderDID: selfDID,
      payload: .text("Saturday morning works best!", replyTo: MLSReplyReference(messageId: "msg-1")),
      createdAtMs: 1_750_000_002_000
    )
    dataSource.ingestRowsForTesting([parentRow, replyRow])

    let replyAdapter = try #require(dataSource.message(for: "msg-2"))
    let replyContext = try #require(replyAdapter.replyContext)
    #expect(replyContext.isTappable)
    #expect(replyContext.referencedMessageID == "msg-1")
    #expect(replyContext.senderDisplayName == "Maya Chen")
    #expect(replyContext.previewText == "Should we book Saturday morning?")
  }

  @Test("Editing the referenced message updates the quoted reply preview")
  func editingReferencedMessageUpdatesQuotedPreview() throws {
    let dataSource = makeDataSource()
    let parentRow = try makeRow(
      id: "msg-1",
      seq: 1,
      senderDID: peerDID,
      payload: .text("Original question"),
      createdAtMs: 1_750_000_001_000
    )
    let replyRow = try makeRow(
      id: "msg-2",
      seq: 2,
      senderDID: selfDID,
      payload: .text("Sounds great", replyTo: MLSReplyReference(messageId: "msg-1")),
      createdAtMs: 1_750_000_002_000
    )
    dataSource.ingestRowsForTesting([parentRow, replyRow])

    let editRow = try makeRow(
      id: "msg-3",
      seq: 3,
      senderDID: peerDID,
      payload: .edit(targetMessageId: "msg-1", newText: "Updated question"),
      createdAtMs: 1_750_000_003_000
    )
    dataSource.ingestRowsForTesting([editRow])

    let replyAdapter = try #require(dataSource.message(for: "msg-2"))
    let replyContext = try #require(replyAdapter.replyContext)
    #expect(replyContext.previewText == "Updated question")
    #expect(replyContext.isTappable)
  }

  @Test("Unsending a referenced message replaces the quoted preview with Deleted message")
  func unsendingReferencedMessageShowsDeletedPlaceholder() async throws {
    let actions = MLSMessageActionPerformer(edit: { _, _, _ in }, unsend: { _, _ in })
    let dataSource = makeDataSource(actionPerformer: actions)
    dataSource.setActionConsentForTesting(resolved: true, pending: false)

    let parentRow = try makeRow(
      id: "msg-1",
      seq: 1,
      senderDID: selfDID,
      payload: .text("Secret message"),
      createdAtMs: 1_750_000_001_000
    )
    let replyRow = try makeRow(
      id: "msg-2",
      seq: 2,
      senderDID: peerDID,
      payload: .text("Replying to secret", replyTo: MLSReplyReference(messageId: "msg-1")),
      createdAtMs: 1_750_000_002_000
    )
    dataSource.ingestRowsForTesting([parentRow, replyRow])

    let unsent = await dataSource.unsendMessage(messageID: "msg-1")
    #expect(unsent)

    let replyAdapter = try #require(dataSource.message(for: "msg-2"))
    let replyContext = try #require(replyAdapter.replyContext)
    #expect(replyContext.kind == .deleted)
    #expect(!replyContext.isTappable)
    #expect(replyContext.referencedMessageID == nil)
    #expect(replyContext.previewText == "Deleted message")
  }

  @Test("Missing or pre-join referenced message renders non-tappable unavailable placeholder")
  func missingReferencedMessageShowsUnavailablePlaceholder() throws {
    let dataSource = makeDataSource()
    let replyRow = try makeRow(
      id: "msg-prejoin-reply",
      seq: 10,
      senderDID: peerDID,
      payload: .text("Count me in too.", replyTo: MLSReplyReference(messageId: "msg-before-join")),
      createdAtMs: 1_750_000_010_000
    )
    dataSource.ingestRowsForTesting([replyRow])

    let replyAdapter = try #require(dataSource.message(for: "msg-prejoin-reply"))
    let replyContext = try #require(replyAdapter.replyContext)
    #expect(replyContext.kind == .beforeUserJoined)
    #expect(!replyContext.isTappable)
    #expect(replyContext.referencedMessageID == nil)
    #expect(replyContext.previewText == "Original message unavailable")
  }

  @Test("Pending send preserves hydrated reply context and Smart Reply receives replyToID")
  func pendingSendAndSmartReplyReceiveReplyContext() throws {
    let dataSource = makeDataSource()
    let parentRow = try makeRow(
      id: "msg-1",
      seq: 1,
      senderDID: peerDID,
      payload: .text("Bringing coffee?"),
      createdAtMs: 1_750_000_001_000
    )
    dataSource.ingestRowsForTesting([parentRow])

    let pendingID = dataSource.beginPendingSend(
      text: "Yes, on my way!",
      embed: nil,
      replyToMessageID: "msg-1"
    )
    let pendingAdapter = try #require(dataSource.message(for: pendingID))
    #expect(pendingAdapter.replyContext?.referencedMessageID == "msg-1")
    #expect(pendingAdapter.replyContext?.previewText == "Bringing coffee?")

    let snapshot = ChatSmartReplyContextBuilder.snapshot(
      for: ChatSmartReplyConversation(threadID: convoID, selfIDs: [selfDID]),
      messages: dataSource.messages
    )
    let replyEntry = try #require(snapshot.entries.last)
    #expect(replyEntry.replyToID == "msg-1")
  }

  @Test("Empty transient window reload does not mark previously loaded messages as deleted")
  func emptyTransientWindowReloadDoesNotMarkLoadedMessagesAsDeleted() throws {
    let dataSource = makeDataSource()
    let parentRow = try makeRow(
      id: "msg-1",
      seq: 1,
      senderDID: peerDID,
      payload: .text("Still here after transient reload"),
      createdAtMs: 1_750_000_001_000
    )
    let replyRow = try makeRow(
      id: "msg-2",
      seq: 2,
      senderDID: selfDID,
      payload: .text("Replying to msg-1", replyTo: MLSReplyReference(messageId: "msg-1")),
      createdAtMs: 1_750_000_002_000
    )
    dataSource.ingestRowsForTesting([parentRow, replyRow])
    #expect(dataSource.message(for: "msg-2")?.replyContext?.isTappable == true)

    // Simulate an empty transient window reload (nextOldestSeq == nil).
    dataSource.applyWindowReloadForTesting([])

    // Reloading the reply without the parent must not classify msg-1 as deleted.
    dataSource.applyWindowReloadForTesting([replyRow])
    let afterEmptyContext = try #require(dataSource.message(for: "msg-2")?.replyContext)
    #expect(afterEmptyContext.kind == .beforeUserJoined)
    #expect(afterEmptyContext.previewText == "Original message unavailable")

    // Once the parent row returns, normal live hydration resumes.
    dataSource.applyWindowReloadForTesting([parentRow, replyRow])
    let restoredContext = try #require(dataSource.message(for: "msg-2")?.replyContext)
    #expect(restoredContext.isTappable)
    #expect(restoredContext.referencedMessageID == "msg-1")
    #expect(restoredContext.previewText == "Still here after transient reload")
  }
}
