import Foundation
import Petrel
import Testing
import os
@testable import Catbird

#if canImport(FoundationModels)
  import FoundationModels
#endif

@Suite("Smart Filter incremental patching and model reuse")
struct SmartFilterIncrementalPatchingTests {

  private actor StubClassifier: PostSemanticClassifying {
    private let resultsByCID: [String: Result<PostSemanticFeatures, Error>]
    private let delay: Duration
    private(set) var classifiedCIDs: [String] = []

    init(
      resultsByCID: [String: Result<PostSemanticFeatures, Error>],
      delay: Duration = .milliseconds(5)
    ) {
      self.resultsByCID = resultsByCID
      self.delay = delay
    }

    func features(for post: FeedFilterCandidate) async throws -> PostSemanticFeatures {
      classifiedCIDs.append(post.cid)
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      if let result = resultsByCID[post.cid] {
        return try result.get()
      }
      return PostSemanticFeatures()
    }
  }

  private static let epoch = Date(timeIntervalSince1970: 1_700_000_000)

  private static func makeFeedViewPost(
    index: Int,
    authorDID: String = "did:plc:alice",
    text: String = "Sample post",
    createdAtOffset: TimeInterval = 0
  ) throws -> AppBskyFeedDefs.FeedViewPost {
    let date = epoch.addingTimeInterval(createdAtOffset)
    let record = AppBskyFeedPost(
      text: text,
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: date)
    )
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: authorDID),
      handle: try Handle(handleString: "alice.test"),
      displayName: "Alice",
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let post = AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://\(authorDID)/app.bsky.feed.post/sf\(index)"),
      cid: CIDString(CID.fromDAGCBOR(Data("smart-filter-cid-\(index)".utf8))),
      author: author,
      record: .record(record),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: nil,
      indexedAt: ATProtocolDate(date: date),
      viewer: nil,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
    return AppBskyFeedDefs.FeedViewPost(
      post: post,
      reply: nil,
      reason: nil,
      feedContext: nil,
      reqId: nil
    )
  }

  private static func makeSlice(from fvp: AppBskyFeedDefs.FeedViewPost) throws -> FeedSlice {
    let record = try #require(fvp.post.record.decoded(AppBskyFeedPost.self))
    let uri = fvp.post.uri.uriString()
    return FeedSlice(
      items: [FeedSliceItem(post: fvp.post, record: record)],
      isIncompleteThread: false,
      rootUri: uri,
      feedPostUri: uri,
      reason: fvp.reason,
      feedContext: fvp.feedContext,
      reqId: fvp.reqId
    )
  }

  private static func dataBaseAddress(_ data: Data) -> UInt {
    data.withUnsafeBytes { buffer in
      buffer.baseAddress.map { UInt(bitPattern: $0) } ?? 0
    }
  }

  #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    @Test("SystemPostSemanticClassifier caches SystemLanguageModel across posts")
    func systemClassifierReusesLanguageModel() async {
      let factoryCalls = OSAllocatedUnfairLock(initialState: 0)
      let classifier = SystemPostSemanticClassifier {
        factoryCalls.withLock { $0 += 1 }
        return SystemLanguageModel(useCase: .contentTagging)
      }

      let first = FeedFilterCandidate(
        cid: "bafyfirst",
        authorDID: "did:plc:alice",
        repostActorDID: nil,
        kind: .original,
        text: "First post",
        authoredAltText: []
      )
      let second = FeedFilterCandidate(
        cid: "bafysecond",
        authorDID: "did:plc:bob",
        repostActorDID: nil,
        kind: .original,
        text: "Second post",
        authoredAltText: []
      )

      _ = try? await classifier.features(for: first)
      _ = try? await classifier.features(for: second)

      let count = factoryCalls.withLock { $0 }
      #expect(count == 1)
    }
  #endif

  @Test("SmartFilterCoordinator reuses one classifier actor and batches completed CIDs")
  func coordinatorReusesClassifierAndBatchesCIDs() async throws {
    let suiteName = "SmartFilterBatchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let accountDID = "did:plc:batchviewer"
    let ruleStore = SmartFilterRuleStore(defaults: defaults)
    let featureCache = PostSemanticFeatureCache(maximumEntries: 64)
    let center = NotificationCenter()

    let rule = FeedFilterRule(
      accountDID: accountDID,
      rawText: "Collapse angry posts",
      targetActorDID: accountDID,
      actorRoles: [.contentAuthor],
      postKinds: [.original],
      semanticGroups: [SemanticPredicateGroup(alternatives: [.tone(.anger)])],
      action: .collapse
    )
    try await ruleStore.save(rule)

    let posts = try (0..<3).map { try Self.makeFeedViewPost(index: $0, text: "Post \($0)") }
    let slices = try posts.map { try Self.makeSlice(from: $0) }
    let expectedCIDs = Set(posts.map { $0.post.cid.string })

    let factoryCount = OSAllocatedUnfairLock(initialState: 0)
    let stub = StubClassifier(
      resultsByCID: Dictionary(
        uniqueKeysWithValues: expectedCIDs.map {
          ($0, .success(PostSemanticFeatures(tones: [.neutral])))
        }
      ),
      delay: .milliseconds(2)
    )
    let coordinator = SmartFilterCoordinator(
      ruleStore: ruleStore,
      cache: featureCache,
      notificationCenter: center,
      batchWindow: .milliseconds(60),
      classifierFactory: {
        factoryCount.withLock { $0 += 1 }
        return stub
      }
    )

    let receivedBatches = OSAllocatedUnfairLock(initialState: [Set<String>]())
    let observer = center.addObserver(
      forName: .smartFilterFeaturesDidChange,
      object: nil,
      queue: nil
    ) { notification in
      if let batch = notification.object as? Set<String> {
        receivedBatches.withLock { $0.append(batch) }
      }
    }
    defer { center.removeObserver(observer) }

    let decisions = await coordinator.evaluateDecisions(
      for: slices,
      accountDID: accountDID,
      ruleStore: ruleStore,
      featureCache: featureCache,
      scheduleSemanticWork: true
    )
    #expect(decisions.count == 3)

    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      let allReceived = receivedBatches.withLock { batches in
        batches.reduce(into: Set<String>()) { $0.formUnion($1) }
      }
      if allReceived == expectedCIDs { break }
      try await Task.sleep(for: .milliseconds(15))
    }

    let batches = receivedBatches.withLock { $0 }
    let union = batches.reduce(into: Set<String>()) { $0.formUnion($1) }
    #expect(union == expectedCIDs)
    #expect(batches.count < expectedCIDs.count)
    #expect(factoryCount.withLock { $0 } == 1)
  }

  @MainActor
  @Test("Incremental patching updates only changed posts, reuses untouched buffers, and skips full preparation")
  func incrementalPatchingTransitionsAndBufferReuse() async throws {
    let suiteName = "SmartFilterPatchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let accountDID = "did:plc:patchviewer"
    let ruleStore = SmartFilterRuleStore(defaults: defaults)
    let featureCache = PostSemanticFeatureCache(maximumEntries: 64)
    let center = NotificationCenter()

    let collapseRule = FeedFilterRule(
      accountDID: accountDID,
      rawText: "Collapse angry posts",
      targetActorDID: accountDID,
      actorRoles: [.contentAuthor],
      postKinds: [.original],
      semanticGroups: [SemanticPredicateGroup(alternatives: [.tone(.anger)])],
      action: .collapse
    )
    let hideRule = FeedFilterRule(
      accountDID: accountDID,
      rawText: "Hide politics posts",
      targetActorDID: accountDID,
      actorRoles: [.contentAuthor],
      postKinds: [.original],
      semanticGroups: [SemanticPredicateGroup(alternatives: [.topic("politics")])],
      action: .hide
    )
    try await ruleStore.save(collapseRule)
    try await ruleStore.save(hideRule)

    let coordinator = SmartFilterCoordinator(
      ruleStore: ruleStore,
      cache: featureCache,
      notificationCenter: center
    )

    let prepareCalls = OSAllocatedUnfairLock(initialState: 0)
    let client = await ATProtoClient(baseURL: URL(string: "https://smart-filter-patch.invalid")!)
    let appState = AppState(userDID: accountDID, client: client)
    defer { appState.cleanup() }

    let feedModel = FeedModel(
      feedManager: FeedManager(client: nil, fetchType: .timeline),
      appState: appState,
      prepareSlices: { slices in
        prepareCalls.withLock { $0 += 1 }
        return try await PreparedFeedSlice.prepare(slices)
      },
      smartFilterCoordinator: coordinator,
      smartFilterNotificationCenter: center
    )

    let untouchedFVP = try Self.makeFeedViewPost(index: 10, text: "Untouched post", createdAtOffset: 40)
    let unaffectedFVP = try Self.makeFeedViewPost(index: 11, text: "Friendly post", createdAtOffset: 30)
    let collapsedFVP = try Self.makeFeedViewPost(index: 12, text: "Angry post", createdAtOffset: 20)
    let hiddenFVP = try Self.makeFeedViewPost(index: 13, text: "Politics post", createdAtOffset: 10)
    let timedOutFVP = try Self.makeFeedViewPost(index: 14, text: "Timed out post", createdAtOffset: 5)

    let feedKey = "\(accountDID)-\(FetchType.timeline.identifier)"
    let untouched = try #require(CachedFeedViewPost(from: untouchedFVP, feedType: feedKey))
    let unaffected = try #require(CachedFeedViewPost(from: unaffectedFVP, feedType: feedKey))
    let collapsed = try #require(CachedFeedViewPost(from: collapsedFVP, feedType: feedKey))
    let hidden = try #require(CachedFeedViewPost(from: hiddenFVP, feedType: feedKey))
    let timedOut = try #require(CachedFeedViewPost(from: timedOutFVP, feedType: feedKey))

    unaffected.isSmartFilterPending = true
    collapsed.isSmartFilterPending = true
    hidden.isSmartFilterPending = true
    timedOut.isSmartFilterPending = true

    feedModel.posts = [untouched, unaffected, collapsed, hidden, timedOut]
    let untouchedBufferBefore = Self.dataBaseAddress(untouched.serializedPost)
    let untouchedSignatureBefore = FeedPostContentSignature(untouched)

    let modelGeneration = ProcessInfo.processInfo.operatingSystemVersionString
    await featureCache.insert(
      PostSemanticFeatures(tones: [.positive]),
      for: PostSemanticFeatureCache.Key(
        accountDID: accountDID,
        cid: unaffectedFVP.post.cid.string,
        classifierVersion: 1,
        modelGeneration: modelGeneration
      )
    )
    await featureCache.insert(
      PostSemanticFeatures(tones: [.anger]),
      for: PostSemanticFeatureCache.Key(
        accountDID: accountDID,
        cid: collapsedFVP.post.cid.string,
        classifierVersion: 1,
        modelGeneration: modelGeneration
      )
    )
    await featureCache.insert(
      PostSemanticFeatures(topics: ["politics"]),
      for: PostSemanticFeatureCache.Key(
        accountDID: accountDID,
        cid: hiddenFVP.post.cid.string,
        classifierVersion: 1,
        modelGeneration: modelGeneration
      )
    )
    // Intentionally leave timedOutFVP absent from featureCache to verify fail-open behavior.

    let stateManager = FeedStateManager(appState: appState, feedModel: feedModel, feedType: .timeline)
    defer { stateManager.cleanup() }
    let untouchedVM = stateManager.viewModel(for: untouched)
    let collapsedVM = stateManager.viewModel(for: collapsed)

    let completedBatch: Set<String> = [
      unaffectedFVP.post.cid.string,
      collapsedFVP.post.cid.string,
      hiddenFVP.post.cid.string,
      timedOutFVP.post.cid.string
    ]
    await feedModel.applyIncrementalSmartFilterPatch(completedCIDs: completedBatch)

    // Never invoked PreparedFeedSlice.prepare during incremental patching.
    #expect(prepareCalls.withLock { $0 } == 0)

    // Visibility and decision transitions.
    let visibleIDs = feedModel.posts.map(\.id)
    let expectedVisibleIDs = [untouched.id, unaffected.id, collapsed.id, timedOut.id]
    #expect(visibleIDs == expectedVisibleIDs)
    #expect(feedModel.smartFilterHeldPostsForTesting.map(\.id) == [hidden.id])
    #expect(!unaffected.isSmartFilterPending)
    #expect(unaffected.smartFilterCollapseRuleID == nil)
    #expect(!collapsed.isSmartFilterPending)
    #expect(collapsed.smartFilterCollapseRuleID == collapseRule.id.uuidString)
    // Timed-out post fails open: stays visible and clears pending.
    #expect(!timedOut.isSmartFilterPending)
    #expect(timedOut.smartFilterCollapseRuleID == nil)

    // Untouched post retains identical object reference and serializedPost CoW buffer pointer.
    #expect(feedModel.posts[0] === untouched)
    #expect(Self.dataBaseAddress(feedModel.posts[0].serializedPost) == untouchedBufferBefore)
    #expect(untouchedSignatureBefore.matches(feedModel.posts[0]))

    // FeedStateManager propagated changed IDs and refreshed only changed ViewModels.
    let changedIDs = stateManager.consumeSmartFilterChangedPostIDs()
    #expect(changedIDs == Set([unaffected.id, collapsed.id, hidden.id, timedOut.id]))
    #expect(!changedIDs.contains(untouched.id))
    #expect(collapsedVM.contentSignature.smartFilterCollapseRuleID == collapseRule.id.uuidString)
    #expect(stateManager.viewModel(for: untouched) === untouchedVM)

    // Re-running with no effective state changes does not publish a new posts array.
    let revisionBeforeNoOp = feedModel.currentContentRevision
    let patchRevisionBeforeNoOp = feedModel.smartFilterPatchRevision
    await feedModel.applyIncrementalSmartFilterPatch(completedCIDs: [unaffectedFVP.post.cid.string])
    #expect(feedModel.currentContentRevision == revisionBeforeNoOp)
    #expect(feedModel.smartFilterPatchRevision == patchRevisionBeforeNoOp)
  }

  @MainActor
  @Test("Rule edit notification triggers full refilter fallback and restores held posts")
  func smartFiltersDidChangeRestoresHeldPosts() async throws {
    let suiteName = "SmartFilterRestoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let accountDID = "did:plc:restoreviewer"
    let ruleStore = SmartFilterRuleStore(defaults: defaults)
    let featureCache = PostSemanticFeatureCache(maximumEntries: 64)
    let center = NotificationCenter()

    let hideRule = FeedFilterRule(
      accountDID: accountDID,
      rawText: "Hide politics posts",
      targetActorDID: accountDID,
      actorRoles: [.contentAuthor],
      postKinds: [.original],
      semanticGroups: [SemanticPredicateGroup(alternatives: [.topic("politics")])],
      action: .hide
    )
    try await ruleStore.save(hideRule)

    let coordinator = SmartFilterCoordinator(
      ruleStore: ruleStore,
      cache: featureCache,
      notificationCenter: center
    )

    let prepareCalls = OSAllocatedUnfairLock(initialState: 0)
    let client = await ATProtoClient(baseURL: URL(string: "https://smart-filter-restore.invalid")!)
    let appState = AppState(userDID: accountDID, client: client)
    defer { appState.cleanup() }

    let feedModel = FeedModel(
      feedManager: FeedManager(client: nil, fetchType: .timeline),
      appState: appState,
      prepareSlices: { slices in
        prepareCalls.withLock { $0 += 1 }
        return try await PreparedFeedSlice.prepare(slices)
      },
      smartFilterCoordinator: coordinator,
      smartFilterNotificationCenter: center
    )

    // Keep an older visible post loaded so feedViewPostsForRefilter merges the newer held post back in.
    let hiddenFVP = try Self.makeFeedViewPost(index: 20, text: "Politics post", createdAtOffset: 100)
    let olderVisibleFVP = try Self.makeFeedViewPost(index: 21, text: "Older visible post", createdAtOffset: 50)
    let feedKey = "\(accountDID)-\(FetchType.timeline.identifier)"
    let hiddenPost = try #require(CachedFeedViewPost(from: hiddenFVP, feedType: feedKey))
    let olderVisiblePost = try #require(CachedFeedViewPost(from: olderVisibleFVP, feedType: feedKey))
    hiddenPost.isSmartFilterPending = true
    feedModel.posts = [hiddenPost, olderVisiblePost]

    await featureCache.insert(
      PostSemanticFeatures(topics: ["politics"]),
      for: PostSemanticFeatureCache.Key(
        accountDID: accountDID,
        cid: hiddenFVP.post.cid.string,
        classifierVersion: 1,
        modelGeneration: ProcessInfo.processInfo.operatingSystemVersionString
      )
    )

    await feedModel.applyIncrementalSmartFilterPatch(completedCIDs: [hiddenFVP.post.cid.string])
    #expect(feedModel.posts.map(\.id) == [olderVisiblePost.id])
    #expect(feedModel.smartFilterHeldPostsForTesting.map(\.id) == [hiddenPost.id])
    #expect(prepareCalls.withLock { $0 } == 0)

    // Removing the rule and posting .smartFiltersDidChange runs the full refilter fallback.
    try await ruleStore.remove(id: hideRule.id, accountDID: accountDID)
    center.post(name: .smartFiltersDidChange, object: accountDID)

    let deadline = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < deadline {
      if feedModel.posts.count == 2 { break }
      try await Task.sleep(for: .milliseconds(25))
    }

    #expect(prepareCalls.withLock { $0 } >= 1)
    #expect(feedModel.posts.map(\.id) == [hiddenPost.id, olderVisiblePost.id])
    #expect(feedModel.smartFilterHeldPostsForTesting.isEmpty)
  }
}
