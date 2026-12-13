import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Security
import Testing

@testable import Catbird

/// Counting and fault-injecting `CircleKeychain` spy for cache and batching tests.
private final class SpyCircleKeychain: CircleKeychain, @unchecked Sendable {
  static let lockedError = CircleKeychainError.status(errSecInteractionNotAllowed)

  private let base: InMemoryCircleKeychain
  private let lock = NSLock()
  private var _readCount = 0
  private var _writeCount = 0
  private var _deleteCount = 0
  private var _accountsCount = 0
  private var _failReads = false
  private var _failWrites = false
  private var _failDeletes = false

  init(_ base: InMemoryCircleKeychain = InMemoryCircleKeychain()) {
    self.base = base
  }

  var readCount: Int { lock.withLock { _readCount } }
  var writeCount: Int { lock.withLock { _writeCount } }
  var deleteCount: Int { lock.withLock { _deleteCount } }
  var accountsCount: Int { lock.withLock { _accountsCount } }

  var failReads: Bool {
    get { lock.withLock { _failReads } }
    set { lock.withLock { _failReads = newValue } }
  }

  var failWrites: Bool {
    get { lock.withLock { _failWrites } }
    set { lock.withLock { _failWrites = newValue } }
  }

  var failDeletes: Bool {
    get { lock.withLock { _failDeletes } }
    set { lock.withLock { _failDeletes = newValue } }
  }

  func resetCounts() {
    lock.withLock {
      _readCount = 0
      _writeCount = 0
      _deleteCount = 0
      _accountsCount = 0
    }
  }

  func read(service: String, account: String) throws -> Data? {
    let shouldFail = lock.withLock {
      _readCount += 1
      return _failReads
    }
    if shouldFail { throw Self.lockedError }
    return try base.read(service: service, account: account)
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    let shouldFail = lock.withLock {
      _writeCount += 1
      return _failWrites
    }
    if shouldFail { throw Self.lockedError }
    try base.write(service: service, account: account, data: data, accessibility: accessibility)
  }

  func delete(service: String, account: String) throws {
    let shouldFail = lock.withLock {
      _deleteCount += 1
      return _failDeletes
    }
    if shouldFail { throw Self.lockedError }
    try base.delete(service: service, account: account)
  }

  func accounts(service: String) throws -> [String] {
    lock.withLock { _accountsCount += 1 }
    return try base.accounts(service: service)
  }
}

private enum CacheTestFixtures {
  static let space = "at:space/did:plc:alice/blue.catbird.circle.encrypted/3enc"
  static let legacySpace = "at://did:plc:alice/space/blue.catbird.circle.encrypted/3enc"

  static func makeCircle() throws -> BlueCatbirdCircleDefs.CircleSummary {
    let owner = try DID(didString: "did:plc:alice")
    let spaceURI = try SpaceRef(uriString: space)
    return BlueCatbirdCircleDefs.CircleSummary(
      uri: spaceURI,
      circleId: try TID(tidString: "3l7familycirc"),
      name: "Close",
      owner: owner,
      memberCount: 2,
      muted: nil
    )
  }

  static func makeKeyEntry(version: Int, reason: String = "created") throws -> BlueCatbirdCircleGetKeys.KeyEntry {
    let json = ScriptedCircleCrypto.recordJSON(
      circleID: "3l7familycirc",
      keyVersion: UInt64(version),
      reason: reason,
      createdAt: Date(timeIntervalSince1970: 1_800_000_000),
      head: Data(repeating: 0xA1, count: 32)
    )
    let record = try JSONDecoder().decode(BlueCatbirdCircleKey.self, from: Data(json.utf8))
    let rkey = CircleKeyManager.rkey(for: UInt64(version))
    return BlueCatbirdCircleGetKeys.KeyEntry(
      uri: try ATProtocolURI(uriString: "at://did:plc:alice/blue.catbird.circle.key/\(rkey)"),
      cid: CIDString(CID.fromDAGCBOR(Data("cache-key-\(version)-\(reason)".utf8))),
      keyVersion: version,
      record: record
    )
  }
}

@Suite("CircleKeyStore cache and batching")
struct CircleKeyStoreCacheTests {
  @Test("Opening 50 encrypted posts reads Keychain at most once, then 0 times on warm batch")
  func openBatchUsesCachedBlob() async throws {
    let backing = InMemoryCircleKeychain()
    let seeder = CircleKeyStore(accountDID: CircleOpenFixtures.accountDID, keychain: backing)
    try await seeder.store(
      spaceURI: CircleOpenFixtures.spaceURI.uriString(),
      keyVersion: 1,
      circleKey: CircleOpenFixtures.key(1),
      createdAt: Date(),
      reason: "created"
    )

    let spy = SpyCircleKeychain(backing)
    let store = CircleKeyStore(accountDID: CircleOpenFixtures.accountDID, keychain: spy)
    let crypto = OpenScriptedCrypto()
    let keys = CircleKeyManager(
      crypto: crypto,
      store: store,
      transport: OpenerKeyTransport(),
      ownerDID: try DID(didString: CircleOpenFixtures.accountDID)
    )
    let opener = CirclePostOpener(
      crypto: crypto,
      keys: keys,
      epochs: FakeAuthorEpochResolver(),
      accountDID: CircleOpenFixtures.accountDID,
      cache: CircleFeedCache(),
      mediaLoader: nil
    )

    let firstBatch = (0..<50).map { CircleOpenRequest.feedItem(CircleOpenFixtures.encryptedItem($0)) }
    let firstResults = await opener.openBatch(firstBatch)
    #expect(firstResults.count == 50)
    #expect(firstResults.values.allSatisfy { $0.feedViewPost != nil })
    #expect(spy.readCount == 1)

    spy.resetCounts()
    let secondBatch = (50..<100).map { CircleOpenRequest.feedItem(CircleOpenFixtures.encryptedItem($0)) }
    let secondResults = await opener.openBatch(secondBatch)
    #expect(secondResults.count == 50)
    #expect(secondResults.values.allSatisfy { $0.feedViewPost != nil })
    #expect(spy.readCount == 0)
  }

  @Test("Write-through updates cache immediately and persists identically to Keychain")
  func writeThroughConsistency() async throws {
    let backing = InMemoryCircleKeychain()
    let spy = SpyCircleKeychain(backing)
    let store = CircleKeyStore(accountDID: "did:plc:alice", keychain: spy)
    let key = Data(repeating: 0x33, count: 32)
    let head = Data(repeating: 0x77, count: 32)
    let created = Date(timeIntervalSince1970: 1_800_000_000.456)

    try await store.update(spaceURI: CacheTestFixtures.space) { batch in
      batch.store(keyVersion: 2, circleKey: key, createdAt: created, reason: "manualRotation")
      batch.setRecordCID(keyVersion: 2, cid: "bafy-test-cid")
      batch.setSenderEpochHead(keyVersion: 2, head: head)
      batch.setPendingRewrap(did: "did:plc:bob", reason: "offline")
      batch.setJoinedAtVersion(did: "did:plc:carol", version: 2)
    }
    #expect(spy.writeCount == 1)

    spy.resetCounts()
    #expect(try await store.lookupKey(spaceURI: CacheTestFixtures.space, keyVersion: 2) == .found(key))
    #expect(
      try await store.lookupKey(spaceURI: CacheTestFixtures.space, keyVersion: 3) == .missing(earliest: 2, latest: 2))
    #expect(try await store.recordCID(spaceURI: CacheTestFixtures.space, keyVersion: 2) == "bafy-test-cid")
    #expect(try await store.senderEpochHead(spaceURI: CacheTestFixtures.space, keyVersion: 2) == head)
    #expect(try await store.joinedAtVersion(spaceURI: CacheTestFixtures.space, did: "did:plc:carol") == 2)
    #expect(spy.readCount == 0)

    let reopened = CircleKeyStore(accountDID: "did:plc:alice", keychain: backing)
    #expect(try await reopened.key(spaceURI: CacheTestFixtures.space, keyVersion: 2) == key)
    #expect(try await reopened.recordCID(spaceURI: CacheTestFixtures.space, keyVersion: 2) == "bafy-test-cid")
    #expect(try await reopened.senderEpochHead(spaceURI: CacheTestFixtures.space, keyVersion: 2) == head)
  }

  @Test("Failed Keychain write or delete rolls back without corrupting the in-memory cache")
  func failedWriteAndDeleteRollback() async throws {
    let spy = SpyCircleKeychain()
    let store = CircleKeyStore(accountDID: "did:plc:alice", keychain: spy)
    let key1 = Data(repeating: 1, count: 32)
    let key2 = Data(repeating: 2, count: 32)

    try await store.store(
      spaceURI: CacheTestFixtures.space, keyVersion: 1, circleKey: key1, createdAt: Date(), reason: "created")

    spy.failWrites = true
    await #expect(throws: CircleKeychainError.self) {
      try await store.store(
        spaceURI: CacheTestFixtures.space, keyVersion: 2, circleKey: key2, createdAt: Date(), reason: "rotate")
    }
    spy.failWrites = false

    #expect(try await store.allVersions(spaceURI: CacheTestFixtures.space) == [1])
    #expect(try await store.key(spaceURI: CacheTestFixtures.space, keyVersion: 2) == nil)

    // Failing delete when clearing the last field must keep cached pending entry intact.
    let pendingOnlySpace = CacheTestFixtures.space + "-pending"
    try await store.setPendingRewrap(spaceURI: pendingOnlySpace, did: "did:plc:bob", reason: "offline")
    spy.failDeletes = true
    await #expect(throws: CircleKeychainError.self) {
      try await store.clearPendingRewrap(spaceURI: pendingOnlySpace, did: "did:plc:bob")
    }
    spy.failDeletes = false
    #expect(try await store.pendingRewraps(spaceURI: pendingOnlySpace).map(\.did) == ["did:plc:bob"])
  }

  @Test("Syncing 10 new key versions performs at most 1 Keychain read and 1 Keychain write")
  func syncRemoteBatchesTenVersionsIntoSingleWrite() async throws {
    let spy = SpyCircleKeychain()
    let store = CircleKeyStore(accountDID: "did:plc:alice", keychain: spy)
    let crypto = ScriptedCircleCrypto()
    let transport = KeyRecordingCircleTransport()
    let manager = CircleKeyManager(
      crypto: crypto,
      store: store,
      transport: transport,
      ownerDID: try DID(didString: "did:plc:alice")
    )
    let entries = try (1...10).map { try CacheTestFixtures.makeKeyEntry(version: $0) }
    await transport.setKeyEntries(entries)
    let openable = Dictionary(
      uniqueKeysWithValues: (1...10).map { (UInt64($0), Data(repeating: UInt8($0), count: 32)) }
    )
    await crypto.setOpenable(openable)

    let latest = try await manager.refreshKeys(circle: try CacheTestFixtures.makeCircle())

    #expect(latest == 10)
    #expect(spy.readCount <= 1)
    #expect(spy.writeCount == 1)
    #expect(try await store.allVersions(spaceURI: CacheTestFixtures.space) == Array(1...10))
  }

  @Test("Wipe and registry invalidation evict target account cache and preserve sibling accounts")
  func wipeAndRegistryInvalidation() async throws {
    let spy = SpyCircleKeychain()
    let registry = CircleKeyStoreRegistry()
    let alice = registry.store(accountDID: "did:plc:alice") { spy }
    let bob = registry.store(accountDID: "did:plc:bob") { spy }
    let aliceKey = Data(repeating: 0xAA, count: 32)
    let bobKey = Data(repeating: 0xBB, count: 32)

    try await alice.store(
      spaceURI: CacheTestFixtures.space, keyVersion: 1, circleKey: aliceKey, createdAt: Date(), reason: "created")
    try await bob.store(
      spaceURI: CacheTestFixtures.space, keyVersion: 1, circleKey: bobKey, createdAt: Date(), reason: "created")

    // Registry invalidation forces a reload from Keychain for Alice only.
    spy.resetCounts()
    await registry.invalidate(accountDID: "did:plc:alice")
    #expect(try await bob.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == bobKey)
    #expect(spy.readCount == 0)
    #expect(try await alice.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == aliceKey)
    #expect(spy.readCount == 1)

    // Static wipe deletes Keychain items and invalidates cached blobs immediately.
    spy.resetCounts()
    try CircleKeyStore.wipe(accountDID: "did:plc:alice", keychain: spy)
    #expect(try await alice.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == nil)
    #expect(spy.readCount == 1)
    #expect(try await bob.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == bobKey)
  }

  @Test("I3: locked Keychain read throws without caching a missing entry and succeeds after unlock")
  func lockedKeychainDoesNotCacheMissingEntry() async throws {
    let backing = InMemoryCircleKeychain()
    let key = Data(repeating: 0x55, count: 32)
    try await CircleKeyStore(accountDID: "did:plc:alice", keychain: backing)
      .store(spaceURI: CacheTestFixtures.space, keyVersion: 1, circleKey: key, createdAt: Date(), reason: "created")

    let spy = SpyCircleKeychain(backing)
    spy.failReads = true
    let store = CircleKeyStore(accountDID: "did:plc:alice", keychain: spy)

    await #expect(throws: CircleKeychainError.self) {
      _ = try await store.lookupKey(spaceURI: CacheTestFixtures.space, keyVersion: 1)
    }

    spy.failReads = false
    #expect(try await store.lookupKey(spaceURI: CacheTestFixtures.space, keyVersion: 1) == .found(key))
    #expect(spy.readCount == 2)
  }

  @Test("Alpha migration reflects post-migration blob in cache and resets migration state on wipe")
  func legacyMigrationConsistentWithCacheAndWipe() async throws {
    let backing = InMemoryCircleKeychain()
    let legacyKey = Data(repeating: 0x19, count: 32)
    try await CircleKeyStore(accountDID: "did:plc:alice", keychain: backing)
      .store(
        spaceURI: CacheTestFixtures.legacySpace, keyVersion: 1, circleKey: legacyKey, createdAt: Date(),
        reason: "created")

    let spy = SpyCircleKeychain(backing)
    let store = CircleKeyStore(accountDID: "did:plc:alice", keychain: spy)
    #expect(try await store.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == legacyKey)
    #expect(try await store.alphaRekeyAfterVersion(spaceURI: CacheTestFixtures.space) == 1)

    spy.resetCounts()
    #expect(try await store.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == legacyKey)
    #expect(spy.readCount == 0)

    try CircleKeyStore.wipe(accountDID: "did:plc:alice", keychain: spy)
    #expect(try await store.key(spaceURI: CacheTestFixtures.space, keyVersion: 1) == nil)
    #expect(try await store.alphaRekeyAfterVersion(spaceURI: CacheTestFixtures.space) == nil)
  }
}
