import Foundation
import OSLog
import Petrel

// MARK: - TileResourceLoader

/// Loads, cryptographically verifies (SHA-256 CIDv1), and caches DASL Web Tile blobs from an author's PDS.
/// Raw verified bytes are cached purely by CID under `Library/Caches/TileCache` (decoupled from `content-type`)
/// with a 50 MB per-blob cap and 150 MB LRU disk budget.
actor TileResourceLoader {
  typealias BlobFetcher = @Sendable (URL) async throws -> Data

  static let shared = TileResourceLoader()
  static let defaultMaxBlobBytes: Int = 50 * 1024 * 1024
  static let defaultMaxCacheBytes: Int = 150 * 1024 * 1024

  private let logger = Logger(subsystem: "blue.catbird", category: "TileResourceLoader")
  private let diskCache: TileBlobDiskCache
  private let maxBlobBytes: Int
  private let maxCacheBytes: Int
  private let fetcher: BlobFetcher?

  private var memoryCache: [String: Data] = [:]
  private var memoryAccessOrder: [String] = []
  private var memoryCacheBytes: Int = 0
  private var inFlightTasks: [String: Task<Data, Error>] = [:]

  init(
    cacheDirectory: URL? = nil,
    maxBlobBytes: Int = TileResourceLoader.defaultMaxBlobBytes,
    maxCacheBytes: Int = TileResourceLoader.defaultMaxCacheBytes,
    fetcher: BlobFetcher? = nil
  ) {
    self.maxBlobBytes = maxBlobBytes
    self.maxCacheBytes = maxCacheBytes
    self.fetcher = fetcher
    let resolvedDir = cacheDirectory ?? FileManager.default
      .urls(for: .cachesDirectory, in: .userDomainMask)
      .first?
      .appendingPathComponent("TileCache", isDirectory: true)
    self.diskCache = TileBlobDiskCache(directory: resolvedDir, maxCacheBytes: maxCacheBytes)
    self.diskCache.ensureDirectoryExists()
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

    if let cachedData = try cachedRawData(forCID: cid, expectedSize: expectedSize) {
      return CachedTileResource(cid: cid, data: cachedData, contentType: contentType)
    }

    if let existingTask = inFlightTasks[cid] {
      let data = try await existingTask.value
      if let expectedSize, data.count != expectedSize { throw TileResourceError.cidMismatch }
      return CachedTileResource(cid: cid, data: data, contentType: contentType)
    }

    let verifiedData = try await fetchAndCacheBlob(
      cid: cid,
      expectedSize: expectedSize,
      authorDID: authorDID,
      pdsURL: pdsURL
    )
    return CachedTileResource(cid: cid, data: verifiedData, contentType: contentType)
  }

  /// Temporary compatibility bridge for pre-Task 6 `TileEmbedView.swift`.
  @available(*, deprecated, message: "Use loadResource(cid:contentType:expectedSize:authorDID:pdsURL:) on demand instead")
  func loadResources(
    for manifest: TileManifest,
    authorDID: String,
    pdsHost: String
  ) async throws -> [String: CachedTileResource] {
    var components = URLComponents()
    components.scheme = "https"
    components.host = pdsHost
    guard let pdsURL = components.url else { throw TileResourceError.invalidURL }

    var results: [String: CachedTileResource] = [:]
    try await withThrowingTaskGroup(of: (String, CachedTileResource).self) { group in
      for (path, resource) in manifest.resources {
        guard let cid = resource.src.cidString else { continue }
        let contentType = resource.resolvedContentType(for: path)
        let expectedSize = resource.src.size
        group.addTask {
          let cached = try await self.loadResource(
            cid: cid,
            contentType: contentType,
            expectedSize: expectedSize,
            authorDID: authorDID,
            pdsURL: pdsURL
          )
          return (path, cached)
        }
      }
      for try await (path, cached) in group { results[path] = cached }
    }
    return results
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
  func clearCache() {
    memoryCache.removeAll()
    memoryAccessOrder.removeAll()
    memoryCacheBytes = 0
    diskCache.clear()
  }

  private func validateExpectedSize(_ expectedSize: Int?) throws {
    guard let expectedSize else { return }
    if expectedSize < 0 { throw TileResourceError.cidMismatch }
    if expectedSize > maxBlobBytes {
      throw TileResourceError.blobTooLarge(size: expectedSize, limit: maxBlobBytes)
    }
  }

  private func cachedRawData(forCID cid: String, expectedSize: Int?) throws -> Data? {
    if let memData = memoryCache[cid] {
      if let expectedSize, memData.count != expectedSize { throw TileResourceError.cidMismatch }
      recordMemoryAccess(cid: cid)
      diskCache.touch(cid: cid)
      return memData
    }

    guard let diskData = diskCache.read(cid: cid) else { return nil }
    if diskData.count > maxBlobBytes {
      diskCache.remove(cid: cid)
      throw TileResourceError.blobTooLarge(size: diskData.count, limit: maxBlobBytes)
    }
    guard (try? Self.verifyIntegrity(data: diskData, expectedCID: cid, expectedSize: nil)) != nil else {
      logger.warning("Purging corrupted disk cache entry for CID: \(cid, privacy: .public)")
      diskCache.remove(cid: cid)
      return nil
    }
    if let expectedSize, diskData.count != expectedSize { throw TileResourceError.cidMismatch }
    storeInMemoryCache(diskData, forCID: cid)
    diskCache.touch(cid: cid)
    return diskData
  }

  private func fetchAndCacheBlob(
    cid: String,
    expectedSize: Int?,
    authorDID: String,
    pdsURL: URL
  ) async throws -> Data {
    guard let url = blobURL(cid: cid, authorDID: authorDID, pdsURL: pdsURL) else {
      throw TileResourceError.invalidURL
    }
    let maxBytes = maxBlobBytes
    let customFetcher = fetcher
    let fetchTask = Task<Data, Error> {
      let data: Data
      if let customFetcher {
        data = try await customFetcher(url)
      } else {
        data = try await Self.defaultFetchBlob(from: url, maxBlobBytes: maxBytes)
      }
      guard data.count <= maxBytes else {
        throw TileResourceError.blobTooLarge(size: data.count, limit: maxBytes)
      }
      try Self.verifyIntegrity(data: data, expectedCID: cid, expectedSize: expectedSize)
      return data
    }

    inFlightTasks[cid] = fetchTask
    defer { inFlightTasks.removeValue(forKey: cid) }

    let verifiedData = try await fetchTask.value
    storeInMemoryCache(verifiedData, forCID: cid)
    diskCache.write(verifiedData, cid: cid)
    for evictedCID in diskCache.evictIfNeeded() {
      removeFromMemoryCache(cid: evictedCID)
    }
    return verifiedData
  }

  private static func defaultFetchBlob(from url: URL, maxBlobBytes: Int) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(from: url)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw TileResourceError.fetchFailed(statusCode: -1)
    }
    guard (200...299).contains(httpResponse.statusCode) else {
      throw TileResourceError.fetchFailed(statusCode: httpResponse.statusCode)
    }
    if httpResponse.expectedContentLength > 0, httpResponse.expectedContentLength > Int64(maxBlobBytes) {
      throw TileResourceError.blobTooLarge(size: Int(clamping: httpResponse.expectedContentLength), limit: maxBlobBytes)
    }
    guard data.count <= maxBlobBytes else {
      throw TileResourceError.blobTooLarge(size: data.count, limit: maxBlobBytes)
    }
    return data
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

private struct TileBlobDiskCache: Sendable {
  private struct DiskBlobEntry {
    let url: URL
    let cid: String
    let size: Int
    let modified: Date
  }

  let directory: URL?
  let maxCacheBytes: Int

  func ensureDirectoryExists() {
    guard let directory else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  func read(cid: String) -> Data? {
    diskPath(for: cid).flatMap { try? Data(contentsOf: $0) }
  }

  func write(_ data: Data, cid: String) {
    guard let path = diskPath(for: cid) else { return }
    try? data.write(to: path, options: .atomic)
  }

  func touch(cid: String) {
    guard let path = diskPath(for: cid), FileManager.default.fileExists(atPath: path.path) else { return }
    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.path)
  }

  func remove(cid: String) {
    guard let path = diskPath(for: cid) else { return }
    try? FileManager.default.removeItem(at: path)
  }

  func clear() {
    guard let directory else { return }
    try? FileManager.default.removeItem(at: directory)
    ensureDirectoryExists()
  }

  func evictIfNeeded() -> [String] {
    guard let directory else { return [] }
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: keys,
      options: [.skipsHiddenFiles]
    ) else { return [] }

    var entries: [DiskBlobEntry] = []
    var totalBytes = 0
    for url in urls where url.pathExtension == "blob" {
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
      let size = values.fileSize ?? 0
      let modified = values.contentModificationDate ?? .distantPast
      entries.append(DiskBlobEntry(url: url, cid: url.deletingPathExtension().lastPathComponent, size: size, modified: modified))
      totalBytes += size
    }

    guard totalBytes > maxCacheBytes else { return [] }
    entries.sort { $0.modified != $1.modified ? $0.modified < $1.modified : $0.cid < $1.cid }

    var evicted: [String] = []
    for entry in entries where totalBytes > maxCacheBytes {
      try? FileManager.default.removeItem(at: entry.url)
      evicted.append(entry.cid)
      totalBytes -= entry.size
    }
    return evicted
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
