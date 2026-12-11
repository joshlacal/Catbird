import CryptoKit
import Foundation
import ImageIO
import os
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Two-tier cache for decrypted MLS images:
/// - Fast `OSAllocatedUnfairLock`-guarded memory tier for decoded thumbnails and account revisions.
/// - Dedicated background `DiskStore` actor for disk I/O with incremental byte tracking,
///   coalesced background LRU eviction (200 MB cap across all accounts), and throttled LRU touches.
/// Keyed by blob_id and partitioned by user DID.
final class MLSImageCache: @unchecked Sendable {
  static let shared = MLSImageCache()

  private final class CachedThumbnail: Sendable {
    let cgImage: CGImage
    let cost: Int

    init(cgImage: CGImage) {
      self.cgImage = cgImage
      self.cost = max(cgImage.width * cgImage.height * 4, 1024)
    }
  }

  private final class ThumbnailMemoryTier: @unchecked Sendable {
    let cache: NSCache<NSString, CachedThumbnail>
    var thumbnailKeys: Set<String> = []
    var accountRevisions: [String: UUID] = [:]

    init() {
      let cache = NSCache<NSString, CachedThumbnail>()
      cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB memory limit
      cache.countLimit = 250
      self.cache = cache
    }
  }

  private enum MemoryLookupResult: Sendable {
    case hit(CGImage)
    case miss(requiredRevision: UUID)
    case rejected
  }

  private let memoryLock = OSAllocatedUnfairLock(initialState: ThumbnailMemoryTier())
  private let diskStore: DiskStore

  private init() {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let baseCacheDir = caches.appendingPathComponent("mls-images", isDirectory: true)
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    self.diskStore = DiskStore(baseCacheDir: baseCacheDir, maxSizeBytes: 200 * 1024 * 1024)
  }

  /// Internal initializer for isolated unit tests.
  internal init(baseCacheDir: URL, maxSizeBytes: Int64 = 200 * 1024 * 1024) {
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    self.diskStore = DiskStore(baseCacheDir: baseCacheDir, maxSizeBytes: maxSizeBytes)
  }

  // MARK: - Revisions

  func revision(for userDID: String) async -> UUID {
    currentRevision(for: userDID)
  }

  private func currentRevision(for userDID: String) -> UUID {
    memoryLock.withLock { tier in
      Self.revisionLocked(tier, for: userDID)
    }
  }

  private func matchesRevision(_ expectedRevision: UUID, for userDID: String) -> Bool {
    memoryLock.withLock { tier in
      Self.revisionLocked(tier, for: userDID) == expectedRevision
    }
  }

  private static func revisionLocked(_ tier: ThumbnailMemoryTier, for userDID: String) -> UUID {
    if let revision = tier.accountRevisions[userDID] { return revision }
    let revision = UUID()
    tier.accountRevisions[userDID] = revision
    return revision
  }

  // MARK: - Key & Path Helpers

  fileprivate static func sanitizedDID(_ userDID: String) -> String {
    userDID
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "#", with: "_")
      .replacingOccurrences(of: "?", with: "_")
  }

  /// Maps any blob identifier — including Space blob locators containing `/` and `|`
  /// (`at:space/did:web:.../blue.catbird.labyrinth.conversation/...|did:plc:...|bafkrei...`) —
  /// to a flat, collision-resistant filename safe for the local filesystem.
  fileprivate static func diskFileName(for blobId: String) -> String {
    let digest = SHA256.hash(data: Data(blobId.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  fileprivate static func isSafeLegacyFileName(_ blobId: String) -> Bool {
    !blobId.isEmpty
      && blobId != "."
      && blobId != ".."
      && !blobId.contains("/")
      && !blobId.contains("\\")
      && !blobId.contains("\0")
  }

  private static func memoryKey(blobId: String, userDID: String, maxPixelSize: CGFloat) -> String {
    "\(sanitizedDID(userDID))/\(blobId)@\(Int(maxPixelSize.rounded()))"
  }

  private static func platformImage(from cgImage: CGImage) -> PlatformImage {
    #if os(iOS)
    return UIImage(cgImage: cgImage)
    #else
    return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    #endif
  }

  // MARK: - Off-Main Decoding

  private static func decodeThumbnailCGImage(from data: Data, maxPixelSize: CGFloat) async -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
      guard !Task.isCancelled else { return nil }
      let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false
      ]
      guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return nil
      }
      let thumbOptions: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  /// Decode full-resolution image bytes into a `Sendable` `CGImage` off `@MainActor`.
  func decodeFullResolutionImage(from data: Data) async -> CGImage? {
    await Self.decodeFullResolutionCGImage(from: data)
  }

  private static func decodeFullResolutionCGImage(from data: Data) async -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let task = Task.detached(priority: .userInitiated) { () -> CGImage? in
      guard !Task.isCancelled else { return nil }
      let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false
      ]
      guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return nil
      }
      if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
         let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
         let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int {
        let maxPixelSize = max(pixelWidth, pixelHeight)
        if maxPixelSize > 0 {
          let fullOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
          ]
          if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, fullOptions as CFDictionary) {
            return cgImage
          }
        }
      }
      let decodeOptions: [CFString: Any] = [
        kCGImageSourceShouldCacheImmediately: true
      ]
      return CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  // MARK: - Public Read API

  /// Get an image from cache, optionally downsampled to the requested pixel size.
  func get(blobId: String, userDID: String, maxPixelSize: CGFloat? = nil) async -> PlatformImage? {
    if let maxPixelSize {
      return await getThumbnail(blobId: blobId, userDID: userDID, maxPixelSize: maxPixelSize)
    }
    return await getOriginal(blobId: blobId, userDID: userDID)
  }

  /// Retrieve downsampled thumbnail as a `Sendable` `CGImage` from memory cache or decode from
  /// `knownData` / disk cache off `@MainActor`.
  func getThumbnailCGImage(
    blobId: String, userDID: String, maxPixelSize: CGFloat, knownData: Data? = nil, expectedRevision: UUID? = nil
  ) async -> CGImage? {
    guard !userDID.isEmpty, !blobId.isEmpty, maxPixelSize > 0 else { return nil }
    let memKey = Self.memoryKey(blobId: blobId, userDID: userDID, maxPixelSize: maxPixelSize)

    let lookup: MemoryLookupResult = memoryLock.withLock { tier in
      let current = Self.revisionLocked(tier, for: userDID)
      if let expectedRevision, expectedRevision != current {
        return .rejected
      }
      if let cached = tier.cache.object(forKey: memKey as NSString) {
        return .hit(cached.cgImage)
      }
      return .miss(requiredRevision: expectedRevision ?? current)
    }

    switch lookup {
    case .hit(let cgImage):
      return cgImage
    case .rejected:
      return nil
    case .miss(let requiredRevision):
      let data: Data
      if let knownData {
        data = knownData
      } else if let diskData = await diskStore.readData(blobId: blobId, userDID: userDID) {
        data = diskData
      } else {
        return nil
      }

      guard !Task.isCancelled else { return nil }
      guard let cgImage = await Self.decodeThumbnailCGImage(from: data, maxPixelSize: maxPixelSize) else {
        return nil
      }
      guard !Task.isCancelled else { return nil }

      let entry = CachedThumbnail(cgImage: cgImage)
      let accepted = memoryLock.withLock { tier -> Bool in
        guard tier.accountRevisions[userDID] == requiredRevision else {
          return false
        }
        tier.cache.setObject(entry, forKey: memKey as NSString, cost: entry.cost)
        tier.thumbnailKeys.insert(memKey)
        return true
      }
      return accepted ? cgImage : nil
    }
  }

  /// Retrieve downsampled thumbnail from memory cache or decode from knownData / disk cache
  func getThumbnail(
    blobId: String, userDID: String, maxPixelSize: CGFloat, knownData: Data? = nil, expectedRevision: UUID? = nil
  ) async -> PlatformImage? {
    guard let cgImage = await getThumbnailCGImage(
      blobId: blobId,
      userDID: userDID,
      maxPixelSize: maxPixelSize,
      knownData: knownData,
      expectedRevision: expectedRevision
    ) else { return nil }
    return Self.platformImage(from: cgImage)
  }

  /// Retrieve full-resolution image as a `Sendable` `CGImage` from disk cache off `@MainActor`.
  func getOriginalCGImage(blobId: String, userDID: String) async -> CGImage? {
    guard let data = await getOriginalData(blobId: blobId, userDID: userDID) else { return nil }
    return await Self.decodeFullResolutionCGImage(from: data)
  }

  /// Retrieve full-resolution image from disk cache
  func getOriginal(blobId: String, userDID: String) async -> PlatformImage? {
    guard let cgImage = await getOriginalCGImage(blobId: blobId, userDID: userDID) else { return nil }
    return Self.platformImage(from: cgImage)
  }

  /// Retrieve original decrypted bytes from disk cache
  func getOriginalData(blobId: String, userDID: String) async -> Data? {
    guard !userDID.isEmpty, !blobId.isEmpty else { return nil }
    return await diskStore.readData(blobId: blobId, userDID: userDID)
  }

  // MARK: - Public Write & Purge API

  /// Save original decrypted bytes to disk cache
  @discardableResult
  func put(blobId: String, userDID: String, imageData: Data, expectedRevision: UUID? = nil) async -> Bool {
    guard !userDID.isEmpty, !blobId.isEmpty else { return false }
    if let expectedRevision, !matchesRevision(expectedRevision, for: userDID) {
      return false
    }
    return await diskStore.write(
      blobId: blobId,
      userDID: userDID,
      imageData: imageData,
      isStillValid: { [weak self] in
        guard let self else { return false }
        guard let expectedRevision else { return true }
        return self.matchesRevision(expectedRevision, for: userDID)
      }
    )
  }

  /// Remove the decrypted bytes and every downsampled variant of specific blobs, for a message
  /// erased from this device.
  func remove(blobIds: [String], userDID: String) async {
    guard !userDID.isEmpty else { return }
    let userPrefix = "\(Self.sanitizedDID(userDID))/"
    memoryLock.withLock { tier in
      for blobId in blobIds where !blobId.isEmpty {
        let prefix = "\(userPrefix)\(blobId)@"
        let keys = tier.thumbnailKeys.filter { $0.hasPrefix(prefix) }
        for key in keys {
          tier.cache.removeObject(forKey: key as NSString)
        }
        tier.thumbnailKeys.subtract(keys)
      }
    }
    await diskStore.remove(blobIds: blobIds, userDID: userDID)
  }

  /// Purge all cached images for a specific user DID (called on logout or account removal)
  func purge(for userDID: String) async {
    guard !userDID.isEmpty else { return }
    let userPrefix = "\(Self.sanitizedDID(userDID))/"
    memoryLock.withLock { tier in
      tier.accountRevisions[userDID] = UUID()
      let keys = tier.thumbnailKeys.filter { $0.hasPrefix(userPrefix) }
      for key in keys {
        tier.cache.removeObject(forKey: key as NSString)
      }
      tier.thumbnailKeys.subtract(keys)
    }
    await diskStore.purge(for: userDID)
  }

  /// Purge all cached images across all accounts
  func purgeAll() async {
    memoryLock.withLock { tier in
      tier.accountRevisions.removeAll()
      tier.cache.removeAllObjects()
      tier.thumbnailKeys.removeAll()
    }
    await diskStore.purgeAll()
  }

  /// Internal helper for unit tests to deterministically await coalesced background eviction / scan.
  internal func waitForBackgroundMaintenance() async {
    await diskStore.waitForBackgroundMaintenance()
  }
}

// MARK: - Background Disk Tier

private actor DiskStore {
  private let baseCacheDir: URL
  private let maxSizeBytes: Int64
  private let touchThrottleInterval: TimeInterval = 60

  private var trackedBytes: Int64 = 0
  private var initialScanCompleted = false
  private var initialScanTask: Task<Void, Never>?
  private var bytesDeltaDuringInitialScan: Int64 = 0

  private var evictionTask: Task<Void, Never>?
  private var bytesDeltaDuringEviction: Int64 = 0

  private var purgeGeneration: UInt64 = 0
  private var lastTouchDates: [String: Date] = [:]

  init(baseCacheDir: URL, maxSizeBytes: Int64) {
    self.baseCacheDir = baseCacheDir
    self.maxSizeBytes = maxSizeBytes
  }

  private func userCacheDir(for userDID: String) -> URL {
    let dir = baseCacheDir.appendingPathComponent(MLSImageCache.sanitizedDID(userDID), isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  func readData(blobId: String, userDID: String) -> Data? {
    let dir = userCacheDir(for: userDID)
    let hashedURL = dir.appendingPathComponent(MLSImageCache.diskFileName(for: blobId))
    let fileURL: URL
    if FileManager.default.fileExists(atPath: hashedURL.path) {
      fileURL = hashedURL
    } else if MLSImageCache.isSafeLegacyFileName(blobId) {
      let legacyURL = dir.appendingPathComponent(blobId)
      guard FileManager.default.fileExists(atPath: legacyURL.path) else { return nil }
      fileURL = legacyURL
    } else {
      return nil
    }

    guard let data = try? Data(contentsOf: fileURL) else { return nil }
    scheduleLRUTouchIfNeeded(for: fileURL)
    return data
  }

  func write(
    blobId: String,
    userDID: String,
    imageData: Data,
    isStillValid: @Sendable () -> Bool
  ) -> Bool {
    guard isStillValid() else { return false }

    let fileURL = userCacheDir(for: userDID).appendingPathComponent(MLSImageCache.diskFileName(for: blobId))
    let existingSize = Self.fileSize(at: fileURL)
    do {
      try imageData.write(to: fileURL, options: [.atomic])
    } catch {
      return false
    }

    let delta = Int64(imageData.count) - existingSize
    recordByteDelta(delta)
    startInitialScanIfNeeded()
    scheduleEvictionIfNeeded()
    return true
  }

  func remove(blobIds: [String], userDID: String) {
    let dir = userCacheDir(for: userDID)
    var removedBytes: Int64 = 0
    for blobId in blobIds where !blobId.isEmpty {
      let hashedURL = dir.appendingPathComponent(MLSImageCache.diskFileName(for: blobId))
      removedBytes += Self.removeFileReturningSize(at: hashedURL)
      lastTouchDates.removeValue(forKey: hashedURL.path)
      if MLSImageCache.isSafeLegacyFileName(blobId) {
        let legacyURL = dir.appendingPathComponent(blobId)
        removedBytes += Self.removeFileReturningSize(at: legacyURL)
        lastTouchDates.removeValue(forKey: legacyURL.path)
      }
    }
    if removedBytes > 0 {
      recordByteDelta(-removedBytes)
    }
  }

  func purge(for userDID: String) {
    let dir = baseCacheDir.appendingPathComponent(MLSImageCache.sanitizedDID(userDID), isDirectory: true)
    let dirPrefix = dir.path
    let removedBytes = Self.directorySize(at: dir)
    try? FileManager.default.removeItem(at: dir)
    lastTouchDates = lastTouchDates.filter { !$0.key.hasPrefix(dirPrefix) }
    if removedBytes > 0 {
      recordByteDelta(-removedBytes)
    }
  }

  func purgeAll() {
    purgeGeneration &+= 1
    initialScanTask?.cancel()
    initialScanTask = nil
    evictionTask?.cancel()
    evictionTask = nil
    bytesDeltaDuringInitialScan = 0
    bytesDeltaDuringEviction = 0
    trackedBytes = 0
    initialScanCompleted = true
    lastTouchDates.removeAll()
    try? FileManager.default.removeItem(at: baseCacheDir)
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
  }

  func waitForBackgroundMaintenance() async {
    while initialScanTask != nil || evictionTask != nil {
      if let scan = initialScanTask {
        await scan.value
      }
      if let eviction = evictionTask {
        await eviction.value
      }
    }
  }

  // MARK: - Byte Tracking & Coalesced Background Eviction

  private func recordByteDelta(_ delta: Int64) {
    trackedBytes = max(0, trackedBytes + delta)
    if initialScanTask != nil {
      bytesDeltaDuringInitialScan += delta
    }
    if evictionTask != nil {
      bytesDeltaDuringEviction += delta
    }
  }

  private func startInitialScanIfNeeded() {
    guard !initialScanCompleted, initialScanTask == nil else { return }
    let dir = baseCacheDir
    let generation = purgeGeneration
    bytesDeltaDuringInitialScan = 0
    initialScanTask = Task.detached(priority: .utility) { [weak self] in
      let scannedBytes = Self.directorySize(at: dir)
      await self?.finishInitialScan(scannedBytes: scannedBytes, generation: generation)
    }
  }

  private func finishInitialScan(scannedBytes: Int64, generation: UInt64) {
    guard generation == purgeGeneration else { return }
    initialScanTask = nil
    initialScanCompleted = true
    trackedBytes = max(0, scannedBytes + bytesDeltaDuringInitialScan)
    bytesDeltaDuringInitialScan = 0
    scheduleEvictionIfNeeded()
  }

  private func scheduleEvictionIfNeeded() {
    guard trackedBytes > maxSizeBytes, evictionTask == nil else { return }
    let dir = baseCacheDir
    let limit = maxSizeBytes
    let generation = purgeGeneration
    bytesDeltaDuringEviction = 0
    evictionTask = Task.detached(priority: .utility) { [weak self] in
      let remainingBytes = Self.performEviction(in: dir, maxSizeBytes: limit)
      await self?.finishEviction(remainingBytes: remainingBytes, generation: generation)
    }
  }

  private func finishEviction(remainingBytes: Int64, generation: UInt64) {
    guard generation == purgeGeneration else { return }
    evictionTask = nil
    initialScanCompleted = true
    trackedBytes = max(0, remainingBytes + bytesDeltaDuringEviction)
    bytesDeltaDuringEviction = 0
    if trackedBytes > maxSizeBytes {
      scheduleEvictionIfNeeded()
    }
  }

  private func scheduleLRUTouchIfNeeded(for fileURL: URL) {
    let path = fileURL.path
    let now = Date()
    if let lastTouch = lastTouchDates[path], now.timeIntervalSince(lastTouch) < touchThrottleInterval {
      return
    }
    lastTouchDates[path] = now
    Task.detached(priority: .utility) {
      try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path)
    }
  }

  // MARK: - Filesystem Helpers

  private static func fileSize(at url: URL) -> Int64 {
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
          let size = values.fileSize else { return 0 }
    return Int64(size)
  }

  private static func removeFileReturningSize(at url: URL) -> Int64 {
    let size = fileSize(at: url)
    do {
      try FileManager.default.removeItem(at: url)
      return size
    } catch {
      return 0
    }
  }

  private static func directorySize(at directory: URL) -> Int64 {
    guard let enumerator = FileManager.default.enumerator(
      at: directory,
      includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else { return 0 }

    var total: Int64 = 0
    for case let fileURL as URL in enumerator {
      guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]),
            values.isDirectory == false,
            let size = values.fileSize else { continue }
      total += Int64(size)
    }
    return total
  }

  private static func performEviction(in baseCacheDir: URL, maxSizeBytes: Int64) -> Int64 {
    guard let enumerator = FileManager.default.enumerator(
      at: baseCacheDir,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else { return 0 }

    var totalSize: Int64 = 0
    var fileInfos: [(url: URL, size: Int64, date: Date)] = []

    for case let fileURL as URL in enumerator {
      guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]),
            values.isDirectory == false,
            let size = values.fileSize,
            let date = values.contentModificationDate
      else { continue }
      totalSize += Int64(size)
      fileInfos.append((url: fileURL, size: Int64(size), date: date))
    }

    guard totalSize > maxSizeBytes else { return totalSize }

    // Sort oldest first for LRU eviction
    fileInfos.sort { $0.date < $1.date }

    for info in fileInfos {
      guard totalSize > maxSizeBytes else { break }
      if (try? FileManager.default.removeItem(at: info.url)) != nil {
        totalSize -= info.size
      }
    }

    return max(0, totalSize)
  }
}
