#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  /// Every kind of post shows in a UIKit row with everything the SwiftUI post shows for it, and nothing the
  /// reader does replaces the row's cell.
  @MainActor
  @Suite("Feed row post types", .serialized)
  struct FeedRowPostTypesTests {
    private typealias F = RenderingFixtures
    private static let width: CGFloat = 402

    // MARK: - Header and Banners

    @Test("A pinned post shows its line above the post, which is no button", arguments: [true, false])
    func pinned(byReason: Bool) async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(asPin: byReason, pinned: !byReason)
      let (cell, content) = try Self.cell(showing: post, in: context)
      let frame = try #require(content.layout.pinnedBannerFrame)
      #expect(frame.maxY < content.layout.avatarFrame.minY)
      let banner = try #require(cell.pinnedBannerViewForTesting)
      #expect(!banner.isHidden)
      #expect(banner.accessibilityLabel == "Pinned")
      #expect(!banner.isUserInteractionEnabled)
    }

    @Test("A long post shows its reading time beside the options button, if the setting is on")
    func readingTime() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(text: String(repeating: "word ", count: 220), langs: ["en"])
      let (_, without) = try Self.cell(showing: post, in: context)
      #expect(without.layout.extraFrames.readingTime == nil)

      context.appState.appSettings.showReadingTimeEstimates = true
      let (cell, content) = try Self.cell(showing: post, in: context)
      let frame = try #require(content.layout.extraFrames.readingTime)
      #expect(frame.maxX <= content.layout.optionsButtonFrame.minX)
      #expect(frame.minX > content.layout.timeFrame.maxX)
      #expect(cell.readingTimeLabelForTesting?.text == "2 min read")
      #expect(cell.readingTimeLabelForTesting?.isHidden == false)
    }

    @Test("A topic stands between the header and the text")
    func topic() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(topic: "Photography")
      let (cell, content) = try Self.cell(showing: post, in: context)
      let frame = try #require(content.layout.extraFrames.leaves[.topic])
      #expect(frame.height >= ControlHeight.minHitTarget)
      #expect(frame.minY >= content.layout.nameFrame.maxY)
      #expect(frame.maxY < content.layout.textFrame.minY)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.topic])
    }

    @Test("A live author's avatar has its ring, and a reused cell drops it")
    func liveAuthor() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let (cell, _) = try Self.cell(showing: try FeedRowTestPosts.cachedPost(authorIsLive: true), in: context)
      #expect(cell.avatarViewForTesting.showsLiveRing)
      cell.prepareForReuse()
      #expect(!cell.avatarViewForTesting.showsLiveRing)
    }

    // MARK: - Threads

    @Test("A thread shows every post, joined by lines, with no post replaced")
    func expandedThread() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let thread = try Self.thread(count: 3)
      let (cell, content) = try Self.cell(showing: thread, in: context)
      #expect(content.earlier.count == 1)
      let first = try #require(content.layout.earlierLayouts.first?.section)
      let second = try #require(content.layout.parentPostLayout)
      let firstLine = try #require(content.layout.earlierLayouts.first?.threadLineFrame)
      let secondLine = try #require(content.layout.threadLineFrame)
      #expect(first.postContainerFrame.maxY + FeedRowMetrics.parentPostBottom == second.postContainerFrame.minY)
      #expect(firstLine.minY > first.avatarFrame.maxY)
      #expect(firstLine.maxY <= second.avatarFrame.minY)
      #expect(secondLine.minY > second.avatarFrame.maxY)
      #expect(second.postContainerFrame.maxY < content.layout.avatarFrame.minY)
      #expect(content.layout.height > content.layout.actionBarFrame.maxY)

      let texts = cell.earlierSectionsForTesting.map(\.textViewForTesting.attributedText?.string)
      #expect(texts == ["Thread post 0"])
      #expect(cell.parentSectionViewForTesting?.textViewForTesting.attributedText?.string == "Thread post 1")
      #expect(cell.textViewForTesting.attributedText?.string == "Thread post 2")
      #expect(cell.shownPostURIs.count == 3)
      #expect(cell.leafIDsForTesting.isEmpty)

      cell.prepareForReuse()
      #expect(cell.earlierSectionsForTesting.isEmpty)
    }

    @Test("A long thread shows its first post, the way to the hidden ones, and its last two")
    func collapsedThread() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let thread = try Self.thread(count: 6, hidden: 3)
      let (cell, content) = try Self.cell(showing: thread, in: context)
      #expect(content.earlier.count == 2)
      let root = try #require(content.layout.earlierLayouts.first?.section)
      let separator = try #require(content.layout.earlierLayouts.last?.noticeFrame)
      let parent = try #require(content.layout.parentPostLayout)
      #expect(separator.minY == root.postContainerFrame.maxY)
      #expect(separator.height >= ControlHeight.minHitTarget)
      #expect(parent.postContainerFrame.minY == separator.maxY)
      #expect(cell.earlierSectionsForTesting.first?.textViewForTesting.attributedText?.string == "Thread post 0")
      #expect(cell.parentSectionViewForTesting?.textViewForTesting.attributedText?.string == "Thread post 4")
      #expect(cell.textViewForTesting.attributedText?.string == "Thread post 5")
      #expect(cell.leafIDsForTesting.map(\.slot) == [.post])
    }

    @Test("A post further up a thread opens itself, and one in the thread's gap opens nothing")
    func threadTaps() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let (cell, content) = try Self.cell(showing: try Self.thread(count: 6, hidden: 3), in: context)
      let root = try #require(content.layout.earlierLayouts.first?.section)
      let separator = try #require(content.layout.earlierLayouts.last?.noticeFrame)
      let inRoot = CGPoint(x: root.textFrame.midX, y: root.textFrame.midY)
      #expect(cell.tapTargetPost(at: inRoot)?.uri.uriString().hasSuffix("/thread-0") == true)
      #expect(cell.tapTargetPost(at: CGPoint(x: separator.maxX - 1, y: separator.midY)) == nil)
    }

    // MARK: - Missing and Blocked Posts

    @Test("A reply to a missing or blocked post says so above the reply", arguments: [true, false])
    func unavailableParent(isMissing: Bool) async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(
        text: "orphaned", asReply: true, replyParentNotFound: isMissing, replyParentBlocked: !isMissing)
      let (cell, content) = try Self.cell(showing: post, in: context)
      let notice = try #require(content.layout.earlierLayouts.first?.noticeFrame)
      #expect(notice.height > 20)
      #expect(notice.maxY < content.layout.avatarFrame.minY)
      #expect(content.parentPost == nil)
      #expect(cell.leafIDsForTesting.count == 1)
      #expect(cell.textViewForTesting.attributedText?.string == "orphaned")
    }

    @Test("The post of an author who blocked the reader gives way to the blocked card")
    func blockedByAuthor() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(text: "secret", authorBlockedViewer: true)
      let (cell, content) = try Self.cell(showing: post, in: context)
      #expect(content.text.length == 0, "the blocked post's words must not reach the cell")
      #expect(content.avatarURL == nil)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.card])
      #expect(cell.actionBarForTesting.isHidden)
      #expect(cell.headerViewForTesting.isHidden)
      #expect(cell.textViewForTesting.isHidden)
      let card = try #require(content.layout.extraFrames.leaves[.card])
      #expect(card.minX > content.layout.avatarFrame.maxX)
      #expect(content.layout.height > card.maxY)

      // The cell shows the next post in full.
      let next = try FeedRowTestPosts.cachedPost(text: "open", postKey: "next")
      let row = try Self.content(of: next, in: context)
      cell.prepareForReuse()
      cell.configure(
        row, typography: try #require(context.coordinator.typography), actions: context.coordinator.sharedActions())
      #expect(!cell.actionBarForTesting.isHidden)
      #expect(!cell.headerViewForTesting.isHidden)
      #expect(!cell.textViewForTesting.isHidden)
      #expect(cell.leafIDsForTesting.isEmpty)
    }

    @Test("A record that is no post says it can't be shown, and stored data that can't be read leaves no row")
    func unreadable() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let (cell, _) = try Self.cell(showing: try FeedRowTestPosts.cachedPostWithForeignRecord(), in: context)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.card])
      #expect(!cell.avatarViewForTesting.isAccessibilityElement)

      let broken = try FeedRowTestPosts.cachedPost()
      broken.serializedPost = Data("not a feed post".utf8)
      context.show([broken])
      #expect(context.coordinator.nativeRow(forPostID: broken.id) == nil)
      cell.showNothing()
      #expect(cell.contentView.isHidden)
    }

    // MARK: - Embeds

    @Test("An embed the row does not draw is drawn below the text at its own height")
    func unusualEmbed() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let missing = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedRecordView(
        AppBskyEmbedRecord.View(
          record: .appBskyEmbedRecordViewNotFound(
            AppBskyEmbedRecord.ViewNotFound(
              uri: try ATProtocolURI(uriString: "at://did:plc:gone/app.bsky.feed.post/1"), notFound: true))))
      let post = try FeedRowTestPosts.cachedPost(text: "quoting", embed: missing)
      let (cell, content) = try Self.cell(showing: post, in: context)
      guard case .leaf(let frame, nil)? = content.layout.embedLayout else {
        Issue.record("Expected a SwiftUI embed")
        return
      }
      #expect(frame.height > 20)
      #expect(frame.minY > content.layout.textFrame.maxY)
      #expect(content.layout.actionBarFrame.minY > frame.maxY)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.embed])
    }

    @Test("A row with a SwiftUI view is not laid out off the main actor, where its height is unknown")
    func preparationLeavesMeasuring() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let topic = try FeedRowTestPosts.cachedPost(topic: "Photography", postKey: "topic")
      let plain = try FeedRowTestPosts.cachedPost(postKey: "plain")
      context.show([topic, plain])
      context.coordinator.prepareRows(forPostIDs: [topic.id, plain.id], boundsWidth: Self.width)
      await context.coordinator.preparer.waitForPreparationForTesting()
      #expect(context.coordinator.layoutStore.cachedCount == 1)
      let before = context.coordinator.layoutStore.computedOnCallCount
      _ = try context.content(of: plain, width: Self.width)
      #expect(context.coordinator.layoutStore.computedOnCallCount == before)
      _ = try context.content(of: topic, width: Self.width)
      #expect(context.coordinator.layoutStore.computedOnCallCount == before + 1)
    }

    // MARK: - Smart Filters

    @Test("A post a Smart Filter collapses shows only the notice")
    func collapsedBySmartFilter() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(text: "collapsed words", withImageEmbed: true, asReply: true)
      let (_, open) = try Self.cell(showing: post, in: context)
      post.smartFilterCollapseRuleID = "rule"
      let (cell, content) = try Self.cell(showing: post, in: context)
      #expect(content.layout.height < open.layout.height / 2)
      #expect(content.text.length == 0)
      #expect(content.embed == nil)
      #expect(content.parentPost == nil)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.post])
      #expect(cell.avatarViewForTesting.isHidden)
      #expect(cell.actionBarForTesting.isHidden)
    }

    // MARK: - Moderation

    /// The accounts in these tests have the default policy: adult content off, no labelers of their own.
    @Test("A post moderators hide shows the hidden row and none of the post")
    func hiddenPost() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try Self.labeled("!hide")
      let (cell, content) = try Self.cell(showing: post, in: context)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.post])
      #expect(cell.avatarViewForTesting.isHidden)
      #expect(cell.headerViewForTesting.isHidden)
      #expect(cell.textViewForTesting.isHidden)
      #expect(content.embed == nil)
      #expect(content.layout.height > 40)
    }

    @Test("A warning conceals the words and embed until the reader shows them, in the same cell")
    func bodyGate() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try Self.labeled("!warn", uri: "at://did:web:bob.test/app.bsky.feed.post/warned")
      let (cell, closed) = try Self.cell(showing: post, in: context)
      #expect(cell.leafIDsForTesting.map(\.slot) == [.gate])
      #expect(cell.textViewForTesting.isHidden)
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

      let opened = try Self.content(of: post, in: context)
      cell.configure(
        opened, typography: try #require(context.coordinator.typography), actions: context.coordinator.sharedActions())
      #expect(!cell.textViewForTesting.isHidden)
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
      let chips = try Self.row(
        of: try F.post(labels: [try F.label("custom", src: F.customLabelerDID)], embed: F.imageEmbed),
        policy: F.customLabelerPolicy(blurs: "none", severity: "alert"), in: context)
      #expect(chips.extras?.moderation.chips.isEmpty == false)
      #expect(chips.needsMeasuring)
      guard case .images? = chips.embed else {
        Issue.record("A label that hides nothing must not take the images out of UIKit")
        return
      }

      let warnAll = F.policy(
        labels: ["porn": "warn", "sexual": "warn", "nudity": "warn", "graphic-media": "warn"])
      let avatar = try Self.row(
        of: try F.post(author: try F.profile(labels: [try F.accountLabel("porn")])), policy: warnAll, in: context)
      #expect(avatar.extras?.moderation.concealsAvatar == true)

      let media = try Self.row(
        of: try F.post(labels: [try F.label("porn")], embed: F.imageEmbed), policy: warnAll, in: context)
      guard case .leaf? = media.embed else {
        Issue.record("Concealed media must stay behind PostEmbed's gate")
        return
      }
    }

    @Test("A concealed avatar requests no picture")
    func concealedAvatar() {
      let view = FeedPostAvatarView(frame: CGRect(x: 0, y: 0, width: 48, height: 48))
      view.showConcealed(disc: .systemGray5, accessibilityLabel: "Bob, view profile")
      #expect(view.displayedImage == nil)
      #expect(view.isShowingPlaceholderGlyph)
      #expect(view.accessibilityLabel == "Bob, view profile")
    }

    // MARK: - Helpers

    private static func content(
      of post: CachedFeedViewPost, in context: PreparedRowContext
    ) throws -> NativeFeedRowContent {
      context.show([post])
      return try context.content(of: post, width: width)
    }

    /// A cell laid out for `post` as the feed does.
    private static func cell(
      showing post: CachedFeedViewPost, in context: PreparedRowContext
    ) throws -> (NativeFeedPostCell, NativeFeedRowContent) {
      let content = try content(of: post, in: context)
      let cell = NativeFeedPostCell(frame: CGRect(x: 0, y: 0, width: width, height: content.layout.height))
      cell.configure(
        content, typography: try #require(context.coordinator.typography), actions: context.coordinator.sharedActions())
      cell.layoutIfNeeded()
      return (cell, content)
    }

    private static func labeled(_ label: String, uri: String = F.postURI) throws -> CachedFeedViewPost {
      let post = try F.post(uri: uri, labels: [try F.label(label, uri: uri)], embed: F.imageEmbed)
      let entry = AppBskyFeedDefs.FeedViewPost(post: post, reply: nil, reason: nil, feedContext: nil, reqId: nil)
      return try #require(CachedFeedViewPost(from: entry, feedType: "timeline"))
    }

    /// The row the feed builds for `post` under `policy`, with the context's other settings.
    private static func row(
      of post: AppBskyFeedDefs.PostView, policy: ModerationPolicy, in context: PreparedRowContext
    ) throws -> NativeFeedRowCoordinator.Row {
      let base = try #require(context.coordinator.preparer.delegate?.preparationSettings)
      let settings = NativeFeedRowCoordinator.Settings(
        support: base.support, policy: policy, typography: base.typography, linkStyle: base.linkStyle,
        hideBadges: base.hideBadges, maxContentWidth: base.maxContentWidth, displayScale: base.displayScale,
        colors: base.colors, actionBarFonts: base.actionBarFonts, reduceMotion: base.reduceMotion)
      let entry = AppBskyFeedDefs.FeedViewPost(post: post, reply: nil, reason: nil, feedContext: nil, reqId: nil)
      let cached = try #require(CachedFeedViewPost(from: entry, feedType: "timeline"))
      let decision = NativeFeedRowCoordinator.decide(
        postID: cached.id, entry: NativeFeedRowSupport.Entry(cached), signature: FeedPostContentSignature(cached),
        settings: settings)
      guard case .native(let row) = decision else { throw CocoaError(.coderReadCorrupt) }
      return row
    }

    /// A thread shown as one row: every post, or with `hidden` posts left out after the first.
    private static func thread(count: Int, hidden: Int = 0) throws -> CachedFeedViewPost {
      let items = try (0..<count).map { index -> FeedSliceItem in
        let cached = try FeedRowTestPosts.cachedPost(
          text: "Thread post \(index)", langs: ["en"], postKey: "thread-\(index)")
        let post = try cached.feedViewPost.post
        return FeedSliceItem(post: post, record: try #require(post.record.decoded(AppBskyFeedPost.self)))
      }
      let cached = try FeedRowTestPosts.cachedPost(
        text: "Thread post \(count - 1)", langs: ["en"], postKey: "thread-\(count - 1)")
      cached.threadDisplayMode = hidden > 0 ? "collapsed" : "expanded"
      cached.threadHiddenCount = hidden
      cached.serializedSliceItems = try JSONEncoder().encode(items)
      return cached
    }
  }
#endif
