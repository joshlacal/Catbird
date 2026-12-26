#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Native feed row width", .serialized)
  struct NativeFeedRowWidthTests {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    /// On iPad the feed gets narrower whenever something opens beside it, and wider again when that closes.
    @Test("Visible rows fit the feed at once whenever its width changes, also at a width they had before")
    func widthChangesRelayOutVisibleRowsEveryTime() async throws {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://nativerowwidth.invalid")))
      let appState = AppState(userDID: "did:plc:nativerowwidth", client: client, regulatoryChecker: NoAgePrompt())
      defer { appState.cleanup() }
      let post = try FeedRowTestPosts.cachedPost(postKey: "width")
      let host = try NativeFeedRowControllerHost(appState: appState, posts: [post], width: 834)
      defer { host.tearDown() }
      host.controller.traitOverrides.horizontalSizeClass = .regular
      await host.controller.performUpdate()
      try await host.waitForPostCell(NativeFeedPostCell.self)

      for width: CGFloat in [417, 834, 417, 834] {
        host.controller.view.frame.size.width = width
        host.window.layoutIfNeeded()
        host.controller.collectionView.layoutIfNeeded()
        let cell = try #require(
          host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? NativeFeedPostCell)
        cell.layoutIfNeeded()
        #expect(cell.bounds.width == width)
        #expect(cell.dividerForTesting.frame.width == width)
        // Lets the update that a new width asks for finish, as it has long before someone opens the next post.
        try await Task.sleep(for: .milliseconds(100))
        try await PostListTestSupport.waitUntil(window: host.window, timeout: .seconds(15)) {
          !host.controller.nativeRowsForTesting.hasPendingReconfigure
        }
      }
    }
  }
#endif
