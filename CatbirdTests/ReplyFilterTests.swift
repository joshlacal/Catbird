import Foundation
import Petrel
import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Hide Replies to People You Don't Follow", .serialized)
@MainActor
struct ReplyFilterTests {
  private static let viewerDID = "did:plc:viewer000000000000000001"
  private static let aliceDID = "did:plc:alice0000000000000000002"
  private static let charlieDID = "did:plc:charlie00000000000000003"
  private static let bobDID = "did:plc:bob000000000000000000004"
  private static let daveDID = "did:plc:dave00000000000000000005"

  // MARK: - Reply Filtering Matrix

  @Test("Followed author replying to unfollowed stranger under own root is hidden when ON and shown when OFF")
  func followedReplyToStrangerUnderOwnRoot() async throws {
    let aliceRoot = try makePostView(did: Self.aliceDID, rkey: "alice-root", followed: true)
    let bobReply = try makePostView(
      did: Self.bobDID, rkey: "bob-reply", followed: false,
      replyParent: aliceRoot, replyRoot: aliceRoot
    )
    let aliceReplyToBob = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-reply-to-bob", followed: true,
      parent: bobReply, root: aliceRoot
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)
    let hideOff = makeTunerSettings(hideRepliesByUnfollowed: false)

    #expect(!ContentFilterService().shouldShowFeedViewPost(aliceReplyToBob, settings: hideOn))
    #expect(await FeedTuner().tune([aliceReplyToBob], filterSettings: hideOn).isEmpty)
    #expect(TrendingTopicPreviewPolicy.select([aliceReplyToBob], context: previewContext(hideUnfollowed: true)).media.isEmpty)

    #expect(ContentFilterService().shouldShowFeedViewPost(aliceReplyToBob, settings: hideOff))
    #expect(await FeedTuner().tune([aliceReplyToBob], filterSettings: hideOff).count == 1)
    #expect(TrendingTopicPreviewPolicy.select([aliceReplyToBob], context: previewContext(hideUnfollowed: false)).media.count == 1)
  }

  @Test("Followed author replying to unfollowed stranger under another followed user's root is hidden when ON and shown when OFF")
  func followedReplyToStrangerUnderFollowedRoot() async throws {
    let charlieRoot = try makePostView(did: Self.charlieDID, rkey: "charlie-root", followed: true)
    let bobReply = try makePostView(
      did: Self.bobDID, rkey: "bob-reply", followed: false,
      replyParent: charlieRoot, replyRoot: charlieRoot
    )
    let aliceReplyToBob = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-reply-to-bob", followed: true,
      parent: bobReply, root: charlieRoot
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)
    let hideOff = makeTunerSettings(hideRepliesByUnfollowed: false)

    #expect(!ContentFilterService().shouldShowFeedViewPost(aliceReplyToBob, settings: hideOn))
    #expect(await FeedTuner().tune([aliceReplyToBob], filterSettings: hideOn).isEmpty)
    #expect(TrendingTopicPreviewPolicy.select([aliceReplyToBob], context: previewContext(hideUnfollowed: true)).media.isEmpty)

    #expect(ContentFilterService().shouldShowFeedViewPost(aliceReplyToBob, settings: hideOff))
    #expect(await FeedTuner().tune([aliceReplyToBob], filterSettings: hideOff).count == 1)
    #expect(TrendingTopicPreviewPolicy.select([aliceReplyToBob], context: previewContext(hideUnfollowed: false)).media.count == 1)
  }

  @Test("Self-reply continuing a reply to an unfollowed stranger is hidden when ON (including after cache round-trip)")
  func selfReplyContinuingStrangerConversationIsHidden() async throws {
    // Case A: Alice (root) -> Bob (unfollowed grandparent) -> Alice (parent) -> Alice (self-reply)
    let aliceRoot = try makePostView(did: Self.aliceDID, rkey: "alice-root-4", followed: true)
    let bobReply = try makePostView(
      did: Self.bobDID, rkey: "bob-mid-4", followed: false,
      replyParent: aliceRoot, replyRoot: aliceRoot
    )
    let aliceReplyToBob = try makePostView(
      did: Self.aliceDID, rkey: "alice-parent-4", followed: true,
      replyParent: bobReply, replyRoot: aliceRoot
    )
    let aliceFollowUp = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-followup-4", followed: true,
      parent: aliceReplyToBob, root: aliceRoot, grandparentAuthor: bobReply.author
    )

    // Case B: Bob (unfollowed root) -> Alice (parent) -> Alice (self-reply)
    let bobRoot = try makePostView(did: Self.bobDID, rkey: "bob-root-3", followed: false)
    let aliceReplyOnBobRoot = try makePostView(
      did: Self.aliceDID, rkey: "alice-parent-3", followed: true,
      replyParent: bobRoot, replyRoot: bobRoot
    )
    let aliceSelfReplyUnderBobRoot = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-followup-3", followed: true,
      parent: aliceReplyOnBobRoot, root: bobRoot
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)
    let hideOff = makeTunerSettings(hideRepliesByUnfollowed: false)

    #expect(!ContentFilterService().shouldShowFeedViewPost(aliceFollowUp, settings: hideOn))
    #expect(await FeedTuner().tune([aliceFollowUp], filterSettings: hideOn).isEmpty)
    #expect(!ContentFilterService().shouldShowFeedViewPost(aliceSelfReplyUnderBobRoot, settings: hideOn))
    #expect(await FeedTuner().tune([aliceSelfReplyUnderBobRoot], filterSettings: hideOn).isEmpty)

    // Verify CachedFeedViewPost preserves grandparentAuthor so re-filtering cached rows still catches Case A.
    let offSlices = await FeedTuner().tune([aliceFollowUp], filterSettings: hideOff)
    #expect(offSlices.count == 1)
    let cached = try #require(CachedFeedViewPost(from: offSlices[0], feedType: "timeline"))
    let decoded = try cached.feedViewPostBox.value
    #expect(decoded.reply?.grandparentAuthor?.did.didString() == Self.bobDID)
    #expect(!ContentFilterService().shouldShowFeedViewPost(decoded, settings: hideOn))
  }

  @Test("Pure self-thread by followed author is shown when ON")
  func pureSelfThreadByFollowedAuthorIsShown() async throws {
    let root = try makePostView(did: Self.aliceDID, rkey: "self-0", followed: true)
    let part2 = try makePostView(
      did: Self.aliceDID, rkey: "self-1", followed: true,
      replyParent: root, replyRoot: root
    )
    let twoPostReply = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "self-1", followed: true,
      parent: root, root: root
    )
    let threePostReply = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "self-2", followed: true,
      parent: part2, root: root, grandparentAuthor: root.author
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)

    #expect(ContentFilterService().shouldShowFeedViewPost(twoPostReply, settings: hideOn))
    #expect(await FeedTuner().tune([twoPostReply], filterSettings: hideOn).count == 1)
    #expect(ContentFilterService().shouldShowFeedViewPost(threePostReply, settings: hideOn))
    #expect(await FeedTuner().tune([threePostReply], filterSettings: hideOn).count == 1)
    #expect(TrendingTopicPreviewPolicy.select([threePostReply], context: previewContext(hideUnfollowed: true)).media.count == 1)
  }

  @Test("Followed author replying directly to another followed author or current user is shown when ON")
  func directReplyToFollowedOrSelfIsShown() async throws {
    let charlieRoot = try makePostView(did: Self.charlieDID, rkey: "charlie-0", followed: true)
    let aliceToCharlie = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-to-charlie", followed: true,
      parent: charlieRoot, root: charlieRoot
    )

    let bobRoot = try makePostView(did: Self.bobDID, rkey: "bob-0", followed: false)
    let charlieOnBob = try makePostView(
      did: Self.charlieDID, rkey: "charlie-on-bob", followed: true,
      replyParent: bobRoot, replyRoot: bobRoot
    )
    let aliceToCharlieUnderBob = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-to-charlie-under-bob", followed: true,
      parent: charlieOnBob, root: bobRoot
    )

    let viewerRoot = try makePostView(did: Self.viewerDID, rkey: "viewer-0", followed: false)
    let aliceToViewer = try makeReplyFeedViewPost(
      did: Self.aliceDID, rkey: "alice-to-viewer", followed: true,
      parent: viewerRoot, root: viewerRoot
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)

    for reply in [aliceToCharlie, aliceToCharlieUnderBob, aliceToViewer] {
      #expect(ContentFilterService().shouldShowFeedViewPost(reply, settings: hideOn))
      #expect(await FeedTuner().tune([reply], filterSettings: hideOn).count == 1)
      #expect(TrendingTopicPreviewPolicy.select([reply], context: previewContext(hideUnfollowed: true)).media.count == 1)
    }
  }

  @Test("Current user's own reply is always shown when ON")
  func currentUserOwnReplyIsShown() async throws {
    let bobRoot = try makePostView(did: Self.bobDID, rkey: "bob-own-0", followed: false)
    let ownReply = try makeReplyFeedViewPost(
      did: Self.viewerDID, rkey: "viewer-reply", followed: false,
      parent: bobRoot, root: bobRoot
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)

    #expect(ContentFilterService().shouldShowFeedViewPost(ownReply, settings: hideOn))
    #expect(await FeedTuner().tune([ownReply], filterSettings: hideOn).count == 1)
    #expect(TrendingTopicPreviewPolicy.select([ownReply], context: previewContext(hideUnfollowed: true)).media.count == 1)
  }

  @Test("Missing, deleted, blocked, or orphan reply parent fails closed when ON")
  func missingParentFailsClosed() async throws {
    let aliceRoot = try makePostView(did: Self.aliceDID, rkey: "alice-root-missing", followed: true)
    let deletedParentURI = try ATProtocolURI(uriString: "at://\(Self.bobDID)/app.bsky.feed.post/deleted-parent")
    let blockedParentURI = try ATProtocolURI(uriString: "at://\(Self.bobDID)/app.bsky.feed.post/blocked-parent")

    let deletedParentPost = try makePostView(
      did: Self.aliceDID, rkey: "alice-deleted-parent", followed: true,
      replyParentURI: deletedParentURI, replyRootURI: aliceRoot.uri
    )
    let withDeletedParent = AppBskyFeedDefs.FeedViewPost(
      post: deletedParentPost,
      reply: .init(
        root: .appBskyFeedDefsPostView(aliceRoot),
        parent: .appBskyFeedDefsNotFoundPost(.init(uri: deletedParentURI, notFound: true)),
        grandparentAuthor: nil
      ),
      reason: nil, feedContext: nil, reqId: nil
    )

    let blockedParentPost = try makePostView(
      did: Self.aliceDID, rkey: "alice-blocked-parent", followed: true,
      replyParentURI: blockedParentURI, replyRootURI: aliceRoot.uri
    )
    let withBlockedParent = AppBskyFeedDefs.FeedViewPost(
      post: blockedParentPost,
      reply: .init(
        root: .appBskyFeedDefsPostView(aliceRoot),
        parent: .appBskyFeedDefsBlockedPost(.init(
          uri: blockedParentURI, blocked: true, author: .init(did: try DID(didString: Self.bobDID))
        )),
        grandparentAuthor: nil
      ),
      reason: nil, feedContext: nil, reqId: nil
    )

    let orphanReply = AppBskyFeedDefs.FeedViewPost(
      post: deletedParentPost,
      reply: nil,
      reason: nil, feedContext: nil, reqId: nil
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)
    let hideOff = makeTunerSettings(hideRepliesByUnfollowed: false)

    for entry in [withDeletedParent, withBlockedParent, orphanReply] {
      #expect(!ContentFilterService().shouldShowFeedViewPost(entry, settings: hideOn))
      #expect(await FeedTuner().tune([entry], filterSettings: hideOn).isEmpty)

      // Loading while OFF and re-filtering cached rows after toggling ON must still fail closed
      // (never fabricating `root` as the direct `parent`).
      let offSlices = await FeedTuner().tune([entry], filterSettings: hideOff)
      #expect(offSlices.count == 1)
      let prepared = try #require(PreparedFeedSlice(slice: offSlices[0]))
      #expect(!ContentFilterService().shouldShowFeedViewPost(prepared.feedViewPost, settings: hideOn))
    }

    #expect(ContentFilterService().shouldShowFeedViewPost(withDeletedParent, settings: hideOff))
    #expect(ContentFilterService().shouldShowFeedViewPost(orphanReply, settings: hideOff))
  }

  @Test("Pinned replies still evaluate originalReply context consistently")
  func pinnedReplyEvaluatesOriginalReplyContext() async throws {
    let aliceRoot = try makePostView(did: Self.aliceDID, rkey: "alice-pin-root", followed: true)
    let bobReply = try makePostView(
      did: Self.bobDID, rkey: "bob-pin-mid", followed: false,
      replyParent: aliceRoot, replyRoot: aliceRoot
    )
    let aliceSelfReply = try makePostView(
      did: Self.aliceDID, rkey: "alice-pin-self", followed: true,
      replyParent: aliceRoot, replyRoot: aliceRoot
    )
    let aliceReplyToBob = try makePostView(
      did: Self.aliceDID, rkey: "alice-pin-bob", followed: true,
      replyParent: bobReply, replyRoot: aliceRoot
    )

    let pinnedSelfThread = AppBskyFeedDefs.FeedViewPost(
      post: aliceSelfReply,
      reply: .init(
        root: .appBskyFeedDefsPostView(aliceRoot),
        parent: .appBskyFeedDefsPostView(aliceRoot),
        grandparentAuthor: nil
      ),
      reason: .appBskyFeedDefsReasonPin(.init()),
      feedContext: nil, reqId: nil
    )
    let pinnedReplyToStranger = AppBskyFeedDefs.FeedViewPost(
      post: aliceReplyToBob,
      reply: .init(
        root: .appBskyFeedDefsPostView(aliceRoot),
        parent: .appBskyFeedDefsPostView(bobReply),
        grandparentAuthor: aliceRoot.author
      ),
      reason: .appBskyFeedDefsReasonPin(.init()),
      feedContext: nil, reqId: nil
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)
    let hideOff = makeTunerSettings(hideRepliesByUnfollowed: false)

    #expect(await FeedTuner().tune([pinnedSelfThread], filterSettings: hideOn).count == 1)
    #expect(await FeedTuner().tune([pinnedReplyToStranger], filterSettings: hideOn).isEmpty)
    #expect(await FeedTuner().tune([pinnedReplyToStranger], filterSettings: hideOff).count == 1)
  }

  @Test("Explicit repost of a reply is preserved when hideReposts is false")
  func explicitRepostOfReplyIsPreserved() async throws {
    let daveRoot = try makePostView(did: Self.daveDID, rkey: "dave-root", followed: false)
    let bobReplyPost = try makePostView(
      did: Self.bobDID, rkey: "bob-reply-reposted", followed: false,
      replyParent: daveRoot, replyRoot: daveRoot
    )
    let aliceProfile = try makeProfile(did: Self.aliceDID, followed: true)
    let repostedReply = AppBskyFeedDefs.FeedViewPost(
      post: bobReplyPost,
      reply: .init(
        root: .appBskyFeedDefsPostView(daveRoot),
        parent: .appBskyFeedDefsPostView(daveRoot),
        grandparentAuthor: nil
      ),
      reason: .appBskyFeedDefsReasonRepost(.init(
        by: aliceProfile, uri: nil, cid: nil,
        indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_750_000_000))
      )),
      feedContext: nil, reqId: nil
    )

    let hideOn = makeTunerSettings(hideRepliesByUnfollowed: true)
    #expect(ContentFilterService().shouldShowFeedViewPost(repostedReply, settings: hideOn))
    #expect(await FeedTuner().tune([repostedReply], filterSettings: hideOn).count == 1)
  }

  // MARK: - Defaults & Feed Scope

  @Test("Omitted hideRepliesByUnfollowed follows lexicon default (true) and scopes to Following/List feeds only")
  func lexiconDefaultAndFeedScope() async throws {
    let omitted = FeedViewPreference(
      hideReplies: nil, hideRepliesByUnfollowed: nil, hideRepliesByLikeCount: nil,
      hideReposts: nil, hideQuotePosts: nil
    )
    #expect(omitted.effectiveHideRepliesByUnfollowed == true)

    let explicitOff = FeedViewPreference(
      hideReplies: nil, hideRepliesByUnfollowed: false, hideRepliesByLikeCount: nil,
      hideReposts: nil, hideQuotePosts: nil
    )
    #expect(explicitOff.effectiveHideRepliesByUnfollowed == false)

    let (appState, _, container) = try await makePipelineHarness(initialItems: [])
    defer {
      appState.cleanup()
      _ = container
    }

    let customFeedURI = try ATProtocolURI(uriString: "at://did:plc:creator00000000000000001/app.bsky.feed.generator/discover")
    let listURI = try ATProtocolURI(uriString: "at://did:plc:creator00000000000000001/app.bsky.graph.list/friends")

    // Default nil snapshot on Following/List -> true (lexicon default).
    #expect(appState.makeFilterSettings(snapshot: nil, feedType: .timeline).hideRepliesByUnfollowed == true)
    #expect(appState.makeFilterSettings(snapshot: nil, feedType: .list(listURI)).hideRepliesByUnfollowed == true)

    // Custom, author, likes, and discovery/search feeds -> false even when preference is true.
    let prefsTrue = Preferences(accountDID: Self.viewerDID)
    prefsTrue.hasConfirmedServerPreferences = true
    prefsTrue.feedViewPref = FeedViewPreference(
      hideReplies: false, hideRepliesByUnfollowed: true, hideRepliesByLikeCount: nil,
      hideReposts: false, hideQuotePosts: false
    )
    let snapTrue = FeedPreferenceSnapshot(prefsTrue)
    #expect(appState.makeFilterSettings(snapshot: snapTrue, feedType: .timeline).hideRepliesByUnfollowed == true)
    #expect(appState.makeFilterSettings(snapshot: snapTrue, feedType: .list(listURI)).hideRepliesByUnfollowed == true)
    #expect(appState.makeFilterSettings(snapshot: snapTrue, feedType: .feed(customFeedURI)).hideRepliesByUnfollowed == false)
    #expect(appState.makeFilterSettings(snapshot: snapTrue, feedType: .author(Self.aliceDID)).hideRepliesByUnfollowed == false)
    #expect(appState.makeFilterSettings(snapshot: snapTrue, feedType: .likes(Self.aliceDID)).hideRepliesByUnfollowed == false)
    #expect(await appState.buildFilterSettings().hideRepliesByUnfollowed == false)

    // Explicit false disables filtering on Following and List feeds too.
    let prefsFalse = Preferences(accountDID: Self.viewerDID)
    prefsFalse.hasConfirmedServerPreferences = true
    prefsFalse.feedViewPref = explicitOff
    let snapFalse = FeedPreferenceSnapshot(prefsFalse)
    #expect(appState.makeFilterSettings(snapshot: snapFalse, feedType: .timeline).hideRepliesByUnfollowed == false)
    #expect(appState.makeFilterSettings(snapshot: snapFalse, feedType: .list(listURI)).hideRepliesByUnfollowed == false)
  }

  // MARK: - Toggle Persistence + Live Feed Refresh Pipeline

  @Test("Toggling Hide Replies to People You Don't Follow persists to server, avoids snap-back, and immediately re-filters and refreshes loaded feeds")
  func togglePersistenceAndLiveFeedRefresh() async throws {
    let (appState, transport, container) = try await makePipelineHarness(initialItems: [
      .feedViewPref(.init(feed: "home", hideReplies: false, hideRepliesByUnfollowed: false, hideRepliesByLikeCount: nil, hideReposts: false, hideQuotePosts: false)),
      .adultContentPref(.init(enabled: true))
    ])
    defer {
      appState.cleanup()
      _ = container
    }

    // Build 5 replies in 5 distinct root threads representing every key case.
    let aliceRootForLeak = try makePostView(did: Self.aliceDID, rkey: "live-alice-root-leak", followed: true)
    let aliceRootForSelf = try makePostView(did: Self.aliceDID, rkey: "live-alice-root-self", followed: true)
    let charlieRootForLeak = try makePostView(did: Self.charlieDID, rkey: "live-charlie-root-leak", followed: true)
    let charlieRootForDirect = try makePostView(did: Self.charlieDID, rkey: "live-charlie-root-direct", followed: true)
    let bobRootForOwn = try makePostView(did: Self.bobDID, rkey: "live-bob-root-own", followed: false)
    let bobUnderAlice = try makePostView(did: Self.bobDID, rkey: "live-bob-under-alice", followed: false, replyParent: aliceRootForLeak, replyRoot: aliceRootForLeak)
    let bobUnderCharlie = try makePostView(did: Self.bobDID, rkey: "live-bob-under-charlie", followed: false, replyParent: charlieRootForLeak, replyRoot: charlieRootForLeak)

    let leakOwnRoot = try makeReplyFeedViewPost(did: Self.aliceDID, rkey: "live-leak-own-root", followed: true, parent: bobUnderAlice, root: aliceRootForLeak)
    let leakFollowedRoot = try makeReplyFeedViewPost(did: Self.aliceDID, rkey: "live-leak-followed-root", followed: true, parent: bobUnderCharlie, root: charlieRootForLeak)
    let pureSelfThread = try makeReplyFeedViewPost(did: Self.aliceDID, rkey: "live-pure-self", followed: true, parent: aliceRootForSelf, root: aliceRootForSelf)
    let directToFollowed = try makeReplyFeedViewPost(did: Self.aliceDID, rkey: "live-direct-followed", followed: true, parent: charlieRootForDirect, root: charlieRootForDirect)
    let ownReply = try makeReplyFeedViewPost(did: Self.viewerDID, rkey: "live-own-reply", followed: false, parent: bobRootForOwn, root: bobRootForOwn)

    let allEntries = [leakOwnRoot, leakFollowedRoot, pureSelfThread, directToFollowed, ownReply]

    // Seed initial loaded feed with hideRepliesByUnfollowed == false (all 5 visible).
    _ = try await appState.preferencesManager.refreshSettingsPreferences()
    let refreshContext = SettingsFeedRefreshContext(
      accountDID: Self.viewerDID,
      accountRevision: 1,
      clientIdentity: appState.atProtoClient.map(ObjectIdentifier.init)
    )
    var reloadCount = 0
    final class WeakModelBox { weak var value: FeedModel? }
    let modelBox = WeakModelBox()
    let feedModel = FeedModel(
      feedManager: FeedManager(client: nil, fetchType: .timeline),
      appState: appState,
      settingsAccountContextProvider: { refreshContext },
      settingsReloadOverride: {
        reloadCount += 1
        if let model = modelBox.value {
          await model.setCachedFeed(allEntries, cursor: nil)
        }
      }
    )
    modelBox.value = feedModel
    let stateManager = FeedStateManager(appState: appState, feedModel: feedModel, feedType: .timeline)
    defer { stateManager.cleanup() }

    await feedModel.setCachedFeed(allEntries, cursor: nil)
    #expect(feedModel.posts.count == 5)
    #expect(stateManager.posts.count == 5)

    // Track exact FeedPreferencesChanged notification count (must be 1 per toggle, never duplicate).
    var notificationCount = 0
    let expectedViewerDID = Self.viewerDID
    let observer = NotificationCenter.default.addObserver(
      forName: NSNotification.Name("FeedPreferencesChanged"),
      object: nil,
      queue: .main
    ) { notification in
      if (notification.userInfo?["accountDID"] as? String) == expectedViewerDID {
        notificationCount += 1
      }
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    // Create production-wired FeedPreferenceEditor (same read/write/no-duplicate-post contract).
    let editor = FeedPreferenceEditor(
      accountDID: Self.viewerDID,
      isCurrentAccount: { true },
      read: { try await appState.preferencesManager.refreshSettingsPreferences().feedViewPref },
      write: { edit, did in
        let manager = appState.preferencesManager
        switch edit {
        case .replies(let value): try await manager.setFeedViewPreferences(hideReplies: value, expectedAccountDID: did)
        case .unfollowedReplies(let value): try await manager.setFeedViewPreferences(hideRepliesByUnfollowed: value, expectedAccountDID: did)
        case .minimumLikes(let value): try await manager.setFeedViewPreferences(hideRepliesByLikeCount: value, clearReplyLikeThreshold: value == nil, expectedAccountDID: did)
        case .reposts(let value): try await manager.setFeedViewPreferences(hideReposts: value, expectedAccountDID: did)
        case .quotes(let value): try await manager.setFeedViewPreferences(hideQuotePosts: value, expectedAccountDID: did)
        }
        return try await manager.getPreferences().feedViewPref
      },
      postsChangeNotification: false
    )
    await editor.load()
    #expect(editor.hasLoaded)
    #expect(editor.displayedHideRepliesByUnfollowed == false)

    // 1. Toggle ON -> verify no snap-back, server write, confirmed storage, immediate re-filter + reload.
    editor.scheduleSubmit(.unfollowedReplies(true))
    #expect(editor.displayedHideRepliesByUnfollowed == true)
    await waitUntil { !editor.isSaving && editor.pending == nil }

    #expect(editor.error == nil)
    #expect(editor.confirmed?.hideRepliesByUnfollowed == true)
    #expect(editor.displayedHideRepliesByUnfollowed == true)
    #expect(transport.homeFeedPref?.hideRepliesByUnfollowed == true)
    #expect(try appState.preferencesManager.confirmedFeedFilterPreferences()?.feedViewPref?.hideRepliesByUnfollowed == true)
    #expect(notificationCount == 1)

    await waitUntil { reloadCount == 1 && stateManager.posts.count == 3 }
    let visibleURIsAfterOn = Set(stateManager.posts.compactMap(\.postURIString))
    #expect(visibleURIsAfterOn == Set([
      pureSelfThread.post.uri.uriString(),
      directToFollowed.post.uri.uriString(),
      ownReply.post.uri.uriString()
    ]))
    #expect(!visibleURIsAfterOn.contains(leakOwnRoot.post.uri.uriString()))
    #expect(!visibleURIsAfterOn.contains(leakFollowedRoot.post.uri.uriString()))

    // 2. Toggle OFF -> verify server write, confirmed storage, reload restores all 5 replies.
    editor.scheduleSubmit(.unfollowedReplies(false))
    #expect(editor.displayedHideRepliesByUnfollowed == false)
    await waitUntil { !editor.isSaving && editor.pending == nil }

    #expect(editor.error == nil)
    #expect(editor.confirmed?.hideRepliesByUnfollowed == false)
    #expect(transport.homeFeedPref?.hideRepliesByUnfollowed == false)
    #expect(try appState.preferencesManager.confirmedFeedFilterPreferences()?.feedViewPref?.hideRepliesByUnfollowed == false)
    #expect(notificationCount == 2)

    await waitUntil { reloadCount == 2 && stateManager.posts.count == 5 }
    #expect(stateManager.posts.count == 5)

    // 3. Failed save retains pending display until discarded, then cleanly reverts to confirmed.
    transport.writeStatus = 500
    editor.scheduleSubmit(.unfollowedReplies(true))
    await waitUntil { !editor.isSaving && editor.error != nil }
    #expect(editor.confirmed?.hideRepliesByUnfollowed == false)
    #expect(editor.displayedHideRepliesByUnfollowed == true)
    editor.discardAttempt()
    #expect(editor.pending == nil)
    #expect(editor.error == nil)
    #expect(editor.displayedHideRepliesByUnfollowed == false)
  }

  @Test("Editor defaults nil hideRepliesByUnfollowed to true when server omits the field")
  func editorDefaultsOmittedFieldToTrue() async {
    let editor = FeedPreferenceEditor(
      accountDID: Self.viewerDID,
      isCurrentAccount: { true },
      read: { nil },
      write: { _, _ in nil }
    )
    await editor.load()
    #expect(editor.hasLoaded)
    #expect(editor.confirmed == nil)
    #expect(editor.displayedHideRepliesByUnfollowed == true)
  }

  #if os(iOS)
  @Test("FeedFilterSettingsView renders Reply Details · Catbird section cleanly in Light and Dark modes")
  func feedFilterSettingsSectionRendersVisually() async throws {
    let (appState, _, container) = try await makePipelineHarness(initialItems: [])
    defer {
      appState.cleanup()
      _ = container
    }

    let modes: [(String, UIUserInterfaceStyle, Bool)] = [
      ("light_on", .light, true),
      ("dark_off", .dark, false)
    ]

    for (profileName, style, initialValue) in modes {
      let rootView = NavigationStack {
        FeedFilterSettingsView()
      }
      .environment(appState)
      .environment(AppStateManager.shared)
      .environment(\.fontManager, appState.fontManager)
      .environment(\.feedPreferenceEditorFactory, { _ in
        FeedPreferenceEditor(
          accountDID: Self.viewerDID,
          isCurrentAccount: { true },
          read: {
            FeedViewPreference(
              hideReplies: false,
              hideRepliesByUnfollowed: initialValue,
              hideRepliesByLikeCount: nil,
              hideReposts: false,
              hideQuotePosts: false
            )
          },
          write: { _, _ in nil },
          postsChangeNotification: false
        )
      })
      .modelContainer(container)

      let config = CatbirdSnapshotOracle.Config(
        viewportSize: CGSize(width: 402, height: 960),
        scale: 2.0,
        userInterfaceStyle: style,
        contentSizeCategory: .large,
        settlePasses: 10,
        settleDelayMilliseconds: 40
      )
      let auditContext = CatbirdDesignAuditContext(
        surface: "feed_filter_settings",
        profile: profileName,
        theme: style == .dark ? "dim" : "light",
        accent: "catbird",
        fontStyle: "system",
        dynamicType: "large",
        reduceTransparency: false,
        reduceMotion: false,
        highContrast: false
      )
      let result = try await CatbirdSnapshotOracle.captureAndAudit(
        rootView,
        config: config,
        auditContext: auditContext
      )
      #expect(!result.pngData.isEmpty)
      #expect(result.imageSize.width > 0 && result.imageSize.height > 0)
      let report = result.auditReport
      #expect(report.counts.nonAppFont == 0, "Unexpected non-app font violations for \(profileName): \(report.violations)")
      #expect(report.counts.accentLeak == 0, "Unexpected accent leak violations for \(profileName): \(report.violations)")
      #expect(report.counts.cornerRadius == 0, "Unexpected corner radius violations for \(profileName): \(report.violations)")
      #expect(report.counts.offGridSpacing == 0, "Unexpected off-grid spacing violations for \(profileName): \(report.violations)")
      #expect(report.counts.reduceTransparency == 0, "Unexpected reduce-transparency violations for \(profileName): \(report.violations)")
      let replyDetailsContrastViolations = report.violations.filter {
        $0.category == .surfaceContrast && $0.element != "All Posts"
      }
      #expect(replyDetailsContrastViolations.isEmpty, "Unexpected surface contrast violations for \(profileName): \(replyDetailsContrastViolations)")
      #expect(report.counts.a11yAudit == 0, "Unexpected accessibility violations for \(profileName): \(report.violations)")
    }
  }
  #endif

  // MARK: - Fixtures

  private func makePipelineHarness(
    initialItems: [AppBskyActorDefs.PreferencesForUnionArray]
  ) async throws -> (AppState, ReplyFilterPreferencesTransport, ModelContainer) {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self, DraftPost.self,
      configurations: configuration
    )
    let context = container.mainContext
    context.insert(AppSettingsModel(accountDID: Self.viewerDID))
    context.insert(Preferences(accountDID: Self.viewerDID))
    try context.save()
    let transport = ReplyFilterPreferencesTransport(items: initialItems)
    let client = await ATProtoClient(baseURL: URL(string: "https://reply-filter-fixture.invalid")!)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    appState.initializePreferencesManager(with: context)
    appState.preferencesManager.specificPreferencesTransport = transport.transport
    // Allow `PreferencesManager.configure(accountDID:)`'s bootstrap task to finish while `container` is live.
    for _ in 0..<10 { await Task.yield() }
    return (appState, transport, container)
  }

  private func makeTunerSettings(hideRepliesByUnfollowed: Bool) -> FeedTunerSettings {
    var settings = FeedTunerSettings(
      hideReplies: false,
      hideRepliesByUnfollowed: hideRepliesByUnfollowed,
      hideRepliesByLikeCount: nil,
      hideReposts: false,
      hideQuotePosts: false,
      hideNonPreferredLanguages: false,
      preferredLanguages: [],
      mutedUsers: [],
      blockedUsers: [],
      hideLinks: false,
      onlyTextPosts: false,
      onlyMediaPosts: false,
      hiddenPosts: [],
      currentUserDid: Self.viewerDID
    )
    settings.moderationPolicy = ModerationPolicy(
      accountDID: Self.viewerDID,
      serverAdultContentEnabled: true,
      contentLabelPrefs: [],
      labelerDIDs: [],
      labelerDefinitions: [:],
      isConfirmed: true
    )
    return settings
  }

  private func previewContext(hideUnfollowed: Bool) -> TrendingTopicPreviewPolicy.Context {
    TrendingTopicPreviewPolicy.Context(
      feedPreference: FeedViewPreference(
        hideReplies: false,
        hideRepliesByUnfollowed: hideUnfollowed,
        hideRepliesByLikeCount: nil,
        hideReposts: false,
        hideQuotePosts: false
      ),
      currentUserDID: Self.viewerDID
    )
  }

  private func makeProfile(did: String, followed: Bool) throws -> AppBskyActorDefs.ProfileViewBasic {
    let viewer: AppBskyActorDefs.ViewerState? = followed
      ? AppBskyActorDefs.ViewerState(
        muted: nil, mutedByList: nil, blockedBy: nil, blocking: nil, blockingByList: nil,
        following: try ATProtocolURI(uriString: "at://\(Self.viewerDID)/app.bsky.graph.follow/\(did.suffix(6))"),
        followedBy: nil, knownFollowers: nil, activitySubscription: nil
      )
      : nil
    return AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: did),
      handle: try Handle(handleString: "\(did.suffix(6)).test"),
      displayName: String(did.suffix(6)),
      pronouns: nil, avatar: nil, associated: nil, viewer: viewer,
      labels: [], createdAt: nil, verification: nil, status: nil, debug: nil
    )
  }

  private func makePostView(
    did: String,
    rkey: String,
    followed: Bool,
    replyParent: AppBskyFeedDefs.PostView? = nil,
    replyRoot: AppBskyFeedDefs.PostView? = nil,
    replyParentURI: ATProtocolURI? = nil,
    replyRootURI: ATProtocolURI? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let cid = CIDString(CID.fromDAGCBOR(Data("cid-\(did)-\(rkey)".utf8)))
    let replyRef: AppBskyFeedPost.ReplyRef?
    if let parent = replyParent, let root = replyRoot {
      replyRef = .init(
        root: .init(uri: root.uri, cid: root.cid),
        parent: .init(uri: parent.uri, cid: parent.cid)
      )
    } else if let parentURI = replyParentURI, let rootURI = replyRootURI {
      let placeholderCID = CIDString(CID.fromDAGCBOR(Data("cid-placeholder-\(rkey)".utf8)))
      replyRef = .init(
        root: .init(uri: rootURI, cid: placeholderCID),
        parent: .init(uri: parentURI, cid: placeholderCID)
      )
    } else {
      replyRef = nil
    }
    let record = AppBskyFeedPost(
      text: "Post \(rkey)",
      entities: nil, facets: nil, reply: replyRef, embed: nil,
      langs: nil, labels: nil, tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_750_000_000))
    )
    let thumb = URI(uriString: "https://cdn.example.test/\(rkey)-thumb.jpg")
    let full = URI(uriString: "https://cdn.example.test/\(rkey)-full.jpg")
    let imageEmbed = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedImagesView(
      .init(images: [.init(thumb: thumb, fullsize: full, alt: "alt", aspectRatio: nil)])
    )
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(rkey)"),
      cid: cid,
      author: try makeProfile(did: did, followed: followed),
      record: .knownType(record),
      embed: imageEmbed,
      bookmarkCount: nil, replyCount: 0, repostCount: 0, likeCount: 5, quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_750_000_000)),
      viewer: nil, labels: [], threadgate: nil, debug: nil
    )
  }

  private func makeReplyFeedViewPost(
    did: String,
    rkey: String,
    followed: Bool,
    parent: AppBskyFeedDefs.PostView,
    root: AppBskyFeedDefs.PostView,
    grandparentAuthor: AppBskyActorDefs.ProfileViewBasic? = nil
  ) throws -> AppBskyFeedDefs.FeedViewPost {
    let post = try makePostView(
      did: did, rkey: rkey, followed: followed,
      replyParent: parent, replyRoot: root
    )
    return AppBskyFeedDefs.FeedViewPost(
      post: post,
      reply: .init(
        root: .appBskyFeedDefsPostView(root),
        parent: .appBskyFeedDefsPostView(parent),
        grandparentAuthor: grandparentAuthor
      ),
      reason: nil, feedContext: nil, reqId: nil
    )
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<5_000 {
      if condition() { return }
      await Task.yield()
    }
    Issue.record("Timed out waiting for async reply-filter condition")
  }
}

@MainActor
private final class ReplyFilterPreferencesTransport {
  var items: [AppBskyActorDefs.PreferencesForUnionArray]
  var writeStatus = 200
  private(set) var writeCount = 0

  init(items: [AppBskyActorDefs.PreferencesForUnionArray]) {
    self.items = items
  }

  var homeFeedPref: AppBskyActorDefs.FeedViewPref? {
    items.compactMap { item in
      if case .feedViewPref(let pref) = item, pref.feed == "home" { return pref }
      return nil
    }.last
  }

  var transport: PreferencesManager.SpecificPreferencesTransport {
    PreferencesManager.SpecificPreferencesTransport(
      getPreferences: { self.items },
      putPreferences: { next in
        self.writeCount += 1
        guard (200..<300).contains(self.writeStatus) else { return self.writeStatus }
        self.items = next
        return self.writeStatus
      }
    )
  }
}
