import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

private actor ConcurrencyBatchTracker {
  private(set) var activeCount = 0
  private(set) var peakActiveCount = 0
  private(set) var totalCalls = 0
  private(set) var requestedDIDs: [String] = []
  private var shouldFail = false
  private var labelsByDID: [String: [ComAtprotoLabelDefs.Label]] = [:]
  private var releaseTargetCount: Int?
  private var gateWaiters: [CheckedContinuation<Void, Never>] = []

  func configure(
    labels: [String: [ComAtprotoLabelDefs.Label]] = [:],
    shouldFail: Bool = false,
    releaseWhenActiveCountReaches target: Int? = nil
  ) {
    self.labelsByDID = labels
    self.shouldFail = shouldFail
    self.releaseTargetCount = target
  }

  func setShouldFail(_ value: Bool) {
    shouldFail = value
  }

  func fetch(_ dids: [String]) async throws -> [ComAtprotoLabelDefs.Label] {
    totalCalls += 1
    requestedDIDs.append(contentsOf: dids)
    activeCount += 1
    peakActiveCount = max(peakActiveCount, activeCount)

    if let target = releaseTargetCount {
      if activeCount >= target {
        releaseTargetCount = nil
        let waiters = gateWaiters
        gateWaiters.removeAll()
        for waiter in waiters {
          waiter.resume()
        }
      } else {
        await withCheckedContinuation { continuation in
          gateWaiters.append(continuation)
        }
      }
    }

    defer { activeCount -= 1 }
    if shouldFail {
      throw URLError(.timedOut)
    }
    return dids.flatMap { labelsByDID[$0] ?? [] }
  }
}

private actor SuspendedSpamFetcher {
  private var startedWaiters: [CheckedContinuation<Void, Never>] = []
  private var resultWaiters: [CheckedContinuation<[String: [ComAtprotoLabelDefs.Label]], Never>] = []
  private var resolvedResult: [String: [ComAtprotoLabelDefs.Label]]?
  private(set) var callCount = 0

  func fetch(_ dids: [String]) async -> [String: [ComAtprotoLabelDefs.Label]] {
    callCount += 1
    let waiters = startedWaiters
    startedWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
    if let resolvedResult {
      return resolvedResult
    }
    return await withCheckedContinuation { continuation in
      resultWaiters.append(continuation)
    }
  }

  func waitUntilStarted() async {
    if callCount > 0 { return }
    await withCheckedContinuation { continuation in
      startedWaiters.append(continuation)
    }
  }

  func resolve(_ labels: [String: [ComAtprotoLabelDefs.Label]]) {
    resolvedResult = labels
    let waiters = resultWaiters
    resultWaiters.removeAll()
    for waiter in waiters {
      waiter.resume(returning: labels)
    }
  }
}

extension CatbirdSpamLabelVisibilityTests {
  @Test("getSpamLabels fetches 100-DID chunks in parallel with bounded concurrency")
  func hydratorFetchesMultiBatchesInParallelWithBoundedConcurrency() async throws {
    let hydrator = CatbirdSpamLabelHydrator(positiveTTL: 600, negativeTTL: 300, now: { Self.referenceNow })
    let tracker = ConcurrencyBatchTracker()
    let targetDID = "did:plc:parallel005"
    let label = try makeLabel(val: "mention-spam", uri: targetDID)
    await tracker.configure(labels: [targetDID: [label]], releaseWhenActiveCountReaches: 2)

    let dids = (0..<550).map { String(format: "did:plc:parallel%03d", $0) }
    let fetched = await hydrator.getSpamLabels(dids: dids) { try await tracker.fetch($0) }

    #expect(fetched[targetDID]?.map(\.val) == ["mention-spam"])
    #expect(await tracker.totalCalls == 6)
    #expect(await tracker.peakActiveCount >= 2)
    #expect(await tracker.peakActiveCount <= CatbirdSpamLabelHydrator.maxConcurrentBatches)
  }

  @Test("getSpamLabels coalesces concurrent overlapping DID lookups into one network request per DID")
  func hydratorCoalescesConcurrentOverlappingDIDs() async throws {
    let hydrator = CatbirdSpamLabelHydrator(positiveTTL: 600, negativeTTL: 300, now: { Self.referenceNow })
    let tracker = ConcurrencyBatchTracker()
    let sharedDID = "did:plc:overlapshared"
    let onlyADID = "did:plc:overlapa"
    let onlyBDID = "did:plc:overlapb"
    let sharedLabel = try makeLabel(val: "solicitation-funnel", uri: sharedDID)
    let onlyBLabel = try makeLabel(val: "follow-spam", uri: onlyBDID)
    await tracker.configure(
      labels: [sharedDID: [sharedLabel], onlyBDID: [onlyBLabel]],
      releaseWhenActiveCountReaches: 2
    )

    async let firstCall = hydrator.getSpamLabels(dids: [sharedDID, onlyADID]) {
      try await tracker.fetch($0)
    }
    async let secondCall = hydrator.getSpamLabels(dids: [sharedDID.uppercased(), onlyBDID]) {
      try await tracker.fetch($0)
    }

    let (first, second) = await (firstCall, secondCall)
    #expect(first[sharedDID]?.map(\.val) == ["solicitation-funnel"])
    #expect(second[sharedDID]?.map(\.val) == ["solicitation-funnel"])
    #expect(second[onlyBDID]?.map(\.val) == ["follow-spam"])

    let requested = await tracker.requestedDIDs
    #expect(requested.filter { $0 == sharedDID }.count == 1)
    #expect(Set(requested) == [sharedDID, onlyADID, onlyBDID])
  }

  @Test("Concurrent failed batch fails open without negative-cache poisoning and recovers on retry")
  func hydratorConcurrentFailureRecoversWithoutNegativeCachePoison() async throws {
    let hydrator = CatbirdSpamLabelHydrator(positiveTTL: 600, negativeTTL: 300, now: { Self.referenceNow })
    let tracker = ConcurrencyBatchTracker()
    let targetDID = "did:plc:concurrentfail"
    let label = try makeLabel(val: "cloaked-reply", uri: targetDID)
    await tracker.configure(labels: [targetDID: [label]], shouldFail: true)

    async let first = hydrator.getSpamLabels(dids: [targetDID]) { try await tracker.fetch($0) }
    async let second = hydrator.getSpamLabels(dids: [targetDID]) { try await tracker.fetch($0) }
    let (resA, resB) = await (first, second)

    #expect(resA.isEmpty)
    #expect(resB.isEmpty)
    #expect(await hydrator.cachedLabels(for: targetDID) == nil)

    await tracker.setShouldFail(false)
    let recovered = await hydrator.getSpamLabels(dids: [targetDID]) { try await tracker.fetch($0) }
    #expect(recovered[targetDID]?.map(\.val) == ["cloaked-reply"])
  }

  @Test("NotificationsViewModel waits for spam labels before publishing rows (frame-0 shielding)")
  @MainActor
  func notificationsViewModelShieldsSpamOnFirstPublishedState() async throws {
    let spamDID = "did:plc:frame0spam1"
    let humanDID = "did:plc:frame0human1"
    let notifications = [
      try makeNotification(reason: "follow", token: "af1", authorDID: spamDID),
      try makeNotification(reason: "like", token: "al1", authorDID: humanDID)
    ]
    let spamLabel = try makeLabel(
      val: "follow-spam",
      uri: spamDID,
      cts: Date(),
      exp: Date().addingTimeInterval(3_600)
    )
    let fetcher = SuspendedSpamFetcher()

    let viewModel = NotificationsViewModel(
      client: nil,
      notificationManager: nil,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(),
      pageLoader: { _, _ in
        (200, AppBskyNotificationListNotifications.Output(cursor: nil, notifications: notifications))
      },
      spamLabelFetcher: { dids in
        await fetcher.fetch(dids)
      }
    )

    let loadTask = Task { @MainActor in
      await viewModel.loadNotifications()
    }
    await fetcher.waitUntilStarted()

    // While spam label lookup is in flight, unshielded spam rows must not be published.
    #expect(viewModel.groupedNotifications.isEmpty)
    #expect(viewModel.foldedSpamCount == 0)

    await fetcher.resolve([spamDID: [spamLabel]])
    await loadTask.value

    // First published state already has spam folded into the drawer.
    let visibleReasons = viewModel.groupedNotifications.flatMap(\.notifications).map(\.reason)
    #expect(visibleReasons == ["like"])
    #expect(viewModel.foldedSpamCount == 1)
  }

  private func makeV2ThreadItem(
    _ post: AppBskyFeedDefs.PostView,
    depth: Int,
    moreParents: Bool = false
  ) -> AppBskyUnspeccedGetPostThreadV2.ThreadItem {
    let itemPost = AppBskyUnspeccedDefs.ThreadItemPost(
      post: post,
      moreParents: moreParents,
      moreReplies: 0,
      opThread: false,
      opThreadPostIndex: nil,
      opThreadPostCount: nil,
      hiddenByThreadgate: false,
      mutedByViewer: false
    )
    return AppBskyUnspeccedGetPostThreadV2.ThreadItem(
      uri: post.uri,
      depth: depth,
      value: .appBskyUnspeccedDefsThreadItemPost(itemPost)
    )
  }

  @Test("mergeLoadedParents merges into latest threadData without erasing existing labels")
  func mergeLoadedParentsPreservesExistingLabelsInLatestThreadData() async throws {
    let parentDID = "did:plc:parentauthor1"
    let replyDID = "did:plc:replyauthor1"
    let olderParentDID = "did:plc:olderparent1"

    let existingParent = try AutomatedFunnelTestFixtures.makePost(.init(rkey: "p1", authorDID: parentDID))
    let labeledReply = try AutomatedFunnelTestFixtures.makePost(.init(rkey: "r1", authorDID: replyDID))
    let replyLabel = try makeLabel(val: "cloaked-reply", uri: replyDID)
    let hydratedReply = CatbirdSpamLabelHydrator.hydratePost(labeledReply, labelsByDID: [replyDID: [replyLabel]])
    let olderParent = try AutomatedFunnelTestFixtures.makePost(.init(rkey: "p0", authorDID: olderParentDID))

    let latestData = AppBskyUnspeccedGetPostThreadV2.Output(
      thread: [
        makeV2ThreadItem(existingParent, depth: -1, moreParents: true),
        makeV2ThreadItem(hydratedReply, depth: 1)
      ],
      threadgate: nil,
      hasOtherReplies: false
    )
    let merged = ThreadManager.mergeLoadedParents(
      [makeV2ThreadItem(olderParent, depth: -1)],
      into: latestData,
      topmostParentURI: existingParent.uri,
      fallbackDepthOffset: -1
    )

    #expect(merged.addedCount == 1)
    #expect(merged.output.thread.map(\.depth) == [-2, -1, 1])
    let replyItem = try #require(merged.output.thread.first(where: { $0.uri == hydratedReply.uri }))
    if case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = replyItem.value {
      #expect(itemPost.post.author.labels?.map(\.val) == ["cloaked-reply"])
    } else {
      Issue.record("Expected ThreadItemPost for hydrated reply")
    }
  }
}
