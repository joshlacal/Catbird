@testable import Catbird
import Foundation
import Petrel
import Testing

private actor PaginatedFetchGate {
  private(set) var recordedCursors: [String?] = []
  private var firstRequestStartedContinuation: CheckedContinuation<Void, Never>?
  private var releaseFirstRequestContinuation: CheckedContinuation<Void, Never>?
  private var hasStartedFirstRequest = false
  private var isReleased = false

  func recordAndWaitIfFirst(cursor: String?) async {
    recordedCursors.append(cursor)
    if recordedCursors.count == 1 {
      hasStartedFirstRequest = true
      firstRequestStartedContinuation?.resume()
      firstRequestStartedContinuation = nil
      if !isReleased {
        await withCheckedContinuation { continuation in
          releaseFirstRequestContinuation = continuation
        }
      }
    }
  }

  func waitUntilFirstRequestStarts() async {
    if hasStartedFirstRequest { return }
    await withCheckedContinuation { continuation in
      firstRequestStartedContinuation = continuation
    }
  }

  func releaseFirstRequest() {
    isReleased = true
    releaseFirstRequestContinuation?.resume()
    releaseFirstRequestContinuation = nil
  }
}

private final class MutableClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date

  init(_ initial: Date) {
    self.current = initial
  }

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

    manager.fetchMutesPageOverride = { cursor in
      await gate.recordAndWaitIfFirst(cursor: cursor)
      if cursor == nil {
        return GraphManager.PaginatedDIDPage(dids: ["did:plc:mute1"], cursor: "page2")
      }
      return GraphManager.PaginatedDIDPage(dids: ["did:plc:mute2"], cursor: nil)
    }

    let firstTask = Task { try await manager.refreshMuteCache() }
    await gate.waitUntilFirstRequestStarts()
    let secondTask = Task { try await manager.refreshMuteCache() }
    await Task.yield()
    await gate.releaseFirstRequest()

    let firstResult = try await firstTask.value
    let secondResult = try await secondTask.value
    let expected: Set<String> = ["did:plc:mute1", "did:plc:mute2"]

    #expect(firstResult == expected)
    #expect(secondResult == expected)
    #expect(await manager.muteCache == expected)
    #expect(await gate.recordedCursors == [nil, "page2"])
  }

  @Test("Concurrent refreshBlockCache calls coalesce into a single paginated sequence")
  func concurrentBlockRefreshesCoalesce() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate()

    manager.fetchBlocksPageOverride = { cursor in
      await gate.recordAndWaitIfFirst(cursor: cursor)
      if cursor == nil {
        return GraphManager.PaginatedDIDPage(dids: ["did:plc:block1"], cursor: "b2")
      }
      return GraphManager.PaginatedDIDPage(dids: ["did:plc:block2"], cursor: nil)
    }

    let firstTask = Task { try await manager.refreshBlockCache() }
    await gate.waitUntilFirstRequestStarts()
    let secondTask = Task { try await manager.refreshBlockCache() }
    await Task.yield()
    await gate.releaseFirstRequest()

    let firstResult = try await firstTask.value
    let secondResult = try await secondTask.value
    let expected: Set<String> = ["did:plc:block1", "did:plc:block2"]

    #expect(firstResult == expected)
    #expect(secondResult == expected)
    #expect(await manager.blockCache == expected)
    #expect(await gate.recordedCursors == [nil, "b2"])
  }

  @Test("TTL guard skips network pagination within 1800s unless forced or expired")
  func ttlGuardAndForceRefresh() async throws {
    let clock = MutableClock(Date(timeIntervalSince1970: 1_000_000))
    let muteCalls = AtomicCounter()
    let blockCalls = AtomicCounter()
    let manager = GraphManager(atProtoClient: nil)
    manager.nowProvider = { clock.now() }

    manager.fetchMutesPageOverride = { _ in
      let call = muteCalls.increment()
      return GraphManager.PaginatedDIDPage(dids: ["did:plc:mute-\(call)"], cursor: nil)
    }
    manager.fetchBlocksPageOverride = { _ in
      let call = blockCalls.increment()
      return GraphManager.PaginatedDIDPage(dids: ["did:plc:block-\(call)"], cursor: nil)
    }

    // Initial hydration fetches once per list
    let initialMutes = try await manager.refreshMuteCache()
    let initialBlocks = try await manager.refreshBlockCache()
    #expect(initialMutes == ["did:plc:mute-1"])
    #expect(initialBlocks == ["did:plc:block-1"])
    #expect(muteCalls.value == 1)
    #expect(blockCalls.value == 1)

    // Within 1800s TTL window, repeated calls hit cache without network requests
    clock.advance(by: 1_799)
    let cachedMutes = try await manager.refreshMuteCache()
    let cachedBlocks = try await manager.refreshBlockCache()
    #expect(cachedMutes == ["did:plc:mute-1"])
    #expect(cachedBlocks == ["did:plc:block-1"])
    #expect(muteCalls.value == 1)
    #expect(blockCalls.value == 1)

    // Forced refresh bypasses TTL
    let forcedMutes = try await manager.refreshMuteCache(force: true)
    let forcedBlocks = try await manager.refreshBlockCache(force: true)
    #expect(forcedMutes == ["did:plc:mute-2"])
    #expect(forcedBlocks == ["did:plc:block-2"])
    #expect(muteCalls.value == 2)
    #expect(blockCalls.value == 2)

    // Advancing past 1800s expires the cache and triggers a fresh fetch
    clock.advance(by: 1_800)
    let expiredMutes = try await manager.refreshMuteCache()
    let expiredBlocks = try await manager.refreshBlockCache()
    #expect(expiredMutes == ["did:plc:mute-3"])
    #expect(expiredBlocks == ["did:plc:block-3"])
    #expect(muteCalls.value == 3)
    #expect(blockCalls.value == 3)
  }

  @Test("Failed mute and block refreshes preserve last-known-good caches and threadMuteOverrides")
  func failedRefreshPreservesExistingCaches() async throws {
    let manager = GraphManager(atProtoClient: nil)
    let threadRootURI = "at://did:plc:author/app.bsky.feed.post/root1"

    manager.fetchMutesPageOverride = { _ in
      GraphManager.PaginatedDIDPage(dids: ["did:plc:muted-keep"], cursor: nil)
    }
    manager.fetchBlocksPageOverride = { _ in
      GraphManager.PaginatedDIDPage(dids: ["did:plc:blocked-keep"], cursor: nil)
    }

    _ = try await manager.refreshMuteCache()
    _ = try await manager.refreshBlockCache()
    await MainActor.run {
      manager.setThreadMuteOverride(true, for: threadRootURI)
    }

    manager.fetchMutesPageOverride = { _ in
      throw URLError(.notConnectedToInternet)
    }
    manager.fetchBlocksPageOverride = { _ in
      throw URLError(.timedOut)
    }

    await #expect(throws: URLError.self) {
      _ = try await manager.refreshMuteCache(force: true)
    }
    await #expect(throws: URLError.self) {
      _ = try await manager.refreshBlockCache(force: true)
    }

    #expect(await manager.muteCache == ["did:plc:muted-keep"])
    #expect(await manager.blockCache == ["did:plc:blocked-keep"])
    #expect(await manager.threadMuteOverrides == [threadRootURI: true])
  }

  @Test("Cancelling in-flight refreshes prevents stale pagination from overwriting caches")
  func cancelInFlightRefreshesDiscardsStaleResults() async {
    let manager = GraphManager(atProtoClient: nil)
    let gate = PaginatedFetchGate()

    manager.fetchMutesPageOverride = { cursor in
      await gate.recordAndWaitIfFirst(cursor: cursor)
      return GraphManager.PaginatedDIDPage(dids: ["did:plc:stale-mute"], cursor: nil)
    }

    let refreshTask = Task { try await manager.refreshMuteCache() }
    await gate.waitUntilFirstRequestStarts()
    await MainActor.run {
      manager.cancelInFlightCacheRefreshes()
    }
    await gate.releaseFirstRequest()

    await #expect(throws: CancellationError.self) {
      _ = try await refreshTask.value
    }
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

    // Cleanup suspends account work and rejects further hydration for the retired account
    appState.cleanup()
    #expect(appState.scheduleGraphCacheHydration() == nil)
  }
}
