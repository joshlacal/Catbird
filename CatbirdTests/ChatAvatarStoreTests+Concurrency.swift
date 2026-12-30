import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Catbird

extension ChatAvatarStoreTests {
  private static let concurrencyAccountA = "did:plc:concurrentaccounta00000000"
  private static let concurrencyAccountB = "did:plc:concurrentaccountb00000000"

  private final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var activeCount = 0
    private var peakCount = 0
    private var totalCount = 0
    private var targetPeak = 0
    private var peakReachedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    init(targetPeak: Int = 0, startReleased: Bool = true) {
      self.targetPeak = targetPeak
      self.released = startReleased
    }

    var peak: Int { lock.withLock { peakCount } }
    var total: Int { lock.withLock { totalCount } }

    func enterAndWaitIfNeeded() async {
      let peakWatchers = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
        activeCount += 1
        totalCount += 1
        if activeCount > peakCount {
          peakCount = activeCount
        }
        guard targetPeak > 0, peakCount >= targetPeak else { return [] }
        defer { peakReachedWaiters = [] }
        return peakReachedWaiters
      }
      for watcher in peakWatchers {
        watcher.resume()
      }

      await withCheckedContinuation { continuation in
        let shouldResume = lock.withLock { () -> Bool in
          if released { return true }
          releaseWaiters.append(continuation)
          return false
        }
        if shouldResume { continuation.resume() }
      }
    }

    func leave() {
      lock.withLock {
        activeCount -= 1
      }
    }

    func waitUntilPeakReached() async {
      await withCheckedContinuation { continuation in
        let alreadyReached = lock.withLock { () -> Bool in
          if peakCount >= targetPeak { return true }
          peakReachedWaiters.append(continuation)
          return false
        }
        if alreadyReached { continuation.resume() }
      }
    }

    func releaseAll() {
      let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
        released = true
        defer { releaseWaiters = [] }
        return releaseWaiters
      }
      for continuation in pending {
        continuation.resume()
      }
    }
  }

  private func makeConcurrencyContainer() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ChatAvatarStoreConcurrencyTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func makeSamplePNG(width: Int = 200, height: Int = 200) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.3, green: 0.6, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(
        output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  @Test("Batch saves run downloads concurrently up to the configured cap and never exceed it")
  func concurrentBatchDownloadsRespectConfiguredCap() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let cap = 4
    let tracker = ConcurrencyTracker(targetPeak: cap, startReleased: false)
    let image = try makeSamplePNG()
    let store = ChatAvatarStore(container: container, maxConcurrentDownloads: cap) { _ in
      await tracker.enterAndWaitIfNeeded()
      defer { tracker.leave() }
      return image
    }

    let avatars: [(did: String, avatarURL: URL?)] = (0..<10).map { index in
      let did = "did:plc:batchmember000000000000\(index)"
      let url = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/pic@jpeg")!
      return (did: did, avatarURL: url)
    }

    let saveTask = Task {
      await store.save(avatars, accountDID: Self.concurrencyAccountA)
    }

    await tracker.waitUntilPeakReached()
    #expect(tracker.peak == cap)
    tracker.releaseAll()
    await saveTask.value

    #expect(tracker.peak <= cap)
    #expect(tracker.total == avatars.count)
    for avatar in avatars {
      let file = try #require(
        ChatAvatarFiles.fileURL(
          forDID: avatar.did, accountDID: Self.concurrencyAccountA, container: container))
      #expect(FileManager.default.fileExists(atPath: file.path))
    }
  }

  @Test("Overlapping save calls for the same DID and URL coalesce into a single download")
  func overlappingSavesCoalesceInFlightDownload() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let tracker = ConcurrencyTracker(targetPeak: 1, startReleased: false)
    let image = try makeSamplePNG()
    let store = ChatAvatarStore(container: container) { _ in
      await tracker.enterAndWaitIfNeeded()
      defer { tracker.leave() }
      return image
    }

    let did = "did:plc:coalescedmember0000000000"
    let url = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/same@jpeg")!
    let file = try #require(
      ChatAvatarFiles.fileURL(
        forDID: did, accountDID: Self.concurrencyAccountA, container: container))

    let firstSave = Task {
      await store.save([(did: did, avatarURL: url)], accountDID: Self.concurrencyAccountA)
    }
    await tracker.waitUntilPeakReached()

    let secondSave = Task {
      await store.save([(did: did, avatarURL: url)], accountDID: Self.concurrencyAccountA)
    }
    try await Task.sleep(for: .milliseconds(25))

    tracker.releaseAll()
    await firstSave.value
    await secondSave.value

    #expect(tracker.total == 1)
    #expect(FileManager.default.fileExists(atPath: file.path))
    #expect(FileManager.default.fileExists(atPath: ChatAvatarFiles.sourceRecordURL(for: file).path))
  }

  @Test("clear(accountDID:) during concurrent downloads prevents purged account files while leaving others intact")
  func clearDuringConcurrentDownloadsFencesOnlyTargetAccount() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let tracker = ConcurrencyTracker(targetPeak: 4, startReleased: false)
    let image = try makeSamplePNG()
    let store = ChatAvatarStore(container: container, maxConcurrentDownloads: 4) { _ in
      await tracker.enterAndWaitIfNeeded()
      defer { tracker.leave() }
      return image
    }

    let avatarsA: [(did: String, avatarURL: URL?)] = (0..<4).map { index in
      let did = "did:plc:purgedmember00000000000\(index)"
      return (did: did, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/a@jpeg")!)
    }
    let avatarsB: [(did: String, avatarURL: URL?)] = (0..<2).map { index in
      let did = "did:plc:survivingmember000000000\(index)"
      return (did: did, avatarURL: URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/b@jpeg")!)
    }

    let genA = await store.purgeGeneration(accountDID: Self.concurrencyAccountA)
    let genB = await store.purgeGeneration(accountDID: Self.concurrencyAccountB)
    let taskA = Task { await store.save(avatarsA, accountDID: Self.concurrencyAccountA, ifPurgeGeneration: genA) }
    let taskB = Task { await store.save(avatarsB, accountDID: Self.concurrencyAccountB, ifPurgeGeneration: genB) }

    await tracker.waitUntilPeakReached()
    await store.clear(accountDID: Self.concurrencyAccountA)
    tracker.releaseAll()
    await taskA.value
    await taskB.value

    for avatar in avatarsA {
      let file = try #require(
        ChatAvatarFiles.fileURL(
          forDID: avatar.did, accountDID: Self.concurrencyAccountA, container: container))
      #expect(!FileManager.default.fileExists(atPath: file.path))
      #expect(!FileManager.default.fileExists(atPath: ChatAvatarFiles.sourceRecordURL(for: file).path))
    }
    for avatar in avatarsB {
      let file = try #require(
        ChatAvatarFiles.fileURL(
          forDID: avatar.did, accountDID: Self.concurrencyAccountB, container: container))
      #expect(FileManager.default.fileExists(atPath: file.path))
      #expect(FileManager.default.fileExists(atPath: ChatAvatarFiles.sourceRecordURL(for: file).path))
    }
  }

  @Test("Directory and file backup exclusions persist across cached batches and after clear plus fresh save")
  func backupExclusionPersistsAcrossCachedBatchesAndAfterClear() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let image = try makeSamplePNG()
    let store = ChatAvatarStore(container: container) { _ in image }
    let rootDir = ChatAvatarFiles.directory(in: container)
    let accountDir = try #require(
      ChatAvatarFiles.accountDirectory(forAccountDID: Self.concurrencyAccountA, container: container))

    let firstDID = "did:plc:protectedmember0000000001"
    let secondDID = "did:plc:protectedmember0000000002"
    let firstURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(firstDID)/1@jpeg")!
    let secondURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(secondDID)/2@jpeg")!

    await store.save(
      [(did: firstDID, avatarURL: firstURL), (did: secondDID, avatarURL: secondURL)],
      accountDID: Self.concurrencyAccountA
    )

    let firstFile = try #require(
      ChatAvatarFiles.fileURL(
        forDID: firstDID, accountDID: Self.concurrencyAccountA, container: container))
    let secondFile = try #require(
      ChatAvatarFiles.fileURL(
        forDID: secondDID, accountDID: Self.concurrencyAccountA, container: container))

    #expect(LocalCacheFileProtection.isExcludedFromBackup(rootDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(accountDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(firstFile))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(ChatAvatarFiles.sourceRecordURL(for: firstFile)))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(secondFile))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(ChatAvatarFiles.sourceRecordURL(for: secondFile)))

    await store.clear(accountDID: Self.concurrencyAccountA)
    #expect(!FileManager.default.fileExists(atPath: accountDir.path))

    await store.save([(did: firstDID, avatarURL: firstURL)], accountDID: Self.concurrencyAccountA)
    #expect(LocalCacheFileProtection.isExcludedFromBackup(rootDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(accountDir))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(firstFile))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(ChatAvatarFiles.sourceRecordURL(for: firstFile)))
  }

  @Test("purgeGeneration remains responsive while a download is in flight")
  func purgeGenerationDoesNotBlockOnInFlightDownload() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let tracker = ConcurrencyTracker(targetPeak: 1, startReleased: false)
    let image = try makeSamplePNG()
    let store = ChatAvatarStore(container: container) { _ in
      await tracker.enterAndWaitIfNeeded()
      defer { tracker.leave() }
      return image
    }

    let did = "did:plc:nonblockingmember00000000"
    let url = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/pic@jpeg")!

    let saveTask = Task {
      await store.save([(did: did, avatarURL: url)], accountDID: Self.concurrencyAccountA)
    }
    await tracker.waitUntilPeakReached()

    let generation = await store.purgeGeneration(accountDID: Self.concurrencyAccountA)
    #expect(generation == 0)

    tracker.releaseAll()
    await saveTask.value
  }
}
