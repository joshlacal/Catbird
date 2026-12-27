//
//  CircleFailClosedEncryptionTests.swift
//  CatbirdTests
//

import Foundation
import Petrel
import PetrelCatbird
import SwiftUI
import Testing

@testable import Catbird

@Suite("Circle fail-closed encryption checks", .serialized)
@MainActor
struct CircleFailClosedEncryptionTests {
  // MARK: - CirclePostOpener

  @Test("CirclePostOpener rejects plaintext feed items and thread nodes for encrypted Circles")
  func openerRejectsPlaintextInEncryptedCircle() async throws {
    let harness = OpenerHarness()
    try await harness.holdKeys([1])
    let encryptedCircle = CircleOpenFixtures.circle
    let forgedItem = makeFeedItem(circle: encryptedCircle, rkey: "forged1", text: "Forged plaintext")
    let forgedPostView = try #require(forgedItem.post.feedViewPost?.post)

    let feedOutcome = await harness.opener.open(forgedItem, circle: encryptedCircle)
    guard case .unverifiable(let feedURI) = feedOutcome else {
      Issue.record("Expected .unverifiable for plaintext feed item in encrypted Circle, got \(feedOutcome)")
      return
    }
    #expect(feedURI == forgedPostView.uri)

    let threadOutcome = await harness.opener.open(postView: forgedPostView, circle: encryptedCircle)
    guard case .unverifiable(let threadURI) = threadOutcome else {
      Issue.record("Expected .unverifiable for plaintext thread node in encrypted Circle, got \(threadOutcome)")
      return
    }
    #expect(threadURI == forgedPostView.uri)

    let plainCircle = CircleTestFixtures.family
    let plainItem = makeFeedItem(circle: plainCircle, rkey: "plain1", text: "Plaintext Circle post")
    let plainPostView = try #require(plainItem.post.feedViewPost?.post)
    #expect(await harness.opener.open(plainItem, circle: plainCircle).feedViewPost?.post.uri == plainPostView.uri)
    #expect(
      await harness.opener.open(postView: plainPostView, circle: plainCircle).feedViewPost?.post.uri
        == plainPostView.uri
    )
  }

  // MARK: - CircleFeedModel & Row Rendering

  @Test("CircleFeedModel marks forged plaintext items unverifiable with or without an opener")
  func feedModelMarksForgedPlaintextUnverifiable() async throws {
    let encryptedCircle = CircleOpenFixtures.circle
    let forgedItem = makeFeedItem(circle: encryptedCircle, rkey: "forged2", text: "Injected text")
    let forgedURI = try #require(forgedItem.post.postURI)
    let validItem = CircleOpenFixtures.encryptedItem(0)
    let validURI = try #require(validItem.post.postURI)

    let unrelated = makeFeedItem(circle: CircleTestFixtures.family, rkey: "other", text: "Wrong Circle")
    let transport = MockCircleTransport(feedItems: [unrelated, forgedItem, validItem])
    let modelWithoutOpener = CircleFeedModel(
      service: CircleService(transport: transport),
      space: encryptedCircle.uri,
      accountDID: CircleOpenFixtures.accountDID,
      cache: CircleFeedCache(),
      openerProvider: { nil }
    )
    try await modelWithoutOpener.load()
    #expect(modelWithoutOpener.items.compactMap { $0.post.postURI } == [forgedURI, validURI])
    guard case .unverifiable(let earlyURI)? = modelWithoutOpener.opened[forgedURI] else {
      Issue.record("Expected immediate .unverifiable without opener")
      return
    }
    #expect(earlyURI == forgedURI)
    #expect(modelWithoutOpener.opened[validURI] == nil)

    let harness = OpenerHarness()
    try await harness.holdKeys([1])
    let modelWithOpener = CircleFeedModel(
      service: CircleService(transport: transport),
      space: encryptedCircle.uri,
      accountDID: CircleOpenFixtures.accountDID,
      cache: CircleFeedCache(),
      openerProvider: { harness.opener }
    )
    try await modelWithOpener.load()
    #expect(modelWithOpener.items.compactMap { $0.post.postURI } == [forgedURI, validURI])
    guard case .unverifiable? = modelWithOpener.opened[forgedURI] else {
      Issue.record("Expected .unverifiable with opener")
      return
    }
    #expect(modelWithOpener.opened[validURI]?.feedViewPost != nil)
  }

  @Test("PostView.circleRow and CircleFeedItemRow block plaintext rendering in encrypted Circles")
  func rowRenderingBlocksPlaintextInEncryptedCircle() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(userDID: CircleOpenFixtures.accountDID, client: client)
    let path = Binding.constant(CatbirdNavigationPath())

    let encryptedCircle = CircleOpenFixtures.circle
    let forgedItem = makeFeedItem(circle: encryptedCircle, rkey: "forged3", text: "Spoofed")
    let forgedFeedView = try #require(forgedItem.post.feedViewPost)
    let forgedURI = try #require(forgedItem.post.postURI)

    #expect(PostView.circleRow(item: forgedItem, opened: nil, path: path, appState: appState) == nil)
    #expect(
      PostView.circleRow(item: forgedItem, opened: .post(forgedFeedView, media: []), path: path, appState: appState)
        == nil
    )
    #expect(CircleFeedItemRow.statusState(item: forgedItem, opened: nil) == .unverifiable)
    #expect(CircleFeedItemRow.identity(item: forgedItem, opened: nil) == "\(forgedURI.uriString())-unverifiable")

    let unknownItem = BlueCatbirdCircleDefs.FeedItem(
      post: .unexpected(.data(.object(["$type": .string("blue.catbird.circle.defs#futurePostView")]))),
      circle: encryptedCircle
    )
    #expect(CircleFeedItemRow.statusState(item: unknownItem, opened: nil) == .updateRequired)

    let plainItem = makeFeedItem(circle: CircleTestFixtures.family, rkey: "plain2", text: "Hello family")
    #expect(PostView.circleRow(item: plainItem, opened: nil, path: path, appState: appState) != nil)
  }

  // MARK: - CircleThreadOpening & ThreadManager

  @Test("CircleThreadOpening and ThreadManager replace forged plaintext nodes with .unverifiable placeholders")
  func threadOpeningRejectsForgedPlaintextNodes() async throws {
    let encryptedCircle = CircleOpenFixtures.circle
    let harness = OpenerHarness()
    try await harness.holdKeys([1])

    let validAnchor = CircleOpenFixtures.threadNode(0)
    let forgedReplyItem = makeFeedItem(circle: encryptedCircle, rkey: "forgedreply", text: "Forged reply")
    let forgedReplyPost = try #require(forgedReplyItem.post.feedViewPost?.post)

    let threadView = AppBskyFeedDefs.ThreadViewPost(
      post: validAnchor,
      parent: nil,
      replies: [
        .appBskyFeedDefsThreadViewPost(
          AppBskyFeedDefs.ThreadViewPost(post: forgedReplyPost, parent: nil, replies: nil, threadContext: nil)
        )
      ],
      threadContext: nil
    )
    let page = CircleThreadPage(thread: threadView, circle: encryptedCircle)
    let appState = await makeTestAppState(opener: harness.opener)
    let manager = ThreadManager(appState: appState)

    await manager.loadThread(
      uri: validAnchor.uri,
      visibilityContext: .circle(CircleTestFixtures.family),
      circleService: CircleService(transport: MockCircleTransport(threadPage: page))
    )
    let items = try #require(manager.threadData?.thread)
    #expect(items.count == 2)

    guard case .appBskyUnspeccedDefsThreadItemPost(let openedAnchor) = items[0].value else {
      Issue.record("Expected verified anchor to open as a post")
      return
    }
    #expect(openedAnchor.post.record.decoded(AppBskyFeedPost.self)?.text == CircleOpenFixtures.secretText)
    #expect(
      CircleThreadOpening.placeholder(in: items[1].value)
        == CircleThreadPlaceholder(state: .unverifiable, ownerHandle: nil)
    )

    let onlyForged = ThreadManager.flattenThreadViewPost(
      AppBskyFeedDefs.ThreadViewPost(post: forgedReplyPost, parent: nil, replies: nil, threadContext: nil)
    )
    let closedOnlyForged = await CircleThreadOpening.open(
      onlyForged, circle: encryptedCircle, opener: nil, ownerHandle: { nil }
    )
    #expect(
      CircleThreadOpening.placeholder(in: try #require(closedOnlyForged.first).value)
        == CircleThreadPlaceholder(state: .unverifiable, ownerHandle: nil)
    )
  }

  // MARK: - PostComposerViewModel.restoreCircleParent

  @Test("restoreCircleParent rejects plaintext responses for encrypted Circles and marks restoration failed")
  func restoreCircleParentRejectsPlaintextInEncryptedCircle() async throws {
    let encryptedCircle = CircleOpenFixtures.circle
    let forgedItem = makeFeedItem(circle: encryptedCircle, rkey: "forgedparent", text: "Forged parent")
    let forgedPost = try #require(forgedItem.post.feedViewPost?.post)
    let forgedPage = CircleThreadPage(
      thread: AppBskyFeedDefs.ThreadViewPost(post: forgedPost, parent: nil, replies: nil, threadContext: nil),
      circle: encryptedCircle
    )
    let harness = OpenerHarness()
    try await harness.holdKeys([1])

    let appState = await makeTestAppState(opener: harness.opener)
    let transport = MockCircleTransport(threadPage: forgedPage, circles: [encryptedCircle])
    let model = PostComposerViewModel(appState: appState, circleService: CircleService(transport: transport))

    model.restoreDraftState(makeReplyDraft(parent: forgedPost, circle: encryptedCircle))
    try await waitUntil { model.parentRestoreFailed }
    #expect(model.parentPost == nil)
    #expect(model.replyTo == nil)
  }

  @Test("restoreCircleParent accepts verified opened parent posts for encrypted Circles")
  func restoreCircleParentAcceptsVerifiedEncryptedParent() async throws {
    let encryptedCircle = CircleOpenFixtures.circle
    let validNode = CircleOpenFixtures.threadNode(1)
    let validPage = CircleThreadPage(
      thread: AppBskyFeedDefs.ThreadViewPost(post: validNode, parent: nil, replies: nil, threadContext: nil),
      circle: encryptedCircle
    )
    let harness = OpenerHarness()
    try await harness.holdKeys([1])

    let appState = await makeTestAppState(opener: harness.opener)
    let transport = MockCircleTransport(threadPage: validPage, circles: [encryptedCircle])
    let model = PostComposerViewModel(appState: appState, circleService: CircleService(transport: transport))

    model.restoreDraftState(makeReplyDraft(parent: validNode, circle: encryptedCircle))
    try await waitUntil { model.parentPost != nil }
    #expect(!model.parentRestoreFailed)
    #expect(model.parentPost?.record.decoded(AppBskyFeedPost.self)?.text == CircleOpenFixtures.secretText)
    #expect(model.replyTo?.uri == validNode.uri)
  }
}

// MARK: - PostEmbed & Helpers

extension CircleFailClosedEncryptionTests {
  @Test("PostEmbed allows only image embeds in encrypted Circles and suppresses non-image embeds")
  func postEmbedRestrictsNonImageEmbedsInEncryptedCircle() throws {
    let encryptedContext = PostVisibilityContext.circle(CircleOpenFixtures.circle)
    let plainContext = PostVisibilityContext.circle(CircleTestFixtures.family)
    let fixtures = try makeEmbedFixtures()

    #expect(PostEmbed.allowsEmbed(fixtures.images, in: encryptedContext))
    #expect(!PostEmbed.allowsEmbed(fixtures.external, in: encryptedContext))
    #expect(!PostEmbed.allowsEmbed(fixtures.video, in: encryptedContext))
    #expect(!PostEmbed.allowsEmbed(fixtures.gallery, in: encryptedContext))
    #expect(!PostEmbed.allowsEmbed(fixtures.quote, in: encryptedContext))
    #expect(!PostEmbed.allowsEmbed(fixtures.recordWithMedia, in: encryptedContext))

    for context in [plainContext, PostVisibilityContext.public] {
      #expect(PostEmbed.allowsEmbed(fixtures.images, in: context))
      #expect(PostEmbed.allowsEmbed(fixtures.external, in: context))
      #expect(PostEmbed.allowsEmbed(fixtures.video, in: context))
      #expect(PostEmbed.allowsEmbed(fixtures.gallery, in: context))
      #expect(PostEmbed.allowsEmbed(fixtures.quote, in: context))
      #expect(PostEmbed.allowsEmbed(fixtures.recordWithMedia, in: context))
    }
  }

  private func makeTestAppState(opener: CirclePostOpener?) async -> AppState {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let appState = AppState(
      userDID: CircleOpenFixtures.accountDID,
      client: client,
      regulatoryChecker: NoAgeRequirement()
    )
    appState.circleCapability = .supported
    #if DEBUG
      appState.e2eCircleOpener = opener
    #endif
    return appState
  }

  private func makeReplyDraft(
    parent: AppBskyFeedDefs.PostView,
    circle: CircleSummary
  ) -> PostComposerDraft {
    let reply = CircleDraftDestination.Reply(
      AppBskyFeedPost.ReplyRef(
        root: ComAtprotoRepoStrongRef(uri: parent.uri, cid: parent.cid),
        parent: ComAtprotoRepoStrongRef(uri: parent.uri, cid: parent.cid)
      )
    )
    var draft = PostComposerDraft(
      postText: "Saved encrypted reply", mediaItems: [], videoItem: nil, selectedGif: nil,
      selectedLanguages: [], selectedLabels: [], outlineTags: [], threadEntries: [],
      isThreadMode: false, currentThreadIndex: 0, parentPostURI: parent.uri.uriString(), quotedPostURI: nil
    )
    draft.circleDestination = CircleDraftDestination(
      circle: circle, accountDID: CircleOpenFixtures.accountDID, reply: reply
    )
    return draft
  }

  private struct EmbedFixtures {
    let images: AppBskyFeedDefs.PostViewEmbedUnion
    let external: AppBskyFeedDefs.PostViewEmbedUnion
    let video: AppBskyFeedDefs.PostViewEmbedUnion
    let gallery: AppBskyFeedDefs.PostViewEmbedUnion
    let quote: AppBskyFeedDefs.PostViewEmbedUnion
    let recordWithMedia: AppBskyFeedDefs.PostViewEmbedUnion
  }

  private func makeEmbedFixtures() throws -> EmbedFixtures {
    let images = AppBskyEmbedImages.View(images: [
      .init(
        thumb: try URI(uriString: "https://example.test/thumb"),
        fullsize: try URI(uriString: "https://example.test/full"),
        alt: "Encrypted photo"
      )
    ])
    let external = AppBskyEmbedExternal.View(
      external: AppBskyEmbedExternal.ViewExternal(
        uri: try URI(uriString: "https://example.test/card"),
        title: "Link card",
        description: "External preview",
        thumb: nil
      )
    )
    let video = AppBskyEmbedVideo.View(
      cid: CIDString(CID.fromDAGCBOR(Data("vid".utf8))),
      playlist: try URI(uriString: "https://example.test/video.m3u8"),
      alt: "Video"
    )
    let gallery = AppBskyEmbedGallery.View(items: [
      .appBskyEmbedGalleryViewImage(
        AppBskyEmbedGallery.ViewImage(
          thumbnail: try URI(uriString: "https://example.test/g-thumb"),
          fullsize: try URI(uriString: "https://example.test/g-full"),
          alt: "Gallery photo",
          aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 4, height: 3)
        )
      )
    ])
    let quote = AppBskyEmbedRecord.View(
      record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(uri: CircleOpenFixtures.postURI(9), notFound: true)
      )
    )
    let recordWithMedia = AppBskyEmbedRecordWithMedia.View(
      record: quote,
      media: .appBskyEmbedImagesView(images)
    )
    return EmbedFixtures(
      images: .appBskyEmbedImagesView(images),
      external: .appBskyEmbedExternalView(external),
      video: .appBskyEmbedVideoView(video),
      gallery: .appBskyEmbedGalleryView(gallery),
      quote: .appBskyEmbedRecordView(quote),
      recordWithMedia: .appBskyEmbedRecordWithMediaView(recordWithMedia)
    )
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition())
  }
}
