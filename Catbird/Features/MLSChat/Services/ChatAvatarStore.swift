import Foundation
import ImageIO
#if os(iOS)
import Intents
#endif
import OSLog
import UniformTypeIdentifiers

/// Saves a small copy of each encrypted-chat or direct-message member's profile picture in the
/// App Group under `<AppGroup>/Library/Caches/chat-avatars/<accountDidHash>/`, where the
/// Notification Service Extension reads it (`ChatAvatarFiles`).
actor ChatAvatarStore {
  static let shared = ChatAvatarStore()

  /// Longest side of a saved picture, in pixels. A notification avatar is far smaller.
  static let maxPixelSize = 192

  /// The only CDN hosts avatar downloads may contact.
  static let allowedHosts: Set<String> = ["cdn.bsky.app", "video.bsky.app"]
  static let maxURLLength = 512
  static let maxDownloadBytes = 8 * 1_048_576

  /// HTTPS-only, cookie-free, byte-capped fetch policy for Bluesky CDN avatar downloads.
  static let fetchPolicy = HardenedFetchPolicy(
    allowedSchemes: ["https"],
    maximumRedirects: 0,
    maximumBytes: maxDownloadBytes,
    oversizeBehavior: .fail,
    acceptedMIMETypes: ["application/octet-stream", "binary/octet-stream"],
    acceptedMIMEPrefixes: ["image/"],
    totalTimeout: 15,
    headers: ["Accept": "image/*"]
  )

  /// UserDefaults key recording completion of the one-time legacy unscoped avatar and ungrouped
  /// Siri interaction cleanup.
  static let legacyCleanupCompletedKey = "chatAvatarScopedMigrationCompleted_v1"

  private let logger = Logger(subsystem: "blue.catbird", category: "ChatAvatarStore")
  private let container: URL?
  private let download: @Sendable (URL) async throws -> Data
  /// The SHA-256 source digest each saved file (by path) is known to match, or "" for a file
  /// known to be absent, so a repeated save of the same members touches neither disk nor network.
  /// A failed download records nothing, so the next save tries it again.
  private var knownSources: [String: String] = [:]
  /// Bumped by `clear(accountDID:)`, keyed by canonical `accountDidHash`. A writer that captured
  /// a generation before a purge drops its late write, so a purged account's avatars are never
  /// recreated.
  private var purgeGenerations: [String: UInt64] = [:]

  init(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    fetcher: HardenedURLFetcher = .shared,
    fetchPolicy: HardenedFetchPolicy = ChatAvatarStore.fetchPolicy,
    download: (@Sendable (URL) async throws -> Data)? = nil
  ) {
    self.container = container
    if let download {
      self.download = download
    } else {
      self.download = { url in
        let result = try await fetcher.fetch(url, policy: fetchPolicy)
        guard let finalHost = result.finalURL.host?.lowercased(),
              Self.allowedHosts.contains(finalHost)
        else {
          throw HardenedFetchError.rejected(.blockedHost)
        }
        return result.data
      }
    }
  }

  /// Whether `url` is an HTTPS Bluesky CDN address eligible for avatar download.
  static func isAllowedAvatarURL(_ url: URL) -> Bool {
    guard url.absoluteString.utf8.count <= maxURLLength,
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host?.lowercased(),
          allowedHosts.contains(host),
          components.port == nil,
          components.user == nil,
          components.password == nil
    else { return false }
    return true
  }

  /// The current purge generation for `accountDID`; capture it before a fetch or detached task
  /// whose results are written later.
  func purgeGeneration(accountDID: String) -> UInt64 {
    guard let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID) else { return 0 }
    return purgeGenerations[accountHash, default: 0]
  }

  /// Deletes all saved chat avatars for `accountDID` and advances its purge generation so any
  /// in-flight or queued detached writes for that account are dropped. Other accounts' avatars
  /// remain untouched.
  func clear(accountDID: String) {
    guard let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID) else { return }
    purgeGenerations[accountHash, default: 0] &+= 1
    guard let container,
          let accountDir = ChatAvatarFiles.directory(forAccountHash: accountHash, in: container)
    else { return }
    let prefix = accountDir.path.hasSuffix("/") ? accountDir.path : accountDir.path + "/"
    knownSources = knownSources.filter { !$0.key.hasPrefix(prefix) }
    if FileManager.default.fileExists(atPath: accountDir.path) {
      do {
        try FileManager.default.removeItem(at: accountDir)
      } catch {
        logger.error("Failed to clear chat avatars for account: \(error.localizedDescription)")
      }
    }
  }

  /// Brings the saved pictures for `accountDID` in line with `avatars`: saves a new or changed
  /// picture, leaves an unchanged one alone, and removes the copy of a member who no longer has
  /// one. When `ifPurgeGeneration` is set and the account was purged since that generation was
  /// read (or while a download was in flight), nothing is written.
  func save(
    _ avatars: [(did: String, avatarURL: URL?)],
    accountDID: String,
    ifPurgeGeneration expectedGeneration: UInt64? = nil
  ) async {
    guard let container,
          let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID),
          let accountDir = ChatAvatarFiles.directory(forAccountHash: accountHash, in: container)
    else { return }
    let currentGeneration = purgeGenerations[accountHash, default: 0]
    if let expectedGeneration, expectedGeneration != currentGeneration {
      logger.debug("Dropped a chat avatar write that started before the account was purged")
      return
    }
    let activeGeneration = expectedGeneration ?? currentGeneration
    let rootDir = ChatAvatarFiles.rootDirectory(in: container)

    for (did, avatarURL) in avatars {
      guard purgeGenerations[accountHash, default: 0] == activeGeneration else {
        logger.debug("Dropped remaining chat avatar writes because the account was purged")
        return
      }
      guard let file = ChatAvatarFiles.fileURL(
        forDID: did, accountHash: accountHash, container: container
      ) else { continue }
      let sourceRecord = ChatAvatarFiles.sourceRecordURL(for: file)
      let sourceDigest = avatarURL.map(ChatAvatarFiles.sourceDigest(for:)) ?? ""
      if knownSources[file.path] == sourceDigest { continue }
      guard let avatarURL else {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: sourceRecord)
        knownSources[file.path] = ""
        continue
      }
      guard Self.isAllowedAvatarURL(avatarURL) else {
        logger.debug("Rejected disallowed chat avatar URL host or scheme")
        continue
      }
      if FileManager.default.fileExists(atPath: file.path),
         (try? String(contentsOf: sourceRecord, encoding: .utf8)) == sourceDigest
      {
        knownSources[file.path] = sourceDigest
        continue
      }
      do {
        let data = try await download(avatarURL)
        guard purgeGenerations[accountHash, default: 0] == activeGeneration else {
          logger.debug("Dropped a chat avatar write because the account was purged during download")
          return
        }
        guard let jpeg = Self.thumbnailJPEG(from: data) else {
          logger.debug("Chat member picture could not be decoded; not saved")
          // Not an image at this address: wait for the member's picture to change.
          knownSources[file.path] = sourceDigest
          continue
        }
        try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
        LocalCacheFileProtection.protect(rootDir, logger: logger)
        LocalCacheFileProtection.protect(accountDir, logger: logger)
        // The extension runs while the phone is locked, any time after its first unlock.
        try jpeg.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        LocalCacheFileProtection.protect(file, logger: logger)
        try Data(sourceDigest.utf8).write(
          to: sourceRecord, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        LocalCacheFileProtection.protect(sourceRecord, logger: logger)
        knownSources[file.path] = sourceDigest
      } catch {
        logger.debug("Chat member picture not saved: \(error.localizedDescription)")
      }
    }
  }

  /// One-time upgrade cleanup: deletes legacy unscoped `<AppGroup>/chat-avatars/` files and
  /// calls `INInteraction.deleteAll()` once to clear pre-migration ungrouped Siri donations.
  static func migrateLegacyStorageIfNeeded(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    defaults: UserDefaults? = UserDefaults(suiteName: MLSAccountPreferenceKeys.appGroupSuiteName) ?? .standard,
    deleteAllInteractions: @Sendable () async throws -> Void = {
      #if os(iOS)
      try await INInteraction.deleteAll()
      #endif
    }
  ) async {
    guard let defaults, !defaults.bool(forKey: legacyCleanupCompletedKey) else { return }
    let migrationLogger = Logger(subsystem: "blue.catbird", category: "ChatAvatarStore")
    var legacyRemoved = true

    if let container {
      let legacyDir = ChatAvatarFiles.legacyDirectory(in: container)
      if FileManager.default.fileExists(atPath: legacyDir.path) {
        do {
          try FileManager.default.removeItem(at: legacyDir)
          migrationLogger.info("Removed legacy unscoped chat-avatars directory")
        } catch {
          legacyRemoved = false
          migrationLogger.error("Failed to remove legacy chat-avatars directory: \(error.localizedDescription)")
        }
      }
    }

    var interactionsCleared = true
    do {
      try await deleteAllInteractions()
    } catch {
      interactionsCleared = false
      migrationLogger.error("Failed to clear legacy Siri interactions: \(error.localizedDescription)")
    }

    if legacyRemoved && interactionsCleared {
      defaults.set(true, forKey: legacyCleanupCompletedKey)
    }
  }

  /// Runs `migrateLegacyStorageIfNeeded()` off the main thread at app launch.
  nonisolated static func migrateLegacyStorageInBackground() {
    Task.detached(priority: .utility) {
      await migrateLegacyStorageIfNeeded()
    }
  }

  /// A JPEG no larger than `maxPixelSize` on its longest side, or nil if `data` is not an image.
  static func thumbnailJPEG(from data: Data, maxPixelSize: Int = ChatAvatarStore.maxPixelSize) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
  }
}
