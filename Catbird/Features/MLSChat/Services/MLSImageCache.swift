import CatbirdMLSCore
import CryptoKit
import Foundation
import ImageIO
import Security
import os
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Two-tier cache for decrypted MLS images:
/// - Fast `OSAllocatedUnfairLock`-guarded memory tier for decoded `Sendable` `CGImage` thumbnails
///   and account revisions so hits never block behind disk I/O or eviction.
/// - Dedicated background `DiskStore` actor encrypting all cached image files at rest with
///   AES-256-GCM using a per-account 256-bit Keychain key
///   (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, Data Protection Keychain), with
///   incremental byte tracking, coalesced background LRU eviction (200 MB cap across all accounts),
///   and throttled LRU touches.
/// Keyed by blob_id and partitioned by user DID.
final class MLSImageCache: Sendable {
  static let shared = MLSImageCache()
  static let defaultKeychainService = "blue.catbird.mls.image-cache"

  fileprivate static let logger = Logger(subsystem: "blue.catbird", category: "MLSImageCache")
  /// Versioned binary envelope header: 4-byte magic ("CBIM") + 1-byte version.
  internal static let envelopeMagic = Data([0x43, 0x42, 0x49, 0x4D])
  internal static let envelopeVersion: UInt8 = 1
  fileprivate static let envelopeHeaderLength = 5
  /// Header (5B) + AES-GCM nonce (12B) + AES-GCM tag (16B).
  fileprivate static let minimumEnvelopeLength = 5 + 12 + 16
  fileprivate static let keyByteCount = 32
  /// Hidden sentinel so background eviction (which skips hidden files) ignores it.
  fileprivate static let formatMarkerFileName = ".cache-format-v1"
  fileprivate static let aadDomain = Data("catbird.mls.image-cache.v1".utf8)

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

  /// Triggers one-time startup migration of legacy plaintext cache files off the main thread.
  @discardableResult
  static func migrateLegacyCacheInBackground() -> Task<Void, Never> {
    Task.detached(priority: .utility) {
      _ = MLSImageCache.shared
    }
  }

  private init() {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let baseCacheDir = caches.appendingPathComponent("mls-images", isDirectory: true)
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(baseCacheDir, logger: Self.logger)
    Self.migrateLegacyPlaintextFilesIfNeeded(in: baseCacheDir)
    self.diskStore = DiskStore(
      baseCacheDir: baseCacheDir,
      maxSizeBytes: 200 * 1024 * 1024,
      keychainBackend: SystemKeychainBackend(),
      keychainService: Self.defaultKeychainService,
      keychainAccessGroup: nil
    )
  }

  /// Internal initializer for isolated unit tests.
  internal init(
    baseCacheDir: URL,
    maxSizeBytes: Int64 = 200 * 1024 * 1024,
    keychainBackend: any KeychainBackend = SystemKeychainBackend(),
    keychainService: String = MLSImageCache.defaultKeychainService,
    keychainAccessGroup: String? = nil
  ) {
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(baseCacheDir, logger: Self.logger)
    Self.migrateLegacyPlaintextFilesIfNeeded(in: baseCacheDir)
    self.diskStore = DiskStore(
      baseCacheDir: baseCacheDir,
      maxSizeBytes: maxSizeBytes,
      keychainBackend: keychainBackend,
      keychainService: keychainService,
      keychainAccessGroup: keychainAccessGroup
    )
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

  fileprivate static func normalizedAccountDID(_ userDID: String) -> String {
    userDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  internal static func keyAccountIdentifier(for userDID: String) -> String {
    let normalized = normalizedAccountDID(userDID)
    let digest = SHA256.hash(data: Data(normalized.utf8))
    let hash = digest.map { String(format: "%02x", $0) }.joined()
    return "imgcache:\(hash)"
  }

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

  // MARK: - Envelope Format & Startup Migration

  fileprivate static func isValidEnvelopePrefix(_ data: Data) -> Bool {
    guard data.count >= minimumEnvelopeLength else { return false }
    guard data.prefix(envelopeMagic.count) == envelopeMagic else { return false }
    let versionIndex = data.index(data.startIndex, offsetBy: envelopeMagic.count)
    return data[versionIndex] == envelopeVersion
  }

  fileprivate static func hasValidEnvelopeHeader(at fileURL: URL) -> Bool {
    guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
          let fileSize = values.fileSize,
          fileSize >= minimumEnvelopeLength
    else { return false }
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
    defer { try? handle.close() }
    guard let header = try? handle.read(upToCount: envelopeHeaderLength),
          header.count == envelopeHeaderLength
    else { return false }
    guard header.prefix(envelopeMagic.count) == envelopeMagic else { return false }
    let versionIndex = header.index(header.startIndex, offsetBy: envelopeMagic.count)
    return header[versionIndex] == envelopeVersion
  }

  fileprivate static func writeFormatMarker(in baseCacheDir: URL) {
    let markerURL = baseCacheDir.appendingPathComponent(formatMarkerFileName)
    #if os(iOS)
    let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    let writeOptions: Data.WritingOptions = [.atomic]
    #endif
    try? Data([envelopeVersion]).write(to: markerURL, options: writeOptions)
    LocalCacheFileProtection.protect(markerURL, logger: logger)
  }

  private static func migrateLegacyPlaintextFilesIfNeeded(in baseCacheDir: URL) {
    let markerURL = baseCacheDir.appendingPathComponent(formatMarkerFileName)
    guard !FileManager.default.fileExists(atPath: markerURL.path) else { return }

    var removedCount = 0
    var directories: [URL] = []

    if let enumerator = FileManager.default.enumerator(
      at: baseCacheDir,
      includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
      options: []
    ) {
      for case let itemURL as URL in enumerator {
        if itemURL.lastPathComponent == formatMarkerFileName { continue }
        let isDir = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if isDir {
          directories.append(itemURL)
        } else if !hasValidEnvelopeHeader(at: itemURL) {
          if (try? FileManager.default.removeItem(at: itemURL)) != nil {
            removedCount += 1
          }
        } else {
          LocalCacheFileProtection.protect(itemURL, logger: logger)
        }
      }
    }

    // Remove empty legacy directories deepest-first and protect any remaining directories.
    for dirURL in directories.sorted(by: { $0.path.count > $1.path.count }) {
      let contents = (try? FileManager.default.contentsOfDirectory(atPath: dirURL.path)) ?? []
      if contents.isEmpty {
        try? FileManager.default.removeItem(at: dirURL)
      } else {
        LocalCacheFileProtection.protect(dirURL, logger: logger)
      }
    }

    writeFormatMarker(in: baseCacheDir)
    if removedCount > 0 {
      logger.info("Removed \(removedCount) legacy plaintext MLS image cache file(s) during migration")
    }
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
  /// `knownData` / encrypted disk cache off `@MainActor`.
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

  /// Retrieve downsampled thumbnail from memory cache or decode from knownData / encrypted disk cache.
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

  /// Retrieve full-resolution image as a `Sendable` `CGImage` from encrypted disk cache off `@MainActor`.
  func getOriginalCGImage(blobId: String, userDID: String) async -> CGImage? {
    guard let data = await getOriginalData(blobId: blobId, userDID: userDID) else { return nil }
    return await Self.decodeFullResolutionCGImage(from: data)
  }

  /// Retrieve full-resolution image from encrypted disk cache.
  func getOriginal(blobId: String, userDID: String) async -> PlatformImage? {
    guard let cgImage = await getOriginalCGImage(blobId: blobId, userDID: userDID) else { return nil }
    return Self.platformImage(from: cgImage)
  }

  /// Retrieve original decrypted bytes from encrypted disk cache.
  func getOriginalData(blobId: String, userDID: String) async -> Data? {
    guard !userDID.isEmpty, !blobId.isEmpty else { return nil }
    return await diskStore.readData(blobId: blobId, userDID: userDID)
  }

  // MARK: - Public Write & Purge API

  /// Encrypt and save original decrypted bytes to disk cache. Fails closed without writing if Keychain is unavailable.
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

  /// Remove the encrypted bytes and every downsampled variant of specific blobs, for a message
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

  /// Purge all cached images and destroy the per-account encryption key (called on logout or account removal).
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

  /// Purge all cached images and destroy all cache encryption keys across all accounts.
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

// MARK: - Background Encrypted Disk Tier

private actor DiskStore {
  private let baseCacheDir: URL
  private let maxSizeBytes: Int64
  private let keychainBackend: any KeychainBackend
  private let keychainService: String
  private let keychainAccessGroup: String?
  private let touchThrottleInterval: TimeInterval = 60
  private let maxTrackedTouchEntries = 1000

  private var trackedBytes: Int64 = 0
  private var initialScanCompleted = false
  private var initialScanTask: Task<Void, Never>?
  private var bytesDeltaDuringInitialScan: Int64 = 0

  private var evictionTask: Task<Void, Never>?
  private var bytesDeltaDuringEviction: Int64 = 0

  private var purgeGeneration: UInt64 = 0
  private var lastTouchDates: [String: Date] = [:]
  private var knownKeyAccounts: Set<String> = []

  init(
    baseCacheDir: URL,
    maxSizeBytes: Int64,
    keychainBackend: any KeychainBackend,
    keychainService: String,
    keychainAccessGroup: String?
  ) {
    self.baseCacheDir = baseCacheDir
    self.maxSizeBytes = maxSizeBytes
    self.keychainBackend = keychainBackend
    self.keychainService = keychainService
    self.keychainAccessGroup = keychainAccessGroup
  }

  private func userCacheDirURL(for userDID: String) -> URL {
    baseCacheDir.appendingPathComponent(MLSImageCache.sanitizedDID(userDID), isDirectory: true)
  }

  private func ensureUserCacheDir(for userDID: String) -> URL {
    let dir = userCacheDirURL(for: userDID)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(dir, logger: MLSImageCache.logger)
    return dir
  }

  // MARK: - Keychain & Envelope Encryption

  private enum KeyLookupResult {
    case found(SymmetricKey)
    case notFound
    case unavailable(OSStatus)
  }

  private func baseKeychainQuery(account: String) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account,
      kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
    ]
    if let keychainAccessGroup, !keychainAccessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = keychainAccessGroup
    }
    return query
  }

  private func loadExistingKey(for userDID: String) -> KeyLookupResult {
    let account = MLSImageCache.keyAccountIdentifier(for: userDID)
    var query = baseKeychainQuery(account: account)
    query[kSecReturnData as String] = kCFBooleanTrue
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    let (status, result) = keychainBackend.copyMatching(query)
    if status == errSecItemNotFound {
      return .notFound
    }
    guard status == errSecSuccess else {
      MLSImageCache.logger.error("Keychain read failed for MLS image cache key (OSStatus \(status))")
      return .unavailable(status)
    }
    guard let keyData = result as? Data, keyData.count == MLSImageCache.keyByteCount else {
      MLSImageCache.logger.error("Corrupt MLS image cache key length in Keychain; failing closed")
      return .unavailable(errSecDecode)
    }
    knownKeyAccounts.insert(account)
    return .found(SymmetricKey(data: keyData))
  }

  private func loadOrCreateKey(for userDID: String) -> SymmetricKey? {
    switch loadExistingKey(for: userDID) {
    case .found(let key):
      return key
    case .unavailable:
      return nil
    case .notFound:
      break
    }

    var generated = Data(count: MLSImageCache.keyByteCount)
    let rngStatus = generated.withUnsafeMutableBytes { rawBuffer -> Int32 in
      guard let base = rawBuffer.baseAddress else { return errSecParam }
      return SecRandomCopyBytes(kSecRandomDefault, MLSImageCache.keyByteCount, base)
    }
    guard rngStatus == errSecSuccess else {
      MLSImageCache.logger.error("SecRandomCopyBytes failed for MLS image cache key (status \(rngStatus))")
      return nil
    }

    let account = MLSImageCache.keyAccountIdentifier(for: userDID)
    var addAttrs = baseKeychainQuery(account: account)
    addAttrs[kSecValueData as String] = generated
    addAttrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    addAttrs[kSecAttrSynchronizable as String] = kCFBooleanFalse

    let status = keychainBackend.add(addAttrs)
    if status == errSecDuplicateItem {
      if case .found(let raced) = loadExistingKey(for: userDID) {
        return raced
      }
      return nil
    }
    guard status == errSecSuccess else {
      MLSImageCache.logger.error("Keychain add failed for MLS image cache key (OSStatus \(status))")
      return nil
    }
    knownKeyAccounts.insert(account)
    return SymmetricKey(data: generated)
  }

  private func deleteKey(for userDID: String) {
    let account = MLSImageCache.keyAccountIdentifier(for: userDID)
    knownKeyAccounts.remove(account)
    let status = keychainBackend.delete(baseKeychainQuery(account: account))
    if status != errSecSuccess && status != errSecItemNotFound {
      MLSImageCache.logger.error("Keychain delete failed for MLS image cache key (OSStatus \(status))")
    }
  }

  private func deleteAllKeys() {
    var deletedAccounts = Set<String>()

    var listQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
      kSecReturnAttributes as String: kCFBooleanTrue as Any,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    if let keychainAccessGroup, !keychainAccessGroup.isEmpty {
      listQuery[kSecAttrAccessGroup as String] = keychainAccessGroup
    }

    let (listStatus, result) = keychainBackend.copyMatching(listQuery)
    if listStatus == errSecSuccess {
      let rows: [[String: Any]]
      if let multiple = result as? [[String: Any]] {
        rows = multiple
      } else if let single = result as? [String: Any] {
        rows = [single]
      } else {
        rows = []
      }
      for row in rows {
        if let account = row[kSecAttrAccount as String] as? String,
           deletedAccounts.insert(account).inserted
        {
          let status = keychainBackend.delete(baseKeychainQuery(account: account))
          if status != errSecSuccess && status != errSecItemNotFound {
            MLSImageCache.logger.error("Keychain delete failed during purgeAll (OSStatus \(status))")
          }
        }
      }
    }

    for account in knownKeyAccounts where deletedAccounts.insert(account).inserted {
      let status = keychainBackend.delete(baseKeychainQuery(account: account))
      if status != errSecSuccess && status != errSecItemNotFound {
        MLSImageCache.logger.error("Keychain delete failed for tracked account during purgeAll (OSStatus \(status))")
      }
    }
    knownKeyAccounts.removeAll()

    var serviceDeleteQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
    ]
    if let keychainAccessGroup, !keychainAccessGroup.isEmpty {
      serviceDeleteQuery[kSecAttrAccessGroup as String] = keychainAccessGroup
    }
    let serviceStatus = keychainBackend.delete(serviceDeleteQuery)
    if serviceStatus != errSecSuccess && serviceStatus != errSecItemNotFound {
      MLSImageCache.logger.debug("Service-level Keychain delete returned OSStatus \(serviceStatus)")
    }
  }

  /// Domain-separated, length-prefixed associated data binding account DID and blob ID
  /// so ciphertext cannot be transplanted across accounts or blobs.
  private func associatedData(userDID: String, blobId: String) -> Data {
    let didBytes = Data(MLSImageCache.normalizedAccountDID(userDID).utf8)
    let blobBytes = Data(blobId.utf8)
    var aad = Data(capacity: MLSImageCache.aadDomain.count + 8 + didBytes.count + blobBytes.count)
    aad.append(MLSImageCache.aadDomain)
    var didLength = UInt32(didBytes.count).bigEndian
    var blobLength = UInt32(blobBytes.count).bigEndian
    withUnsafeBytes(of: &didLength) { aad.append(contentsOf: $0) }
    aad.append(didBytes)
    withUnsafeBytes(of: &blobLength) { aad.append(contentsOf: $0) }
    aad.append(blobBytes)
    return aad
  }

  private func seal(_ plaintext: Data, using key: SymmetricKey, userDID: String, blobId: String) -> Data? {
    do {
      let nonce = AES.GCM.Nonce()
      let aad = associatedData(userDID: userDID, blobId: blobId)
      let sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
      guard let combined = sealedBox.combined else { return nil }
      var envelope = Data(capacity: MLSImageCache.envelopeHeaderLength + combined.count)
      envelope.append(MLSImageCache.envelopeMagic)
      envelope.append(MLSImageCache.envelopeVersion)
      envelope.append(combined)
      return envelope
    } catch {
      MLSImageCache.logger.error("AES-GCM seal failed for MLS image cache: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private func open(_ envelope: Data, using key: SymmetricKey, userDID: String, blobId: String) -> Data? {
    guard MLSImageCache.isValidEnvelopePrefix(envelope) else { return nil }
    do {
      let combinedStart = envelope.index(envelope.startIndex, offsetBy: MLSImageCache.envelopeHeaderLength)
      let sealedBox = try AES.GCM.SealedBox(combined: envelope[combinedStart...])
      let aad = associatedData(userDID: userDID, blobId: blobId)
      return try AES.GCM.open(sealedBox, using: key, authenticating: aad)
    } catch {
      MLSImageCache.logger.debug("AES-GCM open failed for MLS image cache: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  // MARK: - Disk Operations

  func readData(blobId: String, userDID: String) -> Data? {
    let dir = userCacheDirURL(for: userDID)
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

    guard let rawData = try? Data(contentsOf: fileURL) else { return nil }
    guard MLSImageCache.isValidEnvelopePrefix(rawData) else {
      let removed = Self.removeFileReturningSize(at: fileURL)
      lastTouchDates.removeValue(forKey: fileURL.path)
      if removed > 0 { recordByteDelta(-removed) }
      return nil
    }

    switch loadExistingKey(for: userDID) {
    case .unavailable:
      return nil
    case .notFound:
      let removed = Self.removeFileReturningSize(at: fileURL)
      lastTouchDates.removeValue(forKey: fileURL.path)
      if removed > 0 { recordByteDelta(-removed) }
      return nil
    case .found(let key):
      guard let plaintext = open(rawData, using: key, userDID: userDID, blobId: blobId) else {
        let removed = Self.removeFileReturningSize(at: fileURL)
        lastTouchDates.removeValue(forKey: fileURL.path)
        if removed > 0 { recordByteDelta(-removed) }
        return nil
      }
      scheduleLRUTouchIfNeeded(for: fileURL)
      return plaintext
    }
  }

  func write(
    blobId: String,
    userDID: String,
    imageData: Data,
    isStillValid: @Sendable () -> Bool
  ) -> Bool {
    guard isStillValid() else { return false }
    guard let key = loadOrCreateKey(for: userDID) else { return false }
    guard let envelope = seal(imageData, using: key, userDID: userDID, blobId: blobId) else { return false }

    let fileURL = ensureUserCacheDir(for: userDID).appendingPathComponent(MLSImageCache.diskFileName(for: blobId))
    let existingSize = Self.fileSize(at: fileURL)
    #if os(iOS)
    let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    let writeOptions: Data.WritingOptions = [.atomic]
    #endif
    do {
      try envelope.write(to: fileURL, options: writeOptions)
    } catch {
      MLSImageCache.logger.error("Failed to write encrypted MLS image cache file: \(error.localizedDescription, privacy: .public)")
      return false
    }
    LocalCacheFileProtection.protect(fileURL, logger: MLSImageCache.logger)

    let delta = Int64(envelope.count) - existingSize
    recordByteDelta(delta)
    startInitialScanIfNeeded()
    scheduleEvictionIfNeeded()
    return true
  }

  func remove(blobIds: [String], userDID: String) {
    let dir = userCacheDirURL(for: userDID)
    guard FileManager.default.fileExists(atPath: dir.path) else { return }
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
    let dir = userCacheDirURL(for: userDID)
    let dirPrefix = dir.path.hasSuffix("/") ? dir.path : dir.path + "/"
    let removedBytes = Self.directorySize(at: dir)
    try? FileManager.default.removeItem(at: dir)
    deleteKey(for: userDID)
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
    deleteAllKeys()
    try? FileManager.default.removeItem(at: baseCacheDir)
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(baseCacheDir, logger: MLSImageCache.logger)
    MLSImageCache.writeFormatMarker(in: baseCacheDir)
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
    if lastTouchDates.count >= maxTrackedTouchEntries {
      let cutoff = now.addingTimeInterval(-touchThrottleInterval)
      lastTouchDates = lastTouchDates.filter { $0.value > cutoff }
      if lastTouchDates.count >= maxTrackedTouchEntries {
        lastTouchDates.removeAll(keepingCapacity: true)
      }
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
