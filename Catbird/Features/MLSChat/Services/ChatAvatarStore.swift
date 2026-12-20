import Foundation
import ImageIO
import OSLog
import UniformTypeIdentifiers

/// Saves a small copy of each encrypted-chat member's profile picture in the App Group, where
/// the Notification Service Extension reads it (`ChatAvatarFiles`).
///
/// Files are partitioned by account DID hash under `Library/Caches/chat-avatars/<accountDidHash>/`,
/// excluded from device backups, and fenced by a per-account purge generation so late background
/// tasks cannot recreate files after an account signs out.
actor ChatAvatarStore {
  static let shared = ChatAvatarStore()

  /// Longest side of a saved picture, in pixels. A notification avatar is far smaller.
  static let maxPixelSize = 192

  /// The only CDN hosts avatar downloads may contact.
  static let allowedHosts: Set<String> = ["cdn.bsky.app", "video.bsky.app"]

  /// HTTPS-only, redirect-free, cookie-free, byte-capped policy for avatar downloads.
  static let fetchPolicy = HardenedFetchPolicy(
    allowedSchemes: ["https"],
    maximumRedirects: 0,
    maximumBytes: 5 * 1_048_576,
    oversizeBehavior: .fail,
    acceptedMIMETypes: ["application/octet-stream", "binary/octet-stream"],
    acceptedMIMEPrefixes: ["image/"],
    totalTimeout: 15,
    headers: ["Accept": "image/*"]
  )

  private let logger = Logger(subsystem: "blue.catbird", category: "ChatAvatarStore")
  private let container: URL?
  private let download: @Sendable (URL) async throws -> Data
  /// The hashed source digest each saved file (by path) is known to match, or "" for a file
  /// known to be absent, so a repeated save of the same members touches neither the disk nor
  /// the network. A failed download records nothing, so the next save tries it again.
  private var knownSources: [String: String] = [:]
  /// Bumped by `clear(accountDID:)`. A writer that captured a generation before a purge drops
  /// its late write so a departed account's avatar files are not recreated.
  private var purgeGenerations: [String: UInt64] = [:]

  init(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    fetcher: HardenedURLFetcher = .shared,
    policy: HardenedFetchPolicy = ChatAvatarStore.fetchPolicy
  ) {
    self.container = container
    self.download = { url in
      try await Self.downloadAvatar(from: url, using: fetcher, policy: policy)
    }
  }

  init(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    download: @escaping @Sendable (URL) async throws -> Data
  ) {
    self.container = container
    self.download = download
  }

  /// Validates that `url` uses HTTPS on an allowlisted Bluesky CDN host with no custom port
  /// or userinfo.
  static func validatedAvatarURL(_ url: URL) -> URL? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == "https",
          let host = components.host?.lowercased(),
          allowedHosts.contains(host),
          components.port == nil,
          components.user == nil,
          components.password == nil
    else { return nil }
    return components.url
  }

  /// Downloads an avatar through `HardenedURLFetcher` after validating the HTTPS CDN allowlist.
  static func downloadAvatar(
    from url: URL,
    using fetcher: HardenedURLFetcher = .shared,
    policy: HardenedFetchPolicy = ChatAvatarStore.fetchPolicy
  ) async throws -> Data {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
      throw HardenedFetchError.rejected(.unsupportedScheme)
    }
    guard let validated = validatedAvatarURL(url) else {
      throw HardenedFetchError.rejected(.blockedHost)
    }
    let result = try await fetcher.fetch(validated, policy: policy)
    guard let finalHost = result.finalURL.host?.lowercased(), allowedHosts.contains(finalHost) else {
      throw HardenedFetchError.rejected(.blockedHost)
    }
    return result.data
  }

  /// The current purge generation for `accountDID`; capture it before an async fetch whose
  /// results are saved later.
  func purgeGeneration(accountDID: String) -> UInt64 {
    guard let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID) else { return 0 }
    return purgeGenerations[accountHash, default: 0]
  }

  /// Brings the saved pictures for `accountDID` in line with `avatars`: saves a new or changed
  /// picture, leaves an unchanged one alone, and removes the copy of a member who no longer has one.
  /// When `ifPurgeGeneration` is set and the account was purged since that generation was read,
  /// nothing is written.
  func save(
    _ avatars: [(did: String, avatarURL: URL?)],
    accountDID: String,
    ifPurgeGeneration expectedGeneration: UInt64? = nil
  ) async {
    guard let container,
          let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID),
          let accountDir = ChatAvatarFiles.accountDirectory(forAccountHash: accountHash, container: container)
    else { return }

    let generationToMatch = expectedGeneration ?? purgeGenerations[accountHash, default: 0]
    guard purgeGenerations[accountHash, default: 0] == generationToMatch else {
      logger.debug("Dropped a chat avatar write that started before the account was purged")
      return
    }

    for (did, avatarURL) in avatars {
      guard purgeGenerations[accountHash, default: 0] == generationToMatch else {
        logger.debug("Stopped a chat avatar write because the account was purged mid-batch")
        return
      }
      guard let file = ChatAvatarFiles.fileURL(forDID: did, accountHash: accountHash, container: container) else {
        continue
      }
      let sourceRecord = ChatAvatarFiles.sourceRecordURL(for: file)
      let sourceDigest = avatarURL.map(ChatAvatarFiles.sourceDigest(for:)) ?? ""
      if knownSources[file.path] == sourceDigest { continue }
      guard let avatarURL else {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: sourceRecord)
        knownSources[file.path] = ""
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
        // Re-check purge generation after the network suspension point so a concurrent
        // `clear(accountDID:)` always wins.
        guard purgeGenerations[accountHash, default: 0] == generationToMatch else {
          logger.debug("Dropped a downloaded chat avatar because the account was purged")
          return
        }
        guard let jpeg = Self.thumbnailJPEG(from: data) else {
          logger.debug("Chat member picture could not be decoded; not saved")
          // Not an image at this address: wait for the member's picture to change.
          knownSources[file.path] = sourceDigest
          continue
        }
        let rootDir = ChatAvatarFiles.directory(in: container)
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

  /// Deletes every saved chat avatar for `accountDID` and bumps its purge generation so any
  /// in-flight or late writes for that account are dropped. Other accounts' avatars stay intact.
  func clear(accountDID: String) async {
    guard let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID) else { return }
    purgeGenerations[accountHash, default: 0] &+= 1
    guard let container,
          let accountDir = ChatAvatarFiles.accountDirectory(forAccountHash: accountHash, container: container)
    else { return }
    let prefix = accountDir.path + "/"
    knownSources = knownSources.filter { key, _ in
      key != accountDir.path && !key.hasPrefix(prefix)
    }
    if FileManager.default.fileExists(atPath: accountDir.path) {
      do {
        try FileManager.default.removeItem(at: accountDir)
      } catch {
        logger.error("Failed to remove chat avatars for account: \(error.localizedDescription)")
      }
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
