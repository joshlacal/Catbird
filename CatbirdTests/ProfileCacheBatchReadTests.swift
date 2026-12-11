import Foundation
import GRDB
import Petrel
import Testing
@testable import Catbird

@Suite("Profile cache batch reads", .serialized)
struct ProfileCacheBatchReadTests {
  private let accountA = "did:plc:batch-account-a"
  private let accountB = "did:plc:batch-account-b"

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProfileCacheBatchReadTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  @Test("Batched read returns cached hits, omits misses, and deduplicates inputs")
  func mixedHitsMissesAndDuplicates() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: "did:plc:alice", handle: "alice.test", displayName: "Alice", avatarURL: "https://example.test/alice.png"),
        (did: "did:plc:bob", handle: "bob.test", displayName: nil, avatarURL: nil)
      ]
    )

    let result = await cache.read(
      accountDID: accountA,
      dids: ["did:plc:alice", "did:plc:missing", "did:plc:alice", "", "did:plc:bob"]
    )

    #expect(result.count == 2)
    #expect(result["did:plc:alice"]?.handle == "alice.test")
    #expect(result["did:plc:alice"]?.displayName == "Alice")
    #expect(result["did:plc:alice"]?.avatarURL == "https://example.test/alice.png")
    #expect(result["did:plc:bob"]?.handle == "bob.test")
    #expect(result["did:plc:bob"]?.displayName == nil)
    #expect(result["did:plc:bob"]?.avatarURL == nil)
    #expect(result["did:plc:missing"] == nil)
  }

  @Test("Empty accountDID or empty DID lists return empty without opening the database")
  func emptyInputsDoNotOpenDatabase() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let dbURL = directory.appendingPathComponent("profiles.db")
    let cache = Catbird.ProfileCacheDatabase(databaseURL: dbURL)

    #expect(await cache.read(accountDID: "", dids: ["did:plc:alice"]).isEmpty)
    #expect(await cache.read(accountDID: accountA, dids: []).isEmpty)
    #expect(await cache.read(accountDID: accountA, dids: ["", ""]).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: dbURL.path))
  }

  @Test("Batched read stays isolated per account and respects account clears")
  func accountIsolation() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: "did:plc:shared", handle: "shared-a.test", displayName: "From A", avatarURL: nil),
        (did: "did:plc:only-a", handle: "only-a.test", displayName: "Only A", avatarURL: nil)
      ]
    )
    await cache.write(
      accountDID: accountB,
      profiles: [
        (did: "did:plc:shared", handle: "shared-b.test", displayName: "From B", avatarURL: nil),
        (did: "did:plc:only-b", handle: "only-b.test", displayName: "Only B", avatarURL: nil)
      ]
    )

    let queried = ["did:plc:shared", "did:plc:only-a", "did:plc:only-b"]
    let fromA = await cache.read(accountDID: accountA, dids: queried)
    #expect(fromA.count == 2)
    #expect(fromA["did:plc:shared"]?.displayName == "From A")
    #expect(fromA["did:plc:only-a"]?.handle == "only-a.test")
    #expect(fromA["did:plc:only-b"] == nil)

    let fromB = await cache.read(accountDID: accountB, dids: queried)
    #expect(fromB.count == 2)
    #expect(fromB["did:plc:shared"]?.displayName == "From B")
    #expect(fromB["did:plc:only-b"]?.handle == "only-b.test")
    #expect(fromB["did:plc:only-a"] == nil)

    await cache.clear(accountDID: accountA)
    #expect(await cache.read(accountDID: accountA, dids: queried).isEmpty)
    let afterClearB = await cache.read(accountDID: accountB, dids: queried)
    #expect(afterClearB.count == 2)
    #expect(afterClearB["did:plc:shared"]?.displayName == "From B")
  }

  @Test("Batched read chunks large DID lists across SQLite bind limits")
  func largeDIDListAcrossBindChunks() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    let totalCached = 1_250
    let profiles: [(did: String, handle: String, displayName: String?, avatarURL: String?)] = (0..<totalCached).map { index in
      (
        did: "did:plc:member-\(index)",
        handle: "member-\(index).test",
        displayName: "Member \(index)",
        avatarURL: nil
      )
    }
    await cache.write(accountDID: accountA, profiles: profiles)

    // Mix all cached DIDs with misses and duplicates across multiple 500-row chunks and >999 total binds.
    var requested = profiles.map(\.did)
    requested.append(contentsOf: (0..<50).map { "did:plc:missing-\($0)" })
    requested.append("did:plc:member-0")
    requested.append("did:plc:member-\(totalCached - 1)")

    let result = await cache.read(accountDID: accountA, dids: requested)
    #expect(result.count == totalCached)
    #expect(result["did:plc:member-0"]?.handle == "member-0.test")
    #expect(result["did:plc:member-500"]?.handle == "member-500.test")
    #expect(result["did:plc:member-1000"]?.handle == "member-1000.test")
    #expect(result["did:plc:member-\(totalCached - 1)"]?.handle == "member-\(totalCached - 1).test")
    #expect(result["did:plc:missing-0"] == nil)
  }

  @Test("Suspended database returns empty for batched reads and recovers on resume")
  func suspendedDatabaseRecoversOnResume() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    GRDBSuspensionCoordinator.setLifecycleSuspended(false, reason: "batch read test setup")
    defer { GRDBSuspensionCoordinator.setLifecycleSuspended(false, reason: "batch read test cleanup") }

    let existingCache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("existing.db"))
    await existingCache.write(
      accountDID: accountA,
      profiles: [
        (did: "did:plc:alice", handle: "alice.test", displayName: "Alice", avatarURL: nil),
        (did: "did:plc:bob", handle: "bob.test", displayName: "Bob", avatarURL: nil)
      ]
    )

    GRDBSuspensionCoordinator.setLifecycleSuspended(true, reason: "batch read test background")
    let suspendedResult = await existingCache.read(accountDID: accountA, dids: ["did:plc:alice", "did:plc:bob"])
    #expect(suspendedResult.isEmpty)

    let deferredURL = directory.appendingPathComponent("deferred.db")
    let deferredCache = Catbird.ProfileCacheDatabase(databaseURL: deferredURL)
    let deferredResult = await deferredCache.read(accountDID: accountA, dids: ["did:plc:alice"])
    #expect(deferredResult.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: deferredURL.path))

    GRDBSuspensionCoordinator.setLifecycleSuspended(false, reason: "batch read test foreground")
    let resumedResult = await existingCache.read(accountDID: accountA, dids: ["did:plc:alice", "did:plc:bob"])
    #expect(resumedResult.count == 2)
    #expect(resumedResult["did:plc:alice"]?.handle == "alice.test")
    #expect(resumedResult["did:plc:bob"]?.handle == "bob.test")

    await deferredCache.write(accountDID: accountA, did: "did:plc:carol", handle: "carol.test", displayName: "Carol", avatarURL: nil)
    let deferredResumed = await deferredCache.read(accountDID: accountA, dids: ["did:plc:carol"])
    #expect(deferredResumed["did:plc:carol"]?.handle == "carol.test")
  }

  @Test("MLSProfileEnricher falls back to batched persisted cache without marking profiles fresh")
  func enricherFallbackUsesBatchedPersistedCache() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: "did:plc:alice", handle: "alice.test", displayName: "Alice", avatarURL: "https://example.test/alice.png"),
        (did: "did:plc:bob", handle: "bob.test", displayName: "Bob", avatarURL: nil)
      ]
    )
    await cache.write(
      accountDID: accountB,
      did: "did:plc:other-account",
      handle: "other.test",
      displayName: "Other",
      avatarURL: nil
    )

    let enricher = MLSProfileEnricher(accountDID: accountA, profileCacheDatabase: cache)
    let client = await ATProtoClient(baseURL: try #require(URL(string: "http://127.0.0.1:1")))

    let resolved = await enricher.ensureProfiles(
      for: ["did:plc:alice#device1", "did:plc:bob", "did:plc:missing", "did:plc:other-account"],
      using: client
    )

    #expect(resolved.count == 2)
    #expect(resolved["did:plc:alice#device1"]?.handle == "alice.test")
    #expect(resolved["did:plc:alice#device1"]?.avatarURL == URL(string: "https://example.test/alice.png"))
    #expect(resolved["did:plc:bob"]?.displayName == "Bob")
    #expect(resolved["did:plc:missing"] == nil)
    #expect(resolved["did:plc:other-account"] == nil)

    // Fallback profiles must not set profileFetchedAt, so they remain eligible for network refresh.
    let needingRefresh = await enricher.didsNeedingRefresh(["did:plc:alice", "did:plc:bob"])
    #expect(Set(needingRefresh) == Set(["did:plc:alice", "did:plc:bob"]))
  }

  @Test("MLSProfileEnricher fallback reads preserve existing in-memory profiles across reentrant calls")
  func enricherFallbackPreservesFresherInMemoryProfiles() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cache = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profiles.db"))

    await cache.write(
      accountDID: accountA,
      profiles: [
        (did: "did:plc:alice", handle: "stale-alice.test", displayName: "Stale Alice", avatarURL: nil),
        (did: "did:plc:bob", handle: "cached-bob.test", displayName: "Cached Bob", avatarURL: nil)
      ]
    )

    let enricher = MLSProfileEnricher(accountDID: accountA, profileCacheDatabase: cache)
    let freshAlice = MLSProfileEnricher.ProfileData(
      did: "did:plc:alice",
      handle: "fresh-alice.test",
      displayName: "Fresh Alice",
      avatarURL: URL(string: "https://example.test/fresh-alice.png")
    )
    await enricher.seedFromDatabase([freshAlice])

    let client = await ATProtoClient(baseURL: try #require(URL(string: "http://127.0.0.1:1")))

    async let ensureResult = enricher.ensureProfiles(for: ["did:plc:alice", "did:plc:bob"], using: client)
    async let refreshResult = enricher.refreshProfiles(for: ["did:plc:alice", "did:plc:bob"], using: client, currentUserDID: accountA)
    let (ensured, refreshed) = await (ensureResult, refreshResult)

    #expect(ensured["did:plc:alice"]?.handle == "fresh-alice.test")
    #expect(ensured["did:plc:alice"]?.displayName == "Fresh Alice")
    #expect(ensured["did:plc:bob"]?.handle == "cached-bob.test")

    #expect(refreshed["did:plc:alice"]?.handle == "fresh-alice.test")
    #expect(refreshed["did:plc:alice"]?.displayName == "Fresh Alice")
    #expect(refreshed["did:plc:bob"]?.handle == "cached-bob.test")
  }
}
