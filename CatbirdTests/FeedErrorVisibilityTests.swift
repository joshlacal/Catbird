import Foundation
import Testing
@testable import Catbird
#if os(iOS)
import Petrel
import SwiftUI
import UIKit
#endif

@Suite("FeedErrorHandler visibility context")
struct FeedErrorHandlerVisibilityTests {
  @Test(
    "Network timeout and dropped connection errors are visible in foreground and silent in background",
    arguments: [
      NSURLErrorTimedOut,
      NSURLErrorNetworkConnectionLost,
    ]
  )
  func timeoutVisibilityRespectsBackgroundContext(code: Int) {
    let error = NSError(domain: NSURLErrorDomain, code: code)
    #expect(FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: false))
    #expect(error.shouldShowToUser(isBackgroundOperation: false))
    #expect(error.shouldShowToUser)
    #expect(!FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: true))
    #expect(!error.shouldShowToUser(isBackgroundOperation: true))
  }

  @Test("URLError timeout and lost connection cases respect background context", arguments: [
    URLError.Code.timedOut,
    URLError.Code.networkConnectionLost,
  ])
  func urlErrorTimeoutVisibilityRespectsBackgroundContext(code: URLError.Code) {
    let error = URLError(code)
    #expect(FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: false))
    #expect(!FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: true))
  }

  @Test("Cancellation errors stay silent in both foreground and background contexts")
  func cancellationErrorsStaySilentInAllContexts() {
    let errors: [Error] = [
      CancellationError(),
      URLError(.cancelled),
      NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled),
    ]
    for error in errors {
      #expect(FeedErrorHandler.isCancellationError(error))
      #expect(!FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: false))
      #expect(!FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: true))
      #expect(!error.shouldShowToUser)
    }
  }

  @Test("Non-timeout failures remain visible in both foreground and background contexts")
  func nonTimeoutErrorsRemainVisible() {
    let error = NSError(domain: "FeedErrorVisibilityTests", code: 503)
    #expect(FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: false))
    #expect(FeedErrorHandler.shouldShowErrorToUser(error, isBackgroundOperation: true))
  }
}

#if os(iOS)
@Suite("FeedModel and FeedStateManager error visibility", .serialized)
@MainActor
struct FeedModelErrorVisibilityTests {
  @Test(
    "Foreground refresh on a non-empty feed surfaces timeout and lost connection errors",
    arguments: [URLError.Code.timedOut, URLError.Code.networkConnectionLost]
  )
  func foregroundRefreshSurfacesTimeoutsOnNonEmptyFeed(code: URLError.Code) async throws {
    let fetcher = ScriptedFetcher(outcomes: [.failure(URLError(code))])
    let (appState, model) = await makeModel(fetcher: fetcher)
    defer { appState.cleanup() }

    let existing = try Self.makeCachedPosts(prefix: "existing", count: 3)
    model.posts = existing

    await model.loadFeed(fetch: .timeline, forceRefresh: true, strategy: .fullRefresh)

    #expect((model.error as? URLError)?.code == code)
    #expect(model.posts.map(\.id) == existing.map(\.id))
  }

  @Test(
    "Background refresh on a non-empty feed suppresses timeout and lost connection errors",
    arguments: [URLError.Code.timedOut, URLError.Code.networkConnectionLost]
  )
  func backgroundRefreshSuppressesTimeoutsOnNonEmptyFeed(code: URLError.Code) async throws {
    let fetcher = ScriptedFetcher(outcomes: [.failure(URLError(code))])
    let (appState, model) = await makeModel(fetcher: fetcher)
    defer { appState.cleanup() }

    let existing = try Self.makeCachedPosts(prefix: "existing", count: 3)
    model.posts = existing
    let stateManager = FeedStateManager(
      appState: appState,
      feedModel: model,
      feedType: .timeline,
      initialScenePhase: .active
    )
    defer { stateManager.cleanup() }

    await stateManager.backgroundRefresh()

    #expect(model.error == nil)
    #expect(stateManager.loadingState == .idle)
    #expect(stateManager.errorMessage == nil)
    #expect(stateManager.posts.map(\.id) == existing.map(\.id))
  }

  @Test("Background refresh on an empty feed still exposes initial-load timeout errors")
  func backgroundRefreshOnEmptyFeedExposesInitialLoadTimeout() async {
    let fetcher = ScriptedFetcher(outcomes: [.failure(URLError(.timedOut))])
    let (appState, model) = await makeModel(fetcher: fetcher)
    defer { appState.cleanup() }

    await model.loadFeed(fetch: .timeline, forceRefresh: false, strategy: .backgroundRefresh)

    #expect((model.error as? URLError)?.code == .timedOut)
  }

  @Test(
    "Pagination timeout sets loadMoreError and paginationError, then clears cleanly on retry",
    arguments: [URLError.Code.timedOut, URLError.Code.networkConnectionLost]
  )
  func paginationTimeoutSurfacesErrorAndRecoversOnRetry(code: URLError.Code) async throws {
    let page2 = try Self.makeFeedViewPosts(prefix: "page2", count: 2)
    let fetcher = ScriptedFetcher(outcomes: [
      .failure(URLError(code)),
      .success((page2, "cursor-3")),
    ])
    let (appState, model) = await makeModel(fetcher: fetcher)
    defer { appState.cleanup() }

    let page1 = try Self.makeCachedPosts(prefix: "page1", count: 2)
    await model.restorePersistedPosts(page1, cursor: "cursor-2")
    let stateManager = FeedStateManager(
      appState: appState,
      feedModel: model,
      feedType: .timeline,
      initialScenePhase: .active
    )
    defer { stateManager.cleanup() }

    await stateManager.loadMore()

    #expect((model.error as? URLError)?.code == code)
    #expect((model.loadMoreError as? URLError)?.code == code)
    #expect((stateManager.paginationError as? URLError)?.code == code)
    #expect(!stateManager.hasReachedEnd)
    #expect(stateManager.loadingState == .idle)
    #expect(stateManager.posts.map(\.id) == page1.map(\.id))

    await stateManager.loadMore()

    #expect(model.loadMoreError == nil)
    #expect(stateManager.paginationError == nil)
    #expect(stateManager.posts.count == page1.count + page2.count)
  }

  @Test("Pagination cancellation stays silent")
  func paginationCancellationStaysSilent() async throws {
    let fetcher = ScriptedFetcher(outcomes: [.failure(URLError(.cancelled))])
    let (appState, model) = await makeModel(fetcher: fetcher)
    defer { appState.cleanup() }

    let page1 = try Self.makeCachedPosts(prefix: "page1", count: 2)
    await model.restorePersistedPosts(page1, cursor: "cursor-2")

    await model.loadMore()

    #expect(model.error == nil)
    #expect(model.loadMoreError == nil)
  }

  @Test("Cursorless restored rows fallback populates loadMoreError on timeout and clears on retry")
  func restoredRowsLackCursorFallbackSurfacesTimeoutAndRecovers() async throws {
    let refreshedHead = try Self.makeFeedViewPosts(prefix: "fresh", count: 2)
    let fetcher = ScriptedFetcher(outcomes: [
      .failure(URLError(.timedOut)),
      .success((refreshedHead, "fresh-cursor")),
    ])
    let (appState, model) = await makeModel(fetcher: fetcher)
    defer { appState.cleanup() }

    let restored = try Self.makeCachedPosts(prefix: "restored", count: 2)
    await model.restorePersistedPosts(restored, cursor: nil)
    #expect(model.restoredRowsLackCursor)

    let stateManager = FeedStateManager(
      appState: appState,
      feedModel: model,
      feedType: .timeline,
      initialScenePhase: .active
    )
    defer { stateManager.cleanup() }

    await stateManager.loadMore()

    #expect((model.error as? URLError)?.code == .timedOut)
    #expect((model.loadMoreError as? URLError)?.code == .timedOut)
    #expect((stateManager.paginationError as? URLError)?.code == .timedOut)
    #expect(stateManager.posts.map(\.id) == restored.map(\.id))

    await stateManager.loadMore()

    #expect(model.error == nil)
    #expect(model.loadMoreError == nil)
    #expect(stateManager.paginationError == nil)
    #expect(!model.restoredRowsLackCursor)
    #expect(model.cursor == "fresh-cursor")
  }

  // MARK: - Helpers

  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  private actor ScriptedFetcher {
    private var outcomes: [Result<([AppBskyFeedDefs.FeedViewPost], String?), Error>]

    init(outcomes: [Result<([AppBskyFeedDefs.FeedViewPost], String?), Error>]) {
      self.outcomes = outcomes
    }

    func next() throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
      guard !outcomes.isEmpty else {
        throw URLError(.timedOut)
      }
      return try outcomes.removeFirst().get()
    }
  }

  private func makeModel(fetcher: ScriptedFetcher) async -> (AppState, FeedModel) {
    let client = await ATProtoClient(baseURL: URL(string: "https://feed-error-visibility.invalid")!)
    let appState = AppState(
      userDID: "did:plc:feederrorvisibility",
      client: client,
      regulatoryChecker: NoAgePrompt()
    )
    let manager = FeedManager(
      client: nil,
      fetchType: .timeline,
        fetchOverride: { _, _, _ in
          let (posts, cursor) = try await fetcher.next()
          return FeedManager.Page(posts: posts, cursor: cursor)
      }
    )
    let model = FeedModel(feedManager: manager, appState: appState)
    return (appState, model)
  }

  private static func makeFeedViewPosts(
    prefix: String,
    count: Int
  ) throws -> [AppBskyFeedDefs.FeedViewPost] {
    try (0..<count).map { index in
      let timestamp = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000 - Double(index)))
      let author = AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:errorvisibilityauthor"),
        handle: try Handle(handleString: "error-visibility.test"),
        displayName: "Error visibility fixture",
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
      let record = AppBskyFeedPost(
        text: "\(prefix) post \(index)",
        entities: nil,
        facets: nil,
        reply: nil,
        embed: nil,
        langs: nil,
        labels: nil,
        tags: nil,
        createdAt: timestamp
      )
      let post = AppBskyFeedDefs.PostView(
        uri: try ATProtocolURI(uriString: "at://did:plc:errorvisibilityauthor/app.bsky.feed.post/\(prefix)\(index)"),
        cid: CIDString(CID.fromDAGCBOR(Data("\(prefix)-\(index)".utf8))),
        author: author,
        record: .record(record),
        embed: nil,
        bookmarkCount: nil,
        replyCount: 0,
        repostCount: 0,
        likeCount: 0,
        quoteCount: nil,
        indexedAt: timestamp,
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
  }

  private static func makeCachedPosts(
    prefix: String,
    count: Int
  ) throws -> [CachedFeedViewPost] {
    try makeFeedViewPosts(prefix: prefix, count: count).map { feedPost in
      try #require(CachedFeedViewPost(from: feedPost, feedType: "timeline"))
    }
  }
}
#endif
