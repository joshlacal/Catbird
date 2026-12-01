import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Tile Resource Loader and Record Resolver Tests")
struct TileResourceLoaderAndResolverTests {
  // MARK: - Helpers

  private func makeTempCacheDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("TileResourceLoaderTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeSampleRecord(includeRoot: Bool = true) -> TileRecord {
    let payload = Data("<html><body>Hello Tile</body></html>".utf8)
    let cid = CID.fromBlob(payload).string
    var resources: [String: TileResource] = [:]
    if includeRoot {
      resources["/"] = TileResource(
        src: TileResourceSource(
          type: "blob",
          ref: TileResourceRef(link: cid),
          size: payload.count,
          mimeType: "application/octet-stream"
        ),
        contentType: "text/html; charset=utf-8"
      )
    } else {
      resources["/style.css"] = TileResource(
        src: TileResourceSource(
          type: "blob",
          ref: TileResourceRef(link: cid),
          size: payload.count,
          mimeType: "application/octet-stream"
        ),
        contentType: "text/css"
      )
    }
    let manifest = TileManifest(name: "Test Tile", resources: resources)
    return TileRecord(
      cid: "bafyreitestmanifestcid1234567890",
      tile: manifest,
      createdAt: Date(timeIntervalSince1970: 1_760_000_000)
    )
  }

  // MARK: - TileResourceLoader Tests

  @Test("Verifies valid raw CIDv1 and caches raw bytes independently of content-type")
  func verifiesValidRawCIDv1AndCachesRawBytesIndependentlyOfContentType() async throws {
    let cacheDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let payload = Data("<!doctype html><h1>Verified Tile</h1>".utf8)
    let validCID = CID.fromBlob(payload).string
    let pdsURL = try #require(URL(string: "https://pds.example.com"))

    let counter = FetchCounter()
    let loader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 1024 * 1024,
      maxCacheBytes: 1024 * 1024,
      fetcher: { _ in
        await counter.increment()
        return payload
      }
    )

    let first = try await loader.loadResource(
      cid: validCID,
      contentType: "text/html",
      expectedSize: payload.count,
      authorDID: "did:plc:abc123",
      pdsURL: pdsURL
    )
    #expect(first.data == payload)
    #expect(first.contentType == "text/html")
    #expect(await counter.value() == 1)

    // Second request with a different content-type hits memory cache without re-fetching
    let second = try await loader.loadResource(
      cid: validCID,
      contentType: "text/plain",
      expectedSize: payload.count,
      authorDID: "did:plc:abc123",
      pdsURL: pdsURL
    )
    #expect(second.data == payload)
    #expect(second.contentType == "text/plain")
    #expect(await counter.value() == 1)

    // Cold loader against the same disk directory reads raw bytes and honors caller's content-type
    let diskCounter = FetchCounter()
    let coldLoader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 1024 * 1024,
      maxCacheBytes: 1024 * 1024,
      fetcher: { _ in
        await diskCounter.increment()
        return payload
      }
    )
    let third = try await coldLoader.loadResource(
      cid: validCID,
      contentType: "text/javascript",
      expectedSize: payload.count,
      authorDID: "did:plc:abc123",
      pdsURL: pdsURL
    )
    #expect(third.data == payload)
    #expect(third.contentType == "text/javascript")
    #expect(await diskCounter.value() == 0)
  }

  @Test("Rejects 1-bit tampered blob and never caches it to memory or disk")
  func rejectsOneBitTamperedBlobAndNeverCachesIt() async throws {
    let cacheDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let original = Data("trusted tile payload bytes".utf8)
    let expectedCID = CID.fromBlob(original).string
    var tampered = original
    tampered[0] ^= 0x01 // flip exactly 1 bit

    let pdsURL = try #require(URL(string: "https://pds.example.com"))
    let shouldTamper = ToggleBox(true)
    let loader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 1024 * 1024,
      maxCacheBytes: 1024 * 1024,
      fetcher: { _ in
        await shouldTamper.get() ? tampered : original
      }
    )

    await #expect(throws: TileResourceError.cidMismatch) {
      _ = try await loader.loadResource(
        cid: expectedCID,
        contentType: "text/html",
        expectedSize: original.count,
        authorDID: "did:plc:abc123",
        pdsURL: pdsURL
      )
    }

    // Disk cache must contain zero files
    let files = try FileManager.default.contentsOfDirectory(atPath: cacheDir.path)
    #expect(files.isEmpty)

    // Subsequent fetch with untampered bytes succeeds (proving tampered payload was not cached in memory)
    await shouldTamper.set(false)
    let recovered = try await loader.loadResource(
      cid: expectedCID,
      contentType: "text/html",
      expectedSize: original.count,
      authorDID: "did:plc:abc123",
      pdsURL: pdsURL
    )
    #expect(recovered.data == original)
  }

  @Test("Rejects oversized blob exceeding maxBlobBytes without caching")
  func rejectsOversizedBlobOverMaxBlobBytes() async throws {
    let cacheDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let oversized = Data(repeating: 0x41, count: 128)
    let cid = CID.fromBlob(oversized).string
    let pdsURL = try #require(URL(string: "https://pds.example.com"))

    let counter = FetchCounter()
    let loader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 64,
      maxCacheBytes: 1024,
      fetcher: { _ in
        await counter.increment()
        return oversized
      }
    )

    // When expectedSize is nil, fetcher runs and post-fetch cap rejects it
    await #expect(throws: TileResourceError.blobTooLarge(size: 128, limit: 64)) {
      _ = try await loader.loadResource(
        cid: cid,
        contentType: "application/octet-stream",
        expectedSize: nil,
        authorDID: "did:plc:abc123",
        pdsURL: pdsURL
      )
    }
    #expect(await counter.value() == 1)

    // When expectedSize exceeds cap, loader rejects before touching network
    await #expect(throws: TileResourceError.blobTooLarge(size: 128, limit: 64)) {
      _ = try await loader.loadResource(
        cid: cid,
        contentType: "application/octet-stream",
        expectedSize: 128,
        authorDID: "did:plc:abc123",
        pdsURL: pdsURL
      )
    }
    #expect(await counter.value() == 1)

    let files = try FileManager.default.contentsOfDirectory(atPath: cacheDir.path)
    #expect(files.isEmpty)
  }

  @Test("Evicts oldest blobs on disk when exceeding maxCacheBytes")
  func evictsOldestBlobsWhenExceedingMaxCacheBytes() async throws {
    let cacheDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let blob1 = Data(repeating: 0x01, count: 90)
    let blob2 = Data(repeating: 0x02, count: 90)
    let blob3 = Data(repeating: 0x03, count: 90)
    let cid1 = CID.fromBlob(blob1).string
    let cid2 = CID.fromBlob(blob2).string
    let cid3 = CID.fromBlob(blob3).string
    let blobsByCID = [cid1: blob1, cid2: blob2, cid3: blob3]

    let pdsURL = try #require(URL(string: "https://pds.example.com"))
    let loader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 200,
      maxCacheBytes: 200,
      fetcher: { url in
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let cid = components?.queryItems?.first(where: { $0.name == "cid" })?.value ?? ""
        guard let data = blobsByCID[cid] else {
          throw TileResourceError.fetchFailed(statusCode: 404)
        }
        return data
      }
    )

    _ = try await loader.loadResource(cid: cid1, contentType: "application/octet-stream", expectedSize: 90, authorDID: "did:plc:abc", pdsURL: pdsURL)
    try await Task.sleep(for: .milliseconds(25))
    _ = try await loader.loadResource(cid: cid2, contentType: "application/octet-stream", expectedSize: 90, authorDID: "did:plc:abc", pdsURL: pdsURL)
    try await Task.sleep(for: .milliseconds(25))
    _ = try await loader.loadResource(cid: cid3, contentType: "application/octet-stream", expectedSize: 90, authorDID: "did:plc:abc", pdsURL: pdsURL)

    let fileNames = Set(try FileManager.default.contentsOfDirectory(atPath: cacheDir.path))
    #expect(!fileNames.contains("\(cid1).blob"), "Oldest blob should have been evicted")
    #expect(fileNames.contains("\(cid2).blob"))
    #expect(fileNames.contains("\(cid3).blob"))
  }

  // MARK: - TileRecordResolver Tests

  @Test("Checks cross-author block before touching third-party PDS")
  func resolverChecksCrossAuthorBlockBeforeTouchingPDS() async throws {
    let pdsCounter = FetchCounter()
    let didToPDSCounter = FetchCounter()

    let identity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:plc:tileauthor": URL(string: "https://pds.tileauthor.example")!],
      onResolvePDS: { await didToPDSCounter.increment() }
    )
    let moderation = MockTileModerationChecker(result: .blocked(reason: "Tile from blocked account"))
    let fetcher = MockTileRecordFetcher(
      record: makeSampleRecord(),
      onFetch: { await pdsCounter.increment() }
    )

    let resolver = TileRecordResolver(
      identityResolver: identity,
      moderationChecker: moderation,
      recordFetcher: fetcher
    )

    let ref = TileReference(authority: .did("did:plc:tileauthor"), rkey: "3m123")
    await #expect(throws: TileResolveError.blockedAuthor("Tile from blocked account")) {
      _ = try await resolver.resolve(
        ref,
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:postauthor",
        bypassWarning: false
      )
    }

    #expect(await pdsCounter.value() == 0)
    #expect(await didToPDSCounter.value() == 0)

    // Also verify DefaultTileAuthorModerationChecker.evaluate handles viewer.blocking & blockedBy
    let blockingProfile = AppBskyActorDefs.ProfileViewDetailed(
      did: try DID(didString: "did:plc:tileauthor"),
      handle: try Handle(handleString: "author.example"),
      viewer: AppBskyActorDefs.ViewerState(
        blocking: try ATProtocolURI(uriString: "at://did:plc:me/app.bsky.graph.block/123")
      )
    )
    if case .blocked = DefaultTileAuthorModerationChecker.evaluate(
      profile: blockingProfile,
      moderationPolicy: .failClosed
    ) {
      // expected
    } else {
      Issue.record("Expected .blocked for viewer.blocking != nil")
    }

    let blockedByProfile = AppBskyActorDefs.ProfileViewDetailed(
      did: try DID(didString: "did:plc:tileauthor"),
      handle: try Handle(handleString: "author.example"),
      viewer: AppBskyActorDefs.ViewerState(blockedBy: true)
    )
    if case .blocked = DefaultTileAuthorModerationChecker.evaluate(
      profile: blockedByProfile,
      moderationPolicy: .failClosed
    ) {
      // expected
    } else {
      Issue.record("Expected .blocked for viewer.blockedBy == true")
    }
  }

  @Test("Gates muted or warned author behind explicit bypassWarning confirmation before touching PDS")
  func resolverGatesMutedOrWarnedAuthorUntilConfirmed() async throws {
    let pdsCounter = FetchCounter()
    let identity = MockTileIdentityResolver(
      handleMap: ["author.example": "did:plc:mutedauthor"],
      pdsMap: ["did:plc:mutedauthor": URL(string: "https://pds.muted.example")!]
    )
    let moderation = MockTileModerationChecker(result: .warn(reason: "Tile from muted account"))
    let sampleRecord = makeSampleRecord()
    let fetcher = MockTileRecordFetcher(
      record: sampleRecord,
      onFetch: { await pdsCounter.increment() }
    )

    let resolver = TileRecordResolver(
      identityResolver: identity,
      moderationChecker: moderation,
      recordFetcher: fetcher
    )

    let ref = TileReference(authority: .handle("author.example"), rkey: "3m456")

    await #expect(throws: TileResolveError.moderationWarning("Tile from muted account")) {
      _ = try await resolver.resolve(
        ref,
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:other",
        bypassWarning: false
      )
    }
    #expect(await pdsCounter.value() == 0)

    let resolved = try await resolver.resolve(
      ref,
      client: nil,
      moderationPolicy: .failClosed,
      enclosingAuthorDID: "did:plc:other",
      bypassWarning: true
    )
    #expect(resolved.authorDID == "did:plc:mutedauthor")
    #expect(resolved.pdsURL == URL(string: "https://pds.muted.example"))
    #expect(resolved.record == sampleRecord)
    #expect(await pdsCounter.value() == 1)

    // Second resolve hits TTL cache without re-fetching PDS
    let cached = try await resolver.resolve(
      ref,
      client: nil,
      moderationPolicy: .failClosed,
      enclosingAuthorDID: "did:plc:other",
      bypassWarning: true
    )
    #expect(cached.recordCID == resolved.recordCID)
    #expect(await pdsCounter.value() == 1)
  }

  @Test("Allows non-Bluesky ATProto repo when getProfile returns HTTP 400 and fails closed on HTTP 500")
  func resolverAllowsNonBlueskyRepoWhenGetProfileReturns400() async throws {
    let pdsCounter = FetchCounter()
    let identity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:plc:nonbsky": URL(string: "https://pds.custom.example")!]
    )
    let sampleRecord = makeSampleRecord()
    let fetcher = MockTileRecordFetcher(
      record: sampleRecord,
      onFetch: { await pdsCounter.increment() }
    )

    let moderation400 = DefaultTileAuthorModerationChecker(profileFetcher: { _, _ in
      throw ATProtoXRPCError(error: "InvalidRequest", message: "Profile not found", statusCode: 400)
    })

    let resolver400 = TileRecordResolver(
      identityResolver: identity,
      moderationChecker: moderation400,
      recordFetcher: fetcher
    )

    let ref = TileReference(authority: .did("did:plc:nonbsky"), rkey: "3m789")
    let resolved = try await resolver400.resolve(
      ref,
      client: nil,
      moderationPolicy: .failClosed,
      enclosingAuthorDID: "did:plc:other",
      bypassWarning: false
    )
    #expect(resolved.authorDID == "did:plc:nonbsky")
    #expect(await pdsCounter.value() == 1)

    // Transient HTTP 500 from AppView must NOT fail open or touch PDS
    let pdsCounter500 = FetchCounter()
    let moderation500 = DefaultTileAuthorModerationChecker(profileFetcher: { _, _ in
      throw ATProtoXRPCError(error: "InternalServerError", message: "Upstream error", statusCode: 500)
    })
    let resolver500 = TileRecordResolver(
      identityResolver: identity,
      moderationChecker: moderation500,
      recordFetcher: MockTileRecordFetcher(record: sampleRecord, onFetch: { await pdsCounter500.increment() })
    )

    do {
      _ = try await resolver500.resolve(
        ref,
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:other",
        bypassWarning: false
      )
      Issue.record("Expected networkFailure on HTTP 500")
    } catch let error as TileResolveError {
      if case .networkFailure = error {
        // expected
      } else {
        Issue.record("Expected .networkFailure, got \(error)")
      }
    }
    #expect(await pdsCounter500.value() == 0)
  }

  @Test("Rejects non-HTTPS PDS URL, missing root resource, and propagates PDS 404 recordNotFound")
  func resolverRejectsNonHTTPSPDSURLAndMissingRootResource() async throws {
    // 1. Non-HTTPS PDS URL
    let pdsCounter = FetchCounter()
    let httpIdentity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:plc:insecure": URL(string: "http://pds.example")!]
    )
    let insecureResolver = TileRecordResolver(
      identityResolver: httpIdentity,
      moderationChecker: MockTileModerationChecker(result: .allow),
      recordFetcher: MockTileRecordFetcher(record: makeSampleRecord(), onFetch: { await pdsCounter.increment() })
    )

    await #expect(throws: TileResolveError.unsafePDSURL) {
      _ = try await insecureResolver.resolve(
        TileReference(authority: .did("did:plc:insecure"), rkey: "3m001"),
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:insecure"
      )
    }
    #expect(await pdsCounter.value() == 0)

    // 2. Missing "/" root resource
    let validIdentity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:plc:noroot": URL(string: "https://pds.example")!]
    )
    let noRootResolver = TileRecordResolver(
      identityResolver: validIdentity,
      moderationChecker: MockTileModerationChecker(result: .allow),
      recordFetcher: MockTileRecordFetcher(record: makeSampleRecord(includeRoot: false))
    )

    await #expect(throws: TileResolveError.missingRootResource) {
      _ = try await noRootResolver.resolve(
        TileReference(authority: .did("did:plc:noroot"), rkey: "3m002"),
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:noroot"
      )
    }

    // 3. PDS 404 -> .recordNotFound
    let notFoundResolver = TileRecordResolver(
      identityResolver: validIdentity,
      moderationChecker: MockTileModerationChecker(result: .allow),
      recordFetcher: MockTileRecordFetcher(error: .recordNotFound)
    )

    await #expect(throws: TileResolveError.recordNotFound) {
      _ = try await notFoundResolver.resolve(
        TileReference(authority: .did("did:plc:noroot"), rkey: "3m404"),
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:noroot"
      )
    }

    // 4. DefaultTileRecordFetcher maps Petrel's typed ATProtoError<ComAtprotoRepoGetRecord.Error>
    //    (.recordNotFound on HTTP 400) and undeclared XRPC 404/RecordNotFound to .recordNotFound,
    //    while preserving 5xx failures as .networkFailure.
    let typedNotFound = ATProtoError<ComAtprotoRepoGetRecord.Error>(
      error: .recordNotFound,
      message: "Could not locate record",
      statusCode: 400
    )
    #expect(DefaultTileRecordFetcher.mapFetchError(typedNotFound) == .recordNotFound)

    let xrpc404 = ATProtoXRPCError(error: "NotFound", message: nil, statusCode: 404)
    #expect(DefaultTileRecordFetcher.mapFetchError(xrpc404) == .recordNotFound)

    let xrpc400Locate = ATProtoXRPCError(
      error: "InvalidRequest",
      message: "Could not locate record: at://did:plc:abc/ing.dasl.masl/123",
      statusCode: 400
    )
    #expect(DefaultTileRecordFetcher.mapFetchError(xrpc400Locate) == .recordNotFound)

    let xrpc500 = ATProtoXRPCError(error: "InternalServerError", message: "Upstream error", statusCode: 500)
    if case .networkFailure = DefaultTileRecordFetcher.mapFetchError(xrpc500) {
      // expected
    } else {
      Issue.record("Expected .networkFailure for HTTP 500")
    }
  }
}

// MARK: - Test Doubles

private actor FetchCounter {
  private var count = 0
  func increment() { count += 1 }
  func value() -> Int { count }
}

private actor ToggleBox {
  private var flag: Bool
  init(_ initial: Bool) { self.flag = initial }
  func get() -> Bool { flag }
  func set(_ value: Bool) { flag = value }
}

private struct MockTileIdentityResolver: TileIdentityResolving {
  let handleMap: [String: String]
  let pdsMap: [String: URL]
  var onResolvePDS: (@Sendable () async -> Void)? = nil

  func resolveHandleToDID(handle: String, client: ATProtoClient?) async throws -> String {
    guard let did = handleMap[handle] else {
      throw TileResolveError.handleMismatch
    }
    return did
  }

  func resolveDIDToPDSURL(did: String, client: ATProtoClient?) async throws -> URL {
    await onResolvePDS?()
    guard let url = pdsMap[did] else {
      throw TileResolveError.recordNotFound
    }
    return url
  }
}

private struct MockTileModerationChecker: TileAuthorModerationChecking {
  let result: TileModerationGateResult

  func checkAuthor(
    did: String,
    client: ATProtoClient?,
    moderationPolicy: ModerationPolicy
  ) async throws -> TileModerationGateResult {
    result
  }
}

private struct MockTileRecordFetcher: TileRecordFetching {
  let record: TileRecord?
  let error: TileResolveError?
  var onFetch: (@Sendable () async -> Void)? = nil

  init(record: TileRecord, onFetch: (@Sendable () async -> Void)? = nil) {
    self.record = record
    self.error = nil
    self.onFetch = onFetch
  }

  init(error: TileResolveError, onFetch: (@Sendable () async -> Void)? = nil) {
    self.record = nil
    self.error = error
    self.onFetch = onFetch
  }

  func fetchRecord(
    did: String,
    rkey: String,
    pdsURL: URL
  ) async throws -> FetchedTileRecord {
    await onFetch?()
    if let error { throw error }
    guard let record else { throw TileResolveError.recordNotFound }
    return FetchedTileRecord(
      uri: "at://\(did)/ing.dasl.masl/\(rkey)",
      cid: "bafyreirecordcid123456",
      record: record
    )
  }
}
