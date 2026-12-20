import Foundation
import OSLog
import Petrel

// MARK: - TileResourceLoader

/// Loads, cryptographically verifies (SHA-256 CIDv1), and caches DASL Web Tile blobs from an author's PDS.
/// Raw verified bytes are cached purely by CID under `Library/Caches/TileCache` (decoupled from `content-type`)
/// with a 50 MB per-blob cap and 150 MB LRU disk budget.
actor TileResourceLoader {
  typealias BlobFetcher = @Sendable (URL) async throws -> Data
  typealias IntegrityVerifier = @Sendable (Data, String, Int?) async throws -> Void

  static let shared = TileResourceLoader()
  static let defaultMaxBlobBytes: Int = 50 * 1024 * 1024
  static let defaultMaxCacheBytes: Int = 150 * 1024 * 1024
  static let defaultTouchThrottleInterval: Duration = .seconds(30)

  private struct DiskLedgerEntry {
    var size: Int
    var lastAccessed: Date
  }

  private enum ColdLoadOutcome: Sendable {
    case disk(Data)
    case network(Data)
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "TileResourceLoader")
  private let diskStorage: any TileBlobDiskStoring
  private let maxBlobBytes: Int
  private let maxCacheBytes: Int
  private let fetcher: BlobFetcher?
  private let integrityVerifier: IntegrityVerifier
  private let touchThrottleInterval: Duration

  private var memoryCache: [String: Data] = [:]
  private var memoryAccessOrder: [String] = []
  private var memoryCacheBytes: Int = 0
  private var inFlightTasks: [String: Task<Data, Error>] = [:]

  private var diskLedger: [String: DiskLedgerEntry] = [:]
  private var diskLedgerBytes: Int = 0
  private var isDiskLedgerSeeded: Bool = false
  private var diskLedgerSeedTask: Task<[DiskBlobMetadata], Never>?
  private var diskLedgerGeneration: Int = 0
  private var lastTouchTimes: [String: ContinuousClock.Instant] = [:]

  init(
    cacheDirectory: URL? = nil,
    maxBlobBytes: Int = TileResourceLoader.defaultMaxBlobBytes,
    maxCacheBytes: Int = TileResourceLoader.defaultMaxCacheBytes,
    fetcher: BlobFetcher? = nil,
    diskStorage: (any TileBlobDiskStoring)? = nil,
    integrityVerifier: @escaping IntegrityVerifier = { data, cid, expectedSize in
      try TileResourceLoader.verifyIntegrity(data: data, expectedCID: cid, expectedSize: expectedSize)
    },
    touchThrottleInterval: Duration = TileResourceLoader.defaultTouchThrottleInterval
  ) {
    self.maxBlobBytes = maxBlobBytes
    self.maxCacheBytes = maxCacheBytes
    self.fetcher = fetcher
    self.integrityVerifier = integrityVerifier
    self.touchThrottleInterval = touchThrottleInterval
    if let diskStorage {
      self.diskStorage = diskStorage
    } else {
      let resolvedDir = cacheDirectory ?? FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appendingPathComponent("TileCache", isDirectory: true)
      self.diskStorage = TileBlobDiskCache(directory: resolvedDir)
    }
  }

  /// Verifies that `data` matches `expectedCID` (SHA-256 CIDv1) and optional `expectedSize`.
  static func verifyIntegrity(data: Data, expectedCID: String, expectedSize: Int?) throws {
    if let expectedSize, data.count != expectedSize {
      throw TileResourceError.cidMismatch
    }
    guard let parsed = try? CID.parse(expectedCID),
          parsed.multihash.algorithm == Multihash.sha256Code,
          parsed.multihash.length == Multihash.sha256Length,
          parsed.multihash.digest.count == Int(Multihash.sha256Length)
    else {
      throw TileResourceError.cidMismatch
    }

    let actualCID = CID.fromBlob(data)
    switch parsed.codec {
    case .raw:
      guard actualCID == parsed else { throw TileResourceError.cidMismatch }
    case .dagCBOR, .dagPB:
      guard actualCID.multihash.digest == parsed.multihash.digest else { throw TileResourceError.cidMismatch }
    default:
      throw TileResourceError.cidMismatch
    }
  }

  /// Load and verify a single resource blob by CID from `pdsURL`.
  func loadResource(
    cid: String,
    contentType: String,
    expectedSize: Int?,
    authorDID: String,
    pdsURL: URL
  ) async throws -> CachedTileResource {
    try validateExpectedSize(expectedSize)

    if let memData = memoryCache[cid] {
      if let expectedSize, memData.count != expectedSize { throw TileResourceError.cidMismatch }
      recordMemoryAccess(cid: cid)
      scheduleThrottledTouch(cid: cid)
      return CachedTileResource(cid: cid, data: memData, contentType: contentType)
    }

    if let existingTask = inFlightTasks[cid] {
      let data = try await existingTask.value
      if let expectedSize, data.count != expectedSize { throw TileResourceError.cidMismatch }
      return CachedTileResource(cid: cid, data: data, contentType: contentType)
    }

    let data = try await loadColdBlob(
      cid: cid,
      authorDID: authorDID,
      pdsURL: pdsURL
    )
    if let expectedSize, data.count != expectedSize { throw TileResourceError.cidMismatch }
    return CachedTileResource(cid: cid, data: data, contentType: contentType)
  }

  /// Builds the HTTPS `com.atproto.sync.getBlob` URL on `pdsURL`.
  func blobURL(cid: String, authorDID: String, pdsURL: URL) -> URL? {
    guard let components = URLComponents(url: pdsURL, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
          components.user == nil,
          components.password == nil
    else { return nil }

    var requestComponents = URLComponents()
    requestComponents.scheme = "https"
    requestComponents.host = host
    requestComponents.port = components.port
    let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
    requestComponents.path = basePath + "/xrpc/com.atproto.sync.getBlob"
    requestComponents.queryItems = [
      URLQueryItem(name: "did", value: authorDID),
      URLQueryItem(name: "cid", value: cid)
    ]
    return requestComponents.url
  }

  /// Clear all memory and disk cached tile blobs.
  func clearCache() async {
    memoryCache.removeAll()
    memoryAccessOrder.removeAll()
    memoryCacheBytes = 0
    diskLedger.removeAll()
    diskLedgerBytes = 0
    diskLedgerGeneration += 1
    isDiskLedgerSeeded = true
    diskLedgerSeedTask?.cancel()
    diskLedgerSeedTask = nil
    lastTouchTimes.removeAll()
    await diskStorage.clear()
  }

  private func validateExpectedSize(_ expectedSize: Int?) throws {
    guard let expectedSize else { return }
    if expectedSize < 0 { throw TileResourceError.cidMismatch }
    if expectedSize > maxBlobBytes {
      throw TileResourceError.blobTooLarge(size: expectedSize, limit: maxBlobBytes)
    }
  }

  private func loadColdBlob(
    cid: String,
    authorDID: String,
    pdsURL: URL
  ) async throws -> Data {
    let resolvedURL = blobURL(cid: cid, authorDID: authorDID, pdsURL: pdsURL)
    let storage = diskStorage
    let maxBytes = maxBlobBytes
    let customFetcher = fetcher
    let verifier = integrityVerifier
    let log = logger

    let offActorTask = Self.startColdBlobTask(
      cid: cid,
      resolvedURL: resolvedURL,
      maxBlobBytes: maxBytes,
      storage: storage,
      customFetcher: customFetcher,
      verifier: verifier,
      logger: log
    )

    let coalescedTask = Task<Data, Error> {
      do {
        let outcome = try await offActorTask.value
        switch outcome {
        case .disk(let diskData):
          self.storeInMemoryCache(diskData, forCID: cid)
          self.scheduleThrottledTouch(cid: cid)
          return diskData
        case .network(let networkData):
          self.storeInMemoryCache(networkData, forCID: cid)
          await self.persistAndEvict(data: networkData, cid: cid)
          return networkData
        }
      } catch {
        self.removeFromDiskLedger(cid: cid)
        throw error
      }
    }

    inFlightTasks[cid] = coalescedTask
    defer { inFlightTasks.removeValue(forKey: cid) }
    return try await coalescedTask.value
  }

  private nonisolated static func startColdBlobTask(
    cid: String,
    resolvedURL: URL?,
    maxBlobBytes: Int,
    storage: any TileBlobDiskStoring,
    customFetcher: BlobFetcher?,
    verifier: @escaping IntegrityVerifier,
    logger: Logger
  ) -> Task<ColdLoadOutcome, Error> {
    Task.detached(priority: Task.currentPriority) {
      if let diskData = await storage.read(cid: cid) {
        if diskData.count > maxBlobBytes {
          await storage.remove(cid: cid)
          throw TileResourceError.blobTooLarge(size: diskData.count, limit: maxBlobBytes)
        }
        if (try? await verifier(diskData, cid, nil)) != nil {
          return .disk(diskData)
        }
        logger.warning("Purging corrupted disk cache entry for CID: \(cid, privacy: .public)")
        await storage.remove(cid: cid)
      }

      guard let url = resolvedURL else {
        throw TileResourceError.invalidURL
      }
      let data: Data
      if let customFetcher {
        data = try await customFetcher(url)
      } else {
        data = try await Self.defaultFetchBlob(from: url, maxBlobBytes: maxBlobBytes)
      }
      guard data.count <= maxBlobBytes else {
        throw TileResourceError.blobTooLarge(size: data.count, limit: maxBlobBytes)
      }
      try await verifier(data, cid, nil)
      return .network(data)
    }
  }

  private func persistAndEvict(data: Data, cid: String) async {
    await ensureDiskLedgerSeeded()
    let writeDate = Date()
    await diskStorage.write(data, cid: cid)
    recordDiskWrite(cid: cid, size: data.count, accessedAt: writeDate)

    let evictedCIDs = selectEvictionsIfNeeded()
    guard !evictedCIDs.isEmpty else { return }
    let storage = diskStorage
    for evictedCID in evictedCIDs {
      await storage.remove(cid: evictedCID)
    }
  }

  private func ensureDiskLedgerSeeded() async {
    if isDiskLedgerSeeded { return }
    if let existingSeed = diskLedgerSeedTask {
      _ = await existingSeed.value
      return
    }
    let generation = diskLedgerGeneration
    let storage = diskStorage
    let seedTask = Task<[DiskBlobMetadata], Never> {
      await storage.scanAll()
    }
    diskLedgerSeedTask = seedTask
    let existingEntries = await seedTask.value
    diskLedgerSeedTask = nil
    guard generation == diskLedgerGeneration, !isDiskLedgerSeeded else { return }
    for entry in existingEntries {
      if diskLedger[entry.cid] == nil {
        diskLedger[entry.cid] = DiskLedgerEntry(size: entry.size, lastAccessed: entry.modified)
        diskLedgerBytes += entry.size
      }
    }
    isDiskLedgerSeeded = true
  }

  private func recordDiskWrite(cid: String, size: Int, accessedAt: Date) {
    if let existing = diskLedger[cid] {
      diskLedgerBytes -= existing.size
    }
    diskLedger[cid] = DiskLedgerEntry(size: size, lastAccessed: accessedAt)
    diskLedgerBytes += size
  }

  private func removeFromDiskLedger(cid: String) {
    if let removed = diskLedger.removeValue(forKey: cid) {
      diskLedgerBytes -= removed.size
    }
    lastTouchTimes.removeValue(forKey: cid)
  }

  private func selectEvictionsIfNeeded() -> [String] {
    guard diskLedgerBytes > maxCacheBytes else { return [] }
    let sorted = diskLedger.sorted { lhs, rhs in
      if lhs.value.lastAccessed != rhs.value.lastAccessed {
        return lhs.value.lastAccessed < rhs.value.lastAccessed
      }
      return lhs.key < rhs.key
    }
    var evicted: [String] = []
    for (cid, entry) in sorted where diskLedgerBytes > maxCacheBytes {
      diskLedger.removeValue(forKey: cid)
      diskLedgerBytes -= entry.size
      lastTouchTimes.removeValue(forKey: cid)
      removeFromMemoryCache(cid: cid)
      evicted.append(cid)
    }
    return evicted
  }

  private func scheduleThrottledTouch(cid: String) {
    let touchDate = Date()
    if var entry = diskLedger[cid] {
      entry.lastAccessed = touchDate
      diskLedger[cid] = entry
    }
    let nowInstant = ContinuousClock.now
    if let lastTouch = lastTouchTimes[cid], nowInstant - lastTouch < touchThrottleInterval {
      return
    }
    lastTouchTimes[cid] = nowInstant
    let storage = diskStorage
    Task.detached(priority: .utility) {
      await storage.touch(cid: cid, at: touchDate)
    }
  }

  /// The PDS is chosen by the tile's author, so blob fetches are untrusted: HTTPS only, every
  /// hop checked by name and resolved address, the connected peer checked again, and the body
  /// streamed against `maxBlobBytes` so an oversized or endless response is never buffered.
  static func blobFetchPolicy(maxBlobBytes: Int) -> HardenedFetchPolicy {
    HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: 3,
      maximumBytes: maxBlobBytes,
      oversizeBehavior: .fail,
      totalTimeout: 120
    )
  }

  static func defaultFetchBlob(
    from url: URL,
    maxBlobBytes: Int,
    using fetcher: HardenedURLFetcher = .shared
  ) async throws -> Data {
    do {
      return try await fetcher.fetch(url, policy: blobFetchPolicy(maxBlobBytes: maxBlobBytes)).data
    } catch let error as HardenedFetchError {
      switch error {
      case .rejected, .tooManyRedirects:
        throw TileResourceError.invalidURL
      case .httpStatus(let status):
        throw TileResourceError.fetchFailed(statusCode: status)
      case .tooLarge(let limit):
        throw TileResourceError.blobTooLarge(size: limit + 1, limit: limit)
      case .unsupportedContent, .timedOut, .network:
        throw TileResourceError.fetchFailed(statusCode: -1)
      }
    }
  }

  private func storeInMemoryCache(_ data: Data, forCID cid: String) {
    let budget = min(maxCacheBytes, 32 * 1024 * 1024)
    if let existing = memoryCache[cid] { memoryCacheBytes -= existing.count }
    memoryCache[cid] = data
    memoryCacheBytes += data.count
    recordMemoryAccess(cid: cid)

    while memoryCacheBytes > budget, memoryAccessOrder.count > 1 {
      let oldest = memoryAccessOrder.removeFirst()
      if let removed = memoryCache.removeValue(forKey: oldest) { memoryCacheBytes -= removed.count }
    }
  }

  private func recordMemoryAccess(cid: String) {
    memoryAccessOrder.removeAll { $0 == cid }
    memoryAccessOrder.append(cid)
  }

  private func removeFromMemoryCache(cid: String) {
    if let removed = memoryCache.removeValue(forKey: cid) { memoryCacheBytes -= removed.count }
    memoryAccessOrder.removeAll { $0 == cid }
  }
}

// MARK: - TileBlobDiskCache

struct DiskBlobMetadata: Sendable {
  let cid: String
  let size: Int
  let modified: Date
}

protocol TileBlobDiskStoring: Sendable {
  func read(cid: String) async -> Data?
  func write(_ data: Data, cid: String) async
  func touch(cid: String, at date: Date) async
  func remove(cid: String) async
  func clear() async
  func scanAll() async -> [DiskBlobMetadata]
}

struct TileBlobDiskCache: TileBlobDiskStoring, Sendable {
  let directory: URL?

  func read(cid: String) async -> Data? {
    guard let path = diskPath(for: cid) else { return nil }
    return await Task.detached(priority: .utility) {
      try? Data(contentsOf: path)
    }.value
  }

  func write(_ data: Data, cid: String) async {
    guard let directory, let path = diskPath(for: cid) else { return }
    await Task.detached(priority: .utility) {
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try? data.write(to: path, options: .atomic)
    }.value
  }

  func touch(cid: String, at date: Date) async {
    guard let path = diskPath(for: cid) else { return }
    await Task.detached(priority: .utility) {
      guard FileManager.default.fileExists(atPath: path.path) else { return }
      try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path.path)
    }.value
  }

  func remove(cid: String) async {
    guard let path = diskPath(for: cid) else { return }
    await Task.detached(priority: .utility) {
      try? FileManager.default.removeItem(at: path)
    }.value
  }

  func clear() async {
    guard let directory else { return }
    await Task.detached(priority: .utility) {
      try? FileManager.default.removeItem(at: directory)
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }.value
  }

  func scanAll() async -> [DiskBlobMetadata] {
    guard let directory else { return [] }
    return await Task.detached(priority: .utility) {
      let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
      guard let urls = try? FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: keys,
        options: [.skipsHiddenFiles]
      ) else { return [] }

      var entries: [DiskBlobMetadata] = []
      entries.reserveCapacity(urls.count)
      for url in urls where url.pathExtension == "blob" {
        guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
        let size = values.fileSize ?? 0
        let modified = values.contentModificationDate ?? .distantPast
        entries.append(DiskBlobMetadata(cid: url.deletingPathExtension().lastPathComponent, size: size, modified: modified))
      }
      return entries
    }.value
  }

  private func diskPath(for cid: String) -> URL? {
    guard let directory, !cid.isEmpty, cid != ".", cid != ".." else { return nil }
    let isSafe = cid.unicodeScalars.allSatisfy { scalar in
      (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        || scalar.value == 0x2D
        || scalar.value == 0x5F
    }
    return isSafe ? directory.appendingPathComponent("\(cid).blob", isDirectory: false) : nil
  }
}

// MARK: - CachedTileResource & TileResourceError

struct CachedTileResource: Sendable {
  let cid: String
  let data: Data
  let contentType: String

  var mimeType: String { contentType }
}

enum TileResourceError: LocalizedError, Equatable, Sendable {
  case invalidURL
  case fetchFailed(statusCode: Int)
  case cidMismatch
  case blobTooLarge(size: Int, limit: Int)
  case resourceNotFound(path: String)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return String(localized: "Invalid blob URL", comment: "Error when web tile blob URL is malformed")
    case .fetchFailed(let code):
      return String(localized: "Failed to fetch blob (HTTP \(code))", comment: "Error with HTTP status code when fetching a web tile blob fails")
    case .cidMismatch:
      return String(localized: "Content integrity check failed", comment: "Error when downloaded web tile resource does not match its expected CID")
    case .blobTooLarge(let size, let limit):
      return String(localized: "Tile resource exceeds size limit (\(size) > \(limit) bytes)", comment: "Error when web tile blob exceeds maximum allowed size")
    case .resourceNotFound(let path):
      return String(localized: "Resource not found: \(path)", comment: "Error when requested web tile resource path is missing")
    }
  }
}
