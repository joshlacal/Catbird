import CatbirdMLSCore
import CoreGraphics
import Foundation
import ImageIO
import Intents
import Testing
import UniformTypeIdentifiers

@testable import Catbird

/// Stub URLProtocol for testing `ChatAvatarStore` through `HardenedURLFetcher` without live network.
private final class AvatarStubURLProtocol: URLProtocol, @unchecked Sendable {
  struct Response: Sendable {
    let statusCode: Int
    let contentType: String
    let body: Data
  }

  private static let lock = NSLock()
  private static var handler: (@Sendable (URL) -> Response)?
  private static var requestedURLs: [URL] = []

  static func install(_ handler: @escaping @Sendable (URL) -> Response) {
    lock.withLock {
      self.handler = handler
      self.requestedURLs = []
    }
  }

  static func reset() {
    lock.withLock {
      self.handler = nil
      self.requestedURLs = []
    }
  }

  static var recordedURLs: [URL] {
    lock.withLock { requestedURLs }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let responseHandler = Self.lock.withLock { () -> (@Sendable (URL) -> Response)? in
      Self.requestedURLs.append(url)
      return Self.handler
    }
    guard let responseHandler else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
      return
    }
    let stub = responseHandler(url)
    let http = HTTPURLResponse(
      url: url,
      statusCode: stub.statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: [
        "Content-Type": stub.contentType,
        "Content-Length": "\(stub.body.count)"
      ]
    )!
    client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: stub.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Sender pictures in encrypted-chat notifications come from copies the app saved earlier,
/// never from a download made when the message arrives.
@Suite("Chat Avatar Store", .serialized)
struct ChatAvatarStoreTests {
  private let accountA = "did:plc:readeraccount000000000000"
  private let accountB = "did:plc:otheraccount0000000000000"

  private final class Downloads: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    var count: Int { lock.withLock { urls.count } }
    func record(_ url: URL) { lock.withLock { urls.append(url) } }
  }

  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
  }

  private final class DownloadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var isOpen = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitForRelease() async {
      await withCheckedContinuation { continuation in
        let (resumeNow, watchers) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
          entered = true
          let watchers = entryWaiters
          entryWaiters = []
          if isOpen { return (true, watchers) }
          releaseWaiters.append(continuation)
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
      let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
        isOpen = true
        defer { releaseWaiters = [] }
        return releaseWaiters
      }
      waiters.forEach { $0.resume() }
    }
  }

  private func stubFetcher() -> HardenedURLFetcher {
    HardenedURLFetcher(
      protocolClasses: [AvatarStubURLProtocol.self],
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

  @Test("The store saves under the account-hash subdirectory, excludes from backup, and hashes .jpg.source")
  func storeFollowsTheProfileAndProtectsFiles() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let downloads = Downloads()
    let image = try pngData(width: 400, height: 400)
    let store = ChatAvatarStore(container: container) { url in
      downloads.record(url)
      return image
    }
    let peerDID = "did:plc:avatarmember0000000000000"
    let accountHash = try MLSAppGroupStorage.accountDidHash(for: accountA)
    let file = try #require(ChatAvatarFiles.fileURL(forDID: peerDID, accountDID: accountA, container: container))
    let sourceRecord = ChatAvatarFiles.sourceRecordURL(for: file)
    let rootDir = ChatAvatarFiles.rootDirectory(in: container)
    let accountDir = try #require(ChatAvatarFiles.directory(forAccountDID: accountA, container: container))
    let first = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(peerDID)/one@jpeg")!
    let second = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(peerDID)/two@jpeg")!

    #expect(file.path.contains("/Library/Caches/chat-avatars/\(accountHash)/"))
    #expect(!file.lastPathComponent.contains(peerDID))

    await store.save([(did: peerDID, avatarURL: first)], accountDID: accountA)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(downloads.count == 1)

    // Backup exclusion applied to root dir, account dir, .jpg, and .jpg.source.
    #expect(LocalCacheFileProtection.isExcludedFromBackup(rootDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(accountDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(file))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(sourceRecord))

    // .jpg.source stores only SHA256(avatarURL.absoluteString), never the raw URL or peer DID.
    let storedSource = try String(contentsOf: sourceRecord, encoding: .utf8)
    #expect(storedSource == ChatAvatarFiles.sourceDigest(for: first))
    #expect(!storedSource.contains(peerDID))
    #expect(!storedSource.contains("cdn.bsky.app"))

    // Unchanged: nothing is downloaded again.
    await store.save([(did: peerDID, avatarURL: first)], accountDID: accountA)
    #expect(downloads.count == 1)

    await store.save([(did: peerDID, avatarURL: second)], accountDID: accountA)
    #expect(downloads.count == 2)
    #expect(try String(contentsOf: sourceRecord, encoding: .utf8) == ChatAvatarFiles.sourceDigest(for: second))

    await store.save([(did: peerDID, avatarURL: nil)], accountDID: accountA)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(!FileManager.default.fileExists(atPath: sourceRecord.path))
    #expect(downloads.count == 2)
  }

  @Test("Something that is not a picture is never saved")
  func undecodableDownloadIsNotSaved() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let store = ChatAvatarStore(container: container) { _ in Data("<html>blocked</html>".utf8) }
    let did = "did:plc:avatarmember0000000000001"
    let file = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: accountA, container: container))

    await store.save(
      [(did: did, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/x@jpeg")!)],
      accountDID: accountA
    )
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test("Disallowed schemes, non-Bluesky hosts, and oversized responses are rejected through HardenedURLFetcher")
  func hardenedFetcherRejectsDisallowedAndOversizedURLs() async throws {
    let container = try scratchContainer()
    defer {
      AvatarStubURLProtocol.reset()
      try? FileManager.default.removeItem(at: container)
    }
    let validImage = try pngData(width: 32, height: 32)
    let oversizedBody = Data(repeating: 0xAB, count: 32_768)

    AvatarStubURLProtocol.install { url in
      if url.path.contains("oversized") {
        return .init(statusCode: 200, contentType: "image/jpeg", body: oversizedBody)
      }
      return .init(statusCode: 200, contentType: "image/png", body: validImage)
    }

    var tightPolicy = ChatAvatarStore.fetchPolicy
    tightPolicy.maximumBytes = 16_384
    let store = ChatAvatarStore(container: container, fetcher: stubFetcher(), fetchPolicy: tightPolicy)

    let httpPeer = "did:plc:httppeer00000000000000000"
    let foreignPeer = "did:plc:foreignpeer00000000000000"
    let oversizedPeer = "did:plc:oversizedpeer000000000000"
    let allowedPeer = "did:plc:allowedpeer00000000000000"

    await store.save([
      (did: httpPeer, avatarURL: URL(string: "http://cdn.bsky.app/img/avatar/plain/a/b@jpeg")!),
      (did: foreignPeer, avatarURL: URL(string: "https://evil.example.com/avatar.jpg")!),
      (did: oversizedPeer, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/oversized@jpeg")!),
      (did: allowedPeer, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/ok@jpeg")!)
    ], accountDID: accountA)

    let httpFile = try #require(ChatAvatarFiles.fileURL(forDID: httpPeer, accountDID: accountA, container: container))
    let foreignFile = try #require(ChatAvatarFiles.fileURL(forDID: foreignPeer, accountDID: accountA, container: container))
    let oversizedFile = try #require(ChatAvatarFiles.fileURL(forDID: oversizedPeer, accountDID: accountA, container: container))
    let allowedFile = try #require(ChatAvatarFiles.fileURL(forDID: allowedPeer, accountDID: accountA, container: container))

    #expect(!FileManager.default.fileExists(atPath: httpFile.path))
    #expect(!FileManager.default.fileExists(atPath: foreignFile.path))
    #expect(!FileManager.default.fileExists(atPath: oversizedFile.path))
    #expect(FileManager.default.fileExists(atPath: allowedFile.path))

    // Non-HTTPS and non-allowlisted hosts were rejected before any network request was issued.
    let hosts = AvatarStubURLProtocol.recordedURLs.compactMap(\.host)
    #expect(hosts.allSatisfy { ChatAvatarStore.allowedHosts.contains($0) })
    #expect(AvatarStubURLProtocol.recordedURLs.allSatisfy { $0.scheme == "https" })
  }

  @Test("clear(accountDID:) deletes only the target account and drops stale or concurrent writes")
  func clearIsAccountScopedAndDropsStaleWrites() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 200, height: 200)
    let peerDID = "did:plc:sharedcontact000000000000"
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(peerDID)/a@jpeg")!

    let store = ChatAvatarStore(container: container) { _ in image }
    await store.save([(did: peerDID, avatarURL: avatarURL)], accountDID: accountA)
    await store.save([(did: peerDID, avatarURL: avatarURL)], accountDID: accountB)

    let fileA = try #require(ChatAvatarFiles.fileURL(forDID: peerDID, accountDID: accountA, container: container))
    let fileB = try #require(ChatAvatarFiles.fileURL(forDID: peerDID, accountDID: accountB, container: container))
    #expect(FileManager.default.fileExists(atPath: fileA.path))
    #expect(FileManager.default.fileExists(atPath: fileB.path))

    // Capture stale generation before purge, then clear accountA only.
    let staleGenA = await store.purgeGeneration(accountDID: accountA)
    let genB = await store.purgeGeneration(accountDID: accountB)
    await store.clear(accountDID: accountA)

    #expect(!FileManager.default.fileExists(atPath: fileA.path))
    #expect(FileManager.default.fileExists(atPath: fileB.path))

    // Late write with stale generation is dropped.
    await store.save([(did: peerDID, avatarURL: avatarURL)], accountDID: accountA, ifPurgeGeneration: staleGenA)
    #expect(!FileManager.default.fileExists(atPath: fileA.path))

    // Another account's generation is unaffected.
    #expect(await store.purgeGeneration(accountDID: accountB) == genB)

    // In-flight download interrupted by clear(accountDID:) is also dropped on resume.
    let gate = DownloadGate()
    let gatedStore = ChatAvatarStore(container: container) { _ in
      await gate.waitForRelease()
      return image
    }
    let inFlightGen = await gatedStore.purgeGeneration(accountDID: accountA)
    let saveTask = Task {
      await gatedStore.save([(did: peerDID, avatarURL: avatarURL)], accountDID: accountA, ifPurgeGeneration: inFlightGen)
    }
    await gate.waitUntilEntered()
    await gatedStore.clear(accountDID: accountA)
    gate.open()
    await saveTask.value
    #expect(!FileManager.default.fileExists(atPath: fileA.path))
  }

  @Test("The extension reads strictly from the recipient account directory and tags INInteraction with groupIdentifier")
  func extensionReadsScopedPictureAndGroupsInteraction() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 300, height: 300)
    let store = ChatAvatarStore(container: container) { _ in image }
    let did = "did:plc:avatarsender00000000000000"
    let hashA = try MLSAppGroupStorage.accountDidHash(for: accountA)
    let hashB = try MLSAppGroupStorage.accountDidHash(for: accountB)

    await store.save(
      [(did: did, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/s@jpeg")!)],
      accountDID: accountA
    )

    let saved = try #require(NotificationService.savedSenderAvatar(
      for: preview(senderDid: "\(did)#device-7"),
      recipientAccountHash: hashA,
      container: container
    ))
    #expect(try pixelSize(of: saved).width == ChatAvatarStore.maxPixelSize)

    // Different recipient account or unknown recipient fails closed.
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: "\(did)#device-7"),
      recipientAccountHash: hashB,
      container: container
    ) == nil)
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: "\(did)#device-7"),
      recipientAccountHash: nil,
      container: container
    ) == nil)
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: "did:plc:someoneelse0000000000000000"),
      recipientAccountHash: hashA,
      container: container
    ) == nil)
    #expect(NotificationService.savedSenderAvatar(
      for: preview(senderDid: did, fallbackGeneric: true),
      recipientAccountHash: hashA,
      container: container
    ) == nil)

    let withPicture = NotificationService.incomingMessageIntent(
      preview: preview(senderDid: did), senderName: "Robin Lark", senderAvatar: saved)
    #expect(withPicture.sender?.image != nil)
    let withoutPicture = NotificationService.incomingMessageIntent(
      preview: preview(senderDid: did), senderName: "Robin Lark")
    #expect(withoutPicture.sender?.image == nil)

    // INInteraction carries the normalized recipient account hash as groupIdentifier.
    let interaction = try #require(NotificationService.incomingMessageInteraction(
      intent: withPicture,
      recipientAccountHash: hashA.uppercased()
    ))
    #expect(interaction.direction == .incoming)
    #expect(interaction.groupIdentifier == hashA)
    #expect(NotificationService.incomingMessageInteraction(intent: withPicture, recipientAccountHash: nil) == nil)
    #expect(NotificationService.incomingMessageInteraction(intent: withPicture, recipientAccountHash: "not-a-hash") == nil)
  }

  @Test("Bluesky chat members' pictures are saved for the extension, never the account's own")
  func blueskyChatMembersGetSavedPictures() {
    let account = "did:plc:readeraccount000000000000"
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
    let file = try #require(ChatAvatarFiles.fileURL(forDID: did, accountDID: accountA, container: container))

    await store.save([(did: did, avatarURL: avatarURL)], accountDID: accountA)
    #expect(!FileManager.default.fileExists(atPath: file.path))

    await store.save([(did: did, avatarURL: avatarURL)], accountDID: accountA)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(downloads.count == 2)

    // Saved now: the same member again downloads nothing.
    await store.save([(did: did, avatarURL: avatarURL)], accountDID: accountA)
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

  @Test("A Bluesky direct message carries the sender's saved picture only for the recipient account")
  func blueskyDirectMessageCarriesSavedPicture() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let image = try pngData(width: 300, height: 300)
    let store = ChatAvatarStore(container: container) { _ in image }
    let did = "did:plc:andrew00000000000000000000"
    await store.save(
      ChatManager.notificationAvatars(
        for: [(did: did, handle: "andrew.test", displayName: "andrew",
               avatarURL: "https://cdn.bsky.app/img/avatar/plain/did:plc:andrew/c@jpeg")],
        accountDID: accountA
      ),
      accountDID: accountA
    )

    let saved = try #require(NotificationService.savedAvatar(
      forDID: did, recipientAccountDID: accountA, container: container))
    #expect(NotificationService.savedAvatar(forDID: did, recipientAccountDID: accountB, container: container) == nil)
    #expect(NotificationService.savedAvatar(forDID: did, recipientAccountDID: nil, container: container) == nil)

    let intent = NotificationService.incomingMessageIntent(
      senderID: NotificationService.canonicalRootDID(did),
      senderName: "andrew",
      conversationID: "3kconvo",
      senderAvatar: saved)
    #expect(intent.sender?.image != nil)

    let recipientHash = try #require(NotificationService.recipientAccountHash(recipientAccountDID: accountA))
    let interaction = try #require(NotificationService.incomingMessageInteraction(
      intent: intent,
      recipientAccountHash: recipientHash
    ))
    #expect(interaction.groupIdentifier == recipientHash)
  }

  @Test("One-time upgrade migration deletes legacy unscoped chat-avatars and clears ungrouped Siri donations once")
  func upgradeMigrationRunsOnce() async throws {
    let container = try scratchContainer()
    defer { try? FileManager.default.removeItem(at: container) }
    let suiteName = "ChatAvatarStoreMigrationTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // Seed legacy unscoped files alongside a new account-scoped file.
    let legacyDir = ChatAvatarFiles.legacyDirectory(in: container)
    try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    let legacyFile = legacyDir.appendingPathComponent("old-peer.jpg")
    try Data([0xFF, 0xD8, 0xFF]).write(to: legacyFile)

    let scopedDir = try #require(ChatAvatarFiles.directory(forAccountDID: accountA, container: container))
    try FileManager.default.createDirectory(at: scopedDir, withIntermediateDirectories: true)
    let scopedFile = scopedDir.appendingPathComponent("current-peer.jpg")
    try Data([0xFF, 0xD8, 0xFF]).write(to: scopedFile)

    let deleteCalls = Counter()
    await ChatAvatarStore.migrateLegacyStorageIfNeeded(
      container: container,
      defaults: defaults,
      deleteAllInteractions: { deleteCalls.increment() }
    )

    #expect(!FileManager.default.fileExists(atPath: legacyDir.path))
    #expect(FileManager.default.fileExists(atPath: scopedFile.path))
    #expect(deleteCalls.count == 1)
    #expect(defaults.bool(forKey: ChatAvatarStore.legacyCleanupCompletedKey))

    // Subsequent launches do not repeat deleteAllInteractions.
    await ChatAvatarStore.migrateLegacyStorageIfNeeded(
      container: container,
      defaults: defaults,
      deleteAllInteractions: { deleteCalls.increment() }
    )
    #expect(deleteCalls.count == 1)
  }
}
