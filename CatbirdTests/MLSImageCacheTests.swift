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

internal final class InMemoryImageCacheKeychainBackend: KeychainBackend, @unchecked Sendable {
  struct StoredEntry {
    let service: String
    let account: String
    let data: Data
    let accessible: String?
    let synchronizable: Bool?
  }

  private let lock = NSLock()
  private var storage: [String: StoredEntry] = [:]
  private var _forcedErrorStatus: OSStatus?

  var forcedErrorStatus: OSStatus? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return _forcedErrorStatus
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      _forcedErrorStatus = newValue
    }
  }

  var storedEntries: [StoredEntry] {
    lock.lock()
    defer { lock.unlock() }
    return Array(storage.values)
  }

  func entry(forAccount account: String) -> StoredEntry? {
    lock.lock()
    defer { lock.unlock() }
    return storage.values.first { $0.account == account }
  }

  private func key(service: String, account: String) -> String {
    "\(service)|\(account)"
  }

  func add(_ attributes: [String: Any]) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    if let forced = _forcedErrorStatus { return forced }
    let service = attributes[kSecAttrService as String] as? String ?? ""
    let account = attributes[kSecAttrAccount as String] as? String ?? ""
    let k = key(service: service, account: account)
    if storage[k] != nil { return errSecDuplicateItem }
    guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
    let accessible = attributes[kSecAttrAccessible as String] as? String
    let synchronizable = attributes[kSecAttrSynchronizable as String] as? Bool
    storage[k] = StoredEntry(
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
    if let forced = _forcedErrorStatus { return (forced, nil) }
    let service = query[kSecAttrService as String] as? String ?? ""
    if let matchLimit = query[kSecMatchLimit as String] as? String,
       matchLimit == (kSecMatchLimitAll as String),
       (query[kSecReturnAttributes as String] as? Bool) == true
    {
      let rows: [[String: Any]] = storage.values
        .filter { $0.service == service }
        .map { entry in
          [
            kSecAttrService as String: entry.service,
            kSecAttrAccount as String: entry.account,
          ]
        }
      if rows.isEmpty { return (errSecItemNotFound, nil) }
      return (errSecSuccess, rows as CFArray)
    }

    let account = query[kSecAttrAccount as String] as? String ?? ""
    guard let entry = storage[key(service: service, account: account)] else {
      return (errSecItemNotFound, nil)
    }
    return (errSecSuccess, entry.data as CFData)
  }

  func update(_ query: [String: Any], _ attributesToUpdate: [String: Any]) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    if let forced = _forcedErrorStatus { return forced }
    let service = query[kSecAttrService as String] as? String ?? ""
    let account = query[kSecAttrAccount as String] as? String ?? ""
    let k = key(service: service, account: account)
    guard let existing = storage[k] else { return errSecItemNotFound }
    guard let data = attributesToUpdate[kSecValueData as String] as? Data else { return errSecParam }
    storage[k] = StoredEntry(
      service: existing.service,
      account: existing.account,
      data: data,
      accessible: existing.accessible,
      synchronizable: existing.synchronizable
    )
    return errSecSuccess
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    if let forced = _forcedErrorStatus { return forced }
    let service = query[kSecAttrService as String] as? String ?? ""
    if let account = query[kSecAttrAccount as String] as? String {
      let removed = storage.removeValue(forKey: key(service: service, account: account))
      return removed == nil ? errSecItemNotFound : errSecSuccess
    }
    let keysToRemove = storage.filter { $0.value.service == service }.map(\.key)
    guard !keysToRemove.isEmpty else { return errSecItemNotFound }
    for k in keysToRemove {
      storage.removeValue(forKey: k)
    }
    return errSecSuccess
  }
}

@Suite("MLS Image Cache Tests", .serialized)
struct MLSImageCacheTests {

  private func makeTempCacheDir() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("MLSImageCacheTests-\(UUID().uuidString)", isDirectory: true)
  }

  private func diskFiles(under directory: URL) -> [URL] {
    guard let enumerator = FileManager.default.enumerator(
      at: directory,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) else { return [] }
    var files: [URL] = []
    for case let url as URL in enumerator {
      let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      if !isDir {
        files.append(url)
      }
    }
    return files
  }

  private func sha256Hex(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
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
  func testMLSImageCacheThumbnailTier() async {
    let cache = MLSImageCache.shared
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

    // Request full-resolution original from disk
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
  func testMLSImageCacheThumbnailFromKnownBytes() async {
    let cache = MLSImageCache.shared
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

  @Test("MLSImageCache purge clears both memory and disk tiers")
  func testMLSImageCachePurge() async {
    let cache = MLSImageCache.shared
    let userDID = "did:plc:purge_user_\(UUID().uuidString)"
    let blobID = "blob_purge_\(UUID().uuidString)"

    let testData = createTestImageData(width: 200, height: 200)
    await cache.put(blobId: blobID, userDID: userDID, imageData: testData)

    // Warm memory cache
    _ = await cache.getThumbnail(blobId: blobID, userDID: userDID, maxPixelSize: 80)

    let beforePurge = await cache.revision(for: userDID)
    await cache.purge(for: userDID)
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

  @Test("MLSImageCache encrypts files on disk with per-account Keychain key and reloads offline across cold start")
  func testEncryptedPersistenceAndColdStartReload() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let userDID = "did:plc:encrypteduser0000000001"
    let pngData = createTestImageData(width: 120, height: 120)
    let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]) + Data(repeating: 0xAB, count: 64)
    let webpBytes = Data("RIFF\u{24}\u{00}\u{00}\u{00}WEBP".utf8) + Data(repeating: 0xCD, count: 64)

    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    #expect(await cache.put(blobId: "blob-png", userDID: userDID, imageData: pngData))
    #expect(await cache.put(blobId: "blob-jpeg", userDID: userDID, imageData: jpegBytes))
    #expect(await cache.put(blobId: "blob-webp", userDID: userDID, imageData: webpBytes))

    // Verify stored Keychain key attributes and hashed account identifier
    let expectedAccount = MLSImageCache.keyAccountIdentifier(for: userDID)
    let keyEntry = try #require(keychain.entry(forAccount: expectedAccount))
    #expect(keyEntry.data.count == 32)
    #expect(keyEntry.accessible == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    #expect(keyEntry.synchronizable == false)
    #expect(!keyEntry.account.contains(userDID))

    // Verify raw files on disk are versioned ciphertext envelopes with no image magic headers
    let pngMagic = Data([0x89, 0x50, 0x4E, 0x47])
    let jpegMagic = Data([0xFF, 0xD8, 0xFF])
    let webpRiffMagic = Data("RIFF".utf8)
    let webpTagMagic = Data("WEBP".utf8)

    let files = diskFiles(under: tempDir)
    #expect(files.count == 3)
    for fileURL in files {
      let raw = try Data(contentsOf: fileURL)
      #expect(raw.prefix(4) == MLSImageCache.envelopeMagic)
      #expect(raw[4] == MLSImageCache.envelopeVersion)
      #expect(raw.prefix(4) != pngMagic)
      #expect(raw.prefix(3) != jpegMagic)
      #expect(!(raw.prefix(4) == webpRiffMagic && raw.range(of: webpTagMagic) != nil))
      #expect(raw != pngData)
      #expect(raw != jpegBytes)
      #expect(raw != webpBytes)
    }

    // Simulate cold start with a fresh MLSImageCache pointing at the same disk dir + Keychain
    let coldStartCache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    #expect(await coldStartCache.getOriginalData(blobId: "blob-png", userDID: userDID) == pngData)
    #expect(await coldStartCache.getOriginalData(blobId: "blob-jpeg", userDID: userDID) == jpegBytes)
    #expect(await coldStartCache.getOriginalData(blobId: "blob-webp", userDID: userDID) == webpBytes)
    #expect(await coldStartCache.getThumbnail(blobId: "blob-png", userDID: userDID, maxPixelSize: 60) != nil)
    #expect(await coldStartCache.getOriginal(blobId: "blob-png", userDID: userDID) != nil)
  }

  @Test("Tampering with an encrypted cache file fails authentication, deletes the file, and returns nil")
  func testTamperedFileFailsAuthenticationAndIsDeleted() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userDID = "did:plc:tamperuser000000000001"
    let blobID = "blob-tamper"
    let imageData = createTestImageData(width: 64, height: 64)

    #expect(await cache.put(blobId: blobID, userDID: userDID, imageData: imageData))
    let files = diskFiles(under: tempDir)
    let fileURL = try #require(files.first)

    var tampered = try Data(contentsOf: fileURL)
    let lastIndex = tampered.index(before: tampered.endIndex)
    tampered[lastIndex] ^= 0xFF
    try tampered.write(to: fileURL, options: [.atomic])

    #expect(await cache.getOriginalData(blobId: blobID, userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: fileURL.path))
  }

  @Test("Locked or failing Keychain fails closed without writing plaintext or destroying valid ciphertext")
  func testKeychainUnavailableFailsClosed() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userDID = "did:plc:lockeduser000000000001"
    let blobID = "blob-locked"
    let imageData = createTestImageData(width: 48, height: 48)

    // Locked Keychain on put must fail closed and write nothing to disk
    keychain.forcedErrorStatus = errSecInteractionNotAllowed
    let storedWhileLocked = await cache.put(blobId: blobID, userDID: userDID, imageData: imageData)
    #expect(!storedWhileLocked)
    #expect(diskFiles(under: tempDir).isEmpty)

    // Unlock Keychain: put succeeds
    keychain.forcedErrorStatus = nil
    #expect(await cache.put(blobId: blobID, userDID: userDID, imageData: imageData))
    let storedFiles = diskFiles(under: tempDir)
    #expect(storedFiles.count == 1)

    // Lock Keychain again: read fails closed without deleting valid encrypted file
    keychain.forcedErrorStatus = errSecInteractionNotAllowed
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userDID) == nil)
    #expect(FileManager.default.fileExists(atPath: storedFiles[0].path))

    // Unlock Keychain: previously cached file is readable again
    keychain.forcedErrorStatus = nil
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userDID) == imageData)
  }

  @Test("Cache directory, per-account folder, and written files are excluded from backup and protected on iOS")
  func testBackupExclusionAndFileProtection() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userDID = "did:plc:protecteduser000000001"
    let imageData = createTestImageData(width: 32, height: 32)

    #expect(await cache.put(blobId: "blob-protected", userDID: userDID, imageData: imageData))
    let fileURL = try #require(diskFiles(under: tempDir).first)
    let accountDir = fileURL.deletingLastPathComponent()

    #expect(LocalCacheFileProtection.isExcludedFromBackup(tempDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(accountDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(fileURL))

    #if os(iOS) && !targetEnvironment(simulator)
    let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    #expect(attrs[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
    #endif
  }

  @Test("Startup migration removes legacy plaintext files while preserving valid encrypted files")
  func testStartupMigrationRemovesLegacyPlaintextFiles() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let userDID = "did:plc:legacyuser000000000001"
    let sanitizedDir = tempDir.appendingPathComponent("did_plc_legacyuser000000000001", isDirectory: true)
    try FileManager.default.createDirectory(at: sanitizedDir, withIntermediateDirectories: true)

    let legacyPlaintextPNG = createTestImageData(width: 32, height: 32)
    let legacyHashedURL = sanitizedDir.appendingPathComponent(sha256Hex("legacy-blob-hashed"))
    let legacyNamedURL = sanitizedDir.appendingPathComponent("legacy-blob-raw")
    try legacyPlaintextPNG.write(to: legacyHashedURL, options: [.atomic])
    try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).write(to: legacyNamedURL, options: [.atomic])

    // Initializing MLSImageCache runs the one-time startup migration
    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)

    #expect(!FileManager.default.fileExists(atPath: legacyHashedURL.path))
    #expect(!FileManager.default.fileExists(atPath: legacyNamedURL.path))
    #expect(diskFiles(under: tempDir).isEmpty)

    // Write a new encrypted file, then re-initialize and confirm it survives
    #expect(await cache.put(blobId: "new-encrypted-blob", userDID: userDID, imageData: legacyPlaintextPNG))
    let reopened = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    #expect(await reopened.getOriginalData(blobId: "new-encrypted-blob", userDID: userDID) == legacyPlaintextPNG)
  }

  @Test("Legacy plaintext file encountered on read is deleted and returns nil")
  func testLegacyPlaintextFileDeletedOnRead() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userDID = "did:plc:plantedlegacy000000001"
    let accountDir = tempDir.appendingPathComponent("did_plc_plantedlegacy000000001", isDirectory: true)
    try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)

    let plaintext = createTestImageData(width: 24, height: 24)
    let hashedPath = accountDir.appendingPathComponent(sha256Hex("planted-hashed"))
    let legacyPath = accountDir.appendingPathComponent("planted-legacy")
    try plaintext.write(to: hashedPath, options: [.atomic])
    try plaintext.write(to: legacyPath, options: [.atomic])

    #expect(await cache.getOriginalData(blobId: "planted-hashed", userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: hashedPath.path))

    #expect(await cache.getOriginalData(blobId: "planted-legacy", userDID: userDID) == nil)
    #expect(!FileManager.default.fileExists(atPath: legacyPath.path))
  }

  @Test("purge(for:) and purgeAll() delete Keychain keys and prevent decryption of copied ciphertext")
  func testPurgeAndPurgeAllDestroyKeychainKeys() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userA = "did:plc:erasureusera0000000001"
    let userB = "did:plc:erasureuserb0000000002"
    let blobID = "blob-erasure"
    let imageData = createTestImageData(width: 40, height: 40)

    #expect(await cache.put(blobId: blobID, userDID: userA, imageData: imageData))
    #expect(await cache.put(blobId: blobID, userDID: userB, imageData: imageData))

    let userAKeyAccount = MLSImageCache.keyAccountIdentifier(for: userA)
    let userBKeyAccount = MLSImageCache.keyAccountIdentifier(for: userB)
    #expect(keychain.entry(forAccount: userAKeyAccount) != nil)
    #expect(keychain.entry(forAccount: userBKeyAccount) != nil)

    // Snapshot user A's ciphertext before purge
    let userAFile = tempDir
      .appendingPathComponent("did_plc_erasureusera0000000001", isDirectory: true)
      .appendingPathComponent(sha256Hex(blobID))
    let savedCiphertext = try Data(contentsOf: userAFile)

    // Purge user A: deletes disk files AND Keychain key
    await cache.purge(for: userA)
    #expect(keychain.entry(forAccount: userAKeyAccount) == nil)
    #expect(keychain.entry(forAccount: userBKeyAccount) != nil)
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userB) == imageData)

    // Even if user A's ciphertext is restored on disk, missing key makes it undecryptable and deletes it
    try FileManager.default.createDirectory(
      at: userAFile.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try savedCiphertext.write(to: userAFile, options: [.atomic])
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userA) == nil)
    #expect(!FileManager.default.fileExists(atPath: userAFile.path))

    // purgeAll destroys all remaining keys and files
    await cache.purgeAll()
    #expect(keychain.storedEntries.isEmpty)
    #expect(await cache.getOriginalData(blobId: blobID, userDID: userB) == nil)
  }

  @Test("Memory thumbnail hits and revision checks succeed concurrently with encrypted disk writes")
  func testMemoryHitsAndRevisionsConcurrentWithDiskWrites() async {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let userDID = "did:plc:concurrent_\(UUID().uuidString)"
    let warmBlobID = "blob_warm_\(UUID().uuidString)"
    let thumbData = createTestImageData(width: 200, height: 200)

    let expectedRevision = await cache.revision(for: userDID)
    let warmThumb = await cache.getThumbnailCGImage(
      blobId: warmBlobID,
      userDID: userDID,
      maxPixelSize: 100,
      knownData: thumbData,
      expectedRevision: expectedRevision
    )
    #expect(warmThumb != nil)

    let writePayload = Data(repeating: 0x5A, count: 64 * 1024)

    await withTaskGroup(of: Void.self) { group in
      for index in 0..<12 {
        group.addTask {
          await cache.put(
            blobId: "blob_write_\(index)",
            userDID: userDID,
            imageData: writePayload,
            expectedRevision: expectedRevision
          )
        }
      }

      for _ in 0..<24 {
        group.addTask {
          let hit = await cache.getThumbnailCGImage(
            blobId: warmBlobID,
            userDID: userDID,
            maxPixelSize: 100,
            expectedRevision: expectedRevision
          )
          #expect(hit != nil)
          let rev = await cache.revision(for: userDID)
          #expect(rev == expectedRevision)
        }
      }
    }

    await cache.waitForBackgroundMaintenance()
  }

  @Test("Coalesced background eviction trims encrypted disk cache to maxSizeBytes budget")
  func testCoalescedBackgroundEvictionTrimsToBudget() async throws {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let budget: Int64 = 20_000
    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, maxSizeBytes: budget, keychainBackend: keychain)
    let userDID = "did:plc:evict_\(UUID().uuidString)"
    let chunk = Data(repeating: 0xEE, count: 8_000)

    // Write 5 blobs (~40,165 encrypted bytes total > 20,000 byte budget)
    for index in 0..<5 {
      let accepted = await cache.put(blobId: "blob_\(index)", userDID: userDID, imageData: chunk)
      #expect(accepted)
      // Brief yield so modification timestamps remain ordered for LRU eviction
      try await Task.sleep(for: .milliseconds(15))
    }

    await cache.waitForBackgroundMaintenance()

    // Measure actual remaining bytes on disk
    var totalDiskBytes: Int64 = 0
    for fileURL in diskFiles(under: tempDir) {
      let values = try fileURL.resourceValues(forKeys: [.fileSizeKey])
      if let size = values.fileSize {
        totalDiskBytes += Int64(size)
      }
    }

    #expect(totalDiskBytes <= budget)
    // Most recently written blob should survive LRU eviction
    let newest = await cache.getOriginalData(blobId: "blob_4", userDID: userDID)
    #expect(newest == chunk)
    // Oldest blob should have been evicted
    let oldest = await cache.getOriginalData(blobId: "blob_0", userDID: userDID)
    #expect(oldest == nil)
  }

  @Test("MLSImageCache decodes full-resolution CGImage off @MainActor")
  @MainActor
  func testDecodeFullResolutionImageOffMainActor() async {
    let tempDir = makeTempCacheDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let keychain = InMemoryImageCacheKeychainBackend()
    let cache = MLSImageCache(baseCacheDir: tempDir, keychainBackend: keychain)
    let imageData = createTestImageData(width: 320, height: 240)

    let cgImage = await cache.decodeFullResolutionImage(from: imageData)
    #expect(cgImage != nil)
    if let cgImage {
      #expect(cgImage.width >= 320)
      #expect(cgImage.height >= 240)
      let wrapped = PlatformImage.image(from: cgImage)
      #expect(wrapped != nil)
    }
  }

  @Test("BlobCrypto.decryptAsync decrypts off @MainActor and preserves errors")
  @MainActor
  func testBlobCryptoDecryptAsyncFromMainActor() async throws {
    let plaintext = createTestImageData(width: 120, height: 80)
    let encrypted = try BlobCrypto.encrypt(plaintext: plaintext)

    let decrypted = try await BlobCrypto.decryptAsync(
      ciphertext: encrypted.ciphertext,
      key: encrypted.key,
      iv: encrypted.iv,
      expectedSHA256: encrypted.sha256
    )
    #expect(decrypted == plaintext)

    await #expect(throws: BlobCryptoError.integrityCheckFailed) {
      _ = try await BlobCrypto.decryptAsync(
        ciphertext: encrypted.ciphertext,
        key: encrypted.key,
        iv: encrypted.iv,
        expectedSHA256: String(repeating: "0", count: 64)
      )
    }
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
