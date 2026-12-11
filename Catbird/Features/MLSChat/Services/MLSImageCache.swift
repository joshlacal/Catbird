import CoreGraphics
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
/// - Fast lock-protected in-memory thumbnail & account-revision tier (`OSAllocatedUnfairLock`)
///   so thumbnail hits and revision lookups never block behind disk I/O or eviction.
/// - Dedicated background `DiskStore` actor for atomic disk persistence, tracked-size
///   coalesced LRU eviction (200 MB cap across all accounts), and throttled access-time touches.
final class MLSImageCache: Sendable {
  static let shared = MLSImageCache()

  /// Sendable decoded full-resolution bitmap and EXIF orientation so full-resolution
  /// decoding can run off `@MainActor` without transferring non-`Sendable` `NSImage`
  /// across concurrency boundaries on macOS.
  struct DecodedImage: Sendable {
    let cgImage: CGImage
    let orientation: CGImagePropertyOrientation

    func makePlatformImage() -> PlatformImage {
      #if os(iOS)
      UIImage(cgImage: cgImage, scale: 1.0, orientation: Self.uiImageOrientation(from: orientation))
      #else
      NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
      #endif
    }

    #if os(iOS)
    private static func uiImageOrientation(from orientation: CGImagePropertyOrientation) -> UIImage.Orientation {
      switch orientation {
      case .up: return .up
      case .upMirrored: return .upMirrored
      case .down: return .down
      case .downMirrored: return .downMirrored
      case .leftMirrored: return .leftMirrored
      case .right: return .right
      case .rightMirrored: return .rightMirrored
      case .left: return .left
      }
    }
    #endif
  }

  private final class ThumbnailCacheEntry: @unchecked Sendable {
    let cgImage: CGImage

    init(cgImage: CGImage) {
      self.cgImage = cgImage
    }
  }

  private struct MemoryState: @unchecked Sendable {
    let thumbnailCache: NSCache<NSString, ThumbnailCacheEntry>
    /// Keys inserted into the thumbnail tier, so one blob's size variants or one user's entries
    /// can be removed together. NSCache may evict entries on its own; a stale key here only
    /// costs a no-op removal.
    var thumbnailKeys: Set<String> = []
    var accountRevisions: [String: UUID] = [:]

    init() {
      let cache = NSCache<NSString, ThumbnailCacheEntry>()
      cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB memory limit
      cache.countLimit = 250
      self.thumbnailCache = cache
    }
  }

  private let memoryLock = OSAllocatedUnfairLock(initialState: MemoryState())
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

  // MARK: - Revision Tracking (Lock-Protected Memory Tier)

  private func currentRevision(for userDID: String) -> UUID {
    memoryLock.withLock { state in
      if let revision = state.accountRevisions[userDID] {
        return revision
      }
      let revision = UUID()
      state.accountRevisions[userDID] = revision
      return revision
    }
  }

  func revision(for userDID: String) async -> UUID {
    currentRevision(for: userDID)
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

  private static func computeCost(for cgImage: CGImage) -> Int {
    max(cgImage.width * cgImage.height * 4, 1024)
  }

  private static func makePlatformImage(from cgImage: CGImage) -> PlatformImage {
    #if os(iOS)
    UIImage(cgImage: cgImage)
    #else
    NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    #endif
  }

  // MARK: - Off-Main Image Decoding

  private static func decodeThumbnailCGImage(from data: Data, maxPixelSize: CGFloat) async -> CGImage? {
    guard !data.isEmpty, maxPixelSize > 0, !Task.isCancelled else { return nil }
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

  /// Decode a full-resolution image off `@MainActor` into a `Sendable` bitmap wrapper.
  func decodeFullResolution(from data: Data) async -> DecodedImage? {
    guard !data.isEmpty, !Task.isCancelled else { return nil }
    let task = Task.detached(priority: .userInitiated) { () -> DecodedImage? in
      guard !Task.isCancelled else { return nil }
      let sourceOptions: [CFString: Any] = [
        kCGImageSourceShouldCache: false
      ]
      guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
        return nil
      }
      let decodeOptions: [CFString: Any] = [
        kCGImageSourceShouldCacheImmediately: true
      ]
      guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary) else {
        return nil
      }
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      let rawOrientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
        ?? (properties?[kCGImagePropertyOrientation] as? Int).map(UInt32.init)
        ?? CGImagePropertyOrientation.up.rawValue
      let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up
      return DecodedImage(cgImage: cgImage, orientation: orientation)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  // MARK: - Public Cache API

  /// Get an image from cache, optionally downsampled to the requested pixel size.
  func get(blobId: String, userDID: String, maxPixelSize: CGFloat? = nil) async -> PlatformImage? {
    if let maxPixelSize {
      return await getThumbnail(blobId: blobId, userDID: userDID, maxPixelSize: maxPixelSize)
    }
    return await getOriginal(blobId: blobId, userDID: userDID)
  }

  /// Retrieve downsampled thumbnail from the fast lock-protected memory tier, or decode
  /// off `@MainActor` from `knownData` / the background disk tier.
  func getThumbnail(
    blobId: String,
    userDID: String,
    maxPixelSize: CGFloat,
    knownData: Data? = nil,
    expectedRevision: UUID? = nil
  ) async -> PlatformImage? {
    guard !userDID.isEmpty, !blobId.isEmpty, maxPixelSize > 0 else { return nil }
    let memKey = Self.memoryKey(blobId: blobId, userDID: userDID, maxPixelSize: maxPixelSize)

    enum FastLookup {
      case staleRevision
      case hit(CGImage)
      case miss(UUID)
    }

    let fastResult: FastLookup = memoryLock.withLock { state in
      let current = state.accountRevisions[userDID] ?? {
        let created = UUID()
        state.accountRevisions[userDID] = created
        return created
      }()
      if let expectedRevision, current != expectedRevision {
        return .staleRevision
      }
      if let entry = state.thumbnailCache.object(forKey: memKey as NSString) {
        return .hit(entry.cgImage)
      }
      return .miss(current)
    }

    let requiredRevision: UUID
    switch fastResult {
    case .staleRevision:
      return nil
    case .hit(let cgImage):
      return Self.makePlatformImage(from: cgImage)
    case .miss(let startRevision):
      requiredRevision = expectedRevision ?? startRevision
    }

    let data: Data
    if let knownData {
      data = knownData
    } else {
      guard let diskData = await diskStore.readData(blobId: blobId, userDID: userDID) else {
        return nil
      }
      data = diskData
    }

    guard !Task.isCancelled else { return nil }

    guard let cgImage = await Self.decodeThumbnailCGImage(from: data, maxPixelSize: maxPixelSize) else {
      return nil
    }

    guard !Task.isCancelled else { return nil }

    let cost = Self.computeCost(for: cgImage)
    let accepted: Bool = memoryLock.withLock { state in
      let current = state.accountRevisions[userDID] ?? {
        let created = UUID()
        state.accountRevisions[userDID] = created
        return created
      }()
      guard current == requiredRevision else { return false }
      state.thumbnailCache.setObject(ThumbnailCacheEntry(cgImage: cgImage), forKey: memKey as NSString, cost: cost)
      state.thumbnailKeys.insert(memKey)
      return true
    }

    guard accepted else { return nil }
    return Self.makePlatformImage(from: cgImage)
  }

  /// Retrieve full-resolution image from disk cache, decoded off `@MainActor`.
  func getOriginal(blobId: String, userDID: String) async -> PlatformImage? {
    guard let data = await getOriginalData(blobId: blobId, userDID: userDID) else { return nil }
    guard let decoded = await decodeFullResolution(from: data) else { return nil }
    return decoded.makePlatformImage()
  }

  /// Retrieve original decrypted bytes from disk cache.
  func getOriginalData(blobId: String, userDID: String) async -> Data? {
    guard !userDID.isEmpty, !blobId.isEmpty else { return nil }
    return await diskStore.readData(blobId: blobId, userDID: userDID)
  }

  /// Save original decrypted bytes to the background disk tier.
  @discardableResult
  func put(blobId: String, userDID: String, imageData: Data, expectedRevision: UUID? = nil) async -> Bool {
    guard !userDID.isEmpty, !blobId.isEmpty else { return false }
    if let expectedRevision {
      guard currentRevision(for: userDID) == expectedRevision else { return false }
    }

    let revisionCheck: @Sendable () -> Bool = { [memoryLock] in
      guard let expectedRevision else { return true }
      return memoryLock.withLock { state in
        if let current = state.accountRevisions[userDID] {
          return current == expectedRevision
        }
        let created = UUID()
        state.accountRevisions[userDID] = created
        return created == expectedRevision
      }
    }

    return await diskStore.write(
      blobId: blobId,
      userDID: userDID,
      imageData: imageData,
      isRevisionValid: revisionCheck
    )
  }

  /// Remove the decrypted bytes and every downsampled variant of specific blobs, for a message
  /// erased from this device.
  func remove(blobIds: [String], userDID: String) async {
    guard !userDID.isEmpty else { return }
    let nonEmptyBlobIds = blobIds.filter { !$0.isEmpty }
    guard !nonEmptyBlobIds.isEmpty else { return }

    let userPrefix = "\(Self.sanitizedDID(userDID))/"
    memoryLock.withLock { state in
      for blobId in nonEmptyBlobIds {
        let prefix = "\(userPrefix)\(blobId)@"
        let keys = state.thumbnailKeys.filter { $0.hasPrefix(prefix) }
        for key in keys {
          state.thumbnailCache.removeObject(forKey: key as NSString)
        }
        state.thumbnailKeys.subtract(keys)
      }
    }

    await diskStore.remove(blobIds: nonEmptyBlobIds, userDID: userDID)
  }

  /// Purge all cached images for a specific user DID (called on logout or account removal).
  func purge(for userDID: String) async {
    guard !userDID.isEmpty else { return }
    let userPrefix = "\(Self.sanitizedDID(userDID))/"
    memoryLock.withLock { state in
      state.accountRevisions[userDID] = UUID()
      let keys = state.thumbnailKeys.filter { $0.hasPrefix(userPrefix) }
      for key in keys {
        state.thumbnailCache.removeObject(forKey: key as NSString)
      }
      state.thumbnailKeys.subtract(keys)
    }

    await diskStore.purge(for: userDID)
  }

  /// Purge all cached images across all accounts.
  func purgeAll() async {
    memoryLock.withLock { state in
      state.accountRevisions.removeAll()
      state.thumbnailCache.removeAllObjects()
      state.thumbnailKeys.removeAll()
    }

    await diskStore.purgeAll()
  }

  // MARK: - Testing Helpers

  internal func waitForPendingBackgroundWork() async {
    await diskStore.waitForPendingBackgroundWork()
  }

  internal func evictionPassCount() async -> Int {
    await diskStore.evictionPassCount()
  }
}

// MARK: - Background Disk Tier

private actor DiskStore {
  private let baseCacheDir: URL
  private let maxSizeBytes: Int64

  private var trackedBytes: Int64 = 0
  private var hasScannedInitialDiskUsage = false
  private var isScanningInitialUsage = false
  private var initialScanTask: Task<Void, Never>?

  private var evictionTask: Task<Void, Never>?
  private var needsAnotherEvictionPass = false
  private var isEvictionPassRunning = false
  private var evictionPassDelta: Int64 = 0
  private var completedEvictionPasses = 0

  private var purgeGeneration: UInt64 = 0
  private var lastTouchDates: [String: Date] = [:]
  private let touchThrottleInterval: TimeInterval = 60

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
    let dir = baseCacheDir.appendingPathComponent(MLSImageCache.sanitizedDID(userDID), isDirectory: true)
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
    scheduleAccessTimeTouchIfNeeded(for: fileURL.path)
    return data
  }

  func write(
    blobId: String,
    userDID: String,
    imageData: Data,
    isRevisionValid: @Sendable () -> Bool
  ) -> Bool {
    guard isRevisionValid() else { return false }

    let fileURL = userCacheDir(for: userDID).appendingPathComponent(MLSImageCache.diskFileName(for: blobId))
    let existingSize = Self.fileSize(at: fileURL)

    do {
      try imageData.write(to: fileURL, options: [.atomic])
    } catch {
      return false
    }

    let delta = Int64(imageData.count) - existingSize
    applyByteDelta(delta)
    startInitialDiskUsageScanIfNeeded()
    scheduleEvictionIfNeeded()
    return true
  }

  func remove(blobIds: [String], userDID: String) {
    let dir = baseCacheDir.appendingPathComponent(MLSImageCache.sanitizedDID(userDID), isDirectory: true)
    var removedBytes: Int64 = 0

    for blobId in blobIds {
      let hashedURL = dir.appendingPathComponent(MLSImageCache.diskFileName(for: blobId))
      removedBytes += removeFileAndReturnSize(at: hashedURL)
      lastTouchDates.removeValue(forKey: hashedURL.path)

      if MLSImageCache.isSafeLegacyFileName(blobId) {
        let legacyURL = dir.appendingPathComponent(blobId)
        removedBytes += removeFileAndReturnSize(at: legacyURL)
        lastTouchDates.removeValue(forKey: legacyURL.path)
      }
    }

    if removedBytes > 0 {
      applyByteDelta(-removedBytes)
    }
  }

  func purge(for userDID: String) {
    let dir = baseCacheDir.appendingPathComponent(MLSImageCache.sanitizedDID(userDID), isDirectory: true)
    let dirPrefix = dir.path
    lastTouchDates = lastTouchDates.filter { !$0.key.hasPrefix(dirPrefix) }

    let removedBytes = Self.directoryByteSize(at: dir)
    try? FileManager.default.removeItem(at: dir)
    if removedBytes > 0 {
      applyByteDelta(-removedBytes)
    }
  }

  func purgeAll() {
    purgeGeneration &+= 1
    initialScanTask?.cancel()
    initialScanTask = nil
    isScanningInitialUsage = false
    hasScannedInitialDiskUsage = true
    trackedBytes = 0
    evictionPassDelta = 0
    needsAnotherEvictionPass = false
    lastTouchDates.removeAll()

    try? FileManager.default.removeItem(at: baseCacheDir)
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
  }

  // MARK: - Tracked Size & Coalesced Background Eviction

  private func applyByteDelta(_ delta: Int64) {
    trackedBytes = max(0, trackedBytes + delta)
    if isEvictionPassRunning {
      evictionPassDelta += delta
    }
  }

  private func startInitialDiskUsageScanIfNeeded() {
    guard !hasScannedInitialDiskUsage, !isScanningInitialUsage else { return }
    isScanningInitialUsage = true
    let generation = purgeGeneration
    let dir = baseCacheDir

    initialScanTask = Task.detached(priority: .utility) { [weak self] in
      let scannedBytes = Self.directoryByteSize(at: dir)
      await self?.finishInitialDiskUsageScan(scannedBytes: scannedBytes, generation: generation)
    }
  }

  private func finishInitialDiskUsageScan(scannedBytes: Int64, generation: UInt64) {
    initialScanTask = nil
    isScanningInitialUsage = false
    guard generation == purgeGeneration, !hasScannedInitialDiskUsage else { return }
    hasScannedInitialDiskUsage = true
    trackedBytes = max(trackedBytes, scannedBytes)
    scheduleEvictionIfNeeded()
  }

  private func scheduleEvictionIfNeeded() {
    guard trackedBytes > maxSizeBytes else { return }
    if evictionTask != nil {
      needsAnotherEvictionPass = true
      return
    }
    evictionTask = Task.detached(priority: .utility) { [weak self] in
      await self?.runEvictionLoop()
    }
  }

  private func runEvictionLoop() async {
    while true {
      needsAnotherEvictionPass = false
      let generation = purgeGeneration
      let dir = baseCacheDir
      let limit = maxSizeBytes

      isEvictionPassRunning = true
      evictionPassDelta = 0

      let remainingBytes = await Task.detached(priority: .utility) {
        Self.performEvictionPass(in: dir, maxSizeBytes: limit)
      }.value

      isEvictionPassRunning = false
      completedEvictionPasses += 1

      if generation == purgeGeneration, let remainingBytes {
        trackedBytes = max(0, remainingBytes + evictionPassDelta)
        hasScannedInitialDiskUsage = true
      }

      if !needsAnotherEvictionPass || trackedBytes <= maxSizeBytes {
        break
      }
    }
    evictionTask = nil
  }

  // MARK: - Throttled Asynchronous LRU Access-Time Touches

  private func scheduleAccessTimeTouchIfNeeded(for path: String) {
    let now = Date()
    if let lastTouch = lastTouchDates[path], now.timeIntervalSince(lastTouch) < touchThrottleInterval {
      return
    }
    if lastTouchDates.count >= 1000 {
      lastTouchDates.removeAll(keepingCapacity: true)
    }
    lastTouchDates[path] = now

    Task.detached(priority: .utility) {
      try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path)
    }
  }

  // MARK: - Testing Helpers

  func waitForPendingBackgroundWork() async {
    if let scanTask = initialScanTask {
      await scanTask.value
    }
    while let task = evictionTask {
      await task.value
    }
  }

  func evictionPassCount() -> Int {
    completedEvictionPasses
  }

  // MARK: - Filesystem Helpers

  private func removeFileAndReturnSize(at url: URL) -> Int64 {
    let size = Self.fileSize(at: url)
    guard size > 0 || FileManager.default.fileExists(atPath: url.path) else { return 0 }
    try? FileManager.default.removeItem(at: url)
    return size
  }

  private static func fileSize(at url: URL) -> Int64 {
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
          let size = values.fileSize else {
      return 0
    }
    return Int64(size)
  }

  private static func directoryByteSize(at directory: URL) -> Int64 {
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

  private static func performEvictionPass(in baseCacheDir: URL, maxSizeBytes: Int64) -> Int64? {
    guard let enumerator = FileManager.default.enumerator(
      at: baseCacheDir,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else { return nil }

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
