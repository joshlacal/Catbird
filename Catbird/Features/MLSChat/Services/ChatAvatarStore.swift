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

  /// Default cap on concurrent avatar downloads per batch, matching `HardenedURLFetcher`'s
  /// `httpMaximumConnectionsPerHost`.
  static let defaultMaxConcurrentDownloads = 4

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

  struct SaveContext: Sendable {
    let accountHash: String
    let accountDir: URL
    let container: URL
    let generationToMatch: UInt64
  }

  struct LatestRequest: Equatable {
    let sequence: UInt64
    let sourceDigest: String
  }

  struct PendingAvatar: Sendable {
    let file: URL
    let sourceRecord: URL
    let avatarURL: URL
    let sourceDigest: String
    let requestSequence: UInt64
  }

  struct InFlightDownload {
    let token: UUID
    let accountHash: String
    let generation: UInt64
    let requestSequence: UInt64
    let sourceDigest: String
    let task: Task<Data?, Error>
  }

  let logger = Logger(subsystem: "blue.catbird", category: "ChatAvatarStore")
  private let container: URL?
  private let maxConcurrentDownloads: Int
  let download: @Sendable (URL) async throws -> Data
  /// The hashed source digest each saved file (by path) is known to match, or "" for a file
  /// known to be absent, so a repeated save of the same members touches neither the disk nor
  /// the network. A failed download records nothing, so the next save tries it again.
  var knownSources: [String: String] = [:]
  /// Bumped by `clear(accountDID:)`. A writer that captured a generation before a purge drops
  /// its late write so a departed account's avatar files are not recreated.
  var purgeGenerations: [String: UInt64] = [:]
  /// Active downloads keyed by destination file path so overlapping saves coalesce onto a single
  /// network fetch and `clear(accountDID:)` can cancel work for a purged account.
  var inFlightDownloads: [String: InFlightDownload] = [:]
  /// Latest requested source digest per destination path so queued or in-flight older work is
  /// invalidated before cache checks and cannot resurrect a removed or superseded avatar.
  var nextRequestSequence: UInt64 = 0
  var latestRequests: [String: LatestRequest] = [:]
  /// Cached directory protection state to avoid repeating filesystem metadata writes per avatar.
  var protectedRootDir = false
  var protectedAccountHashes: Set<String> = []

  init(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    fetcher: HardenedURLFetcher = .shared,
    policy: HardenedFetchPolicy = ChatAvatarStore.fetchPolicy,
    maxConcurrentDownloads: Int = ChatAvatarStore.defaultMaxConcurrentDownloads
  ) {
    self.container = container
    self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
    self.download = { url in
      try await Self.downloadAvatar(from: url, using: fetcher, policy: policy)
    }
  }

  // periphery:ignore - used by unit tests to inject stubbed avatar downloads
  init(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    maxConcurrentDownloads: Int = ChatAvatarStore.defaultMaxConcurrentDownloads,
    download: @escaping @Sendable (URL) async throws -> Data
  ) {
    self.container = container
    self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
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

    let context = SaveContext(
      accountHash: accountHash, accountDir: accountDir,
      container: container, generationToMatch: generationToMatch
    )
    let pendingWork = preparePendingAvatars(from: avatars, context: context)
    guard !pendingWork.isEmpty else { return }

    let workerLimit = min(maxConcurrentDownloads, pendingWork.count)
    var iterator = pendingWork.makeIterator()

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<workerLimit {
        guard let item = iterator.next() else { break }
        group.addTask { await self.fetchAndSave(item, context: context) }
      }
      while await group.next() != nil {
        guard purgeGenerations[accountHash, default: 0] == generationToMatch else {
          logger.debug("Stopped a chat avatar write because the account was purged mid-batch")
          group.cancelAll()
          break
        }
        if let nextItem = iterator.next() {
          group.addTask { await self.fetchAndSave(nextItem, context: context) }
        }
      }
    }
  }

  /// Deletes every saved chat avatar for `accountDID` and bumps its purge generation so any
  /// in-flight or late writes for that account are dropped. Other accounts' avatars stay intact.
  func clear(accountDID: String) async {
    guard let accountHash = ChatAvatarFiles.accountDidHash(for: accountDID) else { return }
    purgeGenerations[accountHash, default: 0] &+= 1
    cancelInFlightDownloads(forAccountHash: accountHash)
    protectedAccountHashes.remove(accountHash)
    protectedRootDir = false

    guard let container,
          let accountDir = ChatAvatarFiles.accountDirectory(forAccountHash: accountHash, container: container)
    else { return }
    let prefix = accountDir.path + "/"
    knownSources = knownSources.filter { key, _ in key != accountDir.path && !key.hasPrefix(prefix) }
    latestRequests = latestRequests.filter { key, _ in key != accountDir.path && !key.hasPrefix(prefix) }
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
    guard
      let source = ImageIOPipeline.makeImageSource(from: data),
      let thumbnail = ImageIOPipeline.downsample(source, maxPixelSize: maxPixelSize),
      let opaque = ImageIOPipeline.opaqueImageForJPEG(thumbnail, source: source)
    else {
      return nil
    }
    return ImageIOPipeline.encodeJPEG(opaque, quality: 0.8)
  }
}
