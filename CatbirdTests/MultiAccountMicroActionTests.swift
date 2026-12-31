//
//  MultiAccountMicroActionTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import Testing

@testable import Catbird

// MARK: - Test Doubles

private actor MockCrossAccountEngagementExecutor: CrossAccountEngagementExecuting {
  struct RecordedCall: Equatable, Sendable {
    let accountDID: String
    let kind: CrossAccountPostActionKind
    let isCreate: Bool
  }

  private(set) var calls: [RecordedCall] = []
  private var nextCounter = 1
  private var remoteStates: [String: CrossAccountViewerEngagement] = [:]

  func fetchViewerEngagement(
    accountDID: String,
    postURI: ATProtocolURI
  ) async throws -> CrossAccountViewerEngagement {
    remoteStates[accountDID] ?? CrossAccountViewerEngagement()
  }

  func createEngagement(
    accountDID: String,
    kind: CrossAccountPostActionKind,
    subject: ComAtprotoRepoStrongRef
  ) async throws -> ATProtocolURI {
    calls.append(RecordedCall(accountDID: accountDID, kind: kind, isCreate: true))
    let rkey = "rkey\(nextCounter)"
    nextCounter += 1
    let collection = kind == .like ? "app.bsky.feed.like" : "app.bsky.feed.repost"
    let uri = try ATProtocolURI(uriString: "at://\(accountDID)/\(collection)/\(rkey)")
    var state = remoteStates[accountDID] ?? CrossAccountViewerEngagement()
    state.setRecordURI(uri, for: kind)
    remoteStates[accountDID] = state
    return uri
  }

  func deleteEngagement(
    accountDID: String,
    kind: CrossAccountPostActionKind,
    recordURI: ATProtocolURI
  ) async throws {
    calls.append(RecordedCall(accountDID: accountDID, kind: kind, isCreate: false))
    var state = remoteStates[accountDID] ?? CrossAccountViewerEngagement()
    state.setRecordURI(nil, for: kind)
    remoteStates[accountDID] = state
  }
}

private struct MockReplyPreflightFetcher: ReplyPermissionPreflightFetching {
  let statesByDID: [String: ReplyPermissionPreflightState]

  func evaluateReplyPermission(
    parentURI: ATProtocolURI,
    as accountDID: String,
    accountHandle: String
  ) async -> ReplyPermissionPreflightState {
    statesByDID[accountDID] ?? .allowed
  }
}

// MARK: - Suite

@Suite("Multi-Account Micro-Actions & Preflight")
struct MultiAccountMicroActionTests {
  @Test("Like and Repost as @alt writes via @alt session without touching @primary PostShadowManager")
  @MainActor
  func crossAccountLikeAndRepostStrictCacheIsolation() async throws {
    let primaryDID = "did:plc:primary111"
    let altDID = "did:plc:alt222"
    let post = try Self.makePost()
    let postURI = post.uri.uriString()

    let primaryShadow = PostShadowManager()
    let altShadow = PostShadowManager()
    let isolatedStore = IsolatedCrossAccountEngagementStore()
    let executor = MockCrossAccountEngagementExecutor()

    let coordinator = MultiAccountPostActionCoordinator(
      primaryAccountDID: primaryDID,
      primaryShadowManager: primaryShadow,
      isolatedStore: isolatedStore,
      executor: executor,
      secondaryShadowLookup: { did in did == altDID ? altShadow : nil }
    )
    let primaryAccount = CrossAccountActionAccount(
      did: primaryDID, handle: "primary.bsky.social", displayName: "Primary", avatarURL: nil, isPrimary: true
    )
    let altAccount = CrossAccountActionAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil, isPrimary: false
    )

    let likeOutcome = try await coordinator.toggle(.like, for: post, as: altAccount)
    #expect(likeOutcome.didCreate == true)
    #expect(primaryShadow.getShadow(forUri: postURI) == nil)
    #expect(primaryShadow.mergeShadow(post: post).viewer?.like == nil)
    #expect(primaryShadow.mergeShadow(post: post).likeCount == 5)
    #expect(await isolatedStore.engagement(for: altDID, postURI: postURI)?.likeURI == likeOutcome.newRecordURI)
    #expect(altShadow.getShadow(forUri: postURI)?.likeUri == likeOutcome.newRecordURI)

    let repostOutcome = try await coordinator.toggle(.repost, for: post, as: altAccount)
    #expect(repostOutcome.didCreate == true)
    #expect(primaryShadow.getShadow(forUri: postURI) == nil)
    #expect(primaryShadow.mergeShadow(post: post).viewer?.repost == nil)
    #expect(await isolatedStore.engagement(for: altDID, postURI: postURI)?.repostURI == repostOutcome.newRecordURI)

    try await coordinator.undo(likeOutcome, for: post)
    #expect(primaryShadow.getShadow(forUri: postURI) == nil)
    #expect(await isolatedStore.engagement(for: altDID, postURI: postURI)?.likeURI == nil)

    let primaryLikeOutcome = try await coordinator.toggle(.like, for: post, as: primaryAccount)
    #expect(primaryShadow.mergeShadow(post: post).viewer?.like == primaryLikeOutcome.newRecordURI)

    let recordedCalls = await executor.calls
    #expect(recordedCalls.map(\.accountDID) == [altDID, altDID, altDID, primaryDID])
    #expect(recordedCalls.map(\.isCreate) == [true, true, false, true])
  }

  @Test("Threadgate and block preflight disables reply for restricted @alt and re-enables for allowed account")
  @MainActor
  func inlineReplyAccountSwitchPreflightBlocksAndReenables() async throws {
    let primaryDID = "did:plc:primary111"
    let restrictedAltDID = "did:plc:restrictedalt"
    let allowedAltDID = "did:plc:allowedalt"

    let parentPost = try Self.makePost()
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://127.0.0.1")))
    let appState = AppState(userDID: primaryDID, client: client)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(parentPost: parentPost, appState: appState)
    viewModel.postText = "Draft reply that must not be lost"
    viewModel.outlineTags = ["atproto"]

    let restrictedDenial = ReplyPermissionDenial(
      kind: .threadgateRestricted,
      title: "Replies restricted",
      message:
        "Replies are restricted by threadgate to followed accounts. @restricted.bsky.social doesn’t match these rules."
    )
    viewModel.replyPreflightFetcher = MockReplyPreflightFetcher(
      statesByDID: [
        primaryDID: .allowed,
        restrictedAltDID: .blocked(restrictedDenial),
        allowedAltDID: .allowed
      ]
    )

    let restrictedAccount = ComposerPostingAccount(
      did: restrictedAltDID, handle: "restricted.bsky.social", displayName: "Restricted Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(restrictedAccount)
    await viewModel.replyPreflightTask?.value

    #expect(viewModel.postText == "Draft reply that must not be lost")
    #expect(viewModel.outlineTags == ["atproto"])
    #expect(viewModel.activePostingAccount.did == restrictedAltDID)
    #expect(viewModel.replyPermissionState == .blocked(restrictedDenial))
    #expect(viewModel.canSubmitPost == false)
    #expect(viewModel.submitValidationState.reason == .replyNotPermitted(restrictedDenial.message))

    let allowedAccount = ComposerPostingAccount(
      did: allowedAltDID, handle: "allowed.bsky.social", displayName: "Allowed Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(allowedAccount)
    await viewModel.replyPreflightTask?.value

    #expect(viewModel.postText == "Draft reply that must not be lost")
    #expect(viewModel.activePostingAccount.did == allowedAltDID)
    #expect(viewModel.replyPermissionState == .allowed)
    #expect(viewModel.canSubmitPost == true)
  }

  @Test("ReplyPermissionEvaluator blocks when author blocked viewer or threadgate disables replies")
  func replyPermissionEvaluatorBlocksAndNobodyGate() throws {
    let blockedViewer = AppBskyActorDefs.ViewerState(
      muted: nil, mutedByList: nil, blockedBy: true, blocking: nil, blockingByList: nil,
      following: nil, followedBy: nil, knownFollowers: nil, activitySubscription: nil
    )
    let blockedPost = try Self.makePost(authorViewer: blockedViewer)
    let blockedState = ReplyPermissionEvaluator.evaluate(
      parentPost: blockedPost, viewerDID: "did:plc:alt", viewerHandle: "alt.bsky.social"
    )
    #expect(blockedState.denial?.kind == .blockedByAuthor)

    let nobodyGateView = try Self.makeThreadgate(allow: [])
    let nobodyPost = try Self.makePost(threadgate: nobodyGateView)
    let nobodyState = ReplyPermissionEvaluator.evaluate(
      parentPost: nobodyPost, viewerDID: "did:plc:other", viewerHandle: "other.bsky.social"
    )
    #expect(nobodyState.denial?.kind == .threadgateRestricted)

    let selfReplyState = ReplyPermissionEvaluator.evaluate(
      parentPost: nobodyPost, viewerDID: "did:plc:author1", viewerHandle: "author.bsky.social"
    )
    #expect(selfReplyState == .allowed)
  }

  @Test("ReplyPermissionEvaluator evaluates FollowingRule threadgate per account")
  func replyPermissionEvaluatorFollowingRule() throws {
    let followingGateView = try Self.makeThreadgate(
      allow: [.appBskyFeedThreadgateFollowingRule(AppBskyFeedThreadgate.FollowingRule())]
    )
    let followedViewer = AppBskyActorDefs.ViewerState(
      muted: nil, mutedByList: nil, blockedBy: false, blocking: nil, blockingByList: nil,
      following: nil,
      followedBy: try ATProtocolURI(uriString: "at://did:plc:author1/app.bsky.graph.follow/abc"),
      knownFollowers: nil, activitySubscription: nil
    )
    let allowedPost = try Self.makePost(authorViewer: followedViewer, threadgate: followingGateView)
    #expect(
      ReplyPermissionEvaluator.evaluate(
        parentPost: allowedPost, viewerDID: "did:plc:friend", viewerHandle: "friend.bsky.social"
      ) == .allowed
    )

    let strangerPost = try Self.makePost(authorViewer: nil, threadgate: followingGateView)
    #expect(
      ReplyPermissionEvaluator.evaluate(
        parentPost: strangerPost, viewerDID: "did:plc:stranger", viewerHandle: "stranger.bsky.social"
      ).denial?.kind == .threadgateRestricted
    )
  }

  @Test("Logged-out public preview uses unauthenticated public.api.bsky.app and explains !no-unauthenticated")
  func loggedOutPublicPreviewIsolationAndExplanations() async throws {
    let service = LoggedOutPublicPreviewService()
    let publicClient = await service.isolatedPublicClient()
    let authMode = await publicClient.authMode
    #expect(authMode == .none)
    #expect(LoggedOutPublicPreviewService.publicAppViewBaseURL.absoluteString == "https://public.api.bsky.app")

    let post = try Self.makePost()
    let hidden = LoggedOutVisibilityClassifier.classifyPost(
      LoggedOutPostVisibilityInput(
        fetchedPost: post,
        unavailableReason: nil,
        sourceAuthorLabels: ["!no-unauthenticated"],
        sourcePostLabels: ["graphic-media"],
        threadgateSummary: "Replies are disabled for everyone on this thread.",
        authorHandle: "private.bsky.social"
      )
    )
    #expect(hidden.isVisible == false)
    #expect(hidden.explanations.contains { $0.kind == .noUnauthenticatedOptOut })
    #expect(hidden.explanations.contains { $0.kind == .moderationLabels(["graphic-media"]) })
    #expect(
      hidden.explanations.contains {
        $0.kind == .threadgateRestricted("Replies are disabled for everyone on this thread.")
      }
    )

    let publicResult = LoggedOutVisibilityClassifier.classifyPost(
      LoggedOutPostVisibilityInput(
        fetchedPost: post, unavailableReason: nil, sourceAuthorLabels: [],
        sourcePostLabels: [], threadgateSummary: nil, authorHandle: "public.bsky.social"
      )
    )
    #expect(publicResult.isVisible == true)
    #expect(publicResult.explanations.isEmpty)
  }
}

// MARK: - Isolated Engagement Store Eviction

extension MultiAccountMicroActionTests {
  @Test("IsolatedCrossAccountEngagementStore clears only the departed account and normalizes DIDs")
  func isolatedEngagementStoreClear() async throws {
    let store = IsolatedCrossAccountEngagementStore()
    let accountA = "did:plc:engage-clear-a"
    let accountB = "did:plc:engage-clear-b"
    let postURI = "at://did:plc:author1/app.bsky.feed.post/3kpost1"
    let likeURIA = try ATProtocolURI(uriString: "at://\(accountA)/app.bsky.feed.like/rkeyA")
    let likeURIB = try ATProtocolURI(uriString: "at://\(accountB)/app.bsky.feed.like/rkeyB")

    await store.setEngagement(
      CrossAccountViewerEngagement(likeURI: likeURIA, repostURI: nil),
      for: " \(accountA) ",
      postURI: postURI
    )
    await store.setEngagement(
      CrossAccountViewerEngagement(likeURI: likeURIB, repostURI: nil),
      for: accountB,
      postURI: postURI
    )

    #expect(await store.engagement(for: accountA, postURI: postURI)?.likeURI == likeURIA)
    await store.clear(accountDID: "\n\(accountA)\t")
    #expect(await store.engagement(for: accountA, postURI: postURI) == nil)
    #expect(await store.engagement(for: accountB, postURI: postURI)?.likeURI == likeURIB)

    await store.clear(accountDID: accountB)
    #expect(await store.engagement(for: accountB, postURI: postURI) == nil)
  }
}

// MARK: - Fixture Builders

extension MultiAccountMicroActionTests {
  fileprivate static func makeThreadgate(
    allow: [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion]
  ) throws -> AppBskyFeedDefs.ThreadgateView {
    let postURI = try ATProtocolURI(uriString: "at://did:plc:author1/app.bsky.feed.post/3kpost1")
    let record = AppBskyFeedThreadgate(
      post: postURI, allow: allow, createdAt: ATProtocolDate(date: Date()), hiddenReplies: nil
    )
    return AppBskyFeedDefs.ThreadgateView(
      uri: try ATProtocolURI(uriString: "at://did:plc:author1/app.bsky.feed.threadgate/3kpost1"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      record: .record(record),
      lists: nil
    )
  }

  fileprivate static func makePost(
    uri: String = "at://did:plc:author1/app.bsky.feed.post/3kpost1",
    authorDID: String = "did:plc:author1",
    authorHandle: String = "author.bsky.social",
    authorViewer: AppBskyActorDefs.ViewerState? = nil,
    threadgate: AppBskyFeedDefs.ThreadgateView? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: authorDID),
      handle: try Handle(handleString: authorHandle),
      displayName: "Author",
      pronouns: nil, avatar: nil, associated: nil, viewer: authorViewer,
      labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil
    )
    let feedPost = AppBskyFeedPost(
      text: "Hello from Bluesky", entities: nil, facets: nil, reply: nil,
      embed: nil, langs: nil, labels: nil, tags: nil, createdAt: ATProtocolDate(date: Date())
    )
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: uri),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      record: .record(feedPost),
      embed: nil, bookmarkCount: 0, replyCount: 0, repostCount: 2, likeCount: 5, quoteCount: 0,
      indexedAt: ATProtocolDate(date: Date()), viewer: nil, labels: nil, threadgate: threadgate, debug: nil
    )
  }
}
