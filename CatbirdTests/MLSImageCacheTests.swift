import CatbirdMLSCore
import CoreGraphics
import CryptoKit
import Foundation
import Security
import Testing
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
@testable import Catbird

/// Thread-safe in-memory `KeychainBackend` for `MLSImageCache` unit tests.
/// Avoids mutating the system Keychain and supports simulating a locked Keychain.
internal final class MLSImageCacheTestKeychainBackend: KeychainBackend, @unchecked Sendable {
  struct StoredItem: Sendable {
    let service: String
    let account: String
    let data: Data
    let accessible: String?
    let synchronizable: Bool?
  }

  private let lock = NSLock()
  private var items: [String: StoredItem] = [:]
  private var _isLocked = false

  var isLocked: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return _isLocked
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      _isLocked = newValue
    }
  }

  private func storageKey(service: String, account: String) -> String {
    "\(service)|\(account)"
  }

  func add(_ attributes: [String: Any]) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    if _isLocked { return errSecInteractionNotAllowed }
    guard let service = attributes[kSecAttrService as String] as? String,
          let account = attributes[kSecAttrAccount as String] as? String,
          let data = attributes[kSecValueData as String] as? Data
    else {
      return errSecParam
    }
    let key = storageKey(service: service, account: account)
    if items[key] != nil { return errSecDuplicateItem }
    let accessible = attributes[kSecAttrAccessible as String] as? String
    let synchronizable: Bool?
    if let cfBool = attributes[kSecAttrSynchronizable as String] as? Bool {
      synchronizable = cfBool
    } else if let number = attributes[kSecAttrSynchronizable as String] as? NSNumber {
      synchronizable = number.boolValue
    } else {
      synchronizable = nil
    }
    items[key] = StoredItem(
      service: service,
      account: account,
      data: data,
      accessible: accessible,
      synchronizable: synchronizable
    )
    return errSecSuccess
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
    lock.lock()
    defer { lock.unlock() }
    if _isLocked { return (errSecInteractionNotAllowed, nil) }
    guard let service = query[kSecAttrService as String] as? String else {
      return (errSecParam, nil)
    }

    if let matchLimit = query[kSecMatchLimit as String] as? String,
       matchLimit == (kSecMatchLimitAll as String)
    {
      let matching = items.values.filter { $0.service == service }
      if matching.isEmpty { return (errSecItemNotFound, nil) }
      let rows: [[String: Any]] = matching.map { item in
        [
          kSecAttrService as String: item.service,
          kSecAttrAccount as String: item.account
        ]
      }
      return (errSecSuccess, rows as NSArray)
    }

    guard let account = query[kSecAttrAccount as String] as? String else {
      return (errSecParam, nil)
    }
    guard let item = items[storageKey(service: service, account: account)] else {
      return (errSecItemNotFound, nil)
    }
    return (errSecSuccess, item.data as CFData)
  }

  func update(_ query: [String: Any], _ attributesToUpdate: [String: Any]) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    if _isLocked { return errSecInteractionNotAllowed }
    guard let service = query[kSecAttrService as String] as? String,
          let account = query[kSecAttrAccount as String] as? String
    else {
      return errSecParam
    }
    let key = storageKey(service: service, account: account)
    guard let existing = items[key] else { return errSecItemNotFound }
    guard let data = attributesToUpdate[kSecValueData as String] as? Data else { return errSecParam }
    items[key] = StoredItem(
      service: existing.service,
      account: existing.account,
      data: data,
      accessible: (attributesToUpdate[kSecAttrAccessible as String] as? String) ?? existing.accessible,
      synchronizable: existing.synchronizable
    )
    return errSecSuccess
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    if _isLocked { return errSecInteractionNotAllowed }
    guard let service = query[kSecAttrService as String] as? String else {
      return errSecParam
    }
    if let account = query[kSecAttrAccount as String] as? String {
      let removed = items.removeValue(forKey: storageKey(service: service, account: account))
      return removed == nil ? errSecItemNotFound : errSecSuccess
    }
    let keysToRemove = items.compactMap { entry in
      entry.value.service == service ? entry.key : nil
    }
    if keysToRemove.isEmpty { return errSecItemNotFound }
    for key in keysToRemove {
      items.removeValue(forKey: key)
    }
    return errSecSuccess
  }

  func storedItems(forService service: String = MLSImageCache.defaultKeychainService) -> [StoredItem] {
    lock.lock()
    defer { lock.unlock() }
    return items.values.filter { $0.service == service }
  }

  func storedItem(
    service: String = MLSImageCache.defaultKeychainService,
    account: String
  ) -> StoredItem? {
    lock.lock()
    defer { lock.unlock() }
    return items[storageKey(service: service, account: account)]
  }
}

@Suite("MLS Image Cache Tests", .serialized)
struct MLSImageCacheTests {

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("MLSImageCacheTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func hashedFileName(for blobId: String) -> String {
    let digest = SHA256.hash(data: Data(blobId.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private func sanitizedDID(_ userDID: String) -> String {
    userDID
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "#", with: "_")
      .replacingOccurrences(of: "?", with: "_")
  }

  private func nonHiddenFiles(in directory: URL) -> [URL] {
    guard let enumerator = FileManager.default.enumerator(
      at: directory,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else { return [] }
    var files: [URL] = []
    for case let fileURL as URL in enumerator {
      if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false {
        files.append(fileURL)
      }
    }
    return files
  }

  private func createTestImageData(width: Int, height: Int) -> Data {
    #if os(iOS)
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
    let image = renderer.image { ctx in
      ctx.cgContext.setFillColor(UIColor.systemBlue.cgColor)
      ctx.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    return image.pngData()!
    #else
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .calibratedRGB,
      bytesPerRow: 0, bitsPerPixel: 0
    )!
    return rep.representation(using: .png, properties: [:])!
    #endif
  }

  @Test("MLSImageCache decodes a bounded thumbnail and retrieves the original")
  func testMLSImageCacheThumbnailTier() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:user_\(UUID().uuidString)"
    let blobID = "blob_large_\(UUID().uuidString)"

    // 1. Create a 400x400 image
    let largeImageData = createTestImageData(width: 400, height: 400)
    await cache.put(blobId: blobID, userDID: userDID, imageData: largeImageData)

    // 2. Request a 100px max thumbnail
    let thumbnail = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 100)
    #expect(thumbnail != nil)

    if let thumb = thumbnail {
      #if os(iOS)
      let width = thumb.size.width * thumb.scale
      let height = thumb.size.height * thumb.scale
      #else
      let width = thumb.size.width
      let height = thumb.size.height
      #endif
      #expect(width <= 100.0)
      #expect(height <= 100.0)
    }

    // Request full-resolution original from encrypted disk cache
    let original = await cache.getOriginal(blobId: blobID, userDID: userDID)
    #expect(original != nil)
    if let orig = original {
      #if os(iOS)
      let origWidth = orig.size.width * orig.scale
      let origHeight = orig.size.height * orig.scale
      #else
      let origWidth = orig.size.width
      let origHeight = orig.size.height
      #endif
      #expect(origWidth >= 400.0)
      #expect(origHeight >= 400.0)
    }

    await cache.purge(for: userDID)
  }

  @Test("MLSImageCache produces downsampled thumbnail from known bytes without disk source")
  func testMLSImageCacheThumbnailFromKnownBytes() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:known_bytes_\(UUID().uuidString)"
    let blobID = "blob_known_\(UUID().uuidString)"

    // 1. Prepare raw image data without saving to disk cache
    let imageData = createTestImageData(width: 300, height: 300)

    // Verify disk has no data for this blob
    let diskDataBefore = await cache.getOriginalData(blobId: blobID, userDID: userDID)
    #expect(diskDataBefore == nil)

    // 2. Decode thumbnail by passing knownData directly
    let thumbnail = await cache.getThumbnail(
      blobId: blobID,
      userDID: userDID,
      maxPixelSize: 100,
      knownData: imageData
    )
    #expect(thumbnail != nil)

    if let thumb = thumbnail {
      #if os(iOS)
      let width = thumb.size.width * thumb.scale
      let height = thumb.size.height * thumb.scale
      #else
      let width = thumb.size.width
      let height = thumb.size.height
      #endif
      #expect(width <= 100.0)
      #expect(height <= 100.0)
    }

    // 3. Verify disk remains empty (thumbnail was created purely in-memory from known bytes)
    let diskOriginal = await cache.getOriginal(blobId: blobID, userDID: userDID)
    #expect(diskOriginal == nil)

    // 4. Verify subsequent lookup hits in-memory tier without passing knownData or disk source
    let memoryCached = await cache.getThumbnail(
      blobId: blobID,
      userDID: userDID,
      maxPixelSize: 100
    )
    #expect(memoryCached != nil)

    await cache.purge(for: userDID)
  }

  @Test("MLSImageCache purge clears memory, disk, and Keychain key")
  func testMLSImageCachePurge() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:purge_user_\(UUID().uuidString)"
    let blobID = "blob_purge_\(UUID().uuidString)"

    let testData = createTestImageData(width: 200, height: 200)
    await cache.put(blobId: blobID, userDID: userDID, imageData: testData)
    #expect(keychain.storedItem(account: MLSImageCache.keyAccount(for: userDID)) != nil)

    // Warm memory cache
    _ = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 80)

    let beforePurge = await cache.revision(for: userDID)
    await cache.purge(for: userDID)

    // Keychain key must be deleted for cryptographic erasure
    #expect(keychain.storedItem(account: MLSImageCache.keyAccount(for: userDID)) == nil)
    #expect(nonHiddenFiles(in: tempDir).isEmpty)

    let staleWriteAccepted = await cache.put(
      blobId: blobID, userDID: userDID, imageData: testData, expectedRevision: beforePurge
    )
    #expect(!staleWriteAccepted)
    let staleThumbnail = await cache.getThumbnail(
      blobId: blobID, userDID: userDID, maxPixelSize: 80, knownData: testData, expectedRevision: beforePurge
    )
    #expect(staleThumbnail == nil)

    // Both thumbnail and original must be nil
    let thumbAfterPurge = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 80)
    let origAfterPurge = await cache.getOriginal(blobId: blobID, userDID: userDID)

    #expect(thumbAfterPurge == nil)
    #expect(origAfterPurge == nil)
  }

  @Test("Disk cache stores encrypted envelopes with no PNG, JPEG, or WebP headers")
  func testDiskFilesAreEncryptedWithNoImageMagicHeaders() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:encrypted_disk_user"
    let pngBytes = createTestImageData(width: 64, height: 64)
    let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]) + Data("JFIF-payload-secret".utf8)
    let webpBytes = Data("RIFF".utf8) + Data([0x24, 0x00, 0x00, 0x00]) + Data("WEBPVP8 secret".utf8)

    await cache.put(blobId: "blob-png", userDID: userDID, imageData: pngBytes)
    await cache.put(blobId: "blob-jpeg", userDID: userDID, imageData: jpegBytes)
    await cache.put(blobId: "blob-webp", userDID: userDID, imageData: webpBytes)

    let storedFiles = nonHiddenFiles(in: tempDir)
    #expect(storedFiles.count == 3)

    let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
    let jpegMagic: [UInt8] = [0xFF, 0xD8, 0xFF]
    let webpMagic: [UInt8] = [0x52, 0x49, 0x46, 0x46]
    let envelopePrefix: [UInt8] = [0x4D, 0x4C, 0x49, 0x43, 0x01]

    for fileURL in storedFiles {
      let diskData = try Data(contentsOf: fileURL)
      #expect(diskData.starts(with: envelopePrefix))
      #expect(!diskData.starts(with: pngMagic))
      #expect(!diskData.starts(with: jpegMagic))
      #expect(!diskData.starts(with: webpMagic))
      #expect(diskData.range(of: pngBytes) == nil)
      #expect(diskData.range(of: jpegBytes) == nil)
      #expect(diskData.range(of: webpBytes) == nil)
    }

    #expect(await cache.getOriginalData(blobId: "blob-png", userDID: userDID) == pngBytes)
    #expect(await cache.getOriginalData(blobId: "blob-jpeg", userDID: userDID) == jpegBytes)
    #expect(await cache.getOriginalData(blobId: "blob-webp", userDID: userDID) == webpBytes)
  }

  @Test("Per-account Keychain key uses AfterFirstUnlockThisDeviceOnly and hashed DID")
  func testKeychainItemAttributesAndHashedAccountIdentifier() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:keychain_attr_test_user"
    let imageData = createTestImageData(width: 32, height: 32)
    await cache.put(blobId: "blob-1", userDID: userDID, imageData: imageData)

    let stored = keychain.storedItems()
    #expect(stored.count == 1)
    let item = try #require(stored.first)
    #expect(item.data.count == 32)
    #expect(item.accessible == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    #expect(item.synchronizable == false)
    #expect(item.account == MLSImageCache.keyAccount(for: userDID))
    #expect(!item.account.contains(userDID))
    #expect(item.account.hasPrefix("imgcache:"))
  }

  @Test("Cold-start cache instance decrypts previously persisted images offline")
  func testColdStartOfflineDecryption() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()

    let userDID = "did:plc:coldstart_user"
    let blobID = "blob-coldstart"
    let imageData = createTestImageData(width: 120, height: 120)

    do {
      let firstSession = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
      await firstSession.put(blobId: blobID, userDID: userDID, imageData: imageData)
    }

    // Fresh instance simulates app restart with empty in-memory caches
    let restartedSession = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    #expect(await restartedSession.getOriginalData(blobId: blobID, userDID: userDID) == imageData)
    #expect(await restartedSession.getOriginal(blobId: blobID, userDID: userDID) != nil)
    #expect(await restartedSession.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 64) != nil)
  }

  @Test("Tampering with a cached file fails authentication, deletes the file, and returns nil")
  func testTamperedFileFailsAuthenticationAndIsDeleted() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:tamper_user"
    let blobID = "blob-tamper"
    let imageData = createTestImageData(width: 48, height: 48)
    await cache.put(blobId: blobID, userDID: userDID, imageData: imageData)

    let fileURL = tempDir
      .appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
      .appendingPathComponent(hashedFileName(for: blobID))
    var bytes = try Data(contentsOf: fileURL)
    bytes[bytes.count - 1] ^= 0xFF
    try bytes.write(to: fileURL, options: [.atomic])

    #expect(await cache.getOriginalData(blobId: blobID, userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: fileURL.path))
  }

  @Test("Renaming an encrypted file to a different blobId fails AAD verification and deletes the file")
  func testCrossBlobRenameFailsAADAuthenticationAndIsDeleted() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:aad_user"
    let imageData = createTestImageData(width: 48, height: 48)
    await cache.put(blobId: "blob-original", userDID: userDID, imageData: imageData)

    let userDir = tempDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
    let sourceURL = userDir.appendingPathComponent(hashedFileName(for: "blob-original"))
    let swappedURL = userDir.appendingPathComponent(hashedFileName(for: "blob-swapped"))
    try FileManager.default.copyItem(at: sourceURL, to: swappedURL)

    #expect(await cache.getOriginalData(blobId: "blob-swapped", userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: swappedURL.path))
    #expect(await cache.getOriginalData(blobId: "blob-original", userDID: userDID) == imageData)
  }

  @Test("One-time startup migration removes legacy plaintext cache files while preserving encrypted ones")
  func testStartupMigrationRemovesLegacyPlaintextFiles() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()

    let userDID = "did:plc:legacy_migration_user"
    let userDir = tempDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
    try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)

    let legacyPNGURL = userDir.appendingPathComponent(hashedFileName(for: "legacy-png"))
    let legacyNamedURL = userDir.appendingPathComponent("legacy_raw_blob")
    try createTestImageData(width: 32, height: 32).write(to: legacyPNGURL)
    try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).write(to: legacyNamedURL)

    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    #expect(!FileManager.default.fileExists(atPath: legacyPNGURL.path))
    #expect(!FileManager.default.fileExists(atPath: legacyNamedURL.path))

    let newImage = createTestImageData(width: 32, height: 32)
    await cache.put(blobId: "encrypted-after-migration", userDID: userDID, imageData: newImage)

    // Subsequent launch must keep valid encrypted files intact
    let secondLaunch = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    #expect(await secondLaunch.getOriginalData(blobId: "encrypted-after-migration", userDID: userDID) == newImage)
  }

  @Test("getOriginalData deletes any legacy plaintext file encountered on disk and returns nil")
  func testGetOriginalDataDeletesLegacyPlaintextFileOnRead() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:legacy_read_user"
    let userDir = tempDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
    try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)

    let hashedLegacyURL = userDir.appendingPathComponent(hashedFileName(for: "blob-legacy-hashed"))
    let plainLegacyURL = userDir.appendingPathComponent("blob-legacy-plain")
    let pngData = createTestImageData(width: 24, height: 24)
    try pngData.write(to: hashedLegacyURL)
    try pngData.write(to: plainLegacyURL)

    #expect(await cache.getOriginalData(blobId: "blob-legacy-hashed", userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: hashedLegacyURL.path))

    #expect(await cache.getOriginalData(blobId: "blob-legacy-plain", userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: plainLegacyURL.path))
  }

  @Test("Locked Keychain fails closed without writing plaintext or deleting valid encrypted files")
  func testFailClosedWhenKeychainIsLocked() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    keychain.isLocked = true

    let userDID = "did:plc:locked_keychain_user"
    let blobID = "blob-locked"
    let imageData = createTestImageData(width: 32, height: 32)

    let lockedCache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    await lockedCache.put(blobId: blobID, userDID: userDID, imageData: imageData)
    #expect(nonHiddenFiles(in: tempDir).isEmpty)
    #expect(await lockedCache.getOriginalData(blobId: blobID, userDID: userDID) == nil)

    // Unlock and persist encrypted entry
    keychain.isLocked = false
    await lockedCache.put(blobId: blobID, userDID: userDID, imageData: imageData)
    #expect(nonHiddenFiles(in: tempDir).count == 1)

    // Simulate cold start while Keychain is locked: read must fail closed without deleting the encrypted file
    let coldLockedCache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    keychain.isLocked = true
    #expect(await coldLockedCache.getOriginalData(blobId: blobID, userDID: userDID) == nil)
    #expect(nonHiddenFiles(in: tempDir).count == 1)

    // Once unlocked, the preserved encrypted file decrypts cleanly
    keychain.isLocked = false
    #expect(await coldLockedCache.getOriginalData(blobId: blobID, userDID: userDID) == imageData)
  }

  @Test("Cache directories and files are excluded from backup and protected on iOS")
  func testBackupExclusionAndIOSFileProtection() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let userDID = "did:plc:protection_user"
    let blobID = "blob-protected"
    await cache.put(blobId: blobID, userDID: userDID, imageData: createTestImageData(width: 32, height: 32))

    let userDir = tempDir.appendingPathComponent(sanitizedDID(userDID), isDirectory: true)
    let fileURL = userDir.appendingPathComponent(hashedFileName(for: blobID))

    #expect(LocalCacheFileProtection.isExcludedFromBackup(tempDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(userDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(fileURL))

    #if os(iOS)
    for url in [tempDir, userDir, fileURL] {
      let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
      let protection = attrs[.protectionKey] as? FileProtectionType
      #expect(protection == .completeUntilFirstUserAuthentication)
    }
    #endif
  }

  @Test("purgeAll removes all cached files and all per-account Keychain keys")
  func testPurgeAllDeletesAllFilesAndKeychainKeys() async throws {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let keychain = MLSImageCacheTestKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    let data = createTestImageData(width: 24, height: 24)
    await cache.put(blobId: "blob-1", userDID: "did:plc:alice", imageData: data)
    await cache.put(blobId: "blob-2", userDID: "did:plc:bob", imageData: data)
    #expect(keychain.storedItems().count == 2)

    await cache.purgeAll()

    #expect(keychain.storedItems().isEmpty)
    #expect(nonHiddenFiles(in: tempDir).isEmpty)
    #expect(await cache.getOriginalData(blobId: "blob-1", userDID: "did:plc:alice") == nil)
    #expect(await cache.getOriginalData(blobId: "blob-2", userDID: "did:plc:bob") == nil)
    #expect(LocalCacheFileProtection.isExcludedFromBackup(tempDir))
  }

#if os(iOS)
  @Test("ZoomableImageViewController updates image and preserves zoom scale and content offset")
  @MainActor
  func testZoomableImageViewControllerUpdateImage() async throws {
    let thumb = UIImage(systemName: "photo") ?? UIImage()
    let full = UIImage(systemName: "photo.fill") ?? UIImage()

    let vc = ZoomableImageViewController(uiImage: thumb, altText: "Test Alt", liveTextSupported: false)
    _ = vc.view
    vc.view.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
    vc.view.layoutIfNeeded()

    let scrollView = vc.view.subviews.compactMap { $0 as? UIScrollView }.first
    #expect(scrollView != nil)
    scrollView?.zoomScale = 2.5
    scrollView?.contentOffset = CGPoint(x: 15, y: 25)

    let imageView = scrollView?.subviews.compactMap { $0 as? UIImageView }.first
    #expect(imageView != nil)
    #expect(imageView?.image === thumb)

    // Update with full-resolution original image
    vc.updateImage(full)

    #expect(imageView?.image === full)
    #expect(scrollView?.zoomScale == 2.5)
    #expect(scrollView?.contentOffset == CGPoint(x: 15, y: 25))

    // Updating with identical image object is a no-op that preserves state
    vc.updateImage(full)
    #expect(imageView?.image === full)
    #expect(scrollView?.zoomScale == 2.5)
    #expect(scrollView?.contentOffset == CGPoint(x: 15, y: 25))
  }
#endif
}
