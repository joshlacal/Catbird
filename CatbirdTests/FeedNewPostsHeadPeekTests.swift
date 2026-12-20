#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("Feed new posts head peek")
@MainActor
struct FeedNewPostsHeadPeekTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  @Test("Head peek diffs newer posts and deduplicates up to 3 unique author avatars without mutating posts")
  func headPeekDiffAndAvatarDeduplication() async throws {
    let baseTime: TimeInterval = 1_700_000_000
    let existing = try [
      Self.makeCachedPost(id: "old0", authorDID: "did:plc:old0", avatar: "https://cdn.example/old0.jpg", timestamp: baseTime),
      Self.makeCachedPost(id: "old1", authorDID: "did:plc:old1", avatar: "https://cdn.example/old1.jpg", timestamp: baseTime - 60),
    ]

    let peeked = try [
      Self.makeFeedViewPost(id: "new4", authorDID: "did:plc:alice", avatar: "https://cdn.example/alice.jpg", timestamp: baseTime + 240),
      Self.makeFeedViewPost(id: "new3", authorDID: "did:plc:alice", avatar: "https://cdn.example/alice.jpg", timestamp: baseTime + 180),
      Self.makeFeedViewPost(id: "new2", authorDID: "did:plc:noavatar", avatar: nil, timestamp: baseTime + 150),
      Self.makeFeedViewPost(id: "new1", authorDID: "did:plc:bob", avatar: "https://cdn.example/bob.jpg", timestamp: baseTime + 120),
      Self.makeFeedViewPost(id: "new0", authorDID: "did:plc:carol", avatar: "https://cdn.example/carol.jpg", timestamp: baseTime + 60),
      Self.makeFeedViewPost(id: "newExtra", authorDID: "did:plc:dave", avatar: "https://cdn.example/dave.jpg", timestamp: baseTime + 30),
      Self.makeFeedViewPost(id: "old0", authorDID: "did:plc:old0", avatar: "https://cdn.example/old0.jpg", timestamp: baseTime),
    ]

    let (appState, model, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    model.posts = existing
    #expect(manager.posts.map(\.id) == existing.map(\.id))

    manager.updateScrollPosition(distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts + 40)
    manager.headPeekProvider = { _, _ in peeked }

    await manager.performHeadPeekIfEligible(now: Date(timeIntervalSince1970: baseTime + 300))

    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 6)
    #expect(manager.newPostsAuthorAvatars == [
      "https://cdn.example/alice.jpg",
      "https://cdn.example/bob.jpg",
      "https://cdn.example/carol.jpg",
    ])
    // Live feed posts must never be mutated by a background head peek.
    #expect(manager.posts.map(\.id) == existing.map(\.id))
  }

  @Test("Dismissal cooldown suppresses identical batch but allows newer posts or post-cooldown alerts")
  func dismissalCooldownBehavior() async throws {
    let baseTime: TimeInterval = 1_700_000_000
    let existing = try [
      Self.makeCachedPost(id: "old0", authorDID: "did:plc:old0", avatar: nil, timestamp: baseTime),
    ]
    let firstBatch = try [
      Self.makeFeedViewPost(id: "new1", authorDID: "did:plc:alice", avatar: "https://cdn.example/alice.jpg", timestamp: baseTime + 60),
    ]
    let newerBatch = try [
      Self.makeFeedViewPost(id: "new2", authorDID: "did:plc:bob", avatar: "https://cdn.example/bob.jpg", timestamp: baseTime + 120),
      Self.makeFeedViewPost(id: "new1", authorDID: "did:plc:alice", avatar: "https://cdn.example/alice.jpg", timestamp: baseTime + 60),
    ]

    let (appState, model, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    model.posts = existing
    manager.newPostsCooldownInterval = 10
    manager.updateScrollPosition(distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts + 20)
    manager.headPeekProvider = { _, _ in firstBatch }

    let t0 = Date(timeIntervalSince1970: baseTime + 100)
    await manager.performHeadPeekIfEligible(now: t0)
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 1)

    // Explicit dismissal starts cooldown.
    manager.dismissNewPostsIndicator(now: t0)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)

    // Same top post within cooldown is suppressed.
    await manager.performHeadPeekIfEligible(now: t0.addingTimeInterval(5))
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)

    // Newer top post overrides cooldown immediately.
    manager.headPeekProvider = { _, _ in newerBatch }
    await manager.performHeadPeekIfEligible(now: t0.addingTimeInterval(6))
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 2)

    // Dismissing again and waiting past cooldown allows re-display.
    manager.dismissNewPostsIndicator(now: t0.addingTimeInterval(6))
    #expect(!manager.hasNewPosts)
    await manager.performHeadPeekIfEligible(now: t0.addingTimeInterval(20))
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 2)
  }

  @Test("Scrolling near top auto-dismisses the indicator and resets count")
  func scrollNearTopDismissesIndicator() async throws {
    let baseTime: TimeInterval = 1_700_000_000
    let existing = try [
      Self.makeCachedPost(id: "old0", authorDID: "did:plc:old0", avatar: nil, timestamp: baseTime),
    ]
    let fresh = try [
      Self.makeFeedViewPost(id: "new1", authorDID: "did:plc:alice", avatar: "https://cdn.example/alice.jpg", timestamp: baseTime + 60),
    ]

    let (appState, model, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    model.posts = existing
    manager.headPeekProvider = { _, _ in fresh }

    // At the top, head peek does not run.
    manager.updateScrollPosition(distanceFromTop: 0)
    await manager.performHeadPeekIfEligible()
    #expect(!manager.hasNewPosts)

    // Scrolled away from top, head peek detects the new post.
    manager.updateScrollPosition(distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts + 10)
    await manager.performHeadPeekIfEligible()
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 1)

    // Scrolling back near the top dismisses and resets state.
    manager.updateScrollPosition(distanceFromTop: FeedStateManager.scrollDismissNewPostsThreshold)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)
    #expect(manager.newPostsAuthorAvatars.isEmpty)
  }

  @Test("Backgrounding, deactivating, or switching to a non-chronological feed cancels polling and clears stale counts")
  func cancellationOnBackgroundAndFeedSwitch() async throws {
    let baseTime: TimeInterval = 1_700_000_000
    let existing = try [
      Self.makeCachedPost(id: "old0", authorDID: "did:plc:old0", avatar: nil, timestamp: baseTime),
    ]
    let fresh = try [
      Self.makeFeedViewPost(id: "new1", authorDID: "did:plc:alice", avatar: "https://cdn.example/alice.jpg", timestamp: baseTime + 60),
    ]

    let (appState, model, manager) = await Self.makeManager(feedType: .timeline)
    defer {
      manager.cleanup()
      appState.cleanup()
    }

    model.posts = existing
    manager.updateScrollPosition(distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts + 25)
    manager.headPeekProvider = { _, _ in fresh }
    #expect(manager.isHeadPeekMonitoringActive)

    await manager.performHeadPeekIfEligible()
    #expect(manager.hasNewPosts)
    #expect(manager.newPostsCount == 1)

    // Backgrounding cancels polling and clears stale counts.
    _ = await manager.handleScenePhaseTransition(.background)
    #expect(!manager.isHeadPeekMonitoringActive)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)

    // Returning to active restarts monitoring for active chronological feeds.
    _ = await manager.handleScenePhaseTransition(.active)
    #expect(manager.isHeadPeekMonitoringActive)

    await manager.performHeadPeekIfEligible()
    #expect(manager.hasNewPosts)

    // Deactivating the feed (switching tabs/feeds) cancels polling and clears stale counts.
    manager.setAutomaticRefreshEligible(false)
    #expect(!manager.isHeadPeekMonitoringActive)
    #expect(!manager.hasNewPosts)
    #expect(manager.newPostsCount == 0)

    // Non-chronological custom feed never starts head peek monitoring.
    let customURI = try ATProtocolURI(uriString: "at://did:plc:feedgen/app.bsky.feed.generator/discover")
    let (customAppState, customModel, customManager) = await Self.makeManager(feedType: .feed(customURI))
    defer {
      customManager.cleanup()
      customAppState.cleanup()
    }
    customModel.posts = existing
    customManager.updateScrollPosition(distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts + 25)
    customManager.headPeekProvider = { _, _ in fresh }
    #expect(!customManager.isHeadPeekMonitoringActive)
    await customManager.performHeadPeekIfEligible()
    #expect(!customManager.hasNewPosts)
  }

  // MARK: - Fixtures

  private static func makeManager(
    feedType: FetchType
  ) async -> (AppState, FeedModel, FeedStateManager) {
    let client = await ATProtoClient(baseURL: URL(string: "https://feed-head-peek.invalid")!)
    let appState = AppState(
      userDID: "did:plc:feedheadpeekfixture",
      client: client,
      regulatoryChecker: NoAgePrompt()
    )
    let model = FeedModel(
      feedManager: FeedManager(client: nil, fetchType: feedType),
      appState: appState
    )
    let manager = FeedStateManager(appState: appState, feedModel: model, feedType: feedType)
    return (appState, model, manager)
  }

  private static func makeFeedViewPost(
    id: String,
    authorDID: String,
    avatar: String?,
    timestamp: TimeInterval
  ) throws -> AppBskyFeedDefs.FeedViewPost {
    let date = ATProtocolDate(date: Date(timeIntervalSince1970: timestamp))
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: authorDID),
      handle: try Handle(handleString: "\(id).test"),
      displayName: "Author \(id)",
      pronouns: nil,
      avatar: avatar.map { URI(uriString: $0) },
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
      uri: try ATProtocolURI(uriString: "at://\(authorDID)/app.bsky.feed.post/\(id)"),
      cid: CIDString(CID.fromDAGCBOR(Data("peek-\(id)".utf8))),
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
    authorDID: String,
    avatar: String?,
    timestamp: TimeInterval
  ) throws -> CachedFeedViewPost {
    let feedPost = try makeFeedViewPost(id: id, authorDID: authorDID, avatar: avatar, timestamp: timestamp)
    return try #require(CachedFeedViewPost(from: feedPost, feedType: "timeline"))
  }
}
#endif
