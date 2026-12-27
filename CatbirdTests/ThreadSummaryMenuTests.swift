#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Thread actions in the post menu")
  struct ThreadSummaryMenuTests {
    private func post(replyCount: Int?, replyingTo root: AppBskyFeedDefs.PostView? = nil) throws
      -> AppBskyFeedDefs.PostView
    {
      let fixture = try FeedRowTestPosts.cachedPost().feedViewPost.post
      let reply = root.map {
        let reference = ComAtprotoRepoStrongRef(uri: $0.uri, cid: $0.cid)
        return AppBskyFeedPost.ReplyRef(root: reference, parent: reference)
      }
      let record = AppBskyFeedPost(text: "A post", reply: reply, createdAt: fixture.indexedAt)
      return AppBskyFeedDefs.PostView(
        uri: fixture.uri, cid: fixture.cid, author: fixture.author, record: .record(record),
        replyCount: replyCount, indexedAt: fixture.indexedAt
      )
    }

    @Test("Opening a standalone post keeps Ask Catbird but omits the thread action when replies are zero or unknown")
    func standalonePost() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: "did:plc:viewer", client: client)
      for count in [0, nil] as [Int?] {
        let anchor = try post(replyCount: count)
        let menu = PostContextMenuViewModel(
          appState: state, post: anchor, allowsThreadSummary: true, rootPostURI: anchor.uri)
        #expect(!menu.allowsThreadSummary)
        let context = PostOptionsMenuContext(
          postState: PostState(postBox: EquatableBox(anchor), currentUserDid: state.userDID),
          contextMenuViewModel: menu, viewModel: PostViewModel(post: anchor, appState: state),
          appState: state, feedInteractionTarget: nil, visibilityContext: .public)
        let titles = PostOptionsMenuBuilder.elements(post: anchor, context: context)
          .compactMap { $0 as? UIMenu }
          .flatMap { $0.children.map(\.title) }
        #expect(!titles.contains(String(localized: "Ask Catbird About Thread")))
        #expect(titles.contains(String(localized: "Ask Catbird")) == CopilotAvailability.isAvailable)
      }
    }

    @Test("Editing a standalone post preserves eligibility when its first reply arrives")
    func editedPost() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: "did:plc:viewer", client: client)
      let menu = PostContextMenuViewModel(appState: state, post: try post(replyCount: 0), allowsThreadSummary: true)
      #expect(!menu.allowsThreadSummary)
      for count in [0, 1] {
        menu.configure(
          appState: state, post: try post(replyCount: count), allowsThreadSummary: menu.threadSummaryRequested,
          visibilityContext: menu.visibilityContext)
        #expect(menu.allowsThreadSummary == (count > 0))
      }
    }

    @Test("Reusing a menu reevaluates the post, visibility and caller preference")
    func reconfiguration() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: "did:plc:viewer", client: client)
      let thread = try post(replyCount: 1)
      let menu = PostContextMenuViewModel(appState: state, post: thread, allowsThreadSummary: true)
      #expect(menu.allowsThreadSummary)
      menu.configure(appState: state, post: try post(replyCount: 0), allowsThreadSummary: true)
      #expect(!menu.allowsThreadSummary)
      let root = try FeedRowTestPosts.cachedPost(postKey: "root").feedViewPost.post
      let leaf = try post(replyCount: 0, replyingTo: root)
      menu.configure(appState: state, post: leaf, allowsThreadSummary: true)
      #expect(menu.allowsThreadSummary)
      menu.configure(appState: state, post: leaf, allowsThreadSummary: false)
      #expect(!menu.allowsThreadSummary)
      menu.configure(
        appState: state, post: thread, allowsThreadSummary: true, visibilityContext: .circle(CircleTestFixtures.family))
      #expect(!menu.allowsThreadSummary)
      menu.configure(appState: state, post: try post(replyCount: nil, replyingTo: thread), allowsThreadSummary: true)
      #expect(!menu.allowsThreadSummary)
    }
  }
#endif
