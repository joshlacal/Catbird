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
    // 1. Blocked did:plc author must perform zero third-party PDS fetches
    //    and cancel any speculative in-flight did:plc PDS resolution.
    let pdsCounter = FetchCounter()
    let plcCancelled = ToggleBox(false)
    let plcStartedGate = TestAsyncGate()

    let plcIdentity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:plc:tileauthor": URL(string: "https://pds.tileauthor.example")!],
      onResolvePDS: {
        plcStartedGate.enter()
        do {
          try await Task.sleep(for: .seconds(5))
        } catch is CancellationError {
          await plcCancelled.set(true)
          throw CancellationError()
        } catch {}
      }
    )
    let moderation = MockTileModerationChecker(
      result: .blocked(reason: "Tile from blocked account"),
      onCheck: {
        await plcStartedGate.waitUntilEntered()
      }
    )
    let fetcher = MockTileRecordFetcher(
      record: makeSampleRecord(),
      onFetch: { await pdsCounter.increment() }
    )

    let resolver = TileRecordResolver(
      identityResolver: plcIdentity,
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
    // Allow cancellation propagation on the background speculative task
    try await Task.sleep(for: .milliseconds(25))
    #expect(await plcCancelled.get() == true)

    // 2. Blocked did:web author must perform zero DID lookups AND zero PDS fetches.
    let didWebRecordCounter = FetchCounter()
    let didWebToPDSCounter = FetchCounter()
    let didWebIdentity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:web:blocked.example": URL(string: "https://pds.blocked.example")!],
      onResolvePDS: { await didWebToPDSCounter.increment() }
    )
    let didWebResolver = TileRecordResolver(
      identityResolver: didWebIdentity,
      moderationChecker: MockTileModerationChecker(result: .blocked(reason: "Tile from blocked account")),
      recordFetcher: MockTileRecordFetcher(record: makeSampleRecord(), onFetch: { await didWebRecordCounter.increment() })
    )

    let didWebRef = TileReference(authority: .did("did:web:blocked.example"), rkey: "3m124")
    await #expect(throws: TileResolveError.blockedAuthor("Tile from blocked account")) {
      _ = try await didWebResolver.resolve(
        didWebRef,
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:postauthor",
        bypassWarning: false
      )
    }
    #expect(await didWebToPDSCounter.value() == 0)
    #expect(await didWebRecordCounter.value() == 0)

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

  @Test("Overlaps moderation preflight with did:plc PDS resolution while keeping did:web sequential")
  func resolverOverlapsDidPLCAndSerializesDidWeb() async throws {
    // Part A: did:plc overlaps moderation preflight and resolveDIDToPDSURL.
    let moderationGate = TestAsyncGate()
    let pdsGate = TestAsyncGate()

    let plcIdentity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:plc:overlap": URL(string: "https://pds.overlap.example")!],
      onResolvePDS: {
        await pdsGate.wait()
      }
    )
    let plcModeration = MockTileModerationChecker(
      result: .allow,
      onCheck: {
        await moderationGate.wait()
      }
    )
    let plcResolver = TileRecordResolver(
      identityResolver: plcIdentity,
      moderationChecker: plcModeration,
      recordFetcher: MockTileRecordFetcher(record: makeSampleRecord())
    )

    let plcTask = Task {
      try await plcResolver.resolve(
        TileReference(authority: .did("did:plc:overlap"), rkey: "3m901"),
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:other"
      )
    }

    // Both must enter before either is released, proving true concurrent execution.
    await moderationGate.waitUntilEntered()
    await pdsGate.waitUntilEntered()
    moderationGate.open()
    pdsGate.open()

    let resolvedPLC = try await plcTask.value
    #expect(resolvedPLC.authorDID == "did:plc:overlap")

    // Part B: did:web must wait for moderation preflight to finish before resolving DID document.
    let webModerationGate = TestAsyncGate()
    let webPDSCounter = FetchCounter()
    let webIdentity = MockTileIdentityResolver(
      handleMap: [:],
      pdsMap: ["did:web:serial.example": URL(string: "https://pds.serial.example")!],
      onResolvePDS: {
        await webPDSCounter.increment()
      }
    )
    let webModeration = MockTileModerationChecker(
      result: .allow,
      onCheck: {
        await webModerationGate.wait()
      }
    )
    let webResolver = TileRecordResolver(
      identityResolver: webIdentity,
      moderationChecker: webModeration,
      recordFetcher: MockTileRecordFetcher(record: makeSampleRecord())
    )

    let webTask = Task {
      try await webResolver.resolve(
        TileReference(authority: .did("did:web:serial.example"), rkey: "3m902"),
        client: nil,
        moderationPolicy: .failClosed,
        enclosingAuthorDID: "did:plc:other"
      )
    }

    await webModerationGate.waitUntilEntered()
    try await Task.sleep(for: .milliseconds(30))
    #expect(await webPDSCounter.value() == 0, "did:web must not resolve DID document before moderation preflight completes")

    webModerationGate.open()
    let resolvedWeb = try await webTask.value
    #expect(resolvedWeb.authorDID == "did:web:serial.example")
    #expect(await webPDSCounter.value() == 1)
  }

  @Test("Memory hits complete immediately while slow disk read, SHA-256 verification, or disk write runs off-actor")
  func loaderServesMemoryHitsConcurrentlyWithSlowDiskAndHashWork() async throws {
    let cacheDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let memBlob = Data("fast memory hit blob".utf8)
    let readBlob = Data("slow disk read blob".utf8)
    let hashBlob = Data("slow sha256 verify blob".utf8)
    let writeBlob = Data("slow disk write blob".utf8)

    let memCID = CID.fromBlob(memBlob).string
    let readCID = CID.fromBlob(readBlob).string
    let hashCID = CID.fromBlob(hashBlob).string
    let writeCID = CID.fromBlob(writeBlob).string

    let blobsByCID = [
      memCID: memBlob,
      readCID: readBlob,
      hashCID: hashBlob,
      writeCID: writeBlob
    ]
    let pdsURL = try #require(URL(string: "https://pds.example.com"))

    let baseDisk = TileBlobDiskCache(directory: cacheDir)
    await baseDisk.write(readBlob, cid: readCID)

    let readGate = TestAsyncGate()
    let writeGate = TestAsyncGate()
    let verifyGate = TestAsyncGate()

    let spyDisk = SpyTileBlobDiskStorage(
      wrapping: baseDisk,
      pausedReadCID: readCID,
      readGate: readGate,
      pausedWriteCID: writeCID,
      writeGate: writeGate
    )

    let loader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 1024 * 1024,
      maxCacheBytes: 1024 * 1024,
      fetcher: { url in
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let cid = components?.queryItems?.first(where: { $0.name == "cid" })?.value ?? ""
        guard let data = blobsByCID[cid] else { throw TileResourceError.fetchFailed(statusCode: 404) }
        return data
      },
      diskStorage: spyDisk,
      integrityVerifier: { data, cid, expectedSize in
        if cid == hashCID {
          await verifyGate.wait()
        }
        try TileResourceLoader.verifyIntegrity(data: data, expectedCID: cid, expectedSize: expectedSize)
      }
    )

    // Warm memCID into memory cache
    _ = try await loader.loadResource(cid: memCID, contentType: "text/plain", expectedSize: memBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)

    // 1. Slow disk read for readCID must not block memory hit for memCID
    let slowReadTask = Task {
      try await loader.loadResource(cid: readCID, contentType: "text/plain", expectedSize: readBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    }
    await readGate.waitUntilEntered()
    let memDuringRead = try await loader.loadResource(cid: memCID, contentType: "text/plain", expectedSize: memBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    #expect(memDuringRead.data == memBlob)
    readGate.open()
    let readResult = try await slowReadTask.value
    #expect(readResult.data == readBlob)

    // 2. Slow SHA-256 verification for hashCID must not block memory hit for memCID
    let slowHashTask = Task {
      try await loader.loadResource(cid: hashCID, contentType: "text/plain", expectedSize: hashBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    }
    await verifyGate.waitUntilEntered()
    let memDuringHash = try await loader.loadResource(cid: memCID, contentType: "text/plain", expectedSize: memBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    #expect(memDuringHash.data == memBlob)
    verifyGate.open()
    let hashResult = try await slowHashTask.value
    #expect(hashResult.data == hashBlob)

    // 3. Slow disk write for writeCID must not block memory hit for memCID
    let slowWriteTask = Task {
      try await loader.loadResource(cid: writeCID, contentType: "text/plain", expectedSize: writeBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    }
    await writeGate.waitUntilEntered()
    let memDuringWrite = try await loader.loadResource(cid: memCID, contentType: "text/plain", expectedSize: memBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    #expect(memDuringWrite.data == memBlob)
    writeGate.open()
    let writeResult = try await slowWriteTask.value
    #expect(writeResult.data == writeBlob)
  }

  @Test("Deduplicates concurrent cold disk reads and evicts oldest blobs without per-write directory scans")
  func loaderDeduplicatesColdDiskReadsAndEvictsIncrementally() async throws {
    let cacheDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: cacheDir) }

    let pdsURL = try #require(URL(string: "https://pds.example.com"))
    let coldBlob = Data("cold disk blob for dedup".utf8)
    let coldCID = CID.fromBlob(coldBlob).string

    let baseDisk = TileBlobDiskCache(directory: cacheDir)
    await baseDisk.write(coldBlob, cid: coldCID)

    let dedupGate = TestAsyncGate()
    let verifyCounter = FetchCounter()
    let spyDedupDisk = SpyTileBlobDiskStorage(
      wrapping: baseDisk,
      pausedReadCID: coldCID,
      readGate: dedupGate
    )

    let coldLoader = TileResourceLoader(
      cacheDirectory: cacheDir,
      maxBlobBytes: 1024,
      maxCacheBytes: 1024,
      fetcher: { _ in throw TileResourceError.fetchFailed(statusCode: 500) },
      diskStorage: spyDedupDisk,
      integrityVerifier: { data, cid, expectedSize in
        await verifyCounter.increment()
        try TileResourceLoader.verifyIntegrity(data: data, expectedCID: cid, expectedSize: expectedSize)
      }
    )

    let firstTask = Task {
      try await coldLoader.loadResource(cid: coldCID, contentType: "text/plain", expectedSize: coldBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    }
    await dedupGate.waitUntilEntered()
    let secondTask = Task {
      try await coldLoader.loadResource(cid: coldCID, contentType: "text/plain", expectedSize: coldBlob.count, authorDID: "did:plc:abc", pdsURL: pdsURL)
    }
    try await Task.sleep(for: .milliseconds(20))
    dedupGate.open()

    let (first, second) = try await (firstTask.value, secondTask.value)
    #expect(first.data == coldBlob)
    #expect(second.data == coldBlob)
    #expect(await spyDedupDisk.readCount(for: coldCID) == 1)
    #expect(await verifyCounter.value() == 1)

    // Incremental LRU eviction without scanning directory on every write
    let evictDir = try makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: evictDir) }

    let blob1 = Data(repeating: 0x11, count: 90)
    let blob2 = Data(repeating: 0x22, count: 90)
    let blob3 = Data(repeating: 0x33, count: 90)
    let blob4 = Data(repeating: 0x44, count: 90)
    let cid1 = CID.fromBlob(blob1).string
    let cid2 = CID.fromBlob(blob2).string
    let cid3 = CID.fromBlob(blob3).string
    let cid4 = CID.fromBlob(blob4).string
    let blobsByCID = [cid1: blob1, cid2: blob2, cid3: blob3, cid4: blob4]

    let spyEvictDisk = SpyTileBlobDiskStorage(wrapping: TileBlobDiskCache(directory: evictDir))
    let evictLoader = TileResourceLoader(
      cacheDirectory: evictDir,
      maxBlobBytes: 200,
      maxCacheBytes: 200,
      fetcher: { url in
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let cid = components?.queryItems?.first(where: { $0.name == "cid" })?.value ?? ""
        guard let data = blobsByCID[cid] else { throw TileResourceError.fetchFailed(statusCode: 404) }
        return data
      },
      diskStorage: spyEvictDisk
    )

    for cid in [cid1, cid2, cid3, cid4] {
      _ = try await evictLoader.loadResource(cid: cid, contentType: "application/octet-stream", expectedSize: 90, authorDID: "did:plc:abc", pdsURL: pdsURL)
      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(await spyEvictDisk.scanCount() == 1, "Directory should be scanned only once for lazy seeding, not on every write")
    let remainingFiles = Set(try FileManager.default.contentsOfDirectory(atPath: evictDir.path))
    #expect(!remainingFiles.contains("\(cid1).blob"))
    #expect(!remainingFiles.contains("\(cid2).blob"))
    #expect(remainingFiles.contains("\(cid3).blob"))
    #expect(remainingFiles.contains("\(cid4).blob"))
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
  var onResolvePDS: (@Sendable () async throws -> Void)? = nil

  func resolveHandleToDID(handle: String, client: ATProtoClient?) async throws -> String {
    guard let did = handleMap[handle] else {
      throw TileResolveError.handleMismatch
    }
    return did
  }

  func resolveDIDToPDSURL(did: String, client: ATProtoClient?) async throws -> URL {
    try await onResolvePDS?()
    guard let url = pdsMap[did] else {
      throw TileResolveError.recordNotFound
    }
    return url
  }
}

private struct MockTileModerationChecker: TileAuthorModerationChecking {
  let result: TileModerationGateResult
  var onCheck: (@Sendable () async -> Void)? = nil

  func checkAuthor(
    did: String,
    client: ATProtoClient?,
    moderationPolicy: ModerationPolicy
  ) async throws -> TileModerationGateResult {
    await onCheck?()
    return result
  }
}

private final class TestAsyncGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isOpen = false
  private var entered = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []

  func enter() {
    let watchers = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      entered = true
      let pending = entryWaiters
      entryWaiters = []
      return pending
    }
    watchers.forEach { $0.resume() }
  }

  func wait() async {
    await withCheckedContinuation { continuation in
      let (resumeNow, watchers) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
        entered = true
        let pending = entryWaiters
        entryWaiters = []
        if isOpen { return (true, pending) }
        waiters.append(continuation)
        return (false, pending)
      }
      watchers.forEach { $0.resume() }
      if resumeNow { continuation.resume() }
    }
  }

  func waitUntilEntered() async {
    await withCheckedContinuation { continuation in
      let already = lock.withLock { () -> Bool in
        if entered { return true }
        entryWaiters.append(continuation)
        return false
      }
      if already { continuation.resume() }
    }
  }

  func open() {
    let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      isOpen = true
      defer { waiters = [] }
      return waiters
    }
    pending.forEach { $0.resume() }
  }
}

private actor SpyTileBlobDiskStorage: TileBlobDiskStoring {
  private let wrapped: any TileBlobDiskStoring
  private let pausedReadCID: String?
  private let readGate: TestAsyncGate?
  private let pausedWriteCID: String?
  private let writeGate: TestAsyncGate?

  private var readsByCID: [String: Int] = [:]
  private var scans: Int = 0

  init(
    wrapping wrapped: any TileBlobDiskStoring,
    pausedReadCID: String? = nil,
    readGate: TestAsyncGate? = nil,
    pausedWriteCID: String? = nil,
    writeGate: TestAsyncGate? = nil
  ) {
    self.wrapped = wrapped
    self.pausedReadCID = pausedReadCID
    self.readGate = readGate
    self.pausedWriteCID = pausedWriteCID
    self.writeGate = writeGate
  }

  func readCount(for cid: String) -> Int {
    readsByCID[cid] ?? 0
  }

  func scanCount() -> Int {
    scans
  }

  func read(cid: String) async -> Data? {
    readsByCID[cid, default: 0] += 1
    if cid == pausedReadCID, let readGate {
      await readGate.wait()
    }
    return await wrapped.read(cid: cid)
  }

  func write(_ data: Data, cid: String) async {
    if cid == pausedWriteCID, let writeGate {
      await writeGate.wait()
    }
    await wrapped.write(data, cid: cid)
  }

  func touch(cid: String, at date: Date) async {
    await wrapped.touch(cid: cid, at: date)
  }

  func remove(cid: String) async {
    await wrapped.remove(cid: cid)
  }

  func clear() async {
    await wrapped.clear()
  }

  func scanAll() async -> [DiskBlobMetadata] {
    scans += 1
    return await wrapped.scanAll()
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
