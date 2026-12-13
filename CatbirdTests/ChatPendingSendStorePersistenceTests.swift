import CatbirdMLSCore
import Foundation
import Security
import Testing
@testable import Catbird

/// Thread-safe fake Keychain that records operation counts and supports simulated latency/errors.
private final class CountingChatPendingSendKeychain: ChatPendingSendKeychain, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String: Data] = [:]
  private var storedReadCount = 0
  private var storedWriteCount = 0
  private var storedDeleteCount = 0
  private var readError: ChatPendingSendKeychainError?
  private var readDelaySeconds: TimeInterval = 0

  var readCount: Int {
    lock.withLock { storedReadCount }
  }

  var writeCount: Int {
    lock.withLock { storedWriteCount }
  }

  var deleteCount: Int {
    lock.withLock { storedDeleteCount }
  }

  private func key(service: String, account: String) -> String {
    "\(service)|\(account)"
  }

  func setReadError(_ error: ChatPendingSendKeychainError?) {
    lock.withLock { readError = error }
  }

  func setReadDelay(seconds: TimeInterval) {
    lock.withLock { readDelaySeconds = seconds }
  }

  func read(service: String, account: String) throws -> Data? {
    let delay = lock.withLock { readDelaySeconds }
    if delay > 0 {
      Thread.sleep(forTimeInterval: delay)
    }
    return try lock.withLock {
      storedReadCount += 1
      if let readError {
        throw readError
      }
      return storage[key(service: service, account: account)]
    }
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    lock.withLock {
      storedWriteCount += 1
      storage[key(service: service, account: account)] = data
    }
  }

  func delete(service: String, account: String) throws {
    lock.withLock {
      storedDeleteCount += 1
      _ = storage.removeValue(forKey: key(service: service, account: account))
    }
  }

  func rawKey(service: String, account: String) -> Data? {
    lock.withLock { storage[key(service: service, account: account)] }
  }
}

@MainActor
@Suite("ChatPendingSendStore Async Persistence")
struct ChatPendingSendStorePersistenceTests {
  private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("catbird-pending-sends-async-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeMLSSend(
    id: String,
    text: String,
    createdAt: Date = Date(timeIntervalSince1970: 1_750_000_000)
  ) -> PersistedMLSPendingSend {
    PersistedMLSPendingSend(
      id: id,
      clientMessageID: "client-\(id)",
      text: text,
      createdAt: createdAt,
      state: .failed("Offline")
    )
  }

  private func makeBlueskySend(
    id: String,
    text: String,
    sentAt: Date = Date(timeIntervalSince1970: 1_750_000_000)
  ) -> PersistedBlueskyPendingSend {
    PersistedBlueskyPendingSend(
      id: id,
      text: text,
      sentAt: sentAt,
      state: .failed("Offline")
    )
  }

  @Test("Per-account Keychain symmetric key is cached across repeated MLS writes and reads")
  func symmetricKeyCachedAcrossWritesAndReads() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "mls-cache")

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    store.replaceMLSPendingSends([makeMLSSend(id: "m1", text: "First")], for: key)
    await store.flush(accountDID: accountDID)
    store.replaceMLSPendingSends([makeMLSSend(id: "m2", text: "Second")], for: key)
    await store.flush(accountDID: accountDID)
    store.replaceMLSPendingSends([makeMLSSend(id: "m3", text: "Third")], for: key)
    await store.flush(accountDID: accountDID)

    #expect(keychain.readCount == 1)
    #expect(keychain.writeCount == 1)

    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key).map(\.text) == ["Third"])
    restarted.replaceMLSPendingSends([makeMLSSend(id: "m4", text: "Fourth")], for: key)
    await restarted.flush(accountDID: accountDID)

    #expect(keychain.readCount == 2)
    #expect(keychain.writeCount == 1)
  }

  @Test("removeAll evicts cached symmetric key so subsequent writes create a fresh key")
  func removeAllEvictsCachedSymmetricKey() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "mls-evict")

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    store.replaceMLSPendingSends([makeMLSSend(id: "m1", text: "Before wipe")], for: key)
    await store.flush(accountDID: accountDID)
    let firstKey = try #require(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID))

    await store.removeAllAndWait(accountDID: accountDID)
    #expect(keychain.deleteCount == 1)
    #expect(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID) == nil)

    store.replaceMLSPendingSends([makeMLSSend(id: "m2", text: "After wipe")], for: key)
    await store.flush(accountDID: accountDID)
    let secondKey = try #require(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID))
    #expect(keychain.writeCount == 2)
    #expect(secondKey != firstKey)

    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key).map(\.text) == ["After wipe"])
  }

  @Test("Coalesced ordered writes converge to final state and preserve writes queued after removeAll")
  func coalescedOrderedWritesAndPostDeleteWrite() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-order")

    let store = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await store.ensureHydrated(accountDID: accountDID)
    for idx in 1...5 {
      store.replaceBlueskyPendingSends([makeBlueskySend(id: "b-\(idx)", text: "Message \(idx)")], for: key)
    }
    await store.flush(accountDID: accountDID)

    let afterBurst = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await afterBurst.ensureHydrated(accountDID: accountDID)
    #expect(afterBurst.blueskyPendingSends(for: key).map(\.text) == ["Message 5"])

    store.removeAll(accountDID: accountDID)
    store.replaceBlueskyPendingSends([makeBlueskySend(id: "b-post", text: "After wipe")], for: key)
    await store.flush(accountDID: accountDID)

    let afterPostDelete = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await afterPostDelete.ensureHydrated(accountDID: accountDID)
    #expect(afterPostDelete.blueskyPendingSends(for: key).map(\.text) == ["After wipe"])
  }

  @Test("In-flight hydration preserves live mutations and keeps non-dirty sibling conversations")
  func inFlightHydrationPreservesLiveMutationAndSibling() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let keyA = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-a")
    let keyB = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-b")

    let seedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    seedStore.replaceMLSPendingSends([makeMLSSend(id: "old-a", text: "Old A")], for: keyA)
    seedStore.replaceMLSPendingSends([makeMLSSend(id: "old-b", text: "Old B")], for: keyB)
    await seedStore.flush(accountDID: accountDID)

    keychain.setReadDelay(seconds: 0.04)
    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    #expect(restarted.hasFailedSend(for: keyA) == false)

    restarted.replaceMLSPendingSends([makeMLSSend(id: "old-a", text: "Live A")], for: keyA)
    await restarted.flush(accountDID: accountDID)

    #expect(restarted.mlsPendingSends(for: keyA).map(\.text) == ["Live A"])
    #expect(restarted.mlsPendingSends(for: keyB).map(\.text) == ["Old B"])

    keychain.setReadDelay(seconds: 0)
    let verified = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await verified.ensureHydrated(accountDID: accountDID)
    #expect(verified.mlsPendingSends(for: keyA).map(\.text) == ["Live A"])
    #expect(verified.mlsPendingSends(for: keyB).map(\.text) == ["Old B"])
  }

  @Test("removeAll during in-flight hydration prevents stale disk records from resurrecting")
  func removeAllDuringInFlightHydrationPreventsResurrection() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-wipe")

    let seedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    seedStore.replaceMLSPendingSends([makeMLSSend(id: "stale-1", text: "Should vanish")], for: key)
    await seedStore.flush(accountDID: accountDID)

    keychain.setReadDelay(seconds: 0.04)
    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    _ = restarted.hasFailedSend(for: key)
    await restarted.removeAllAndWait(accountDID: accountDID)

    #expect(restarted.mlsPendingSends(for: key).isEmpty)
    #expect(restarted.hasFailedSend(for: key) == false)
    #expect(FileManager.default.fileExists(atPath: restarted.mlsFileURL(for: accountDID).path) == false)
    #expect(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID) == nil)
  }

  @Test("Unavailable Keychain before first unlock is not cached and succeeds on retry")
  func unavailableKeychainRetriesOnNextHydration() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-locked")

    let seedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    seedStore.replaceMLSPendingSends([makeMLSSend(id: "locked-1", text: "Wait for unlock")], for: key)
    await seedStore.flush(accountDID: accountDID)

    keychain.setReadError(.status(errSecInteractionNotAllowed))
    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key).isEmpty)

    keychain.setReadError(nil)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key).map(\.text) == ["Wait for unlock"])
  }

  @Test("Pre-hydration sends merge with existing disk failed sends in chronological order")
  func preHydrationSendsMergeWithExistingDiskFailedSends() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-merge")
    let earlier = Date(timeIntervalSince1970: 1_750_000_000)
    let later = Date(timeIntervalSince1970: 1_750_000_060)

    let seedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    seedStore.replaceBlueskyPendingSends([makeBlueskySend(id: "b1", text: "Disk Bluesky", sentAt: earlier)], for: key)
    seedStore.replaceMLSPendingSends([makeMLSSend(id: "m1", text: "Disk MLS", createdAt: earlier)], for: key)
    await seedStore.flush(accountDID: accountDID)

    keychain.setReadDelay(seconds: 0.04)
    let coldStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    coldStore.replaceBlueskyPendingSends([makeBlueskySend(id: "b2", text: "New Bluesky", sentAt: later)], for: key)
    coldStore.replaceMLSPendingSends([makeMLSSend(id: "m2", text: "New MLS", createdAt: later)], for: key)
    await coldStore.ensureHydrated(accountDID: accountDID)
    await coldStore.flush(accountDID: accountDID)

    #expect(coldStore.blueskyPendingSends(for: key).map(\.text) == ["Disk Bluesky", "New Bluesky"])
    #expect(coldStore.mlsPendingSends(for: key).map(\.text) == ["Disk MLS", "New MLS"])

    keychain.setReadDelay(seconds: 0)
    let verified = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await verified.ensureHydrated(accountDID: accountDID)
    #expect(verified.blueskyPendingSends(for: key).map(\.text) == ["Disk Bluesky", "New Bluesky"])
    #expect(verified.mlsPendingSends(for: key).map(\.text) == ["Disk MLS", "New MLS"])
  }

  @Test("Permanently missing MLS Keychain key completes hydration and persists new sends with fresh key")
  func permanentlyMissingKeychainKeyAllowsHydrationAndPersist() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let keychain = CountingChatPendingSendKeychain()
    let accountDID = "did:plc:alice"
    let key = ChatPendingSendKey(accountDID: accountDID, conversationID: "convo-orphaned")

    let seedStore = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    seedStore.replaceMLSPendingSends([makeMLSSend(id: "m-old", text: "Orphaned")], for: key)
    await seedStore.flush(accountDID: accountDID)
    let originalKey = try #require(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID))

    try keychain.delete(service: ChatPendingSendStore.keychainService, account: accountDID)
    #expect(FileManager.default.fileExists(atPath: seedStore.mlsFileURL(for: accountDID).path))
    #expect(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID) == nil)

    let restarted = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await restarted.ensureHydrated(accountDID: accountDID)
    #expect(restarted.mlsPendingSends(for: key).isEmpty)

    restarted.replaceMLSPendingSends([makeMLSSend(id: "m-new", text: "After key loss")], for: key)
    await restarted.flush(accountDID: accountDID)

    let freshKey = try #require(keychain.rawKey(service: ChatPendingSendStore.keychainService, account: accountDID))
    #expect(freshKey != originalKey)

    let verified = ChatPendingSendStore(storageDirectory: dir, keychain: keychain)
    await verified.ensureHydrated(accountDID: accountDID)
    #expect(verified.mlsPendingSends(for: key).map(\.text) == ["After key loss"])
  }
}
