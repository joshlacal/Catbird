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

/// LRU disk cache for decrypted MLS images with a size-keyed in-memory thumbnail tier.
/// Keyed by blob_id and partitioned by user DID, 200MB max disk across all accounts.
/// All cached image files are encrypted at rest with AES-256-GCM using a per-account
/// 256-bit Keychain key (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
actor MLSImageCache {
  static let shared = MLSImageCache()
  static let defaultKeychainService = "blue.catbird.mls.image-cache"

  private static let logger = Logger(subsystem: "blue.catbird", category: "MLSImageCache")
  /// Versioned binary envelope header: 4-byte magic ("CBIM") + 1-byte version.
  internal static let envelopeMagic = Data([0x43, 0x42, 0x49, 0x4D])
  internal static let envelopeVersion: UInt8 = 1
  private static let envelopeHeaderLength = 5
  /// Header (5B) + AES-GCM nonce (12B) + AES-GCM tag (16B).
  private static let minimumEnvelopeLength = 5 + 12 + 16
  private static let keyByteCount = 32
  /// Hidden sentinel so `evictIfNeeded()` (which skips hidden files) ignores it.
  private static let formatMarkerFileName = ".cache-format-v1"
  private static let aadDomain = Data("catbird.mls.image-cache.v1".utf8)

  private let baseCacheDir: URL
  private let keychainBackend: any KeychainBackend
  private let keychainService: String
  private let keychainAccessGroup: String?
  private let maxSizeBytes: Int64 = 200 * 1024 * 1024
  private let thumbnailMemoryCache: NSCache<NSString, PlatformImage> = {
    let cache = NSCache<NSString, PlatformImage>()
    cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB memory limit
    cache.countLimit = 250
    return cache
  }()

  /// Keys inserted into the thumbnail tier, so one blob's size variants can be removed together.
  /// NSCache may evict entries on its own; a stale key here only costs a no-op removal.
  private var thumbnailKeys: Set<String> = []
  private var accountRevisions: [String: UUID] = [:]
  private var knownKeyAccounts: Set<String> = []

  /// Triggers one-time startup migration of legacy plaintext cache files off the main thread.
  @discardableResult
  static func migrateLegacyCacheInBackground() -> Task<Void, Never> {
    Task.detached(priority: .utility) {
      _ = MLSImageCache.shared
    }
  }

  func revision(for userDID: String) -> UUID {
    if let revision = accountRevisions[userDID] { return revision }
    let revision = UUID()
    accountRevisions[userDID] = revision
    return revision
  }

  private init() {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    baseCacheDir = caches.appendingPathComponent("mls-images", isDirectory: true)
    keychainBackend = SystemKeychainBackend()
    keychainService = Self.defaultKeychainService
    keychainAccessGroup = nil
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(baseCacheDir, logger: Self.logger)
    Self.migrateLegacyPlaintextFilesIfNeeded(in: baseCacheDir)
  }

  /// Internal initializer for isolated unit tests.
  internal init(
    baseCacheDir: URL,
    keychainBackend: any KeychainBackend = SystemKeychainBackend(),
    keychainService: String = MLSImageCache.defaultKeychainService,
    keychainAccessGroup: String? = nil
  ) {
    self.baseCacheDir = baseCacheDir
    self.keychainBackend = keychainBackend
    self.keychainService = keychainService
    self.keychainAccessGroup = keychainAccessGroup
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(baseCacheDir, logger: Self.logger)
    Self.migrateLegacyPlaintextFilesIfNeeded(in: baseCacheDir)
  }

  // MARK: - Path & Identifier Helpers

  private static func normalizedAccountDID(_ userDID: String) -> String {
    userDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  internal static func keyAccountIdentifier(for userDID: String) -> String {
    let normalized = normalizedAccountDID(userDID)
    let digest = SHA256.hash(data: Data(normalized.utf8))
    let hash = digest.map { String(format: "%02x", $0) }.joined()
    return "imgcache:\(hash)"
  }

  private func sanitizedDID(_ userDID: String) -> String {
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
  private func diskFileName(for blobId: String) -> String {
    let digest = SHA256.hash(data: Data(blobId.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private func isSafeLegacyFileName(_ blobId: String) -> Bool {
    !blobId.isEmpty
      && blobId != "."
      && blobId != ".."
      && !blobId.contains("/")
      && !blobId.contains("\\")
      && !blobId.contains("\0")
  }

  private func userCacheDirURL(for userDID: String) -> URL {
    baseCacheDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
  }

  private func ensureUserCacheDir(for userDID: String) -> URL {
    let dir = userCacheDirURL(for: userDID)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(dir, logger: Self.logger)
    return dir
  }

  private func memoryKey(blobId: String, userDID: String, maxPixelSize: CGFloat) -> String {
    "\(sanitizedDID(userDID))/\(blobId)@\(Int(maxPixelSize.rounded()))"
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
    ]
    if let keychainAccessGroup, !keychainAccessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = keychainAccessGroup
    }
    return query
  }

  private func loadExistingKey(for userDID: String) -> KeyLookupResult {
    let account = Self.keyAccountIdentifier(for: userDID)
    var query = baseKeychainQuery(account: account)
    query[kSecReturnData as String] = kCFBooleanTrue
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    let (status, result) = keychainBackend.copyMatching(query)
    if status == errSecItemNotFound {
      return .notFound
    }
    guard status == errSecSuccess else {
      Self.logger.error("Keychain read failed for MLS image cache key (OSStatus \(status))")
      return .unavailable(status)
    }
    guard let keyData = result as? Data, keyData.count == Self.keyByteCount else {
      Self.logger.error("Corrupt MLS image cache key length in Keychain; failing closed")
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

    var generated = Data(count: Self.keyByteCount)
    let rngStatus = generated.withUnsafeMutableBytes { rawBuffer -> Int32 in
      guard let base = rawBuffer.baseAddress else { return errSecParam }
      return SecRandomCopyBytes(kSecRandomDefault, Self.keyByteCount, base)
    }
    guard rngStatus == errSecSuccess else {
      Self.logger.error("SecRandomCopyBytes failed for MLS image cache key (status \(rngStatus))")
      return nil
    }

    let account = Self.keyAccountIdentifier(for: userDID)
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
      Self.logger.error("Keychain add failed for MLS image cache key (OSStatus \(status))")
      return nil
    }
    knownKeyAccounts.insert(account)
    return SymmetricKey(data: generated)
  }

  private func deleteKey(for userDID: String) {
    let account = Self.keyAccountIdentifier(for: userDID)
    knownKeyAccounts.remove(account)
    let status = keychainBackend.delete(baseKeychainQuery(account: account))
    if status != errSecSuccess && status != errSecItemNotFound {
      Self.logger.error("Keychain delete failed for MLS image cache key (OSStatus \(status))")
    }
  }

  private func deleteAllKeys() {
    var deletedAccounts = Set<String>()

    var listQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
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
            Self.logger.error("Keychain delete failed during purgeAll (OSStatus \(status))")
          }
        }
      }
    }

    for account in knownKeyAccounts where deletedAccounts.insert(account).inserted {
      let status = keychainBackend.delete(baseKeychainQuery(account: account))
      if status != errSecSuccess && status != errSecItemNotFound {
        Self.logger.error("Keychain delete failed for tracked account during purgeAll (OSStatus \(status))")
      }
    }
    knownKeyAccounts.removeAll()

    var serviceDeleteQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
    ]
    if let keychainAccessGroup, !keychainAccessGroup.isEmpty {
      serviceDeleteQuery[kSecAttrAccessGroup as String] = keychainAccessGroup
    }
    let serviceStatus = keychainBackend.delete(serviceDeleteQuery)
    if serviceStatus != errSecSuccess && serviceStatus != errSecItemNotFound {
      Self.logger.debug("Service-level Keychain delete returned OSStatus \(serviceStatus)")
    }
  }

  /// Domain-separated, length-prefixed associated data binding account DID and blob ID
  /// so ciphertext cannot be transplanted across accounts or blobs.
  private func associatedData(userDID: String, blobId: String) -> Data {
    let didBytes = Data(Self.normalizedAccountDID(userDID).utf8)
    let blobBytes = Data(blobId.utf8)
    var aad = Data(capacity: Self.aadDomain.count + 8 + didBytes.count + blobBytes.count)
    aad.append(Self.aadDomain)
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
      var envelope = Data(capacity: Self.envelopeHeaderLength + combined.count)
      envelope.append(Self.envelopeMagic)
      envelope.append(Self.envelopeVersion)
      envelope.append(combined)
      return envelope
    } catch {
      Self.logger.error("AES-GCM seal failed for MLS image cache: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private func open(_ envelope: Data, using key: SymmetricKey, userDID: String, blobId: String) -> Data? {
    guard Self.isValidEnvelopePrefix(envelope) else { return nil }
    do {
      let combinedStart = envelope.index(envelope.startIndex, offsetBy: Self.envelopeHeaderLength)
      let sealedBox = try AES.GCM.SealedBox(combined: envelope[combinedStart...])
      let aad = associatedData(userDID: userDID, blobId: blobId)
      return try AES.GCM.open(sealedBox, using: key, authenticating: aad)
    } catch {
      Self.logger.debug("AES-GCM open failed for MLS image cache: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private static func isValidEnvelopePrefix(_ data: Data) -> Bool {
    guard data.count >= minimumEnvelopeLength else { return false }
    guard data.prefix(envelopeMagic.count) == envelopeMagic else { return false }
    let versionIndex = data.index(data.startIndex, offsetBy: envelopeMagic.count)
    return data[versionIndex] == envelopeVersion
  }

  private static func hasValidEnvelopeHeader(at fileURL: URL) -> Bool {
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

  private static func writeFormatMarker(in baseCacheDir: URL) {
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

  // MARK: - Image Decoding & Caching

  private func computeCost(for image: PlatformImage) -> Int {
    #if os(iOS)
    let scale = image.scale
    let pixelWidth = image.size.width * scale
    let pixelHeight = image.size.height * scale
    return max(Int(pixelWidth * pixelHeight * 4), 1024)
    #else
    if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
      return max(cgImage.width * cgImage.height * 4, 1024)
    }
    return max(Int(image.size.width * image.size.height * 4), 1024)
    #endif
  }

  private func decodeThumbnail(from data: Data, maxPixelSize: CGFloat) -> PlatformImage? {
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
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
      return nil
    }
    #if os(iOS)
    return UIImage(cgImage: cgImage)
    #else
    return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    #endif
  }

  /// Get an image from cache, optionally downsampled to the requested pixel size.
  func get(blobId: String, userDID: String, maxPixelSize: CGFloat? = nil) -> PlatformImage? {
    if let maxPixelSize {
      return getThumbnail(blobId: blobId, userDID: userDID, maxPixelSize: maxPixelSize)
    }
    return getOriginal(blobId: blobId, userDID: userDID)
  }

  /// Retrieve downsampled thumbnail from memory cache or decode from knownData / disk cache
  func getThumbnail(
    blobId: String, userDID: String, maxPixelSize: CGFloat, knownData: Data? = nil, expectedRevision: UUID? = nil
  ) -> PlatformImage? {
    guard !userDID.isEmpty, !blobId.isEmpty, maxPixelSize > 0,
          expectedRevision == nil || expectedRevision == revision(for: userDID) else { return nil }
    let memKey = memoryKey(blobId: blobId, userDID: userDID, maxPixelSize: maxPixelSize)
    if let cached = thumbnailMemoryCache.object(forKey: memKey as NSString) {
      return cached
    }

    guard let data = knownData ?? getOriginalData(blobId: blobId, userDID: userDID) else { return nil }
    guard let thumbnail = decodeThumbnail(from: data, maxPixelSize: maxPixelSize) else { return nil }
    thumbnailMemoryCache.setObject(thumbnail, forKey: memKey as NSString, cost: computeCost(for: thumbnail))
    thumbnailKeys.insert(memKey)
    return thumbnail
  }

  /// Retrieve full-resolution image from disk cache
  func getOriginal(blobId: String, userDID: String) -> PlatformImage? {
    guard let data = getOriginalData(blobId: blobId, userDID: userDID) else { return nil }
    return PlatformImage(data: data)
  }

  /// Retrieve original decrypted bytes from encrypted disk cache
  func getOriginalData(blobId: String, userDID: String) -> Data? {
    guard !userDID.isEmpty, !blobId.isEmpty else { return nil }
    let dir = userCacheDirURL(for: userDID)
    let hashedURL = dir.appendingPathComponent(diskFileName(for: blobId))
    let fileURL: URL
    if FileManager.default.fileExists(atPath: hashedURL.path) {
      fileURL = hashedURL
    } else if isSafeLegacyFileName(blobId) {
      let legacyURL = dir.appendingPathComponent(blobId)
      guard FileManager.default.fileExists(atPath: legacyURL.path) else { return nil }
      fileURL = legacyURL
    } else {
      return nil
    }

    guard let rawData = try? Data(contentsOf: fileURL) else { return nil }
    guard Self.isValidEnvelopePrefix(rawData) else {
      try? FileManager.default.removeItem(at: fileURL)
      return nil
    }

    switch loadExistingKey(for: userDID) {
    case .unavailable:
      return nil
    case .notFound:
      try? FileManager.default.removeItem(at: fileURL)
      return nil
    case .found(let key):
      guard let plaintext = open(rawData, using: key, userDID: userDID, blobId: blobId) else {
        try? FileManager.default.removeItem(at: fileURL)
        return nil
      }
      // Touch file to update access time for LRU
      try? FileManager.default.setAttributes(
        [.modificationDate: Date()], ofItemAtPath: fileURL.path
      )
      return plaintext
    }
  }

  /// Encrypt and save original bytes to disk cache. Fails closed without writing if Keychain is unavailable.
  @discardableResult
  func put(blobId: String, userDID: String, imageData: Data, expectedRevision: UUID? = nil) -> Bool {
    guard !userDID.isEmpty, !blobId.isEmpty,
          expectedRevision == nil || expectedRevision == revision(for: userDID) else { return false }
    guard let key = loadOrCreateKey(for: userDID) else { return false }
    guard let envelope = seal(imageData, using: key, userDID: userDID, blobId: blobId) else { return false }

    let fileURL = ensureUserCacheDir(for: userDID).appendingPathComponent(diskFileName(for: blobId))
    #if os(iOS)
    let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    let writeOptions: Data.WritingOptions = [.atomic]
    #endif
    do {
      try envelope.write(to: fileURL, options: writeOptions)
    } catch {
      Self.logger.error("Failed to write encrypted MLS image cache file: \(error.localizedDescription, privacy: .public)")
      return false
    }
    LocalCacheFileProtection.protect(fileURL, logger: Self.logger)
    evictIfNeeded()
    return true
  }

  /// Remove the decrypted bytes and every downsampled variant of specific blobs, for a message
  /// erased from this device.
  func remove(blobIds: [String], userDID: String) {
    guard !userDID.isEmpty else { return }
    let dir = userCacheDirURL(for: userDID)
    let userPrefix = "\(sanitizedDID(userDID))/"
    for blobId in blobIds where !blobId.isEmpty {
      try? FileManager.default.removeItem(at: dir.appendingPathComponent(diskFileName(for: blobId)))
      if isSafeLegacyFileName(blobId) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(blobId))
      }
      let prefix = "\(userPrefix)\(blobId)@"
      let keys = thumbnailKeys.filter { $0.hasPrefix(prefix) }
      for key in keys {
        thumbnailMemoryCache.removeObject(forKey: key as NSString)
      }
      thumbnailKeys.subtract(keys)
    }
  }

  /// Purge all cached images and destroy the per-account encryption key (called on logout or account removal)
  func purge(for userDID: String) {
    guard !userDID.isEmpty else { return }
    accountRevisions[userDID] = UUID()
    let dir = baseCacheDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
    try? FileManager.default.removeItem(at: dir)
    deleteKey(for: userDID)
    thumbnailMemoryCache.removeAllObjects()
    thumbnailKeys.removeAll()
  }

  /// Purge all cached images and destroy all cache encryption keys across all accounts
  func purgeAll() {
    accountRevisions.removeAll()
    deleteAllKeys()
    try? FileManager.default.removeItem(at: baseCacheDir)
    try? FileManager.default.createDirectory(at: baseCacheDir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(baseCacheDir, logger: Self.logger)
    Self.writeFormatMarker(in: baseCacheDir)
    thumbnailMemoryCache.removeAllObjects()
    thumbnailKeys.removeAll()
  }

  private func evictIfNeeded() {
    guard let enumerator = FileManager.default.enumerator(
      at: baseCacheDir,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else { return }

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

    guard totalSize > maxSizeBytes else { return }

    // Sort oldest first for LRU eviction
    fileInfos.sort { $0.date < $1.date }

    for info in fileInfos {
      guard totalSize > maxSizeBytes else { break }
      try? FileManager.default.removeItem(at: info.url)
      totalSize -= info.size
    }
  }
}
