import Foundation
import Testing

@testable import Catbird

extension ChatAvatarStoreTests {
  private final class RequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var cancelledOnResume = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    var wasCancelledOnResume: Bool { lock.withLock { cancelledOnResume } }

    func enterAndWait() async {
      let watchers = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
        entered = true
        defer { entryWaiters = [] }
        return entryWaiters
      }
      for watcher in watchers {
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

      let isCancelled = Task.isCancelled
      lock.withLock {
        cancelledOnResume = isCancelled
      }
    }

    func waitUntilEntered() async {
      await withCheckedContinuation { continuation in
        let alreadyEntered = lock.withLock { () -> Bool in
          if entered { return true }
          entryWaiters.append(continuation)
          return false
        }
        if alreadyEntered { continuation.resume() }
      }
    }

    func release() {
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

  private final class RecordedDownloads: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedURLs: [URL] = []

    var urls: [URL] { lock.withLock { recordedURLs } }

    func record(_ url: URL) {
      lock.withLock {
        recordedURLs.append(url)
      }
    }
  }

  @Test("Removing a queued avatar before a single worker reaches it prevents the older URL from saving")
  func queuedRemovalPreventsSupersededDownloadFromSaving() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let didA = "did:plc:queuedblockeda0000000000"
    let didB = "did:plc:queuedremovedb0000000000"
    let urlA = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(didA)/a@jpeg")!
    let urlB = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(didB)/b@jpeg")!
    let gateA = RequestGate()
    let downloads = RecordedDownloads()
    let image = try makeSamplePNG()

    let store = ChatAvatarStore(container: container, maxConcurrentDownloads: 1) { url in
      downloads.record(url)
      if url == urlA {
        await gateA.enterAndWait()
      }
      return image
    }

    let firstSave = Task {
      await store.save(
        [(did: didA, avatarURL: urlA), (did: didB, avatarURL: urlB)],
        accountDID: Self.concurrencyAccountA
      )
    }

    await gateA.waitUntilEntered()
    await store.save([(did: didB, avatarURL: nil)], accountDID: Self.concurrencyAccountA)
    gateA.release()
    await firstSave.value

    let fileA = try #require(
      ChatAvatarFiles.fileURL(
        forDID: didA, accountDID: Self.concurrencyAccountA, container: container))
    let fileB = try #require(
      ChatAvatarFiles.fileURL(
        forDID: didB, accountDID: Self.concurrencyAccountA, container: container))

    #expect(downloads.urls == [urlA])
    #expect(FileManager.default.fileExists(atPath: fileA.path))
    #expect(!FileManager.default.fileExists(atPath: fileB.path))
    #expect(!FileManager.default.fileExists(atPath: ChatAvatarFiles.sourceRecordURL(for: fileB).path))
  }

  @Test("Repeated removal cancels a newer active download instead of hitting the known-source shortcut")
  func repeatedRemovalCancelsActiveDownloadAndPreventsReappearing() async throws {
    let container = try makeConcurrencyContainer()
    defer { try? FileManager.default.removeItem(at: container) }

    let did = "did:plc:repeatedremoval000000000"
    let url = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(did)/pic@jpeg")!
    let gate = RequestGate()
    let image = try makeSamplePNG()

    let store = ChatAvatarStore(container: container, maxConcurrentDownloads: 1) { _ in
      await gate.enterAndWait()
      return image
    }

    // First removal populates knownSources[path] == "".
    await store.save([(did: did, avatarURL: nil)], accountDID: Self.concurrencyAccountA)

    let activeSave = Task {
      await store.save([(did: did, avatarURL: url)], accountDID: Self.concurrencyAccountA)
    }
    await gate.waitUntilEntered()

    // Second removal arrives while knownSources[path] is still "" and the download is active.
    await store.save([(did: did, avatarURL: nil)], accountDID: Self.concurrencyAccountA)
    gate.release()
    await activeSave.value

    let file = try #require(
      ChatAvatarFiles.fileURL(
        forDID: did, accountDID: Self.concurrencyAccountA, container: container))

    #expect(gate.wasCancelledOnResume)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(!FileManager.default.fileExists(atPath: ChatAvatarFiles.sourceRecordURL(for: file).path))
  }
}
