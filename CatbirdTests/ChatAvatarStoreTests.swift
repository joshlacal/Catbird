import CatbirdMLSCore
import CoreGraphics
import Foundation
import ImageIO
import Intents
import Testing
import UniformTypeIdentifiers

@testable import Catbird

/// Sender pictures in encrypted-chat notifications come from copies the app saved earlier,
/// never from a download made when the message arrives.
@Suite("Chat Avatar Store", .serialized)
struct ChatAvatarStoreTests {
  private static let accountA = "did:plc:readeraccount000000000000"
  private static let accountB = "did:plc:otheraccount0000000000000"

  private final class Downloads: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var count: Int { lock.withLock { urls.count } }
    func record(_ url: URL) { lock.withLock { urls.append(url) } }
  }

  private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var entered = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
      await withCheckedContinuation { continuation in
        let (resumeNow, watchers) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
          entered = true
          let watchers = entryWaiters
          entryWaiters = []
          if opened { return (true, watchers) }
          waiters.append(continuation)
          return (false, watchers)
        }
        watchers.forEach { $0.resume() }
        if resumeNow { continuation.resume() }
      }
    }

    func waitUntilEntered() async {
      await withCheckedContinuation { continuation in
        let already = lock.withLock { () -> Bool in
          if entered { return true }
          entryWaiters.append(continuation)
          return false
        }
        if already { continuation.resume() }
      }
    }

    func open() {
      let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
        opened = true
        defer { waiters = [] }
        return waiters
      }
      pending.forEach { $0.resume() }
    }
  }

  private final class AvatarStubProtocol: URLProtocol, @unchecked Sendable {
    private struct Entry {
      var mime: String
      var data: Data
      var requests: Int = 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [String: Entry] = [:]

    static func reset() {
      lock.withLock { entries.removeAll() }
    }

    static func install(host: String, mime: String, data: Data) {
      lock.withLock { entries[host.lowercased()] = Entry(mime: mime, data: data) }
    }

    static func requestCount(host: String) -> Int {
      lock.withLock { entries[host.lowercased()]?.requests ?? 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      guard let url = request.url, let host = url.host?.lowercased() else {
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        return
      }
      let entry = Self.lock.withLock { () -> Entry? in
        Self.entries[host]?.requests += 1
        return Self.entries[host]
      }
      guard let entry else {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
        return
      }
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": entry.mime]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: entry.data)
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private static func stubFetcher() -> HardenedURLFetcher {
    HardenedURLFetcher(
      protocolClasses: [AvatarStubProtocol.self],
      resolver: { _ in [.v4(WebFetchURLPolicy.IPv4Address("93.184.216.34")!)] },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )
  }

  private func scratchContainer() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ChatAvatarStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func pngData(width: Int, height: Int) throws -> Data {
    let context = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
      output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private func pixelSize(of data: Data) throws -> (width: Int, height: Int) {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return (image.width, image.height)
  }

  private func preview(senderDid: String, fallbackGeneric: Bool = false) -> NotificationPreview {
    NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000020",
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      senderDid: senderDid,
      senderDisplayName: nil,
      groupTitle: nil,
      body: "On my way",
      epoch: 1,
      seq: 3,
      fromCache: false,
      fallbackGeneric: fallbackGeneric,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: false,
      isOwnSiblingSender: false
    )
  }

  @Test("A saved picture is a small JPEG, whatever was downloaded")
  func thumbnailIsSmallJPEG() throws {
    let jpeg = try #require(ChatAvatarStore.thumbnailJPEG(from: try pngData(width: 900, height: 600)))
    let size = try pixelSize(of: jpeg)
    #expect(max(size.width, size.height) == ChatAvatarStore.maxPixelSize)
    #expect(size.width > size.height)
    #expect(ChatAvatarStore.thumbnailJPEG(from: Data("not an image".utf8)) == nil)
  }

  @Test(
    "thumbnailJPEG selects the designated primary image of multi-image HEIF",
    .enabled(
      if: ComposerHEIFFixtures.encodes(.heic),
      "HEIC encoder cannot finalize a fixture on this host"
    )
  )
  func thumbnailJPEGUsesHEIFPrimaryImage() throws {
    let heic = try #require(ComposerHEIFFixtures.heicWithSecondImagePrimary())
    let jpeg = try #require(ChatAvatarStore.thumbnailJPEG(from: heic, maxPixelSize: 96))

    let size = try pixelSize(of: jpeg)
    #expect(size.width == 64)
    #expect(size.height == 96)

    let actual = ComposerHEIFFixtures.storedQuadrantColours(of: jpeg)
    let expected = ComposerHEIFFixtures.expectedUprightColours(orientation: 6)
    #expect(
      ComposerHEIFFixtures.coloursMatch(actual, expected),
      "Expected HEIF primary image quadrants, got \(String(describing: actual))"
    )
  }

  @Test("The store saves under the account-hash cache directory, excludes from backup, and hashes source metadata")
  func storeFollowsTheProfileAndProtectsFiles() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let downloads = Downloads()
    let image = try pngData(width: 400, height: 400)
    let store = ChatAvatarStore(container: container) { url in
      downloads.record(url)
      return image
    }
    let did = "did:plc:avatarmember0000000000000"
    let accountHash = try #require(ChatAvatarFiles.accountDidHash(for: Self.accountA))
    #expect(accountHash == (try MLSAppGroupStorage.accountDidHash(for: Self.accountA)))
    let file = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: Self.accountA, container: container))
    let sourceRecord = ChatAvatarFiles.sourceRecordURL(for: file)
    let rootDir = ChatAvatarFiles.directory(in: container)
    let accountDir = try #require(ChatAvatarFiles.accountDirectory(forAccountDID: Self.accountA, container: container))
    let first = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/one@jpeg")!
    let second = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/two@jpeg")!

    #expect(file.path.contains("/Library/Caches/chat-avatars/\(accountHash)/"))
    #expect(!file.path.contains("did:plc:"))

    await store.save([(did: did, avatarURL: first)], accountDID: Self.accountA)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(FileManager.default.fileExists(atPath: sourceRecord.path))
    #expect(downloads.count == 1)

    // Backup exclusion is applied to root dir, account dir, image file, and source record.
    #expect(LocalCacheFileProtection.isExcludedFromBackup(rootDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(accountDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(file))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(sourceRecord))

    // `.jpg.source` contains only the SHA-256 digest of the URL, never the raw URL or peer DID.
    let storedSource = try String(contentsOf: sourceRecord, encoding: .utf8)
    #expect(storedSource == ChatAvatarFiles.sourceDigest(for: first))
    #expect(!storedSource.contains("did:plc:"))
    #expect(!storedSource.contains("https://"))

    // Unchanged: nothing is downloaded again.
    await store.save([(did: did, avatarURL: first)], accountDID: Self.accountA)
    #expect(downloads.count == 1)

    await store.save([(did: did, avatarURL: second)], accountDID: Self.accountA)
    #expect(downloads.count == 2)
    #expect((try String(contentsOf: sourceRecord, encoding: .utf8)) == ChatAvatarFiles.sourceDigest(for: second))

    await store.save([(did: did, avatarURL: nil)], accountDID: Self.accountA)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(!FileManager.default.fileExists(atPath: sourceRecord.path))
    #expect(downloads.count == 2)
  }

  @Test("HardenedURLFetcher rejects non-HTTPS, non-allowlisted, and oversized avatar URLs")
  func hardenedFetcherRejectsUnsafeAndOversizedURLs() async throws {
    AvatarStubProtocol.reset()
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 200, height: 200)
    AvatarStubProtocol.install(host: "cdn.bsky.app", mime: "image/png", data: image)
    AvatarStubProtocol.install(host: "evil.example", mime: "image/png", data: image)

    let fetcher = Self.stubFetcher()
    let did = "did:plc:avatarmember0000000000002"

    // Non-HTTPS rejected before connecting.
    let insecureURL = URL(string: "http://cdn.bsky.app/img/avatar/plain/\(did)/a@jpeg")!
    await #expect(throws: HardenedFetchError.rejected(.unsupportedScheme)) {
      _ = try await ChatAvatarStore.downloadAvatar(from: insecureURL, using: fetcher)
    }

    // Non-allowlisted host rejected before connecting.
    let untrustedURL = URL(string: "https://evil.example/avatar.png")!
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await ChatAvatarStore.downloadAvatar(from: untrustedURL, using: fetcher)
    }
    #expect(AvatarStubProtocol.requestCount(host: "evil.example") == 0)

    // Oversized payload rejected by HardenedFetchPolicy byte cap.
    let tightPolicy = HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: 0,
      maximumBytes: 64,
      oversizeBehavior: .fail,
      acceptedMIMEPrefixes: ["image/"],
      totalTimeout: 10
    )
    let validURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/a@jpeg")!
    await #expect(throws: HardenedFetchError.tooLarge(limit: 64)) {
      _ = try await ChatAvatarStore.downloadAvatar(from: validURL, using: fetcher, policy: tightPolicy)
    }

    // Through ChatAvatarStore.save: rejected URLs never write files; valid HTTPS CDN URL succeeds.
    let store = ChatAvatarStore(container: container, fetcher: fetcher)
    await store.save([(did: did, avatarURL: insecureURL)], accountDID: Self.accountA)
    await store.save([(did: did, avatarURL: untrustedURL)], accountDID: Self.accountA)
    let file = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: Self.accountA, container: container))
    #expect(!FileManager.default.fileExists(atPath: file.path))

    let oversizedStore = ChatAvatarStore(container: container, fetcher: fetcher, policy: tightPolicy)
    await oversizedStore.save([(did: did, avatarURL: validURL)], accountDID: Self.accountA)
    #expect(!FileManager.default.fileExists(atPath: file.path))

    await store.save([(did: did, avatarURL: validURL)], accountDID: Self.accountA)
    #expect(FileManager.default.fileExists(atPath: file.path))
  }

  @Test("clear(accountDID:) removes only the target account's files and drops stale or concurrent writes")
  func clearIsAccountScopedAndFencesConcurrentWrites() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 200, height: 200)
    let did = "did:plc:sharedpeer000000000000000"
    let url = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/a@jpeg")!

    let store = ChatAvatarStore(container: container) { _ in image }
    await store.save([(did: did, avatarURL: url)], accountDID: Self.accountA)
    await store.save([(did: did, avatarURL: url)], accountDID: Self.accountB)

    let fileA = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: Self.accountA, container: container))
    let fileB = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: Self.accountB, container: container))
    #expect(FileManager.default.fileExists(atPath: fileA.path))
    #expect(FileManager.default.fileExists(atPath: fileB.path))

    let staleGeneration = await store.purgeGeneration(accountDID: Self.accountA)
    await store.clear(accountDID: Self.accountA)

    #expect(!FileManager.default.fileExists(atPath: fileA.path))
    #expect(FileManager.default.fileExists(atPath: fileB.path))

    // A late write carrying the pre-purge generation is dropped.
    await store.save([(did: did, avatarURL: url)], accountDID: Self.accountA, ifPurgeGeneration: staleGeneration)
    #expect(!FileManager.default.fileExists(atPath: fileA.path))

    // A write whose download is in flight when clear(accountDID:) runs is also dropped.
    let gate = AsyncGate()
    let racingStore = ChatAvatarStore(container: container) { _ in
      await gate.wait()
      return image
    }
    let genBeforeRace = await racingStore.purgeGeneration(accountDID: Self.accountA)
    let inFlight = Task {
      await racingStore.save([(did: did, avatarURL: url)], accountDID: Self.accountA, ifPurgeGeneration: genBeforeRace)
    }
    await gate.waitUntilEntered()
    await racingStore.clear(accountDID: Self.accountA)
    gate.open()
    await inFlight.value
    #expect(!FileManager.default.fileExists(atPath: fileA.path))
  }

  @Test("Something that is not a picture is never saved")
  func undecodableDownloadIsNotSaved() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let store = ChatAvatarStore(container: container) { _ in Data("<html>blocked</html>".utf8) }
    let did = "did:plc:avatarmember0000000000001"
    let file = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: Self.accountA, container: container))

    await store.save(
      [(did: did, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/x@jpeg")!)],
      accountDID: Self.accountA
    )
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test("The extension reads avatars strictly from the recipient account directory and tags Siri interactions")
  func extensionReadsScopedPictureAndTagsInteraction() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 300, height: 300)
    let store = ChatAvatarStore(container: container) { _ in image }
    let did = "did:plc:avatarsender00000000000000"
    let hashA = try #require(ChatAvatarFiles.accountDidHash(for: Self.accountA))
    let hashB = try #require(ChatAvatarFiles.accountDidHash(for: Self.accountB))

    await store.save(
      [(did: did, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/s@jpeg")!)],
      accountDID: Self.accountA
    )

    let saved = try #require(NotificationService.savedSenderAvatar(
      for: preview(senderDid: "\(did)#device-7"),
      recipientAccountHash: hashA,
      container: container
    ))
    #expect(try pixelSize(of: saved).width == ChatAvatarStore.maxPixelSize)

    // Another account cannot read account A's cached avatar, and unknown recipients fail closed.
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: did), recipientAccountHash: hashB, container: container) == nil)
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: did), recipientAccountHash: nil, container: container) == nil)
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: did), recipientAccountHash: "", container: container) == nil)

    // No saved picture, or nothing decrypted: no picture, and nothing is fetched.
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: "did:plc:someoneelse0000000000000000"),
      recipientAccountHash: hashA,
      container: container) == nil)
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: did, fallbackGeneric: true),
      recipientAccountHash: hashA,
      container: container) == nil)

    let withPicture = NotificationService.incomingMessageIntent(
      preview: preview(senderDid: did), senderName: "Robin Lark", senderAvatar: saved)
    #expect(withPicture.sender?.image != nil)
    let withoutPicture = NotificationService.incomingMessageIntent(
      preview: preview(senderDid: did), senderName: "Robin Lark")
    #expect(withoutPicture.sender?.image == nil)

    // Donated Siri interactions carry the recipient account hash as groupIdentifier.
    let interaction = NotificationService.incomingMessageInteraction(
      intent: withPicture, recipientAccountHash: hashA.uppercased())
    #expect(interaction.direction == .incoming)
    #expect(interaction.groupIdentifier == hashA)

    let unknownRecipientInteraction = NotificationService.incomingMessageInteraction(
      intent: withPicture, recipientAccountHash: nil)
    #expect(unknownRecipientInteraction.groupIdentifier == nil)
  }

  @Test("Bluesky chat members' pictures are saved for the extension, never the account's own")
  func blueskyChatMembersGetSavedPictures() {
    let account = Self.accountA
    let avatars = ChatManager.notificationAvatars(
      for: [
        (did: account, handle: "reader.test", displayName: "Reader", avatarURL: "https://cdn.bsky.app/img/avatar/plain/a/b@jpeg"),
        (did: "did:plc:andrew00000000000000000000", handle: "andrew.test", displayName: "andrew",
         avatarURL: "https://cdn.bsky.app/img/avatar/plain/did:plc:andrew/c@jpeg"),
        (did: "did:plc:nopicture000000000000000", handle: "plain.test", displayName: nil, avatarURL: nil),
        // The same member in a second conversation is listed once.
        (did: "did:plc:andrew00000000000000000000", handle: "andrew.test", displayName: "andrew",
         avatarURL: "https://cdn.bsky.app/img/avatar/plain/did:plc:andrew/c@jpeg"),
      ],
      accountDID: account.uppercased()
    )
    #expect(avatars.map { $0.did } == ["did:plc:andrew00000000000000000000", "did:plc:nopicture000000000000000"])
    #expect(avatars[0].avatarURL?.host == "cdn.bsky.app")
    // A member without a picture is listed so a picture they removed is removed here too.
    #expect(avatars[1].avatarURL == nil)
  }

  @Test("A picture whose download failed is tried again on the next save")
  func failedDownloadIsRetried() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let downloads = Downloads()
    let image = try pngData(width: 200, height: 200)
    let store = ChatAvatarStore(container: container) { url in
      downloads.record(url)
      if downloads.count == 1 { throw URLError(.timedOut) }
      return image
    }
    let did = "did:plc:andrew00000000000000000000"
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/andrew@jpeg")!
    let file = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: Self.accountA, container: container))

    await store.save([(did: did, avatarURL: avatarURL)], accountDID: Self.accountA)
    #expect(!FileManager.default.fileExists(atPath: file.path))

    await store.save([(did: did, avatarURL: avatarURL)], accountDID: Self.accountA)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(downloads.count == 2)

    // Saved now: the same member again downloads nothing.
    await store.save([(did: did, avatarURL: avatarURL)], accountDID: Self.accountA)
    #expect(downloads.count == 2)
  }

  @Test("A Bluesky direct message is shown from its sender, by cached profile or the push's own title")
  func blueskyChatSenderNameFallsBackToThePushTitle() {
    #expect(NotificationService.blueskyChatSenderName(
      cachedDisplayName: "andrew", cachedHandle: "andrew.test", pushTitle: "New message") == "andrew")
    #expect(NotificationService.blueskyChatSenderName(
      cachedDisplayName: " ", cachedHandle: "andrew.test", pushTitle: "") == "andrew.test")
    // Not cached on this device: the gateway already named the sender in the title.
    #expect(NotificationService.blueskyChatSenderName(
      cachedDisplayName: nil, cachedHandle: nil, pushTitle: "andrew") == "andrew")
    // The gateway could not name them either.
    #expect(NotificationService.blueskyChatSenderName(
      cachedDisplayName: nil, cachedHandle: nil, pushTitle: "New message") == nil)
    #expect(NotificationService.blueskyChatSenderName(
      cachedDisplayName: nil, cachedHandle: nil, pushTitle: "  ") == nil)
  }

  @Test("A Bluesky direct message carries the sender's saved picture scoped to the recipient account")
  func blueskyDirectMessageCarriesSavedPicture() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 300, height: 300)
    let store = ChatAvatarStore(container: container) { _ in image }
    let did = "did:plc:andrew00000000000000000000"
    let hashA = try #require(ChatAvatarFiles.accountDidHash(for: Self.accountA))
    let hashB = try #require(ChatAvatarFiles.accountDidHash(for: Self.accountB))

    await store.save(
      ChatManager.notificationAvatars(
        for: [(did: did, handle: "andrew.test", displayName: "andrew",
               avatarURL: "https://cdn.bsky.app/img/avatar/plain/did:plc:andrew/c@jpeg")],
        accountDID: Self.accountA
      ),
      accountDID: Self.accountA
    )

    let saved = try #require(NotificationService.savedAvatar(
      forDID: did, recipientAccountHash: hashA, container: container))
    #expect(NotificationService.savedAvatar(
      forDID: did, recipientAccountHash: hashB, container: container) == nil)
    #expect(NotificationService.savedAvatar(
      forDID: did, recipientAccountHash: nil, container: container) == nil)

    let intent = NotificationService.incomingMessageIntent(
      senderID: NotificationService.canonicalRootDID(did),
      senderName: "andrew",
      conversationID: "3kconvo",
      senderAvatar: saved)
    #expect(intent.sender?.image != nil)
    let interaction = NotificationService.incomingMessageInteraction(
      intent: intent, recipientAccountHash: hashA)
    #expect(interaction.groupIdentifier == hashA)
  }
}
