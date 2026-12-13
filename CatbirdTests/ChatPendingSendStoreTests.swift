import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

/// In-memory fake Keychain for `ChatPendingSendStore` tests.
private final class FakeChatPendingSendKeychain: ChatPendingSendKeychain, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String: Data] = [:]

  private func key(service: String, account: String) -> String {
    "\(service)|\(account)"
  }

  func read(service: String, account: String) throws -> Data? {
    lock.withLock { storage[key(service: service, account: account)] }
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    lock.withLock { storage[key(service: service, account: account)] = data }
  }

  func delete(service: String, account: String) throws {
    lock.withLock { _ = storage.removeValue(forKey: key(service: service, account: account)) }
  }

  func hasKey(service: String, account: String) -> Bool {
    lock.withLock { storage[key(service: service, account: account)] != nil }
  }
}

@MainActor
@Suite("ChatPendingSendStore")
struct ChatPendingSendStoreTests {
  private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("catbird-pending-sends-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeChatManager() async -> ChatManager {
    let client = await ATProtoClient(baseURL: URL(string: "https://pending-send-test.invalid")!)
    return ChatManager(client: client, messagePageLoader: { _, _ in (200, .init(messages: [])) })
  }

  @Test("Bluesky pending sends persist text, embed, reply, timestamp, and failure reason across restarts")
  func blueskyPersistenceRoundTrip() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = FakeChatPendingSendKeychain()
    let key = ChatPendingSendKey(accountDID: "did:plc:alice", conversationID: "convo-dm-1")
    let sentAt = Date(timeIntervalSince1970: 1_750_000_000)

    let record = PersistedBlueskyPendingSend(
      id: "pending-1",
      text: "Check out this post",
      sentAt: sentAt,
      embedRecordURI: "at://did:plc:bob/app.bsky.feed.post/3k2abc",
      embedRecordCID: "bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku",
      replyToMessageID: "msg-42",
      replyContext: PersistedReplyContext(
        messageID: "msg-42",
        senderDID: "did:plc:bob",
        senderDisplayName: "Bob",
        previewText: "Original message",
        isTappable: true
      ),
      state: .failed("Offline")
    )

    let firstStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    firstStore.replaceBlueskyPendingSends([record], for: key)
    #expect(firstStore.hasFailedSend(for: key) == true)
    await firstStore.flush(accountDID: "did:plc:alice")

    // Simulate cold relaunch with a brand-new store instance reading from the same directory.
    let restartedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restartedStore.ensureHydrated(accountDID: "did:plc:alice")
    let restored = restartedStore.blueskyPendingSends(for: key)
    #expect(restored == [record])
    #expect(restartedStore.hasFailedSend(for: key) == true)

    let hydrated = try #require(restored.first?.toPendingBlueskySend())
    #expect(hydrated.text == "Check out this post")
    #expect(hydrated.replyTo?.messageId == "msg-42")
    #expect(hydrated.replyContext?.referencedMessageID == "msg-42")
    #expect(hydrated.unifiedEmbed != nil)
    #expect(hydrated.sendState == .failed("Offline"))
  }

  @Test("Cold launch converts stale .sending records to .failed Not Delivered for both Bluesky and MLS")
  func coldLaunchConvertsStaleSendingToFailed() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = FakeChatPendingSendKeychain()
    let dmKey = ChatPendingSendKey(accountDID: "did:plc:alice", conversationID: "convo-dm")
    let mlsKey = ChatPendingSendKey(accountDID: "did:plc:alice", conversationID: "convo-mls")

    let firstStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    firstStore.replaceBlueskyPendingSends(
      [
        PersistedBlueskyPendingSend(
          id: "pending-inflight-dm",
          text: "Interrupted DM",
          sentAt: Date(),
          state: .sending
        )
      ],
      for: dmKey
    )
    firstStore.replaceMLSPendingSends(
      [
        PersistedMLSPendingSend(
          id: "pending:inflight-mls",
          clientMessageID: "client-id-123",
          text: "Interrupted MLS",
          embed: nil,
          createdAt: Date(),
          state: .sending
        )
      ],
      for: mlsKey
    )
    await firstStore.flush(accountDID: "did:plc:alice")

    // Fresh store instance simulates cold launch after crash/termination mid-send.
    let restartedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restartedStore.ensureHydrated(accountDID: "did:plc:alice")
    let restoredDM = try #require(restartedStore.blueskyPendingSends(for: dmKey).first)
    let restoredMLS = try #require(restartedStore.mlsPendingSends(for: mlsKey).first)

    #expect(restoredDM.state == .failed(ChatPendingSendStore.coldLaunchNotDeliveredReason))
    #expect(restoredMLS.state == .failed(ChatPendingSendStore.coldLaunchNotDeliveredReason))
    #expect(restartedStore.hasFailedSend(for: dmKey) == true)
    #expect(restartedStore.hasFailedSend(for: mlsKey) == true)
  }

  @Test("MLS pending sends are encrypted at rest with a Keychain-backed key and never write plaintext to disk")
  func mlsPendingSendsEncryptedAtRest() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = FakeChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "mls-convo-secret")
    let secretText = "top-secret-mls-plaintext-payload-987654"
    let secretClientID = "client-uuid-secret-999"
    let embed: MLSEmbedData = .link(
      MLSLinkEmbed(url: "https://catbird.blue/private-link", title: "Private Link")
    )

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    let pending = PersistedMLSPendingSend(
      id: "pending:secret-1",
      clientMessageID: secretClientID,
      text: secretText,
      embed: embed,
      createdAt: Date(timeIntervalSince1970: 1_750_000_123),
      state: .failed("No network")
    )
    store.replaceMLSPendingSends([pending], for: key)
    await store.flush(accountDID: accountDID)

    // Keychain must hold the per-account symmetric key.
    #expect(keychain.hasKey(service: ChatPendingSendStore.keychainService, account: accountDID) == true)

    // Raw file bytes on disk must NOT contain plaintext text, link URL, or clientMessageID.
    let encryptedURL = store.mlsFileURL(for: accountDID)
    let rawBytes = try Data(contentsOf: encryptedURL)
    #expect(!rawBytes.isEmpty)
    #expect(rawBytes.range(of: Data(secretText.utf8)) == nil)
    #expect(rawBytes.range(of: Data(secretClientID.utf8)) == nil)
    #expect(rawBytes.range(of: Data("private-link".utf8)) == nil)

    // Cold-launch store with the same Keychain decrypts cleanly.
    let restartedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restartedStore.ensureHydrated(accountDID: accountDID)
    let restored = restartedStore.mlsPendingSends(for: key)
    #expect(restored == [pending])

    // Without the Keychain key, encrypted bytes cannot be restored.
    let emptyKeychain = FakeChatPendingSendKeychain()
    let lockedStore = ChatPendingSendStore(storageDirectory: dir, keychain: emptyKeychain)
    await lockedStore.ensureHydrated(accountDID: accountDID)
    #expect(lockedStore.mlsPendingSends(for: key).isEmpty)
  }

  @Test("Account isolation and removeAll wipes memory, disk files, and Keychain key for only that account")
  func accountIsolationAndWipe() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = FakeChatPendingSendKeychain()
    let alice = "did:plc:alice"
    let bob = "did:plc:bob"
    let aliceKey = ChatPendingSendKey(accountDID: alice, conversationID: "convo-shared-id")
    let bobKey = ChatPendingSendKey(accountDID: bob, conversationID: "convo-shared-id")

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    store.replaceBlueskyPendingSends(
      [PersistedBlueskyPendingSend(id: "pending-a", text: "Alice DM", sentAt: Date(), state: .failed("err"))],
      for: aliceKey
    )
    store.replaceMLSPendingSends(
      [
        PersistedMLSPendingSend(
          id: "pending:a-mls",
          clientMessageID: "cid-a",
          text: "Alice MLS",
          createdAt: Date(),
          state: .failed("err")
        )
      ],
      for: aliceKey
    )
    store.replaceMLSPendingSends(
      [
        PersistedMLSPendingSend(
          id: "pending:b-mls",
          clientMessageID: "cid-b",
          text: "Bob MLS",
          createdAt: Date(),
          state: .failed("err")
        )
      ],
      for: bobKey
    )

    await store.flush()

    // Wipe Alice (sign-out / removal / retirement).
    await store.removeAllAndWait(accountDID: alice)

    #expect(store.blueskyPendingSends(for: aliceKey).isEmpty)
    #expect(store.mlsPendingSends(for: aliceKey).isEmpty)
    #expect(store.hasFailedSend(for: aliceKey) == false)
    #expect(FileManager.default.fileExists(atPath: store.blueskyFileURL(for: alice).path) == false)
    #expect(FileManager.default.fileExists(atPath: store.mlsFileURL(for: alice).path) == false)
    #expect(keychain.hasKey(service: ChatPendingSendStore.keychainService, account: alice) == false)

    // Bob's pending sends and encryption key remain intact.
    #expect(store.mlsPendingSends(for: bobKey).count == 1)
    #expect(store.hasFailedSend(for: bobKey) == true)
    #expect(keychain.hasKey(service: ChatPendingSendStore.keychainService, account: bob) == true)
  }

  @Test("ChatListPreviewLine prioritizes Not Delivered over drafts and last message")
  func previewLinePrecedence() {
    #expect(ChatListPreviewLine.resolve(draftText: "unsent draft", hasFailedSend: true) == .notDelivered)
    #expect(ChatListPreviewLine.resolve(draftText: nil, hasFailedSend: true) == .notDelivered)
    #expect(ChatListPreviewLine.resolve(draftText: "unsent draft", hasFailedSend: false) == .draft("unsent draft"))
    #expect(ChatListPreviewLine.resolve(draftText: nil, hasFailedSend: false) == .lastMessage)
  }

  @Test("BlueskyConversationDataSource hydrates failed sends and removes persisted record on retry success or delete")
  func blueskyDataSourceHydrationRetryAndDelete() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = FakeChatPendingSendKeychain()
    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    let key = ChatPendingSendKey(accountDID: "did:plc:alice", conversationID: "convo-dm")

    let manager = await makeChatManager()
    defer { manager.stopAllPolling() }

    // First session: send fails while offline.
    var shouldSucceed = false
    let firstSource = BlueskyConversationDataSource(
      chatManager: manager,
      convoID: "convo-dm",
      currentUserDID: "did:plc:alice",
      messageSender: { _, text, _, _, onConfirmed in
        guard shouldSucceed else { return false }
        let view = ChatBskyConvoDefs.MessageView(
          id: "server-msg-1",
          rev: "rev-1",
          text: text,
          facets: nil,
          embed: nil,
          reactions: nil,
          replyTo: nil,
          sender: ChatBskyConvoDefs.MessageViewSender(did: try! DID(didString: "did:plc:alice")),
          sentAt: ATProtocolDate(date: Date())
        )
        onConfirmed(view)
        return true
      },
      pendingSendStore: store
    )

    let firstSent = await firstSource.sendMessage(text: "Will retry later", embed: nil, replyTo: nil)
    #expect(firstSent == false)
    #expect(store.hasFailedSend(for: key) == true)
    await store.flush(accountDID: "did:plc:alice")

    // Second session (reopening thread after restart): hydrates failed bubble and retries successfully.
    shouldSucceed = true
    let restartedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    let secondSource = BlueskyConversationDataSource(
      chatManager: manager,
      convoID: "convo-dm",
      currentUserDID: "did:plc:alice",
      messageSender: { _, text, _, _, onConfirmed in
        let view = ChatBskyConvoDefs.MessageView(
          id: "server-msg-2",
          rev: "rev-2",
          text: text,
          facets: nil,
          embed: nil,
          reactions: nil,
          replyTo: nil,
          sender: ChatBskyConvoDefs.MessageViewSender(did: try! DID(didString: "did:plc:alice")),
          sentAt: ATProtocolDate(date: Date())
        )
        onConfirmed(view)
        return true
      },
      pendingSendStore: restartedStore
    )

    await secondSource.loadMessages()
    let restored = try #require(secondSource.pendingSends.first)
    #expect(restored.text == "Will retry later")
    await secondSource.retryFailedSend(pendingID: restored.id)

    #expect(secondSource.pendingSends.isEmpty)
    #expect(restartedStore.blueskyPendingSends(for: key).isEmpty)
    #expect(restartedStore.hasFailedSend(for: key) == false)

    // Deleting a failed bubble removes it from both transcript and persistent store.
    let failedID = secondSource.beginPendingSend(text: "Discard me")
    secondSource.failPendingSend(id: failedID, reason: "Offline")
    #expect(restartedStore.hasFailedSend(for: key) == true)
    await secondSource.deleteMessage(messageID: failedID)
    #expect(secondSource.pendingSends.isEmpty)
    #expect(restartedStore.blueskyPendingSends(for: key).isEmpty)
    #expect(restartedStore.hasFailedSend(for: key) == false)
  }

  @Test("MLSConversationDataSource hydrates failed sends with original clientMessageID and clears on delete or confirmation")
  func mlsDataSourceHydrationDeleteAndConfirmation() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = FakeChatPendingSendKeychain()
    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    let key = ChatPendingSendKey(accountDID: "did:plc:alice", conversationID: "convo-mls")

    let firstSource = MLSConversationDataSource(
      conversationId: "convo-mls",
      currentUserDID: "did:plc:alice",
      appState: nil,
      pendingSendStore: store
    )
    let pendingID = firstSource.beginPendingSend(
      text: "Encrypted offline message",
      embed: nil,
      clientMessageID: "stable-client-id-42"
    )
    firstSource.failPendingSend(id: pendingID, reason: "Offline")
    #expect(store.hasFailedSend(for: key) == true)
    await store.flush(accountDID: "did:plc:alice")

    // Simulate cold restart and reopening the encrypted thread.
    let restartedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    let secondSource = MLSConversationDataSource(
      conversationId: "convo-mls",
      currentUserDID: "did:plc:alice",
      appState: nil,
      pendingSendStore: restartedStore
    )

    await secondSource.loadMessages()
    let restored = try #require(secondSource.pendingSends.first)
    #expect(restored.id == pendingID)
    #expect(restored.clientMessageID == "stable-client-id-42")
    #expect(restored.text == "Encrypted offline message")
    #expect(secondSource.message(for: pendingID)?.canDeleteForMe == true)

    // Deleting the restored failed message clears both transcript and encrypted storage.
    await secondSource.deleteMessageForMe(messageID: pendingID)
    #expect(secondSource.pendingSends.isEmpty)
    #expect(secondSource.message(for: pendingID) == nil)
    #expect(restartedStore.mlsPendingSends(for: key).isEmpty)
    #expect(restartedStore.hasFailedSend(for: key) == false)

    // Completing a send immediately removes it from persistent storage.
    let secondID = secondSource.beginPendingSend(text: "Delivered now", embed: nil)
    #expect(restartedStore.mlsPendingSends(for: key).count == 1)
    secondSource.completePendingSend(id: secondID, realMessageID: "server-mls-99")
    #expect(restartedStore.mlsPendingSends(for: key).isEmpty)
  }
}
