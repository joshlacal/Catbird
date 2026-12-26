import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Post edit propagation", .serialized)
@MainActor
struct PostEditPropagationTests {
  private static let authorDID = "did:plc:editauthor"
  private static let otherDID = "did:plc:otheruser"

  private final class EditSubscriber: StateInvalidationSubscriber {
    var receivedPosts: [AppBskyFeedDefs.PostView] = []

    func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
      if case .postEdited = event { return true }
      return false
    }

    func handleStateInvalidation(_ event: StateInvalidationEvent) async {
      if case .postEdited(let post) = event {
        receivedPosts.append(post)
      }
    }
  }

  private static func makePost(
    did: String = authorDID,
    rkey: String,
    text: String,
    cidSeed: String,
    editedAt: Date? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: did),
      handle: try Handle(handleString: "author.bsky.social"),
      displayName: "Author",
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
      text: text,
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_750_000_000))
    )
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(CID.fromDAGCBOR(Data(cidSeed.utf8))),
      author: author,
      record: .record(record),
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_750_000_100)),
      editedAt: editedAt.map { ATProtocolDate(date: $0) }
    )
  }

  private static func makeThreadItem(
    post: AppBskyFeedDefs.PostView,
    depth: Int
  ) -> AppBskyUnspeccedGetPostThreadV2.ThreadItem {
    let itemPost = AppBskyUnspeccedDefs.ThreadItemPost(
      post: post,
      moreParents: false,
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

  private static func makeOtherThreadItem(
    post: AppBskyFeedDefs.PostView,
    depth: Int
  ) -> AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem {
    let itemPost = AppBskyUnspeccedDefs.ThreadItemPost(
      post: post,
      moreParents: false,
      moreReplies: 0,
      opThread: false,
      opThreadPostIndex: nil,
      opThreadPostCount: nil,
      hiddenByThreadgate: false,
      mutedByViewer: false
    )
    return AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem(
      uri: post.uri,
      depth: depth,
      value: .appBskyUnspeccedDefsThreadItemPost(itemPost)
    )
  }

  // MARK: - StateInvalidationBus throttling

  @Test("Different post URIs edited within 500 ms are both delivered without cross-URI throttling")
  func busDeliversDistinctURIsWithoutCrossThrottling() async throws {
    let bus = StateInvalidationBus()
    let subscriber = EditSubscriber()
    bus.subscribe(subscriber)

    let firstEdited = try Self.makePost(
      rkey: "post-a", text: "Edited A", cidSeed: "cid-a2", editedAt: Date()
    )
    let secondEdited = try Self.makePost(
      rkey: "post-b", text: "Edited B", cidSeed: "cid-b2", editedAt: Date()
    )

    bus.notifyPostEdited(firstEdited)
    bus.notifyPostEdited(secondEdited)
    // Duplicate notification for the same URI within 500 ms is throttled.
    bus.notifyPostEdited(firstEdited)

    try? await Task.sleep(for: .milliseconds(50))

    #expect(subscriber.receivedPosts.count == 2)
    #expect(subscriber.receivedPosts.map(\.uri) == [firstEdited.uri, secondEdited.uri])
  }

  // MARK: - Shared PostEditPatcher

  @Test("PostEditPatcher replaces matching PostView across FeedViewPost top-level, reply parent, and reply root")
  func patcherUpdatesFeedViewPostAndReplyRef() throws {
    let rootV1 = try Self.makePost(rkey: "root", text: "Root v1", cidSeed: "root-v1")
    let rootV2 = try Self.makePost(
      rkey: "root", text: "Root v2", cidSeed: "root-v2", editedAt: Date()
    )
    let parentV1 = try Self.makePost(rkey: "parent", text: "Parent v1", cidSeed: "parent-v1")
    let parentV2 = try Self.makePost(
      rkey: "parent", text: "Parent v2", cidSeed: "parent-v2", editedAt: Date()
    )
    let replyPost = try Self.makePost(did: Self.otherDID, rkey: "reply", text: "Reply", cidSeed: "reply-v1")

    let entry = AppBskyFeedDefs.FeedViewPost(
      post: replyPost,
      reply: AppBskyFeedDefs.ReplyRef(
        root: .appBskyFeedDefsPostView(rootV1),
        parent: .appBskyFeedDefsPostView(parentV1),
        grandparentAuthor: nil
      ),
      reason: nil,
      feedContext: "ctx-1",
      reqId: "req-1"
    )

    let sameCIDResult = PostEditPatcher.patch(entry, with: rootV1)
    #expect(!sameCIDResult.changed)

    let rootPatched = PostEditPatcher.patch(entry, with: rootV2)
    #expect(rootPatched.changed)
    #expect(rootPatched.value.feedContext == "ctx-1")
    #expect(rootPatched.value.reqId == "req-1")
    if case .appBskyFeedDefsPostView(let patchedRoot) = rootPatched.value.reply?.root {
      #expect(patchedRoot.cid == rootV2.cid)
      #expect(patchedRoot.editedAt != nil)
    } else {
      Issue.record("Expected patched reply root PostView")
    }

    let parentPatched = PostEditPatcher.patch(rootPatched.value, with: parentV2)
    #expect(parentPatched.changed)
    if case .appBskyFeedDefsPostView(let patchedParent) = parentPatched.value.reply?.parent {
      #expect(patchedParent.cid == parentV2.cid)
      #expect(patchedParent.editedAt != nil)
    } else {
      Issue.record("Expected patched reply parent PostView")
    }
  }

  // MARK: - FeedModel

  @Test("FeedModel patches top-level and nested reply parent/root posts on .postEdited and rejects foreign DIDs")
  func feedModelPatchesTopLevelAndReplyEntries() async throws {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.authorDID, client: client)
    defer { appState.cleanup() }

    let feedModel = FeedModel(
      feedManager: FeedManager(client: nil, fetchType: .timeline),
      appState: appState
    )

    let editedOriginal = try Self.makePost(rkey: "shared", text: "Before edit", cidSeed: "shared-v1")
    let editedUpdated = try Self.makePost(
      rkey: "shared", text: "After edit", cidSeed: "shared-v2", editedAt: Date()
    )
    let childReply = try Self.makePost(did: Self.otherDID, rkey: "child", text: "Child reply", cidSeed: "child-v1")

    let topLevelEntry = AppBskyFeedDefs.FeedViewPost(
      post: editedOriginal, reply: nil, reason: nil, feedContext: "ctx-top", reqId: nil
    )
    let replyEntry = AppBskyFeedDefs.FeedViewPost(
      post: childReply,
      reply: AppBskyFeedDefs.ReplyRef(
        root: .appBskyFeedDefsPostView(editedOriginal),
        parent: .appBskyFeedDefsPostView(editedOriginal),
        grandparentAuthor: nil
      ),
      reason: nil,
      feedContext: "ctx-reply",
      reqId: nil
    )

    let cachedTop = try #require(
      CachedFeedViewPost(from: topLevelEntry, cursor: "c0", feedType: "timeline", feedOrder: 0)
    )
    let cachedReply = try #require(
      CachedFeedViewPost(from: replyEntry, cursor: "c1", feedType: "timeline", feedOrder: 1)
    )
    feedModel.posts = [cachedTop, cachedReply]

    // Foreign author edit must be ignored.
    let foreignEdit = try Self.makePost(
      did: Self.otherDID, rkey: "child", text: "Foreign edit", cidSeed: "child-v2", editedAt: Date()
    )
    await feedModel.handleStateInvalidation(.postEdited(foreignEdit))
    #expect(try feedModel.posts[1].feedViewPost.post.cid == childReply.cid)

    // Own author edit patches both top-level and nested reply root/parent in order.
    await feedModel.handleStateInvalidation(.postEdited(editedUpdated))

    #expect(feedModel.posts.count == 2)
    let patchedTop = try feedModel.posts[0].feedViewPost
    #expect(patchedTop.post.cid == editedUpdated.cid)
    #expect(patchedTop.post.editedAt != nil)
    #expect(patchedTop.feedContext == "ctx-top")
    #expect(feedModel.posts[0].feedOrder == 0)

    let patchedReply = try feedModel.posts[1].feedViewPost
    #expect(patchedReply.feedContext == "ctx-reply")
    #expect(feedModel.posts[1].feedOrder == 1)
    if case .appBskyFeedDefsPostView(let parent) = patchedReply.reply?.parent {
      #expect(parent.cid == editedUpdated.cid)
      #expect(parent.editedAt != nil)
    } else {
      Issue.record("Expected patched reply parent in FeedModel")
    }
    if case .appBskyFeedDefsPostView(let root) = patchedReply.reply?.root {
      #expect(root.cid == editedUpdated.cid)
      #expect(root.editedAt != nil)
    } else {
      Issue.record("Expected patched reply root in FeedModel")
    }
  }

  // MARK: - ProfileViewModel

  @Test("ProfileViewModel subscribes immediately and patches all collections in place on .postEdited")
  func profileViewModelPatchesAllCollectionsInPlace() async throws {
    let bus = StateInvalidationBus()
    let viewModel = ProfileViewModel(
      client: nil,
      userDID: Self.authorDID,
      currentUserDID: Self.authorDID,
      stateInvalidationBus: bus
    )

    let original = try Self.makePost(rkey: "prof-post", text: "Typo", cidSeed: "prof-v1")
    let updated = try Self.makePost(
      rkey: "prof-post", text: "Fixed typo", cidSeed: "prof-v2", editedAt: Date()
    )
    let otherPost = try Self.makePost(did: Self.otherDID, rkey: "other", text: "Other", cidSeed: "other-v1")

    let ownFeedEntry = AppBskyFeedDefs.FeedViewPost(
      post: original, reply: nil, reason: nil, feedContext: nil, reqId: nil
    )
    let replyFeedEntry = AppBskyFeedDefs.FeedViewPost(
      post: otherPost,
      reply: AppBskyFeedDefs.ReplyRef(
        root: .appBskyFeedDefsPostView(original),
        parent: .appBskyFeedDefsPostView(original),
        grandparentAuthor: nil
      ),
      reason: nil,
      feedContext: nil,
      reqId: nil
    )

    #if DEBUG
      viewModel.seedPostsForTesting(
        posts: [ownFeedEntry],
        replies: [replyFeedEntry],
        media: [ownFeedEntry],
        pinned: ownFeedEntry,
        likes: [ownFeedEntry],
        otherUserLikes: [original]
      )
    #endif

    // Deliver immediately after init (no 100ms deferred sleep needed).
    bus.notifyPostEdited(updated)
    try? await Task.sleep(for: .milliseconds(50))

    #expect(viewModel.boxedPosts.first?.value.post.cid == updated.cid)
    #expect(viewModel.boxedPosts.first?.value.post.editedAt != nil)
    #expect(viewModel.boxedPostsWithMedia.first?.value.post.cid == updated.cid)
    #expect(viewModel.pinnedPost?.value.post.cid == updated.cid)
    #expect(viewModel.displayPosts.first?.value.post.cid == updated.cid)
    #expect(viewModel.likes.first?.post.cid == updated.cid)
    #expect(viewModel.otherUserLikes.first?.cid == updated.cid)
    #expect(!PostEditPolicy.canEdit(updated))

    if case .appBskyFeedDefsPostView(let patchedReplyParent) = viewModel.boxedReplies.first?.value.reply?.parent {
      #expect(patchedReplyParent.cid == updated.cid)
    } else {
      Issue.record("Expected patched reply parent in ProfileViewModel.boxedReplies")
    }

    // Foreign author edits must be ignored.
    let foreignUpdated = try Self.makePost(
      did: Self.otherDID, rkey: "other", text: "Foreign", cidSeed: "other-v2", editedAt: Date()
    )
    #expect(!viewModel.applyPostEdit(foreignUpdated))
    #expect(viewModel.boxedReplies.first?.value.post.cid == otherPost.cid)
  }

  // MARK: - ThreadManager

  @Test("ThreadManager patches threadData, hiddenReplies, and prefill cache in place")
  func threadManagerPatchesThreadHiddenAndPrefill() async throws {
    ThreadManager.clearPrefillCache()
    defer { ThreadManager.clearPrefillCache() }

    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.authorDID, client: client)
    defer { appState.cleanup() }

    let manager = ThreadManager(appState: appState)
    let anchorV1 = try Self.makePost(rkey: "anchor", text: "Anchor v1", cidSeed: "anchor-v1")
    let anchorV2 = try Self.makePost(
      rkey: "anchor", text: "Anchor v2", cidSeed: "anchor-v2", editedAt: Date()
    )
    let parentV1 = try Self.makePost(rkey: "parent", text: "Parent v1", cidSeed: "parent-v1")
    let hiddenV1 = try Self.makePost(rkey: "hidden", text: "Hidden v1", cidSeed: "hidden-v1")
    let hiddenV2 = try Self.makePost(
      rkey: "hidden", text: "Hidden v2", cidSeed: "hidden-v2", editedAt: Date()
    )

    manager.threadData = AppBskyUnspeccedGetPostThreadV2.Output(
      thread: [
        Self.makeThreadItem(post: parentV1, depth: -1),
        Self.makeThreadItem(post: anchorV1, depth: 0)
      ],
      threadgate: nil,
      hasOtherReplies: true
    )
    manager.hiddenReplies = [Self.makeOtherThreadItem(post: hiddenV1, depth: 1)]
    ThreadManager.storePrefillPost(anchorV1, userDID: Self.authorDID)

    #expect(manager.applyPostEdit(anchorV2))
    #expect(manager.applyPostEdit(hiddenV2))

    if case .appBskyUnspeccedDefsThreadItemPost(let patchedAnchor) = manager.threadData?.thread[1].value {
      #expect(patchedAnchor.post.cid == anchorV2.cid)
      #expect(patchedAnchor.post.editedAt != nil)
    } else {
      Issue.record("Expected patched anchor in ThreadManager.threadData")
    }

    if case .appBskyUnspeccedDefsThreadItemPost(let patchedHidden) = manager.hiddenReplies.first?.value {
      #expect(patchedHidden.post.cid == hiddenV2.cid)
      #expect(patchedHidden.post.editedAt != nil)
    } else {
      Issue.record("Expected patched reply in ThreadManager.hiddenReplies")
    }

    let prefilled = ThreadManager.prefillPost(for: anchorV1.uri, userDID: Self.authorDID)
    #expect(prefilled?.cid == anchorV2.cid)
    #expect(prefilled?.editedAt != nil)

    // Cross-account edit must not patch this account's thread or prefill cache.
    let foreignPost = try Self.makePost(
      did: Self.otherDID, rkey: "foreign", text: "Foreign", cidSeed: "foreign-v1"
    )
    let foreignEdited = try Self.makePost(
      did: Self.otherDID, rkey: "foreign", text: "Foreign v2", cidSeed: "foreign-v2", editedAt: Date()
    )
    ThreadManager.storePrefillPost(foreignPost, userDID: Self.authorDID)
    #expect(!manager.applyPostEdit(foreignEdited))
    #expect(ThreadManager.prefillPost(for: foreignPost.uri, userDID: Self.authorDID)?.cid == foreignPost.cid)
  }
}
