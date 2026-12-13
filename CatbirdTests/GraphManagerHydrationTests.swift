import Foundation
import Petrel
import Testing

@testable import Catbird

private actor PaginatedFetchGate {
  private let pauseOnRequestNumber: Int
  private(set) var recordedCursors: [String?] = []
  private var pausedStartedContinuation: CheckedContinuation<Void, Never>?
  private var releasePausedContinuation: CheckedContinuation<Void, Never>?
  private var hasStartedPaused = false
  private var isReleased = false

  init(pauseOnRequestNumber: Int = 1) {
    self.pauseOnRequestNumber = pauseOnRequestNumber
  }

  func recordAndWaitIfPaused(cursor: String?) async {
    recordedCursors.append(cursor)
    guard recordedCursors.count == pauseOnRequestNumber else { return }
    hasStartedPaused = true
    pausedStartedContinuation?.resume()
    pausedStartedContinuation = nil
    guard !isReleased else { return }
    await withCheckedContinuation { continuation in
      releasePausedContinuation = continuation
    }
  }

  func waitUntilPausedRequestStarts() async {
    if hasStartedPaused { return }
    await withCheckedContinuation { continuation in
      pausedStartedContinuation = continuation
    }
  }

  func releasePausedRequest() {
    isReleased = true
    releasePausedContinuation?.resume()
    releasePausedContinuation = nil
  }
}

private final class MutableClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date

  init(_ initial: Date) { self.current = initial }

  func now() -> Date {
    lock.lock()
    defer { lock.unlock() }
    return current
  }

  func advance(by interval: TimeInterval) {
    lock.lock()
    current = current.addingTimeInterval(interval)
    lock.unlock()
  }
}

private final class AtomicCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  @discardableResult
  func increment() -> Int {
    lock.lock()
    defer { lock.unlock() }
    count += 1
    return count
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
}

struct GraphManagerHydrationTests {
  @Test("Concurrent refreshMuteCache calls coalesce into a single paginated sequence")
  func concurrentMuteRefreshesCoalesce() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate()
    await MainActor.run {
      manager.fetchMutesPageOverride = { cursor in
        await gate.recordAndWaitIfPaused(cursor: cursor)
        return cursor == nil
          ? GraphManager.PaginatedDIDPage(dids: ["did:plc:mute1"], cursor: "page2")
          : GraphManager.PaginatedDIDPage(dids: ["did:plc:mute2"], cursor: nil)
      }
    }

    let firstTask = Task { try await manager.refreshMuteCache() }
    await gate.waitUntilPausedRequestStarts()
    let secondTask = Task { try await manager.refreshMuteCache() }
    await Task.yield()
    await gate.releasePausedRequest()

    let expected: Set<String> = ["did:plc:mute1", "did:plc:mute2"]
    #expect(try await firstTask.value == expected)
    #expect(try await secondTask.value == expected)
    #expect(await manager.muteCache == expected)
    #expect(await gate.recordedCursors == [nil, "page2"])
  }

  @Test("Concurrent refreshBlockCache calls coalesce into a single paginated sequence")
  func concurrentBlockRefreshesCoalesce() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate()
    await MainActor.run {
      manager.fetchBlocksPageOverride = { cursor in
        await gate.recordAndWaitIfPaused(cursor: cursor)
        return cursor == nil
          ? GraphManager.PaginatedDIDPage(dids: ["did:plc:block1"], cursor: "b2")
          : GraphManager.PaginatedDIDPage(dids: ["did:plc:block2"], cursor: nil)
      }
    }

    let firstTask = Task { try await manager.refreshBlockCache() }
    await gate.waitUntilPausedRequestStarts()
    let secondTask = Task { try await manager.refreshBlockCache() }
    await Task.yield()
    await gate.releasePausedRequest()

    let expected: Set<String> = ["did:plc:block1", "did:plc:block2"]
    #expect(try await firstTask.value == expected)
    #expect(try await secondTask.value == expected)
    #expect(await manager.blockCache == expected)
    #expect(await gate.recordedCursors == [nil, "b2"])
  }

  @Test("TTL guard skips network pagination within 1800s unless forced or expired")
  func ttlGuardAndForceRefresh() async throws {
    let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
    let muteCalls = AtomicCounter()
    let blockCalls = AtomicCounter()
    let manager = GraphManager(atProtoClient: nil)
    await MainActor.run {
      manager.nowProvider = { clock.now() }
      manager.fetchMutesPageOverride = { _ in
        GraphManager.PaginatedDIDPage(dids: ["did:plc:mute-\(muteCalls.increment())"], cursor: nil)
      }
      manager.fetchBlocksPageOverride = { _ in
        GraphManager.PaginatedDIDPage(dids: ["did:plc:block-\(blockCalls.increment())"], cursor: nil)
      }
    }

    #expect(try await manager.refreshMuteCache() == ["did:plc:mute-1"])
    #expect(try await manager.refreshBlockCache() == ["did:plc:block-1"])
    #expect(muteCalls.value == 1 && blockCalls.value == 1)

    clock.advance(by: 1_799)
    #expect(try await manager.refreshMuteCache() == ["did:plc:mute-1"])
    #expect(try await manager.refreshBlockCache() == ["did:plc:block-1"])
    #expect(muteCalls.value == 1 && blockCalls.value == 1)

    #expect(try await manager.refreshMuteCache(force: true) == ["did:plc:mute-2"])
    #expect(try await manager.refreshBlockCache(force: true) == ["did:plc:block-2"])
    #expect(muteCalls.value == 2 && blockCalls.value == 2)

    clock.advance(by: 1_800)
    #expect(try await manager.refreshMuteCache() == ["did:plc:mute-3"])
    #expect(try await manager.refreshBlockCache() == ["did:plc:block-3"])
    #expect(muteCalls.value == 3 && blockCalls.value == 3)
  }

  @Test("Failed mute and block refreshes preserve last-known-good caches and threadMuteOverrides")
  func failedRefreshPreservesExistingCaches() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let threadRootURI = "at://did:plc:author/app.bsky.feed.post/root1"

    await MainActor.run {
      manager.fetchMutesPageOverride = { _ in
        GraphManager.PaginatedDIDPage(dids: ["did:plc:muted-keep"], cursor: nil)
      }
      manager.fetchBlocksPageOverride = { _ in
        GraphManager.PaginatedDIDPage(dids: ["did:plc:blocked-keep"], cursor: nil)
      }
    }

    _ = try await manager.refreshMuteCache()
    _ = try await manager.refreshBlockCache()
    await MainActor.run {
      manager.setThreadMuteOverride(true, for: threadRootURI)
      manager.fetchMutesPageOverride = { _ in throw URLError(.notConnectedToInternet) }
      manager.fetchBlocksPageOverride = { _ in throw URLError(.timedOut) }
    }

    await #expect(throws: URLError.self) { _ = try await manager.refreshMuteCache(force: true) }
    await #expect(throws: URLError.self) { _ = try await manager.refreshBlockCache(force: true) }
    #expect(await manager.muteCache == ["did:plc:muted-keep"])
    #expect(await manager.blockCache == ["did:plc:blocked-keep"])
    #expect(await manager.threadMuteOverrides == [threadRootURI: true])
  }

  @Test("Cancelling in-flight refreshes prevents stale pagination from overwriting caches")
  func cancelInFlightRefreshesDiscardsStaleResults() async {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate()

    await MainActor.run {
      manager.fetchMutesPageOverride = { cursor in
        await gate.recordAndWaitIfPaused(cursor: cursor)
        return GraphManager.PaginatedDIDPage(dids: ["did:plc:stale-mute"], cursor: nil)
      }
    }

    let refreshTask = Task { try await manager.refreshMuteCache() }
    await gate.waitUntilPausedRequestStarts()
    await MainActor.run { manager.cancelInFlightCacheRefreshes() }
    await gate.releasePausedRequest()

    await #expect(throws: CancellationError.self) { _ = try await refreshTask.value }
    #expect(await manager.muteCache.isEmpty)
  }

  @MainActor
  @Test("AppState hydrates FeedTunerSettings and trending preview filters with push notifications off")
  func appStateHydratesCachesWithPushNotificationsDisabled() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:viewer", client: client)
    defer { appState.cleanup() }

    #expect(appState.notificationManager.notificationsEnabled == false)
    appState.graphManager.fetchMutesPageOverride = { _ in
      GraphManager.PaginatedDIDPage(dids: ["did:plc:muted-author"], cursor: nil)
    }
    appState.graphManager.fetchBlocksPageOverride = { _ in
      GraphManager.PaginatedDIDPage(dids: ["did:plc:blocked-author"], cursor: nil)
    }

    let hydrationTask = appState.scheduleGraphCacheHydration()
    await hydrationTask?.value

    #expect(appState.graphManager.muteCache == ["did:plc:muted-author"])
    #expect(appState.graphManager.blockCache == ["did:plc:blocked-author"])

    let tunerSettings = appState.makeFilterSettings(snapshot: nil)
    #expect(tunerSettings.mutedUsers == ["did:plc:muted-author"])
    #expect(tunerSettings.blockedUsers == ["did:plc:blocked-author"])

    let previewContext = TrendingTopicPreviewPolicy.Context(
      mutedUsers: appState.graphManager.muteCache,
      blockedUsers: appState.graphManager.blockCache
    )
    #expect(previewContext.mutedUsers == ["did:plc:muted-author"])
    #expect(previewContext.blockedUsers == ["did:plc:blocked-author"])

    appState.cleanup()
    #expect(appState.scheduleGraphCacheHydration() == nil)
  }
}

struct GraphManagerLocalMutationHydrationTests {
  @Test("Single local mute or block before initial hydration does not suppress full paginated fetch")
  func localMutationBeforeInitialHydrationDoesNotSuppressFullFetch() async {
    let clock = MutableClock(Date(timeIntervalSince1970: 2_000_000))
    let mutePageCalls = AtomicCounter()
    let blockPageCalls = AtomicCounter()
    let manager = GraphManager(atProtoClient: nil)

    await MainActor.run {
      manager.nowProvider = { clock.now() }
      manager.fetchMutesPageOverride = { cursor in
        mutePageCalls.increment()
        return cursor == nil
          ? GraphManager.PaginatedDIDPage(dids: ["did:plc:server-mute-1"], cursor: "m2")
          : GraphManager.PaginatedDIDPage(dids: ["did:plc:server-mute-2", "did:plc:local-mute"], cursor: nil)
      }
      manager.fetchBlocksPageOverride = { cursor in
        blockPageCalls.increment()
        return cursor == nil
          ? GraphManager.PaginatedDIDPage(dids: ["did:plc:server-block-1"], cursor: "b2")
          : GraphManager.PaginatedDIDPage(dids: ["did:plc:server-block-2", "did:plc:local-block"], cursor: nil)
      }
      manager.addToMuteCache(did: "did:plc:local-mute")
      manager.addToBlockCache(did: "did:plc:local-block")
    }

    await manager.hydrateMuteAndBlockCachesIfNeeded()

    #expect(mutePageCalls.value == 2 && blockPageCalls.value == 2)
    #expect(await manager.muteCache == ["did:plc:server-mute-1", "did:plc:server-mute-2", "did:plc:local-mute"])
    #expect(await manager.blockCache == ["did:plc:server-block-1", "did:plc:server-block-2", "did:plc:local-block"])

    // Once full paginated hydration completes, subsequent hydration within 1800s uses the TTL cache
    await manager.hydrateMuteAndBlockCachesIfNeeded()
    #expect(mutePageCalls.value == 2 && blockPageCalls.value == 2)
  }

  @Test("Concurrent local mute and unmute survive in-flight paginated refresh")
  func inFlightMuteRefreshPreservesConcurrentLocalMutations() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate(pauseOnRequestNumber: 2)

    await MainActor.run {
      manager.fetchMutesPageOverride = { cursor in
        await gate.recordAndWaitIfPaused(cursor: cursor)
        return cursor == nil
          ? GraphManager.PaginatedDIDPage(
            dids: ["did:plc:mute-p1", "did:plc:mute-unmuted-midflight"],
            cursor: "page2"
          )
          : GraphManager.PaginatedDIDPage(dids: ["did:plc:mute-p2"], cursor: nil)
      }
    }

    let refreshTask = Task { try await manager.refreshMuteCache() }
    await gate.waitUntilPausedRequestStarts()
    await MainActor.run {
      manager.addToMuteCache(did: "did:plc:mute-local-add")
      manager.removeFromMuteCache(did: "did:plc:mute-unmuted-midflight")
    }
    await gate.releasePausedRequest()

    let expected: Set<String> = ["did:plc:mute-p1", "did:plc:mute-p2", "did:plc:mute-local-add"]
    #expect(try await refreshTask.value == expected)
    #expect(await manager.muteCache == expected)
  }

  @Test("Concurrent local block and unblock survive in-flight paginated refresh")
  func inFlightBlockRefreshPreservesConcurrentLocalMutations() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate(pauseOnRequestNumber: 2)

    await MainActor.run {
      manager.fetchBlocksPageOverride = { cursor in
        await gate.recordAndWaitIfPaused(cursor: cursor)
        return cursor == nil
          ? GraphManager.PaginatedDIDPage(
            dids: ["did:plc:block-p1", "did:plc:block-unblocked-midflight"],
            cursor: "b2"
          )
          : GraphManager.PaginatedDIDPage(dids: ["did:plc:block-p2"], cursor: nil)
      }
    }

    let refreshTask = Task { try await manager.refreshBlockCache() }
    await gate.waitUntilPausedRequestStarts()
    await MainActor.run {
      manager.addToBlockCache(did: "did:plc:block-local-add")
      manager.removeFromBlockCache(did: "did:plc:block-unblocked-midflight")
    }
    await gate.releasePausedRequest()

    let expected: Set<String> = ["did:plc:block-p1", "did:plc:block-p2", "did:plc:block-local-add"]
    #expect(try await refreshTask.value == expected)
    #expect(await manager.blockCache == expected)
  }
}
