#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("Feed head peek polling and new posts diffing")
@MainActor
struct FeedHeadPeekTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  // MARK: - Pure Diff & Avatar Deduplication Tests

  @Test("Head peek diff counts only posts newer than the current head and deduplicates up to 3 author avatars")
  func diffCountsNewerPostsAndDeduplicatesAvatars() throws {
    let baseTime: TimeInterval = 1_700_000_000
    let existing = [
      try Self.makeCachedPost(id: "old0", authorSuffix: "old", timestamp: baseTime),
      try Self.makeCachedPost(id: "old1", authorSuffix: "old", timestamp: baseTime - 60),
    ]

    let peeked = [
      try Self.makeFeedViewPost(
        id: "new0",
        authorSuffix: "alice",
        avatarURL: "https://cdn.example.invalid/alice.jpg",
        timestamp: baseTime + 50
      ),
      try Self.makeFeedViewPost(
        id: "new1",
        authorSuffix: "alice",
        avatarURL: "https://cdn.example.invalid/alice.jpg",
        timestamp: baseTime + 40
      ),
      try Self.makeFeedViewPost(
        id: "new2",
        authorSuffix: "bob",
        avatarURL: nil,
        timestamp: baseTime + 30
      ),
      try Self.makeFeedViewPost(
        id: "new3",
        authorSuffix: "carol",
        avatarURL: "https://cdn.example.invalid/carol.jpg",
        timestamp: baseTime + 20
      ),
      try Self.makeFeedViewPost(
        id: "new4",
        authorSuffix: "dave",
        avatarURL: "https://cdn.example.invalid/dave.jpg",
        timestamp: baseTime + 10
      ),
      try Self.makeFeedViewPost(
        id: "new5",
        authorSuffix: "eve",
        avatarURL: "https://cdn.example.invalid/eve.jpg",
        timestamp: baseTime + 5
      ),
      // Already in existing feed (must not be counted)
      try Self.makeFeedViewPost(
        id: "old0",
        authorSuffix: "old",
        avatarURL: "https://cdn.example.invalid/old.jpg",
        timestamp: baseTime
      ),
    ]

    let diff = FeedHeadPeekDiff.evaluate(peekedPosts: peeked, against: existing)
    #expect(diff.count == 6)
    #expect(diff.authorAvatars == [
      "https://cdn.example.invalid/alice.jpg",
      "https://cdn.example.invalid/carol.jpg",
      "https://cdn.example.invalid/dave.jpg",
    ])
  }

  @Test("Head peek returns empty diff when no posts are newer than current head")
  func diffReturnsEmptyWhenNoNewerPosts() throws {
    let baseTime: TimeInterval = 1_700_000_000
    let existing = [
      try Self.makeCachedPost(id: "head", authorSuffix: "alice", timestamp: baseTime),
    ]
    let peeked = [
      try Self.makeFeedViewPost(id: "head", authorSuffix: "alice", avatarURL: nil, timestamp: baseTime),
      try Self.makeFeedViewPost(id: "older", authorSuffix: "bob", avatarURL: nil, timestamp: baseTime - 30),
    ]

    let diff = FeedHeadPeekDiff.evaluate(peekedPosts: peeked, against: existing)
    #expect(diff == .empty)
  }

  // MARK: - Polling, Cooldown, Mutation Safety, and Cancellation Tests

  @Test("Head peek updates indicator without mutating FeedStateManager.posts and enforces cooldown")
  func headPeekDoesNotMutatePostsAndEnforcesCooldown() async throws {
    let (appState, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    let baseTime: TimeInterval = 1_700_000_000
    let existing = [
      try Self.makeCachedPost(id: "existing0", authorSuffix: "orig", timestamp: baseTime),
      try Self.makeCachedPost(id: "existing1", authorSuffix: "orig", timestamp: baseTime - 60),
    ]
    await manager.restorePersistedPosts(existing, cursor: "cursor-1")
    manager.headPeekCooldown = FeedConstants.newPostsCheckInterval
    manager.setScrolledAwayFromTop(true)

    let freshBatch = [
      try Self.makeFeedViewPost(
        id: "fresh0",
        authorSuffix: "a1",
        avatarURL: "https://cdn.example.invalid/a1.jpg",
        timestamp: baseTime + 20
      ),
      try Self.makeFeedViewPost(
        id: "fresh1",
        authorSuffix: "a2",
        avatarURL: "https://cdn.example.invalid/a2.jpg",
        timestamp: baseTime + 10
      ),
    ]

    var fetchCount = 0
    manager.headPeekFetcher = { _, _ in
      fetchCount += 1
      return freshBatch
    }

    let t0 = Date(timeIntervalSince1970: baseTime + 100)
    let firstRan = await manager.performHeadPeekIfEligible(now: t0)
    #expect(firstRan)
    #expect(fetchCount == 1)
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 2)
    #expect(manager.newPostsAuthorAvatars == [
      "https://cdn.example.invalid/a1.jpg",
      "https://cdn.example.invalid/a2.jpg",
    ])
    // Posts must remain untouched (no scroll jump).
    #expect(manager.posts.map(\.id) == existing.map(\.id))

    // Second peek within cooldown window is skipped.
    let secondRan = await manager.performHeadPeekIfEligible(now: t0.addingTimeInterval(30))
    #expect(!secondRan)
    #expect(fetchCount == 1)

    // Peek after cooldown window runs again.
    let thirdRan = await manager.performHeadPeekIfEligible(
      now: t0.addingTimeInterval(FeedConstants.newPostsCheckInterval)
    )
    #expect(thirdRan)
    #expect(fetchCount == 2)
  }

  @Test("Scrolling back near the top automatically dismisses the new posts pill")
  func scrollingNearTopDismissesIndicator() async throws {
    let (appState, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    let baseTime: TimeInterval = 1_700_000_000
    let existing = [
      try Self.makeCachedPost(id: "existing0", authorSuffix: "orig", timestamp: baseTime),
    ]
    await manager.restorePersistedPosts(existing, cursor: "cursor-1")

    manager.handleScrollDistanceFromTop(FeedConstants.newPostsMinScrollOffsetToShow + 40)
    #expect(manager.isScrolledAwayFromTop)

    let fresh = [
      try Self.makeFeedViewPost(
        id: "fresh0",
        authorSuffix: "a1",
        avatarURL: "https://cdn.example.invalid/a1.jpg",
        timestamp: baseTime + 15
      ),
    ]
    manager.applyHeadPeekResult(fresh)
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 1)

    manager.handleScrollDistanceFromTop(FeedConstants.newPostsScrollDismissThreshold - 10)
    #expect(!manager.isScrolledAwayFromTop)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)
    #expect(manager.newPostsAuthorAvatars.isEmpty)
  }

  @Test("Backgrounding and deactivating cancel head peek polling and clear stale counts")
  func backgroundingAndFeedDeactivationCancelPolling() async throws {
    let (appState, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    let baseTime: TimeInterval = 1_700_000_000
    let existing = [
      try Self.makeCachedPost(id: "existing0", authorSuffix: "orig", timestamp: baseTime),
    ]
    await manager.restorePersistedPosts(existing, cursor: "cursor-1")
    manager.setScrolledAwayFromTop(true)
    manager.applyHeadPeekResult([
      try Self.makeFeedViewPost(id: "fresh0", authorSuffix: "a1", avatarURL: nil, timestamp: baseTime + 10),
    ])

    #expect(manager.isHeadPeekMonitoringActive)
    #expect(manager.hasNewPosts)

    // Backgrounding cancels polling and clears stale counts.
    _ = await manager.handleScenePhaseTransition(.background)
    #expect(!manager.isHeadPeekMonitoringActive)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)

    // Returning to active resumes monitoring for eligible chronological feeds.
    _ = await manager.handleScenePhaseTransition(.active)
    #expect(manager.isHeadPeekMonitoringActive)

    // Deactivating the feed (switching tabs/feeds) cancels polling and clears stale counts.
    manager.applyHeadPeekResult([
      try Self.makeFeedViewPost(id: "fresh1", authorSuffix: "a2", avatarURL: nil, timestamp: baseTime + 20),
    ])
    #expect(manager.hasNewPosts)

    manager.setAutomaticRefreshEligible(false)
    #expect(!manager.isHeadPeekMonitoringActive)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)
  }

  @Test("Non-chronological feeds do not run head peek polling")
  func nonChronologicalFeedSkipsHeadPeek() async throws {
    let feedURI = try ATProtocolURI(uriString: "at://did:plc:discoverfixture/app.bsky.feed.generator/whats-hot")
    let (appState, manager) = await Self.makeManager(feedType: .feed(feedURI))
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    let baseTime: TimeInterval = 1_700_000_000
    let existing = [
      try Self.makeCachedPost(id: "existing0", authorSuffix: "orig", timestamp: baseTime),
    ]
    await manager.restorePersistedPosts(existing, cursor: "cursor-1")
    manager.setScrolledAwayFromTop(true)

    var fetchCalled = false
    manager.headPeekFetcher = { _, _ in
      fetchCalled = true
      return []
    }

    #expect(!manager.isHeadPeekMonitoringActive)
    let didRun = await manager.performHeadPeekIfEligible()
    #expect(!didRun)
    #expect(!fetchCalled)
    #expect(!manager.hasNewPosts)
  }

  // MARK: - Fixtures

  private static func makeManager(feedType: FetchType) async -> (AppState, FeedStateManager) {
    let client = await ATProtoClient(baseURL: URL(string: "https://feed-head-peek.invalid")!)
    let appState = AppState(
      userDID: "did:plc:headpeekfixture",
      client: client,
      regulatoryChecker: NoAgePrompt()
    )
    let model = FeedModel(feedManager: FeedManager(client: nil, fetchType: feedType), appState: appState)
    let manager = FeedStateManager(appState: appState, feedModel: model, feedType: feedType)
    return (appState, manager)
  }

  private static func makeFeedViewPost(
    id: String,
    authorSuffix: String,
    avatarURL: String?,
    timestamp: TimeInterval
  ) throws -> AppBskyFeedDefs.FeedViewPost {
    let date = ATProtocolDate(date: Date(timeIntervalSince1970: timestamp))
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:headpeek\(authorSuffix)"),
      handle: try Handle(handleString: "\(authorSuffix).test"),
      displayName: authorSuffix.capitalized,
      pronouns: nil,
      avatar: avatarURL.map { URI(uriString: $0) },
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let record = AppBskyFeedPost(
      text: "post \(id)",
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: date
    )
    let post = AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:headpeek\(authorSuffix)/app.bsky.feed.post/\(id)"),
      cid: CIDString(CID.fromDAGCBOR(Data("headpeek-\(id)".utf8))),
      author: author,
      record: .record(record),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: nil,
      indexedAt: date,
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

  private static func makeCachedPost(
    id: String,
    authorSuffix: String,
    timestamp: TimeInterval
  ) throws -> CachedFeedViewPost {
    let feedPost = try makeFeedViewPost(
      id: id,
      authorSuffix: authorSuffix,
      avatarURL: nil,
      timestamp: timestamp
    )
    return try #require(CachedFeedViewPost(from: feedPost, feedType: "timeline"))
  }
}
#endif
