//
//  FeedInteractionPolicyTests.swift
//  CatbirdTests
//

import CoreFoundation
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Feed interaction feedback policy")
struct FeedInteractionPolicyTests {
  private static let discoverURI = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot"
  private static let videoURI = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/thevids"
  fileprivate static let thirdPartyURI = "at://did:plc:creator123/app.bsky.feed.generator/cats"

  private func feed(_ uri: String) throws -> FetchType {
    .feed(try ATProtocolURI(uriString: uri))
  }

  private func info(
    _ uri: String,
    did: String? = "did:web:feeds.example.com",
    accepts: Bool,
    fetchedAt: Date = Date()
  ) -> FeedGeneratorInteractionInfo {
    FeedGeneratorInteractionInfo(
      feedURI: uri, generatorDID: did, acceptsInteractions: accepts, fetchedAt: fetchedAt)
  }

  @Test("A third-party feed that accepts interactions gets a target")
  func acceptingThirdPartyFeed() throws {
    let target = FeedInteractionPolicy.target(
      for: try feed(Self.thirdPartyURI), info: info(Self.thirdPartyURI, accepts: true))
    #expect(target == FeedInteractionTarget(feedURI: Self.thirdPartyURI, generatorDID: "did:web:feeds.example.com"))
  }

  @Test("A third-party feed that does not accept interactions gets none")
  func nonAcceptingThirdPartyFeed() throws {
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.thirdPartyURI), info: info(Self.thirdPartyURI, accepts: false)) == nil)
  }

  @Test("Discover and Video accept feedback without declaring it", arguments: [discoverURI, videoURI])
  func blueskyFeedbackFeeds(uri: String) throws {
    let target = FeedInteractionPolicy.target(for: try feed(uri), info: info(uri, accepts: false))
    #expect(target?.feedURI == uri)
  }

  @Test("No target while generator info is loading or lacks a DID")
  func missingInfoOrDID() throws {
    #expect(FeedInteractionPolicy.target(for: try feed(Self.discoverURI), info: nil) == nil)
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.discoverURI), info: info(Self.discoverURI, did: nil, accepts: true)) == nil)
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.discoverURI), info: info(Self.discoverURI, did: "", accepts: true)) == nil)
  }

  @Test("Info for a different feed never enables the current one")
  func mismatchedFeedInfo() throws {
    #expect(FeedInteractionPolicy.target(
      for: try feed(Self.thirdPartyURI), info: info(Self.discoverURI, accepts: true)) == nil)
  }

  @Test("Timelines, lists, author and likes feeds never get a target")
  func nonCustomFeeds() throws {
    let accepting = info(Self.thirdPartyURI, accepts: true)
    let listURI = try ATProtocolURI(uriString: "at://did:plc:creator123/app.bsky.graph.list/abc")
    for fetchType: FetchType in [.timeline, .list(listURI), .author("did:plc:creator123"), .likes("did:plc:creator123")] {
      #expect(FeedInteractionPolicy.target(for: fetchType, info: accepting) == nil)
    }
  }

  fileprivate func makeGeneratorView(
    uri: String = thirdPartyURI,
    displayName: String = "Cats",
    description: String? = "Feline posts",
    likeCount: Int? = 42,
    likeURI: ATProtocolURI? = nil,
    acceptsInteractions: Bool? = true,
    indexedAt: Date = Date(timeIntervalSinceReferenceDate: 1_000_000)
  ) -> AppBskyFeedDefs.GeneratorView {
    AppBskyFeedDefs.GeneratorView(
      uri: try! ATProtocolURI(uriString: uri),
      cid: CIDString(try! CID.parse("bafyreie5737gdxlw5i64vzichcalba3z2v5n6icifvx5xytvske7mr3hpm")),
      did: try! DID(didString: "did:web:feeds.example.com"),
      creator: AppBskyActorDefs.ProfileView(
        did: try! DID(didString: "did:plc:creator123"),
        handle: try! Handle(handleString: "creator.example.com"),
        displayName: nil, pronouns: nil, description: nil, avatar: nil, associated: nil,
        indexedAt: nil, createdAt: nil, viewer: nil, labels: nil, verification: nil,
        status: nil, debug: nil),
      displayName: displayName,
      description: description,
      descriptionFacets: nil,
      avatar: nil,
      likeCount: likeCount,
      acceptsInteractions: acceptsInteractions,
      labels: nil,
      viewer: likeURI.map { AppBskyFeedDefs.GeneratorViewerState(like: $0) },
      contentMode: nil,
      indexedAt: ATProtocolDate(date: indexedAt)
    )
  }

  @Test("Cached generator info and full view expire after the TTL")
  @MainActor
  func cacheExpiresAfterTTL() {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })
    #expect(cache.info(for: Self.thirdPartyURI) == nil)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)

    let view = makeGeneratorView(description: nil, likeCount: nil, indexedAt: now)
    let stored = cache.store(view)
    #expect(stored.acceptsInteractions)
    #expect(cache.info(for: Self.thirdPartyURI) == stored)
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Cats")

    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive - 1)
    #expect(cache.info(for: Self.thirdPartyURI) == stored)
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Cats")

    now = now.addingTimeInterval(2)
    #expect(cache.info(for: Self.thirdPartyURI) == nil)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)
  }

  @Test("Placeholder seeding preserves non-empty descriptions and never overwrites a fresh GeneratorView")
  @MainActor
  func placeholderSeedingAndNonClobbering() {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })

    // Whitespace-only displayName is ignored.
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "   ", description: "Ignored"),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)

    // Initial seed trims whitespace and stores description.
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: " John Wayne ", description: " Classic Western discussions "),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI) == FeedGeneratorPlaceholder(
      displayName: "John Wayne",
      description: "Classic Western discussions"
    ))

    // Subsequent seed with nil or empty description must not clobber the existing description.
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "John Wayne", description: nil),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI)?.description == "Classic Western discussions")

    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "John Wayne", description: "   "),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI)?.description == "Classic Western discussions")

    // Storing a full GeneratorView supersedes the placeholder, and later placeholder seeds cannot overwrite it.
    let fullView = makeGeneratorView(displayName: "John Wayne", description: "Server description", indexedAt: now)
    cache.store(fullView)
    #expect(cache.generator(for: Self.thirdPartyURI)?.description == "Server description")
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)

    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "Stale Name", description: "Stale desc"),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "John Wayne")
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)

    // Once the full GeneratorView expires, seeding a fresh placeholder succeeds again and expires after TTL.
    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    cache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: "Fresh Topic", description: nil),
      forFeedURI: Self.thirdPartyURI
    )
    #expect(cache.placeholder(for: Self.thirdPartyURI) == FeedGeneratorPlaceholder(displayName: "Fresh Topic", description: nil))

    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    #expect(cache.placeholder(for: Self.thirdPartyURI) == nil)
  }

  @Test("updateLikeState updates cached viewer like and count while preserving generator metadata")
  @MainActor
  func updateLikeStateUpdatesCachedGenerator() throws {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })
    let likeURI = try ATProtocolURI(uriString: "at://did:plc:viewer123/app.bsky.feed.like/3klike")

    // No-op on cache miss.
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: likeURI, likeCount: 1)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)

    let initial = makeGeneratorView(displayName: "Cats", description: "Feline posts", likeCount: 10, likeURI: nil, indexedAt: now)
    cache.store(initial)

    // Like
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: likeURI, likeCount: 11)
    let likedView = try #require(cache.generator(for: Self.thirdPartyURI))
    #expect(likedView.viewer?.like == likeURI)
    #expect(likedView.likeCount == 11)
    #expect(likedView.displayName == "Cats")
    #expect(likedView.description == "Feline posts")
    #expect(likedView.acceptsInteractions == true)

    // Unlike back to 0/nil
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: nil, likeCount: nil)
    let unlikedView = try #require(cache.generator(for: Self.thirdPartyURI))
    #expect(unlikedView.viewer?.like == nil)
    #expect(unlikedView.likeCount == nil)
    #expect(unlikedView.displayName == "Cats")

    // Expired entry is evicted rather than mutated.
    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    cache.updateLikeState(forFeedURI: Self.thirdPartyURI, likeURI: likeURI, likeCount: 12)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)
  }
}

@Suite("FeedGeneratorInfoCache single-flight")
@MainActor
struct FeedGeneratorInfoCacheSingleFlightTests {
  private static let thirdPartyURI = FeedInteractionPolicyTests.thirdPartyURI

  private func makeGeneratorView(
    uri: String = thirdPartyURI,
    displayName: String = "Cats",
    description: String? = "Feline posts",
    likeCount: Int? = 42,
    likeURI: ATProtocolURI? = nil,
    acceptsInteractions: Bool? = true,
    indexedAt: Date = Date(timeIntervalSinceReferenceDate: 1_000_000)
  ) -> AppBskyFeedDefs.GeneratorView {
    FeedInteractionPolicyTests().makeGeneratorView(
      uri: uri,
      displayName: displayName,
      description: description,
      likeCount: likeCount,
      likeURI: likeURI,
      acceptsInteractions: acceptsInteractions,
      indexedAt: indexedAt
    )
  }

  @MainActor
  private final class SingleFlightGate {
    var continuation: CheckedContinuation<AppBskyFeedDefs.GeneratorView, Error>?
    var loaderCalls = 0
    var loaderSawCancellation = false

    func waitForRelease() async throws -> AppBskyFeedDefs.GeneratorView {
      loaderCalls += 1
      let view = try await withCheckedThrowingContinuation { continuation in
        MainActor.assumeIsolated {
          self.continuation = continuation
        }
      }
      loaderSawCancellation = Task.isCancelled
      return view
    }

    func resume(returning view: AppBskyFeedDefs.GeneratorView) {
      let pending = continuation
      continuation = nil
      pending?.resume(returning: view)
    }
  }

  @Test("Concurrent cold-cache requests for one feed URI execute one loader and return the same view")
  @MainActor
  func singleFlightCoalescesConcurrentColdRequests() async throws {
    let cache = FeedGeneratorInfoCache()
    let expected = makeGeneratorView(displayName: "Cats", description: "Feline posts", likeCount: 42)
    let gate = SingleFlightGate()

    let task1 = Task { @MainActor in
      try await cache.generator(for: Self.thirdPartyURI) {
        try await gate.waitForRelease()
      }
    }
    let task2 = Task { @MainActor in
      try await cache.generator(for: Self.thirdPartyURI) {
        gate.loaderCalls += 1
        return expected
      }
    }
    let task3 = Task { @MainActor in
      try await cache.generator(for: Self.thirdPartyURI) {
        gate.loaderCalls += 1
        return expected
      }
    }

    while gate.continuation == nil {
      await Task.yield()
    }
    for _ in 0..<5 {
      await Task.yield()
    }
    gate.resume(returning: expected)

    let (view1, view2, view3) = try await (task1.value, task2.value, task3.value)
    #expect(gate.loaderCalls == 1)
    #expect(view1.uri == expected.uri)
    #expect(view1.displayName == expected.displayName)
    #expect(view2.uri == expected.uri)
    #expect(view2.displayName == expected.displayName)
    #expect(view3.uri == expected.uri)
    #expect(view3.displayName == expected.displayName)
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == expected.displayName)
  }

  @Test("Warm-cache requests skip the loader while forceRefresh bypasses the cache")
  @MainActor
  func warmCacheSkipsLoaderAndForceRefreshBypassesCache() async throws {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    let cache = FeedGeneratorInfoCache(now: { now })
    var loaderCalls = 0
    let initial = makeGeneratorView(displayName: "Cats", likeCount: 10, indexedAt: now)
    let refreshed = makeGeneratorView(displayName: "Updated Cats", likeCount: 25, indexedAt: now)

    let first = try await cache.generator(for: Self.thirdPartyURI) {
      loaderCalls += 1
      return initial
    }
    #expect(loaderCalls == 1)
    #expect(first.displayName == "Cats")

    let warm = try await cache.generator(for: Self.thirdPartyURI) {
      loaderCalls += 1
      return refreshed
    }
    #expect(loaderCalls == 1)
    #expect(warm.displayName == "Cats")

    let forced = try await cache.generator(for: Self.thirdPartyURI, forceRefresh: true) {
      loaderCalls += 1
      return refreshed
    }
    #expect(loaderCalls == 2)
    #expect(forced.displayName == "Updated Cats")
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Updated Cats")

    now = now.addingTimeInterval(FeedGeneratorInfoCache.timeToLive + 1)
    let afterExpiry = try await cache.generator(for: Self.thirdPartyURI) {
      loaderCalls += 1
      return initial
    }
    #expect(loaderCalls == 3)
    #expect(afterExpiry.displayName == "Cats")
  }

  @Test("Failed fetch clears its in-flight entry so the next call retries cleanly")
  @MainActor
  func failedFetchClearsInFlightAndAllowsCleanRetry() async throws {
    struct StubError: Error, Equatable {}

    let cache = FeedGeneratorInfoCache()
    var loaderCalls = 0
    let expected = makeGeneratorView(displayName: "Recovered Cats")

    await #expect(throws: StubError.self) {
      _ = try await cache.generator(for: Self.thirdPartyURI) {
        loaderCalls += 1
        throw StubError()
      }
    }
    #expect(loaderCalls == 1)
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)

    let retried = try await cache.generator(for: Self.thirdPartyURI) {
      loaderCalls += 1
      return expected
    }
    #expect(loaderCalls == 2)
    #expect(retried.displayName == "Recovered Cats")
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Recovered Cats")
  }

  @Test("Cancelling one caller does not abort another concurrent caller")
  @MainActor
  func cancellingOneCallerDoesNotAbortConcurrentCaller() async throws {
    let cache = FeedGeneratorInfoCache()
    let expected = makeGeneratorView(displayName: "Shared Cats")
    let gate = SingleFlightGate()

    let task1 = Task { @MainActor in
      try await cache.generator(for: Self.thirdPartyURI) {
        try await gate.waitForRelease()
      }
    }
    let task2 = Task { @MainActor in
      try await cache.generator(for: Self.thirdPartyURI) {
        gate.loaderCalls += 1
        return expected
      }
    }

    while gate.continuation == nil {
      await Task.yield()
    }
    for _ in 0..<5 {
      await Task.yield()
    }

    task1.cancel()
    let firstResult = await task1.result
    if case .failure(let error) = firstResult {
      #expect(error is CancellationError)
    } else {
      Issue.record("Expected cancelled first caller to throw CancellationError")
    }

    gate.resume(returning: expected)
    let secondView = try await task2.value
    #expect(gate.loaderCalls == 1)
    #expect(!gate.loaderSawCancellation)
    #expect(secondView.displayName == "Shared Cats")
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Shared Cats")
  }

  @Test("Cancelling the final caller cancels the in-flight fetch and clears state for retries")
  @MainActor
  func cancellingSoleCallerClearsInFlightForRetry() async throws {
    let cache = FeedGeneratorInfoCache()
    let expected = makeGeneratorView(displayName: "Fresh Cats")
    let gate = SingleFlightGate()

    let task1 = Task { @MainActor in
      try await cache.generator(for: Self.thirdPartyURI) {
        try await gate.waitForRelease()
      }
    }

    while gate.continuation == nil {
      await Task.yield()
    }

    task1.cancel()
    let firstResult = await task1.result
    if case .failure(let error) = firstResult {
      #expect(error is CancellationError)
    } else {
      Issue.record("Expected cancelled sole caller to throw CancellationError")
    }

    gate.resume(returning: makeGeneratorView(displayName: "Stale Cats"))
    for _ in 0..<5 {
      await Task.yield()
    }
    #expect(cache.generator(for: Self.thirdPartyURI) == nil)

    let retried = try await cache.generator(for: Self.thirdPartyURI) {
      gate.loaderCalls += 1
      return expected
    }
    #expect(gate.loaderCalls == 2)
    #expect(retried.displayName == "Fresh Cats")
    #expect(cache.generator(for: Self.thirdPartyURI)?.displayName == "Fresh Cats")
  }
}

@Suite("Custom feed metadata loading", .serialized)
@MainActor
struct CustomFeedMetadataLoadingTests {
  private static let feedAURI = "at://did:plc:creator123/app.bsky.feed.generator/cats"
  private static let feedBURI = "at://did:plc:creator123/app.bsky.feed.generator/dogs"

  @Test("Custom feed load publishes posts before slow generator metadata finishes")
  func customFeedPublishesPostsBeforeSlowMetadata() async throws {
    let server = CustomFeedMetadataStubProtocol.makeServer()
    defer {
      server.releaseHeldGeneratorRequests()
      CustomFeedMetadataStubProtocol.release(server)
    }
    server.configureGenerator(uri: Self.feedAURI, status: 200, acceptsInteractions: true, isHeld: true)

    let (appState, model) = try await makeModel(server: server, did: "did:plc:customfeedslowmeta")
    defer { appState.cleanup() }

    let uriA = try ATProtocolURI(uriString: Self.feedAURI)
    await model.loadFeed(fetch: .feed(uriA), forceRefresh: true)

    // Posts are published immediately even while getFeedGenerator is still held.
    #expect(model.posts.count == 1)
    #expect(model.hasLoadedInitialResponse)
    #expect(model.error == nil)
    #expect(model.generatorInteractionInfo == nil)
    #expect(FeedInteractionPolicy.target(for: .feed(uriA), info: model.generatorInteractionInfo) == nil)

    try await Self.waitUntil("getFeedGenerator to reach the stub server") {
      server.heldGeneratorRequestCount == 1
    }
    server.releaseHeldGeneratorRequests()

    try await Self.waitUntil("generatorInteractionInfo to resolve") {
      model.generatorInteractionInfo != nil
    }
    #expect(model.generatorInteractionInfo?.feedURI == Self.feedAURI)
    #expect(model.generatorInteractionInfo?.acceptsInteractions == true)
    #expect(appState.feedGeneratorInfoCache.info(for: Self.feedAURI) == model.generatorInteractionInfo)
    #expect(FeedInteractionPolicy.target(for: .feed(uriA), info: model.generatorInteractionInfo) != nil)
  }

  @Test("Custom feed load publishes posts when generator metadata fails")
  func customFeedPublishesPostsWhenMetadataFails() async throws {
    let server = CustomFeedMetadataStubProtocol.makeServer()
    defer {
      server.releaseHeldGeneratorRequests()
      CustomFeedMetadataStubProtocol.release(server)
    }
    server.configureGenerator(uri: Self.feedAURI, status: 500, acceptsInteractions: true, isHeld: false)

    let (appState, model) = try await makeModel(server: server, did: "did:plc:customfeedfailedmeta")
    defer { appState.cleanup() }

    let uriA = try ATProtocolURI(uriString: Self.feedAURI)
    await model.loadFeed(fetch: .feed(uriA), forceRefresh: true)

    #expect(model.posts.count == 1)
    #expect(model.hasLoadedInitialResponse)
    #expect(model.error == nil)
    #expect(model.generatorInteractionInfo == nil)
    #expect(FeedInteractionPolicy.target(for: .feed(uriA), info: model.generatorInteractionInfo) == nil)
  }

  @Test("Switching feeds ignores a late generator metadata response from the previous feed")
  func feedSwitchIgnoresLateGeneratorMetadata() async throws {
    let server = CustomFeedMetadataStubProtocol.makeServer()
    defer {
      server.releaseHeldGeneratorRequests()
      CustomFeedMetadataStubProtocol.release(server)
    }
    server.configureGenerator(uri: Self.feedAURI, status: 200, acceptsInteractions: true, isHeld: true)
    server.configureGenerator(uri: Self.feedBURI, status: 200, acceptsInteractions: false, isHeld: false)

    let (appState, model) = try await makeModel(server: server, did: "did:plc:customfeedswitchmeta")
    defer { appState.cleanup() }

    let uriA = try ATProtocolURI(uriString: Self.feedAURI)
    let uriB = try ATProtocolURI(uriString: Self.feedBURI)

    await model.loadFeed(fetch: .feed(uriA), forceRefresh: true)
    try await Self.waitUntil("feed A getFeedGenerator to reach the stub server") {
      server.heldGeneratorRequestCount == 1
    }

    await model.loadFeed(fetch: .feed(uriB), forceRefresh: true)
    server.releaseHeldGeneratorRequests()

    try await Self.waitUntil("feed B generatorInteractionInfo to resolve") {
      model.generatorInteractionInfo?.feedURI == Self.feedBURI
    }
    #expect(model.generatorInteractionInfo?.acceptsInteractions == false)
    #expect(FeedInteractionPolicy.target(for: .feed(uriB), info: model.generatorInteractionInfo) == nil)
    #expect(appState.feedGeneratorInfoCache.info(for: Self.feedAURI) == nil)
  }

  @Test("Concurrent FeedModel and HomeFeedContextModel loads share one getFeedGenerator request")
  func concurrentFeedModelAndHomeContextShareSingleGeneratorRequest() async throws {
    let server = CustomFeedMetadataStubProtocol.makeServer()
    defer {
      server.releaseHeldGeneratorRequests()
      CustomFeedMetadataStubProtocol.release(server)
    }
    server.configureGenerator(uri: Self.feedAURI, status: 200, acceptsInteractions: true, isHeld: true)

    let (appState, model) = try await makeModel(server: server, did: "did:plc:customfeedsharedfetch")
    defer { appState.cleanup() }

    let uriA = try ATProtocolURI(uriString: Self.feedAURI)
    let homeContext = HomeFeedContextModel()

    let homeTask = Task { @MainActor in
      await homeContext.loadMetadata(for: .feed(uriA), appState: appState)
    }
    await model.loadFeed(fetch: .feed(uriA), forceRefresh: true)

    try await Self.waitUntil("getFeedGenerator to reach the stub server") {
      server.heldGeneratorRequestCount == 1
    }
    server.releaseHeldGeneratorRequests()

    await homeTask.value
    try await Self.waitUntil("generatorInteractionInfo to resolve") {
      model.generatorInteractionInfo?.feedURI == Self.feedAURI
    }

    #expect(server.generatorRequestCount(for: Self.feedAURI) == 1)
    #expect(homeContext.generator?.uri == uriA)
    #expect(model.generatorInteractionInfo?.acceptsInteractions == true)

    // Repeat warm-cache load issues zero additional getFeedGenerator requests.
    await homeContext.loadMetadata(for: .feed(uriA), appState: appState)
    #expect(server.generatorRequestCount(for: Self.feedAURI) == 1)
  }

  // MARK: - Helpers

  private func makeModel(
    server: CustomFeedMetadataStubServer,
    did: String
  ) async throws -> (AppState, FeedModel) {
    let client = try await ModerationStateNetworkHook.withProtocol(CustomFeedMetadataStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    let appState = AppState(
      userDID: did,
      client: client,
      regulatoryChecker: PreviewOfflineAgeChecker()
    )
    let model = FeedModel(
      feedManager: FeedManager(client: client, fetchType: .timeline),
      appState: appState
    )
    return (appState, model)
  }

  private struct TimedOut: Error {}

  private static func waitUntil(
    _ what: String,
    timeout: Duration = .seconds(5),
    _ condition: () -> Bool
  ) async throws {
    for _ in 0..<Int(timeout / .milliseconds(10)) {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for \(what)")
    throw TimedOut()
  }
}

private final class CustomFeedMetadataStubServer: @unchecked Sendable {
  struct GeneratorConfig {
    let status: Int
    let acceptsInteractions: Bool
    let isHeld: Bool
  }

  struct Reply {
    let status: Int
    let body: Data
    let isHeld: Bool
  }

  private static let cid = "bafyreie5737gdxlw5i64vzichcalba3z2v5n6icifvx5xytvske7mr3hpm"
  private static let indexedAt = "2026-10-15T00:00:00.000Z"
  private static let creator = #"{"did":"did:plc:creator123","handle":"creator.example.com"}"#

  let port: Int
  private let lock = NSLock()
  private var generatorConfigs: [String: GeneratorConfig] = [:]
  private var generatorRequestCounts: [String: Int] = [:]
  private var heldReplies: [@Sendable () -> Void] = []
  private var heldGeneratorRequests = 0

  init(port: Int) { self.port = port }

  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }
  var heldGeneratorRequestCount: Int { lock.withLock { heldGeneratorRequests } }
  func generatorRequestCount(for uri: String) -> Int { lock.withLock { generatorRequestCounts[uri, default: 0] } }

  func configureGenerator(uri: String, status: Int, acceptsInteractions: Bool, isHeld: Bool) {
    lock.withLock {
      generatorConfigs[uri] = GeneratorConfig(
        status: status,
        acceptsInteractions: acceptsInteractions,
        isHeld: isHeld
      )
    }
  }

  func reply(for url: URL) -> Reply {
    switch url.path {
    case "/xrpc/app.bsky.actor.getPreferences":
      return Reply(status: 200, body: Data(#"{"preferences":[]}"#.utf8), isHeld: false)
    case "/xrpc/app.bsky.feed.getFeed":
      let body = #"{"feed":[{"post":{"uri":"at://did:plc:creator123/app.bsky.feed.post/p1","cid":"\#(Self.cid)","author":\#(Self.creator),"record":{"$type":"app.bsky.feed.post","text":"Custom feed post","createdAt":"\#(Self.indexedAt)"},"indexedAt":"\#(Self.indexedAt)"}}]}"#
      return Reply(status: 200, body: Data(body.utf8), isHeld: false)
    case "/xrpc/app.bsky.feed.getFeedGenerator":
      let feedURI = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "feed" })?.value ?? ""
      let config = lock.withLock {
        generatorRequestCounts[feedURI, default: 0] += 1
        return generatorConfigs[feedURI] ?? GeneratorConfig(status: 200, acceptsInteractions: true, isHeld: false)
      }
      guard config.status == 200 else {
        return Reply(
          status: config.status,
          body: Data(#"{"error":"InternalServerError","message":"stub failure"}"#.utf8),
          isHeld: config.isHeld
        )
      }
      let accepts = config.acceptsInteractions ? "true" : "false"
      let body = #"{"view":{"uri":"\#(feedURI)","cid":"\#(Self.cid)","did":"did:web:feeds.example.com","creator":\#(Self.creator),"displayName":"Stub Feed","acceptsInteractions":\#(accepts),"indexedAt":"\#(Self.indexedAt)"},"isOnline":true,"isValid":true}"#
      return Reply(status: 200, body: Data(body.utf8), isHeld: config.isHeld)
    default:
      return Reply(status: 404, body: Data(#"{"error":"NotFound"}"#.utf8), isHeld: false)
    }
  }

  func hold(_ answer: @escaping @Sendable () -> Void) {
    lock.withLock {
      heldGeneratorRequests += 1
      heldReplies.append(answer)
    }
  }

  func releaseHeldGeneratorRequests() {
    let replies = lock.withLock {
      defer { heldReplies.removeAll() }
      return heldReplies
    }
    replies.forEach { $0() }
  }
}

private final class CustomFeedMetadataStubProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: CustomFeedMetadataStubServer] = [:]
  nonisolated(unsafe) private static var nextPort = 48_000

  static func makeServer() -> CustomFeedMetadataStubServer {
    lock.withLock {
      nextPort += 1
      let server = CustomFeedMetadataStubServer(port: nextPort)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: CustomFeedMetadataStubServer) {
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override static func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private let stateLock = NSLock()
  private var isStopped = false

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
          let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    let reply = server.reply(for: url)
    guard reply.isHeld else {
      answer(url: url, status: reply.status, body: reply.body)
      return
    }
    nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
    server.hold { [self] in
      CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
        guard !self.stateLock.withLock({ self.isStopped }) else { return }
        self.answer(url: url, status: reply.status, body: reply.body)
      }
      CFRunLoopWakeUp(runLoop)
    }
  }

  override func stopLoading() {
    stateLock.withLock { isStopped = true }
  }

  private func answer(url: URL, status: Int, body: Data) {
    guard let response = HTTPURLResponse(
      url: url,
      statusCode: status,
      httpVersion: nil,
      headerFields: ["Content-Type": "application/json"]
    ) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
}
