import Foundation
import GRDB
import Petrel
import Testing
@testable import Catbird

@Suite("Profile cache batch reads", .serialized)
struct ProfileCacheBatchReadTests {
  private let accountA = "did:plc:batch-account-a"
  private let accountB = "did:plc:batch-account-b"
  private let alice = "did:plc:batch-alice"
  private let bob = "did:plc:batch-bob"
  private let carol = "did:plc:batch-carol"
  private let missing = "did:plc:batch-missing"

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProfileCacheBatchReadTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  @Test("Batched read returns matching profiles, ignores misses, and deduplicates DIDs")
  func mixedHitsMissesAndDuplicates() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: alice, handle: "alice.test", displayName: "Alice", avatarURL: "https://cdn.example/alice.jpg"),
        (did: bob, handle: "bob.test", displayName: nil, avatarURL: nil),
      ]
    )

    let results = await cache.read(
      accountDID: accountA,
      dids: [alice, bob, missing, alice, ""]
    )

    #expect(results.count == 2)
    #expect(results[alice]?.handle == "alice.test")
    #expect(results[alice]?.displayName == "Alice")
    #expect(results[alice]?.avatarURL == "https://cdn.example/alice.jpg")
    #expect(results[bob]?.handle == "bob.test")
    #expect(results[bob]?.displayName == nil)
    #expect(results[bob]?.avatarURL == nil)
    #expect(results[missing] == nil)
  }

  @Test("Empty accountDID or empty DIDs return empty without opening the database")
  func emptyInputsDoNotOpenDatabase() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("profiles.db")
    let cache = Catbird.ProfileCacheDatabase(databaseURL: url)

    #expect(await cache.read(accountDID: "", dids: [alice]).isEmpty)
    #expect(await cache.read(accountDID: accountA, dids: []).isEmpty)
    #expect(await cache.read(accountDID: accountA, dids: ["", ""]).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test("Batched reads stay isolated per account")
  func batchReadIsAccountScoped() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: alice, handle: "alice-a.test", displayName: "Alice A", avatarURL: nil),
        (did: bob, handle: "bob-a.test", displayName: "Bob A", avatarURL: nil),
      ]
    )
    await cache.write(
      accountDID: accountB,
      profiles: [
        (did: alice, handle: "alice-b.test", displayName: "Alice B", avatarURL: nil),
        (did: carol, handle: "carol-b.test", displayName: "Carol B", avatarURL: nil),
      ]
    )

    let fromA = await cache.read(accountDID: accountA, dids: [alice, bob, carol])
    #expect(fromA.count == 2)
    #expect(fromA[alice]?.displayName == "Alice A")
    #expect(fromA[bob]?.displayName == "Bob A")
    #expect(fromA[carol] == nil)

    let fromB = await cache.read(accountDID: accountB, dids: [alice, bob, carol])
    #expect(fromB.count == 2)
    #expect(fromB[alice]?.displayName == "Alice B")
    #expect(fromB[carol]?.displayName == "Carol B")
    #expect(fromB[bob] == nil)

    await cache.clear(accountDID: accountA)
    #expect(await cache.read(accountDID: accountA, dids: [alice, bob]).isEmpty)
    let afterClearB = await cache.read(accountDID: accountB, dids: [alice, carol])
    #expect(afterClearB.count == 2)
    #expect(afterClearB[alice]?.displayName == "Alice B")
  }

  @Test("Batched read handles DID lists spanning multiple SQLite bind chunks")
  func largeDIDListSpansMultipleBindChunks() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    let totalCount = Catbird.ProfileCacheDatabase.readBatchChunkSize * 2 + 25
    let rows: [(did: String, handle: String, displayName: String?, avatarURL: String?)] = (0..<totalCount).map { idx in
      (
        did: "did:plc:chunk-\(idx)",
        handle: "user-\(idx).test",
        displayName: "User \(idx)",
        avatarURL: nil
      )
    }
    await cache.write(accountDID: accountA, profiles: rows)

    var requested = rows.map(\.did)
    requested.append(missing)
    requested.append(rows[0].did)

    let results = await cache.read(accountDID: accountA, dids: requested)
    #expect(results.count == totalCount)
    #expect(results["did:plc:chunk-0"]?.handle == "user-0.test")
    #expect(results["did:plc:chunk-\(Catbird.ProfileCacheDatabase.readBatchChunkSize)"]?.handle == "user-\(Catbird.ProfileCacheDatabase.readBatchChunkSize).test")
    #expect(results["did:plc:chunk-\(totalCount - 1)"]?.handle == "user-\(totalCount - 1).test")
    #expect(results[missing] == nil)
  }

  /// GRDB lets a WAL database keep reading while suspended: a read takes no lock that iOS would
  /// terminate the app for. A database that is not open yet stays closed.
  @Test("While suspended, an open cache still reads and an unopened one stays closed until resume")
  func suspendedDatabaseReadsOnlyIfAlreadyOpen() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    GRDBSuspensionCoordinator.setLifecycleSuspended(false, reason: "test setup")
    defer { GRDBSuspensionCoordinator.setLifecycleSuspended(false, reason: "test cleanup") }

    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))
    await cache.write(
      accountDID: accountA,
      profiles: [(did: alice, handle: "alice.test", displayName: "Alice", avatarURL: nil)]
    )

    let deferredURL = directory.appendingPathComponent("deferred.db")
    let deferredCache = Catbird.ProfileCacheDatabase(databaseURL: deferredURL)

    GRDBSuspensionCoordinator.setLifecycleSuspended(true, reason: "test background")
    #expect(await cache.read(accountDID: accountA, dids: [alice])[alice]?.handle == "alice.test")
    #expect(await deferredCache.read(accountDID: accountA, dids: [alice]).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: deferredURL.path))

    GRDBSuspensionCoordinator.setLifecycleSuspended(false, reason: "test foreground")
    let recovered = await cache.read(accountDID: accountA, dids: [alice])
    #expect(recovered[alice]?.handle == "alice.test")
    await deferredCache.write(accountDID: accountA, did: alice, handle: "deferred.test", displayName: nil, avatarURL: nil)
    #expect(await deferredCache.read(accountDID: accountA, dids: [alice])[alice]?.handle == "deferred.test")
  }

  @Test("MLSProfileEnricher falls back to batched persisted cache without setting fetch timestamp")
  func enricherFallbackFillsFromPersistedCacheWithoutTimestamp() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: alice, handle: "alice.test", displayName: "Alice", avatarURL: "https://cdn.example/alice.jpg"),
        (did: bob, handle: "bob.test", displayName: nil, avatarURL: nil),
      ]
    )

    let enricher = MLSProfileEnricher(accountDID: accountA, profileCacheDatabase: cache)
    let client = await ATProtoClient(baseURL: try #require(URL(string: "http://127.0.0.1:1")))
    let aliceDevice = "\(alice)#device-1"

    let ensured = await enricher.ensureProfiles(for: [aliceDevice, bob, missing], using: client)
    #expect(ensured.count == 2)
    #expect(ensured[aliceDevice]?.handle == "alice.test")
    #expect(ensured[aliceDevice]?.displayName == "Alice")
    #expect(ensured[aliceDevice]?.avatarURL == URL(string: "https://cdn.example/alice.jpg"))
    #expect(ensured[bob]?.handle == "bob.test")
    #expect(ensured[missing] == nil)

    // Fallback entries have no network fetch timestamp, so they remain eligible for refresh.
    let needingRefresh = await enricher.didsNeedingRefresh([alice, bob, missing])
    #expect(Set(needingRefresh) == Set([alice, bob, missing]))

    await enricher.clearCache()
    let refreshed = await enricher.refreshProfiles(for: [alice, missing], using: client, currentUserDID: nil)
    #expect(refreshed.count == 1)
    #expect(refreshed[alice]?.displayName == "Alice")
  }

  @Test("MLSProfileEnricher preserves concurrent profile updates across fallback read suspension")
  func enricherReentrancyPreservesConcurrentProfileDuringFallbackRead() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: alice, handle: "alice.stale.test", displayName: "Stale Alice", avatarURL: nil),
        (did: bob, handle: "bob.persisted.test", displayName: "Persisted Bob", avatarURL: nil),
      ]
    )
    let pool = try await cache.getPool()
    let enricher = MLSProfileEnricher(accountDID: accountA, profileCacheDatabase: cache)

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }

    DispatchQueue.global().async {
      try? pool.barrierWriteWithoutTransaction { _ in
        entered.signal()
        release.wait()
      }
    }
    await Task.detached { entered.wait() }.value

    let fallbackTask = Task {
      await enricher.fillUnresolvedFromPersistedCache([alice, bob])
    }

    // Allow fillUnresolvedFromPersistedCache to enter and suspend on the blocked pool.read.
    try await Task.sleep(for: .milliseconds(30))

    let freshAlice = MLSProfileEnricher.ProfileData(
      did: alice,
      handle: "alice.fresh.test",
      displayName: "Fresh Alice",
      avatarURL: URL(string: "https://cdn.example/fresh.jpg")
    )
    await enricher.seedFromDatabase([freshAlice])

    release.signal()
    await fallbackTask.value

    let resolvedAlice = await enricher.getCachedProfile(for: alice)
    let resolvedBob = await enricher.getCachedProfile(for: bob)
    #expect(resolvedAlice?.handle == "alice.fresh.test")
    #expect(resolvedAlice?.displayName == "Fresh Alice")
    #expect(resolvedAlice?.avatarURL == URL(string: "https://cdn.example/fresh.jpg"))
    #expect(resolvedBob?.handle == "bob.persisted.test")
    #expect(resolvedBob?.displayName == "Persisted Bob")
  }
}
