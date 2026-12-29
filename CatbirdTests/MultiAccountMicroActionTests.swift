//
//  MultiAccountMicroActionTests.swift
//  CatbirdTests
//

import CoreGraphics
import Foundation
import ImageIO
import Petrel
import SwiftUI
import Testing

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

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

private actor RecordedClientUploads {
  struct Entry: Sendable {
    let clientLabel: String
    let mimeType: String
    let cid: String
  }

  private(set) var entries: [Entry] = []
  private(set) var resolvedAlternateDIDs: [String] = []
  private var counter = 0

  func recordAlternateResolution(did: String) {
    resolvedAlternateDIDs.append(did)
  }

  func recordUpload(clientLabel: String, mimeType: String, size: Int) -> Blob {
    counter += 1
    let tag = "\(clientLabel)-blob-\(counter)"
    let cid = CID.fromDAGCBOR(Data(tag.utf8))
    entries.append(Entry(clientLabel: clientLabel, mimeType: mimeType, cid: cid.string))
    return Blob(type: "blob", ref: ATProtoLink(cid: cid), mimeType: mimeType, size: size)
  }
}

private actor DownloadGate {
  private let gatedCallIndex: Int
  private var callCount = 0
  private var startedContinuations: [CheckedContinuation<Void, Never>] = []
  private var releaseContinuations: [CheckedContinuation<Void, Never>] = []
  private var hasStarted = false
  private var isReleased = false

  init(gatedCallIndex: Int = 1) {
    self.gatedCallIndex = gatedCallIndex
  }

  func recordCallAndWaitIfGated() async {
    callCount += 1
    guard callCount == gatedCallIndex else { return }
    hasStarted = true
    let starters = startedContinuations
    startedContinuations.removeAll()
    for continuation in starters {
      continuation.resume()
    }
    if isReleased { return }
    await withCheckedContinuation { continuation in
      releaseContinuations.append(continuation)
    }
  }

  func waitUntilStarted() async {
    if hasStarted { return }
    await withCheckedContinuation { continuation in
      startedContinuations.append(continuation)
    }
  }

  func release() {
    isReleased = true
    let waiters = releaseContinuations
    releaseContinuations.removeAll()
    for continuation in waiters {
      continuation.resume()
    }
  }
}

private actor MultiAccountThreadSubmitCapture {
  private(set) var posts: [String] = []
  private(set) var facets: [[AppBskyRichtextFacet]] = []
  private(set) var embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?] = []

  func record(
    posts: [String],
    facets: [[AppBskyRichtextFacet]],
    embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?]
  ) {
    self.posts = posts
    self.facets = facets
    self.embeds = embeds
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

  @Test("Alternate-account GIF embed uploads preview blob through resolveActivePostingClient()")
  @MainActor
  func alternateAccountGifEmbedRoutesThroughActivePostingClient() async throws {
    let primaryDID = "did:plc:primarygif1"
    let altDID = "did:plc:altgif2"
    let primaryClient = await ATProtoClient(baseURL: try #require(URL(string: "https://primary.pds.test")))
    let altClient = await ATProtoClient(baseURL: try #require(URL(string: "https://alt.pds.test")))
    let appState = await Self.makeAgeClearedAppState(userDID: primaryDID, client: primaryClient)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(appState: appState)
    let recorder = RecordedClientUploads()
    let previewJPEG = try Self.makeJPEG()

    viewModel.alternateClientResolverForTesting = { did in
      await recorder.recordAlternateResolution(did: did)
      return altClient
    }
    viewModel.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]
      )!
      return (previewJPEG, response)
    }
    viewModel.clientBlobUploadForTesting = { client, data, mimeType in
      let label = client === altClient ? "alt" : (client === primaryClient ? "primary" : "other")
      return await recorder.recordUpload(clientLabel: label, mimeType: mimeType, size: data.count)
    }

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)

    let gif = Self.makeTenorGif(previewURL: "https://media.tenor.test/preview.jpg")
    let embed = try await viewModel.createGifEmbed(gif)

    let uploads = await recorder.entries
    let resolvedDIDs = await recorder.resolvedAlternateDIDs
    #expect(resolvedDIDs == [altDID])
    #expect(uploads.map(\.clientLabel) == ["alt"])

    if case .appBskyEmbedExternal(let externalEmbed) = embed {
      #expect(externalEmbed.external.thumb?.ref?.cid.string == uploads.first?.cid)
    } else {
      Issue.record("Expected external embed for GIF")
    }
  }

  @Test("Alternate-account link-card pre-upload ignores primary thumbnailBlob and uploads via alt client")
  @MainActor
  func alternateAccountLinkCardPreUploadIgnoresPrimaryBlob() async throws {
    let primaryDID = "did:plc:primarycard1"
    let altDID = "did:plc:altcard2"
    let primaryClient = await ATProtoClient(baseURL: try #require(URL(string: "https://primary.pds.test")))
    let altClient = await ATProtoClient(baseURL: try #require(URL(string: "https://alt.pds.test")))
    let appState = await Self.makeAgeClearedAppState(userDID: primaryDID, client: primaryClient)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(appState: appState)
    let recorder = RecordedClientUploads()
    let thumbJPEG = try Self.makeJPEG()
    let cardURL = "https://example.com/shared-article"
    let primaryBlob = Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("primary-stale-blob".utf8))),
      mimeType: "image/jpeg",
      size: thumbJPEG.count
    )

    viewModel.alternateClientResolverForTesting = { did in
      await recorder.recordAlternateResolution(did: did)
      return altClient
    }
    viewModel.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]
      )!
      return (thumbJPEG, response)
    }
    viewModel.clientBlobUploadForTesting = { client, data, mimeType in
      let label = client === altClient ? "alt" : (client === primaryClient ? "primary" : "other")
      return await recorder.recordUpload(clientLabel: label, mimeType: mimeType, size: data.count)
    }

    let primaryKey = ThumbnailCacheKey(accountDID: primaryDID, resolvedURL: cardURL)
    let altKey = ThumbnailCacheKey(accountDID: altDID, resolvedURL: cardURL)
    viewModel.thumbnailCache[primaryKey] = primaryBlob

    let cardWithPrimaryBlob = URLCardResponse(
      error: "", likelyType: "html", url: cardURL, title: "Shared Article",
      description: "Summary", image: "https://example.com/thumb.jpg",
      sourceURL: cardURL, thumbnailBlob: primaryBlob
    )
    viewModel.urlCards[cardURL] = cardWithPrimaryBlob
    viewModel.selectedEmbedURL = cardURL
    #expect(viewModel.thumbnailUploadTasks.isEmpty)

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)

    // Account switch cleared the stale primary thumbnailBlob and started alt pre-upload.
    #expect(viewModel.urlCards[cardURL]?.thumbnailBlob == nil)
    let altTask = try #require(viewModel.thumbnailUploadTasks[altKey])
    let preUploadedBlob = await altTask.value

    // Even if a stale URLCardResponse copy still carries primaryBlob, embed creation must ignore it.
    let embed = await viewModel.createExternalEmbedWithThumbnail(cardWithPrimaryBlob)
    let uploads = await recorder.entries
    #expect(uploads.map(\.clientLabel) == ["alt"])
    #expect(preUploadedBlob?.ref?.cid.string == uploads.first?.cid)
    #expect(viewModel.thumbnailCache[primaryKey]?.ref?.cid.string == primaryBlob.ref?.cid.string)
    #expect(viewModel.thumbnailCache[altKey]?.ref?.cid.string == uploads.first?.cid)

    if case .appBskyEmbedExternal(let externalEmbed) = embed {
      #expect(externalEmbed.external.thumb?.ref?.cid.string == uploads.first?.cid)
      #expect(externalEmbed.external.thumb?.ref?.cid.string != primaryBlob.ref?.cid.string)
    } else {
      Issue.record("Expected external embed for link card")
    }
  }

  @Test("Mid-flight account switch cancels previous thumbnail task and blocks stale cache write")
  @MainActor
  func midFlightAccountSwitchCancelsPreviousThumbnailTask() async throws {
    let primaryDID = "did:plc:primarymid1"
    let altDID = "did:plc:altmid2"
    let primaryClient = await ATProtoClient(baseURL: try #require(URL(string: "https://primary.pds.test")))
    let altClient = await ATProtoClient(baseURL: try #require(URL(string: "https://alt.pds.test")))
    let appState = await Self.makeAgeClearedAppState(userDID: primaryDID, client: primaryClient)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(appState: appState)
    let recorder = RecordedClientUploads()
    let primaryDownloadGate = DownloadGate(gatedCallIndex: 1)
    let thumbJPEG = try Self.makeJPEG()
    let cardURL = "https://example.com/midflight"
    let primaryKey = ThumbnailCacheKey(accountDID: primaryDID, resolvedURL: cardURL)
    let altKey = ThumbnailCacheKey(accountDID: altDID, resolvedURL: cardURL)

    viewModel.alternateClientResolverForTesting = { did in
      await recorder.recordAlternateResolution(did: did)
      return altClient
    }
    viewModel.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]
      )!
      await primaryDownloadGate.recordCallAndWaitIfGated()
      return (thumbJPEG, response)
    }
    viewModel.clientBlobUploadForTesting = { client, data, mimeType in
      let label = client === altClient ? "alt" : (client === primaryClient ? "primary" : "other")
      return await recorder.recordUpload(clientLabel: label, mimeType: mimeType, size: data.count)
    }

    let card = URLCardResponse(
      error: "", likelyType: "html", url: cardURL, title: "Midflight Card",
      description: "", image: "https://example.com/midflight.jpg", sourceURL: cardURL
    )
    viewModel.urlCards[cardURL] = card
    viewModel.selectedEmbedURL = cardURL

    let primaryTask = try #require(viewModel.thumbnailUploadTasks[primaryKey])
    await primaryDownloadGate.waitUntilStarted()

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)

    #expect(primaryTask.isCancelled)
    #expect(viewModel.thumbnailUploadTasks[primaryKey] == nil)
    let altTask = try #require(viewModel.thumbnailUploadTasks[altKey])

    // Release primary's paused download to simulate a late completion after the switch.
    await primaryDownloadGate.release()
    let primaryResult = await primaryTask.value
    let altResult = await altTask.value

    let uploads = await recorder.entries
    #expect(primaryResult == nil)
    #expect(altResult != nil)
    #expect(uploads.map(\.clientLabel) == ["alt"])
    #expect(viewModel.thumbnailCache[primaryKey] == nil)
    #expect(viewModel.thumbnailCache[altKey]?.ref?.cid.string == uploads.first?.cid)
    #expect(viewModel.urlCards[cardURL]?.thumbnailBlob?.ref?.cid.string == uploads.first?.cid)
  }

  @Test("Switching Primary -> Alternate -> Primary cancels alt upload and reuses primary cached blob")
  @MainActor
  func rapidAccountToggleReusesPrimaryCachedBlob() async throws {
    let primaryDID = "did:plc:primarytoggle1"
    let altDID = "did:plc:alttoggle2"
    let primaryClient = await ATProtoClient(baseURL: try #require(URL(string: "https://primary.pds.test")))
    let altClient = await ATProtoClient(baseURL: try #require(URL(string: "https://alt.pds.test")))
    let appState = await Self.makeAgeClearedAppState(userDID: primaryDID, client: primaryClient)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(appState: appState)
    let recorder = RecordedClientUploads()
    let altDownloadGate = DownloadGate(gatedCallIndex: 2)
    let thumbJPEG = try Self.makeJPEG()
    let cardURL = "https://example.com/toggle-card"
    let primaryKey = ThumbnailCacheKey(accountDID: primaryDID, resolvedURL: cardURL)
    let altKey = ThumbnailCacheKey(accountDID: altDID, resolvedURL: cardURL)

    viewModel.alternateClientResolverForTesting = { did in
      await recorder.recordAlternateResolution(did: did)
      return altClient
    }
    viewModel.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]
      )!
      await altDownloadGate.recordCallAndWaitIfGated()
      return (thumbJPEG, response)
    }
    viewModel.clientBlobUploadForTesting = { client, data, mimeType in
      let label = client === altClient ? "alt" : (client === primaryClient ? "primary" : "other")
      return await recorder.recordUpload(clientLabel: label, mimeType: mimeType, size: data.count)
    }

    let card = URLCardResponse(
      error: "", likelyType: "html", url: cardURL, title: "Toggle Card",
      description: "", image: "https://example.com/toggle.jpg", sourceURL: cardURL
    )
    viewModel.urlCards[cardURL] = card
    viewModel.selectedEmbedURL = cardURL

    // 1. Primary uploads and caches the thumbnail.
    let primaryTask = try #require(viewModel.thumbnailUploadTasks[primaryKey])
    let primaryBlob = try #require(await primaryTask.value)
    #expect((await recorder.entries).map(\.clientLabel) == ["primary"])

    // 2. Switch A -> B: alt upload starts and pauses mid-flight.
    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)
    let altTask = try #require(viewModel.thumbnailUploadTasks[altKey])
    await altDownloadGate.waitUntilStarted()

    // 3. Switch B -> A: alt task cancels, and primary reuses its cached blob without re-uploading.
    let primaryAccount = ComposerPostingAccount(
      did: primaryDID, handle: "primary.bsky.social", displayName: "Primary", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(primaryAccount)
    #expect(altTask.isCancelled)
    #expect(viewModel.thumbnailUploadTasks.isEmpty)

    await altDownloadGate.release()
    #expect(await altTask.value == nil)

    let embed = await viewModel.createExternalEmbedWithThumbnail(card)
    let uploads = await recorder.entries
    #expect(uploads.map(\.clientLabel) == ["primary"])
    #expect(viewModel.thumbnailCache[altKey] == nil)

    if case .appBskyEmbedExternal(let externalEmbed) = embed {
      #expect(externalEmbed.external.thumb?.ref?.cid.string == primaryBlob.ref?.cid.string)
    } else {
      Issue.record("Expected external embed reusing primary blob")
    }
  }

  @Test("Thread entries isolate link-card thumbnails, GIFs, images, and mentions for alternate account")
  @MainActor
  func threadEntriesIsolateLinkCardsGifsImagesAndMentionsForAlternateAccount() async throws {
    let primaryDID = "did:plc:primarythread1"
    let altDID = "did:plc:altthread2"
    let primaryClient = await ATProtoClient(baseURL: try #require(URL(string: "https://primary.pds.test")))
    let altClient = await ATProtoClient(baseURL: try #require(URL(string: "https://alt.pds.test")))
    let appState = await Self.makeAgeClearedAppState(userDID: primaryDID, client: primaryClient)
    defer { appState.cleanup() }

    let viewModel = PostComposerViewModel(appState: appState)
    let recorder = RecordedClientUploads()
    let capture = MultiAccountThreadSubmitCapture()
    let thumbJPEG = try Self.makeJPEG()

    let primaryStaleBlob = Blob(
      type: "blob",
      ref: ATProtoLink(cid: CID.fromDAGCBOR(Data("primary-thread-stale".utf8))),
      mimeType: "image/jpeg",
      size: thumbJPEG.count
    )

    let cardURL0 = "https://example.com/thread-0"
    let cardURL1 = "https://example.com/thread-1"
    let card0 = URLCardResponse(
      error: "", likelyType: "html", url: cardURL0, title: "Thread Card 0",
      description: "", image: "https://example.com/t0.jpg",
      sourceURL: cardURL0, thumbnailBlob: primaryStaleBlob
    )
    let card1 = URLCardResponse(
      error: "", likelyType: "html", url: cardURL1, title: "Thread Card 1",
      description: "", image: "https://example.com/t1.jpg",
      sourceURL: cardURL1, thumbnailBlob: primaryStaleBlob
    )

    var entry0 = ThreadEntry(text: "Entry 0 @alice.test \(cardURL0)")
    entry0.urlCards = [cardURL0: card0]
    entry0.selectedEmbedURL = cardURL0

    var entry1 = ThreadEntry(text: "Entry 1 \(cardURL1)")
    entry1.urlCards = [cardURL1: card1]
    entry1.selectedEmbedURL = cardURL1

    var entry2 = ThreadEntry(text: "Entry 2 gif")
    entry2.selectedGif = Self.makeTenorGif(previewURL: "https://media.tenor.test/thread-gif.jpg")

    viewModel.isThreadMode = true
    viewModel.threadEntries = [entry0, entry1, entry2]
    viewModel.currentThreadIndex = 0
    viewModel.loadEntryState()

    viewModel.alternateClientResolverForTesting = { did in
      await recorder.recordAlternateResolution(did: did)
      return altClient
    }
    viewModel.thumbnailDownloadForTesting = { url in
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"]
      )!
      return (thumbJPEG, response)
    }
    viewModel.clientBlobUploadForTesting = { client, data, mimeType in
      let label = client === altClient ? "alt" : (client === primaryClient ? "primary" : "other")
      return await recorder.recordUpload(clientLabel: label, mimeType: mimeType, size: data.count)
    }
    viewModel.mentionSearchForTesting = { handle in
      guard handle == "alice.test" else { return nil }
      return AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:alice000000000000000001"),
        handle: try Handle(handleString: "alice.test"),
        displayName: "Alice", pronouns: nil, avatar: nil, associated: nil,
        viewer: nil, labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil
      )
    }
    viewModel.threadSubmitForTesting = { posts, facets, embeds in
      await capture.record(posts: posts, facets: facets, embeds: embeds)
    }

    let altAccount = ComposerPostingAccount(
      did: altDID, handle: "alt.bsky.social", displayName: "Alt", avatarURL: nil
    )
    viewModel.selectPostingAccountInPlace(altAccount)

    // Stale primary thumbnailBlob fields are cleared across all thread entries while preserving drafts.
    #expect(viewModel.urlCards[cardURL0]?.thumbnailBlob == nil)
    #expect(viewModel.threadEntries[0].urlCards[cardURL0]?.thumbnailBlob == nil)
    #expect(viewModel.threadEntries[1].urlCards[cardURL1]?.thumbnailBlob == nil)
    #expect(viewModel.threadEntries.count == 3)

    let completed = try await viewModel.createThread()
    #expect(completed)

    let uploads = await recorder.entries
    #expect(uploads.count == 3)
    #expect(uploads.allSatisfy { $0.clientLabel == "alt" })

    let submittedEmbeds = await capture.embeds
    let submittedFacets = await capture.facets
    #expect(submittedEmbeds.count == 3)
    #expect(submittedFacets[0].isEmpty == false)

    let altUploadCIDs = Set(uploads.map(\.cid))
    for (index, embed) in submittedEmbeds.enumerated() {
      if case .appBskyEmbedExternal(let external) = embed {
        let thumbCID = try #require(external.external.thumb?.ref?.cid.string)
        #expect(altUploadCIDs.contains(thumbCID), "Entry \(index) must attach an alt-PDS blob")
        #expect(thumbCID != primaryStaleBlob.ref?.cid.string)
      } else {
        Issue.record("Entry \(index) expected external embed")
      }
    }

    // Verify createImagesEmbed also routes through resolveActivePostingClient() for alternate accounts.
    let photoItem = try Self.makeLoadedPhoto(altText: "Alt photo")
    let imagesEmbed = try await viewModel.createImagesEmbed(items: [photoItem])
    if case .appBskyEmbedImages(let images) = imagesEmbed {
      #expect(images.images.count == 1)
    } else {
      Issue.record("Expected images embed for alternate account")
    }
    let allUploads = await recorder.entries
    #expect(allUploads.count == 4)
    #expect(allUploads.allSatisfy { $0.clientLabel == "alt" })
  }
}

// MARK: - Fixture Builders

extension MultiAccountMicroActionTests {
  @MainActor
  fileprivate static func makeAgeClearedAppState(
    userDID: String,
    client: ATProtoClient
  ) async -> AppState {
    let checker = AgeAccessControlledChecker()
    let appState = AppState(userDID: userDID, client: client, regulatoryChecker: checker)
    let joined = await ageAccessJoinedRefresh(appState.ageAccess)
    await checker.waitForCalls(1)
    await checker.resolve(1, with: .none)
    await joined.value
    return appState
  }

  fileprivate static func makeJPEG(width: Int = 16, height: Int = 16) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    )
    context.setFillColor(CGColor(red: 0.25, green: 0.55, blue: 0.75, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  @MainActor
  fileprivate static func makeLoadedPhoto(altText: String) throws -> PostComposerViewModel.MediaItem {
    let data = try makeJPEG(width: 24, height: 24)
    var item = PostComposerViewModel.MediaItem()
    item.rawData = data
    #if os(iOS)
      item.image = Image(uiImage: try #require(UIImage(data: data)))
    #else
      item.image = Image(nsImage: try #require(NSImage(data: data)))
    #endif
    item.altText = altText
    item.aspectRatio = CGSize(width: 24, height: 24)
    item.isLoading = false
    return item
  }

  fileprivate static func makeTenorGif(previewURL: String) -> TenorGif {
    let mediaItem = TenorMediaItem(
      url: "https://media.tenor.test/sample.gif",
      dims: [320, 240],
      duration: nil,
      preview: previewURL,
      size: 1024
    )
    let previewItem = TenorMediaItem(
      url: previewURL,
      dims: [320, 240],
      duration: nil,
      preview: previewURL,
      size: 512
    )
    let formats = TenorMediaFormats(
      gif: mediaItem, mediumgif: nil, tinygif: nil, nanogif: nil,
      mp4: nil, loopedmp4: nil, tinymp4: nil, nanomp4: nil,
      webm: nil, tinywebm: nil, nanowebm: nil, webp: nil,
      gifpreview: previewItem, tinygifpreview: nil, nanogifpreview: nil
    )
    return TenorGif(
      id: "gif-1",
      title: "Sample GIF",
      content_description: "Sample GIF description",
      itemurl: "https://tenor.test/view/sample-gif-1",
      url: "https://tenor.test/view/sample-gif-1",
      tags: ["sample"],
      media_formats: formats,
      created: 0,
      flags: [],
      hasaudio: false,
      content_description_source: "fixture"
    )
  }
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
