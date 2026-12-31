#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  private typealias Fixtures = RenderingFixtures

  /// What a UIKit feed row shows of a post that a Smart Filter collapses or moderation covers.
  @MainActor
  @Suite("Feed row moderation and Smart Filters", .serialized)
  struct FeedRowCoveredPostTests {
    // MARK: - Smart Filters

    @Test("A post a Smart Filter collapses shows only the card")
    func collapsedBySmartFilter() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(text: "collapsed words", withImageEmbed: true, asReply: true)
      let (_, open) = try RowFixture.cell(showing: post, in: context)
      post.smartFilterCollapseRuleID = "rule"
      let (cell, content) = try RowFixture.cell(showing: post, in: context)
      #expect(content.layout.height < open.layout.height / 2)
      #expect(content.text.length == 0)
      #expect(content.embed == nil)
      #expect(content.parentPost == nil)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.post])
      #expect(cell.avatarViewForTesting.isHidden)
      #expect(cell.actionBarForTesting.isHidden)

      post.smartFilterCollapseRuleID = "other"
      let (other, _) = try RowFixture.cell(showing: post, in: context)
      #expect(
        other.leafIDsForTesting.map(\.variant) == ["collapsed-other"], "the card names the rule that hid the post")
    }

    // MARK: - Moderation

    /// The accounts in these tests have the default policy: adult content off, no labelers of their own.
    @Test("A post moderators hide shows the hidden row and none of the post")
    func hiddenPost() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try RowFixture.labeled("!hide")
      let (cell, content) = try RowFixture.cell(showing: post, in: context)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.post])
      #expect(cell.avatarViewForTesting.isHidden)
      #expect(cell.headerViewForTesting.isHidden)
      #expect(cell.textViewForTesting.isHidden)
      #expect(content.embed == nil)
      #expect(content.layout.height > 40)
    }

    @Test("A covered post's video is not loaded ahead", arguments: [("!hide", false), ("!warn", false), ("test", true)])
    func coveredVideo(label: String, loadsAhead: Bool) async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try RowFixture.labeled(
        label, uri: "at://did:web:bob.test/app.bsky.feed.post/video", embed: FeedRowTestPosts.videoEmbed())
      _ = try RowFixture.cell(showing: post, in: context)
      #expect((context.coordinator.cachedVideoModel(forPostID: post.id) != nil) == loadsAhead)
    }

    @Test("A warning conceals the words and embed until the reader shows them, in the same cell")
    func bodyGate() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try RowFixture.labeled("!warn", uri: "at://did:web:bob.test/app.bsky.feed.post/warned")
      let (cell, closed) = try RowFixture.cell(showing: post, in: context)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.gate])
      #expect(cell.textViewForTesting.isHidden)
      #expect(!RowFixture.isRead(cell.textViewForTesting, in: cell))
      #expect(closed.embed == nil, "nothing behind the gate may load")
      #expect(!cell.headerViewForTesting.isHidden)
      #expect(!cell.actionBarForTesting.isHidden)

      let feedPost = try post.feedViewPost.post
      let moderation = PostModerationPresentation.make(post: feedPost, policy: context.appState.moderationPolicy)
      let subject = feedPost.uri.uriString()
      ModerationRevealStore.shared.setRevealed(
        true, ui: moderation.body, gate: .body, subject: subject, accountDID: context.appState.userDID)
      defer {
        ModerationRevealStore.shared.setRevealed(
          false, ui: moderation.body, gate: .body, subject: subject, accountDID: context.appState.userDID)
      }
      try await Task.sleep(for: .milliseconds(50))
      #expect(context.coordinator.takeReconfigureRequest(postID: post.id), "the row must follow the choice")

      let opened = try RowFixture.content(of: post, in: context)
      cell.configure(
        opened, typography: try #require(context.coordinator.typography), actions: context.coordinator.sharedActions())
      #expect(!cell.textViewForTesting.isHidden)
      #expect(RowFixture.isRead(cell.textViewForTesting, in: cell), "VoiceOver must reach the shown words")
      #expect(opened.embed != nil)
      #expect(opened.layout.height > closed.layout.height)
      let bar = try #require(opened.layout.extraFrames.leaves[.gate])
      #expect(bar.maxY < opened.layout.textFrame.minY)
      #expect(cell.leafIDsForTesting.contains { $0.slot == .gate })
    }

    @Test("Label chips, a concealed avatar and concealed media are resolved for the row")
    func labelsAvatarAndMedia() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      context.show([])
      let chips = try RowFixture.row(
        of: try Fixtures.post(
          labels: [try Fixtures.label("custom", src: Fixtures.customLabelerDID)], embed: Fixtures.imageEmbed),
        policy: Fixtures.customLabelerPolicy(blurs: "none", severity: "alert"), in: context)
      #expect(chips.extras?.moderation.chips.isEmpty == false)
      #expect(chips.needsMeasuring)
      guard case .images? = chips.embed else {
        Issue.record("A label that hides nothing must not take the images out of UIKit")
        return
      }

      let warnAll = Fixtures.policy(
        labels: ["porn": "warn", "sexual": "warn", "nudity": "warn", "graphic-media": "warn"])
      let avatar = try RowFixture.row(
        of: try Fixtures.post(author: Self.pictured(labels: [try Fixtures.accountLabel("porn")])),
        policy: warnAll, in: context)
      #expect(avatar.extras?.moderation.concealsAvatar == true)
      #expect(avatar.avatarURL == nil, "a concealed photo must not be requested")
      let open = try RowFixture.row(
        of: try Fixtures.post(author: Self.pictured(labels: nil)), policy: warnAll, in: context)
      #expect(open.avatarURL != nil)

      let media = try RowFixture.row(
        of: try Fixtures.post(labels: [try Fixtures.label("porn")], embed: Fixtures.imageEmbed),
        policy: warnAll, in: context)
      guard case .leaf? = media.embed else {
        Issue.record("Concealed media must stay behind PostEmbed's gate")
        return
      }
    }

    @Test("A hidden post does not name who liked it")
    func hiddenPostLikers() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      context.show([])
      func shown(labels: [ComAtprotoLabelDefs.Label]) throws -> (NativeFeedPostCell, NativeFeedRowContent) {
        let row = try RowFixture.row(
          of: try Self.likedByFriend(labels: labels), policy: Fixtures.policy(labels: [:]), in: context)
        let content = try #require(context.coordinator.content(for: row, width: RowFixture.width))
        return (try RowFixture.cell(drawing: content, in: context), content)
      }
      let (openCell, open) = try shown(labels: [])
      #expect(openCell.knownLikersControlForTesting?.isHidden == false)
      let (hiddenCell, hidden) = try shown(labels: [try Fixtures.label("!hide")])
      #expect(hidden.layout.extraFrames.replacesPost)
      #expect(hiddenCell.knownLikersControlForTesting?.isHidden != false)
      #expect(hidden.layout.height < open.layout.height)
    }

    private static func pictured(labels: [ComAtprotoLabelDefs.Label]?) throws -> AppBskyActorDefs.ProfileViewBasic {
      AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: Fixtures.authorDID), handle: try Handle(handleString: "bob.test"),
        displayName: "Bob", avatar: URI(uriString: "https://cdn.example.test/bob.jpg"), labels: labels)
    }

    private static func likedByFriend(labels: [ComAtprotoLabelDefs.Label]) throws -> AppBskyFeedDefs.PostView {
      let post = try Fixtures.post(labels: labels)
      let likers = AppBskyFeedDefs.KnownLikers(count: 1, actors: [try Fixtures.profile(did: "did:web:alice.test")])
      return AppBskyFeedDefs.PostView(
        uri: post.uri, cid: post.cid, author: post.author, record: post.record, indexedAt: post.indexedAt,
        viewer: AppBskyFeedDefs.ViewerState(knownLikers: likers), labels: labels)
    }

    @Test("A concealed avatar requests no picture")
    func concealedAvatar() {
      let view = FeedPostAvatarView(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
      view.showConcealed(disc: .systemGray5, accessibilityLabel: "Bob, view profile")
      #expect(view.displayedImage == nil)
      #expect(view.isShowingPlaceholderGlyph)
      #expect(view.accessibilityLabel == "Bob, view profile")
    }
  }
#endif
