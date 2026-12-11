import CatbirdMLSCore
import CryptoKit
import Foundation
import ImageIO
import OSLog
import Security
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Encrypted LRU disk cache for decrypted MLS images with a size-keyed in-memory thumbnail tier.
/// Keyed by blob_id and partitioned by user DID, 200MB max disk across all accounts.
/// Disk entries are encrypted at rest with AES-256-GCM using per-account 256-bit Keychain keys.
actor MLSImageCache {
  static let shared = MLSImageCache()

  internal static let defaultKeychainService = "blue.catbird.mls.image-cache"
  private static let envelopeMagic: [UInt8] = [0x4D, 0x4C, 0x49, 0x43] // "MLIC"
  private static let envelopeVersion: UInt8 = 0x01
  private static let envelopeHeaderLength = 5 // 4-byte magic + 1-byte version
  private static let minimumEnvelopeLength = 5 + 12 + 16 // header + 12-byte nonce + 16-byte GCM tag
  private static let migrationMarkerFileName = ".encryption-migration-v1"
  private static let logger = Logger(subsystem: "blue.catbird", category: "MLSImageCache")

  private enum KeyLookupResult {
    case found(SymmetricKey)
    case notFound
    case unavailable(OSStatus)
  }

  private let baseCacheDir: URL
  private let keychainBackend: any KeychainBackend
  private let keychainService: String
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
  private var accountKeys: [String: SymmetricKey] = [:]
  private var protectedAccountDirs: Set<String> = []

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
    Self.prepareBaseCacheDirectory(baseCacheDir)
    Self.migrateLegacyPlaintextFilesIfNeeded(in: baseCacheDir)
  }

  /// Internal initializer for isolated unit tests.
  internal init(
    baseCacheDir: URL,
    keychainBackend: any KeychainBackend = SystemKeychainBackend(),
    keychainService: String = MLSImageCache.defaultKeychainService
  ) {
    self.baseCacheDir = baseCacheDir
    self.keychainBackend = keychainBackend
    self.keychainService = keychainService
    Self.prepareBaseCacheDirectory(baseCacheDir)
    Self.migrateLegacyPlaintextFilesIfNeeded(in: baseCacheDir)
  }

  private static func prepareBaseCacheDirectory(_ dir: URL) {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(dir, logger: logger)
  }

  private static func normalizedDID(_ userDID: String) -> String {
    userDID.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func sanitizedDID(_ userDID: String) -> String {
    Self.normalizedDID(userDID)
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "#", with: "_")
      .replacingOccurrences(of: "?", with: "_")
  }

  internal static func keyAccount(for userDID: String) -> String {
    let digest = SHA256.hash(data: Data(normalizedDID(userDID).utf8))
    let hash = digest.map { String(format: "%02x", $0) }.joined()
    return "imgcache:\(hash)"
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

  private func userCacheDirPath(for userDID: String) -> URL {
    baseCacheDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
  }

  private func userCacheDir(for userDID: String) -> URL {
    let sanitized = sanitizedDID(userDID)
    let dir = baseCacheDir.appendingPathComponent(sanitized, isDirectory: true)
    let needsCreate = !FileManager.default.fileExists(atPath: dir.path)
    if needsCreate {
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    if needsCreate || !protectedAccountDirs.contains(sanitized) {
      LocalCacheFileProtection.protect(dir, logger: Self.logger)
      protectedAccountDirs.insert(sanitized)
    }
    return dir
  }

  private func memoryKey(blobId: String, userDID: String, maxPixelSize: CGFloat) -> String {
    "\(sanitizedDID(userDID))/\(blobId)@\(Int(maxPixelSize.rounded()))"
  }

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

  // MARK: - Keychain Key Management

  private func baseKeychainQuery(account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: account
    ]
  }

  private func loadExistingKey(for userDID: String) -> KeyLookupResult {
    let normalized = Self.normalizedDID(userDID)
    if let cached = accountKeys[normalized] {
      return .found(cached)
    }

    var query = baseKeychainQuery(account: Self.keyAccount(for: normalized))
    query[kSecReturnData as String] = kCFBooleanTrue as Any
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    let (status, result) = keychainBackend.copyMatching(query)
    if status == errSecItemNotFound {
      return .notFound
    }
    guard status == errSecSuccess else {
      Self.logger.error("Keychain lookup for MLS image cache key failed with OSStatus \(status)")
      return .unavailable(status)
    }
    guard let data = result as? Data, data.count == 32 else {
      Self.logger.error("Corrupt MLS image cache key length in Keychain")
      return .unavailable(errSecDecode)
    }

    let key = SymmetricKey(data: data)
    accountKeys[normalized] = key
    return .found(key)
  }

  private func loadOrCreateKey(for userDID: String) -> SymmetricKey? {
    let normalized = Self.normalizedDID(userDID)
    switch loadExistingKey(for: normalized) {
    case .found(let key):
      return key
    case .unavailable:
      return nil
    case .notFound:
      break
    }

    var generated = Data(count: 32)
    let rngStatus = generated.withUnsafeMutableBytes { rawBuffer -> OSStatus in
      guard let base = rawBuffer.baseAddress else { return errSecParam }
      return SecRandomCopyBytes(kSecRandomDefault, 32, base)
    }
    guard rngStatus == errSecSuccess else {
      Self.logger.error("SecRandomCopyBytes failed for MLS image cache key: \(rngStatus)")
      return nil
    }

    var addAttrs = baseKeychainQuery(account: Self.keyAccount(for: normalized))
    addAttrs[kSecValueData as String] = generated
    addAttrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    addAttrs[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any

    let status = keychainBackend.add(addAttrs)
    if status == errSecDuplicateItem {
      if case .found(let raced) = loadExistingKey(for: normalized) {
        return raced
      }
      return nil
    }
    guard status == errSecSuccess else {
      Self.logger.error("Keychain add for MLS image cache key failed with OSStatus \(status)")
      return nil
    }

    let key = SymmetricKey(data: generated)
    accountKeys[normalized] = key
    return key
  }

  private func deleteKey(for userDID: String) {
    let normalized = Self.normalizedDID(userDID)
    accountKeys.removeValue(forKey: normalized)
    let status = keychainBackend.delete(baseKeychainQuery(account: Self.keyAccount(for: normalized)))
    if status != errSecSuccess && status != errSecItemNotFound {
      Self.logger.error("Keychain delete for MLS image cache key failed with OSStatus \(status)")
    }
  }

  private func deleteAllKeys() {
    accountKeys.removeAll()
    let listQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecReturnAttributes as String: kCFBooleanTrue as Any,
      kSecMatchLimit as String: kSecMatchLimitAll
    ]
    let (status, result) = keychainBackend.copyMatching(listQuery)
    if status == errSecSuccess {
      let rows: [[String: Any]]
      if let multi = result as? [[String: Any]] {
        rows = multi
      } else if let single = result as? [String: Any] {
        rows = [single]
      } else {
        rows = []
      }
      for row in rows {
        if let account = row[kSecAttrAccount as String] as? String {
          _ = keychainBackend.delete(baseKeychainQuery(account: account))
        }
      }
    }
    _ = keychainBackend.delete([
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService
    ])
  }

  // MARK: - Envelope Encryption & Legacy Migration

  private static func associatedData(userDID: String, blobId: String) -> Data {
    let didBytes = Data(normalizedDID(userDID).utf8)
    let blobBytes = Data(blobId.utf8)
    var aad = Data(capacity: envelopeHeaderLength + 8 + didBytes.count + blobBytes.count)
    aad.append(contentsOf: envelopeMagic)
    aad.append(envelopeVersion)
    var didLen = UInt32(didBytes.count).bigEndian
    withUnsafeBytes(of: &didLen) { aad.append(contentsOf: $0) }
    aad.append(didBytes)
    var blobLen = UInt32(blobBytes.count).bigEndian
    withUnsafeBytes(of: &blobLen) { aad.append(contentsOf: $0) }
    aad.append(blobBytes)
    return aad
  }

  private static func seal(
    _ plaintext: Data,
    using key: SymmetricKey,
    userDID: String,
    blobId: String
  ) -> Data? {
    let aad = associatedData(userDID: userDID, blobId: blobId)
    guard let sealedBox = try? AES.GCM.seal(
      plaintext,
      using: key,
      nonce: AES.GCM.Nonce(),
      authenticating: aad
    ),
      let combined = sealedBox.combined
    else {
      return nil
    }
    var envelope = Data(capacity: envelopeHeaderLength + combined.count)
    envelope.append(contentsOf: envelopeMagic)
    envelope.append(envelopeVersion)
    envelope.append(combined)
    return envelope
  }

  private static func hasValidEnvelopeHeader(_ data: Data) -> Bool {
    guard data.count >= minimumEnvelopeLength else { return false }
    let header = data.prefix(envelopeHeaderLength)
    let versionIndex = header.index(header.startIndex, offsetBy: 4)
    return header.starts(with: envelopeMagic) && header[versionIndex] == envelopeVersion
  }

  private static func fileHasValidEnvelopeHeader(at url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
          let size = values.fileSize,
          size >= minimumEnvelopeLength,
          let handle = try? FileHandle(forReadingFrom: url)
    else {
      return false
    }
    defer { try? handle.close() }
    guard let prefix = try? handle.read(upToCount: envelopeHeaderLength),
          prefix.count == envelopeHeaderLength
    else {
      return false
    }
    let versionIndex = prefix.index(prefix.startIndex, offsetBy: 4)
    return prefix.starts(with: envelopeMagic) && prefix[versionIndex] == envelopeVersion
  }

  private static func writeMigrationMarker(in baseCacheDir: URL) {
    let markerURL = baseCacheDir.appendingPathComponent(migrationMarkerFileName)
    #if os(iOS)
    let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    let options: Data.WritingOptions = [.atomic]
    #endif
    try? Data([envelopeVersion]).write(to: markerURL, options: options)
    LocalCacheFileProtection.protect(markerURL, logger: logger)
  }

  private static func migrateLegacyPlaintextFilesIfNeeded(in baseCacheDir: URL) {
    let markerURL = baseCacheDir.appendingPathComponent(migrationMarkerFileName)
    guard !FileManager.default.fileExists(atPath: markerURL.path) else { return }

    if let enumerator = FileManager.default.enumerator(
      at: baseCacheDir,
      includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    ) {
      var removedCount = 0
      for case let fileURL as URL in enumerator {
        guard let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey]),
              values.isDirectory == false
        else { continue }
        if !fileHasValidEnvelopeHeader(at: fileURL) {
          try? FileManager.default.removeItem(at: fileURL)
          removedCount += 1
        }
      }
      if removedCount > 0 {
        logger.info("Removed \(removedCount) legacy unencrypted MLS image cache file(s) during startup migration")
      }
    }

    writeMigrationMarker(in: baseCacheDir)
  }

  // MARK: - Public Cache API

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

  /// Retrieve original decrypted bytes from disk cache
  func getOriginalData(blobId: String, userDID: String) -> Data? {
    guard !userDID.isEmpty, !blobId.isEmpty else { return nil }
    let dir = userCacheDirPath(for: userDID)
    let hashedURL = dir.appendingPathComponent(diskFileName(for: blobId))
    if !FileManager.default.fileExists(atPath: hashedURL.path) {
      if isSafeLegacyFileName(blobId) {
        let legacyURL = dir.appendingPathComponent(blobId)
        if FileManager.default.fileExists(atPath: legacyURL.path) {
          try? FileManager.default.removeItem(at: legacyURL)
        }
      }
      return nil
    }

    guard let rawData = try? Data(contentsOf: hashedURL) else { return nil }
    guard Self.hasValidEnvelopeHeader(rawData) else {
      try? FileManager.default.removeItem(at: hashedURL)
      return nil
    }

    let key: SymmetricKey
    switch loadExistingKey(for: userDID) {
    case .found(let existingKey):
      key = existingKey
    case .notFound:
      try? FileManager.default.removeItem(at: hashedURL)
      return nil
    case .unavailable:
      // Fail closed without deleting valid encrypted cache files when Keychain is temporarily locked.
      return nil
    }

    let combined = rawData.dropFirst(Self.envelopeHeaderLength)
    let aad = Self.associatedData(userDID: userDID, blobId: blobId)
    guard let sealedBox = try? AES.GCM.SealedBox(combined: combined),
          let plaintext = try? AES.GCM.open(sealedBox, using: key, authenticating: aad)
    else {
      try? FileManager.default.removeItem(at: hashedURL)
      return nil
    }

    // Touch file to update access time for LRU
    try? FileManager.default.setAttributes(
      [.modificationDate: Date()], ofItemAtPath: hashedURL.path
    )
    return plaintext
  }

  /// Encrypt and save original bytes to disk cache.
  /// Fails closed when Keychain is unavailable by skipping disk persistence rather than writing plaintext.
  @discardableResult
  func put(blobId: String, userDID: String, imageData: Data, expectedRevision: UUID? = nil) -> Bool {
    guard !userDID.isEmpty, !blobId.isEmpty,
          expectedRevision == nil || expectedRevision == revision(for: userDID) else { return false }

    guard let key = loadOrCreateKey(for: userDID),
          let envelope = Self.seal(imageData, using: key, userDID: userDID, blobId: blobId)
    else {
      return true
    }

    let fileURL = userCacheDir(for: userDID).appendingPathComponent(diskFileName(for: blobId))
    #if os(iOS)
    let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
    #else
    let writeOptions: Data.WritingOptions = [.atomic]
    #endif
    do {
      try envelope.write(to: fileURL, options: writeOptions)
      LocalCacheFileProtection.protect(fileURL, logger: Self.logger)
      evictIfNeeded()
    } catch {
      Self.logger.debug("Could not persist encrypted MLS image cache file: \(error.localizedDescription, privacy: .public)")
    }
    return true
  }

  /// Remove the decrypted bytes and every downsampled variant of specific blobs, for a message
  /// erased from this device.
  func remove(blobIds: [String], userDID: String) {
    guard !userDID.isEmpty else { return }
    let dir = userCacheDirPath(for: userDID)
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

  /// Purge all cached images and the per-account encryption key for a specific user DID
  /// (called on logout or account removal).
  func purge(for userDID: String) {
    guard !userDID.isEmpty else { return }
    accountRevisions[userDID] = UUID()
    deleteKey(for: userDID)
    let sanitized = sanitizedDID(userDID)
    protectedAccountDirs.remove(sanitized)
    let dir = baseCacheDir.appendingPathComponent(sanitized, isDirectory: true)
    try? FileManager.default.removeItem(at: dir)
    thumbnailMemoryCache.removeAllObjects()
    thumbnailKeys.removeAll()
  }

  /// Purge all cached images and encryption keys across all accounts.
  func purgeAll() {
    accountRevisions.removeAll()
    protectedAccountDirs.removeAll()
    deleteAllKeys()
    try? FileManager.default.removeItem(at: baseCacheDir)
    Self.prepareBaseCacheDirectory(baseCacheDir)
    Self.writeMigrationMarker(in: baseCacheDir)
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
