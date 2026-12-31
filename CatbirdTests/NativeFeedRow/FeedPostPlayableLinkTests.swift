#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  /// Link cards with a player (YouTube, Spotify and so on) in a native row: which ones it takes, the
  /// space the "Play on" line needs, which must be the SwiftUI card's, and what a tap does.
  @MainActor
  @Suite("Feed post playable link")
  struct FeedPostPlayableLinkTests {
    private typealias MediaSettings = NativeFeedRowSupport.ExternalMediaSettings

    private static let youTube = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    private static let width: CGFloat = 402

    // MARK: - Which Links

    @Test("The reader's choice for the site decides what the card does")
    func treatmentFollowsConsent() throws {
      let video = try #require(URL(string: Self.youTube))
      let provider = try #require(ExternalMediaSite.provider(for: video))
      #expect(MediaSettings().treatment(for: video) == .consent)
      #expect(MediaSettings(consents: [provider: .undecided]).treatment(for: video) == .consent)
      #expect(MediaSettings(consents: [provider: .hide]).treatment(for: video) == .hosted)
      #expect(MediaSettings(consents: [provider: .allow]).treatment(for: video) == .player(siteName: "YouTube"))
      #expect(
        MediaSettings(playsInPosts: false, consents: [provider: .allow]).treatment(for: video) == .link)
      let article = try #require(URL(string: "https://example.com/article/1"))
      #expect(MediaSettings().treatment(for: article) == .link)
    }

    @Test("Hidden sites stay in the SwiftUI row")
    func hiddenSitesStayHosted() throws {
      let allowed = Dictionary(
        uniqueKeysWithValues: ExternalMediaProvider.allCases.map { ($0, ExternalMediaConsent.allow) })
      let hidden = allowed.mapValues { _ in ExternalMediaConsent.hide }
      let video = try Self.post(uri: Self.youTube)
      #expect(Self.classify(video, MediaSettings(consents: hidden)) == .hosted(.embed))
      #expect(Self.classify(video, MediaSettings(consents: allowed)) == .native)
      #expect(Self.classify(video, MediaSettings()) == .native)
    }

    private static func post(uri: String, postKey: String = "play", thumb: Bool = true) throws -> CachedFeedViewPost {
      let embed =
        thumb ? FeedRowTestPosts.externalEmbed(uri: uri) : FeedRowTestPosts.externalEmbed(uri: uri, thumb: nil)
      return try FeedRowTestPosts.cachedPost(text: "watch this", langs: ["en"], embed: embed, postKey: postKey)
    }

    private static func classify(
      _ post: CachedFeedViewPost, _ externalMedia: MediaSettings
    ) -> NativeFeedRowSupport {
      NativeFeedRowSupport.classify(
        post, moderation: .empty,
        settings: NativeFeedRowSupport.Settings(
          deviceLanguageCode: "en", preferredContentLanguages: ["en"],
          showLanguageIndicators: false, showReadingTimeEstimates: false, externalMedia: externalMedia))
    }

    // MARK: - The Card

    @Test("An allowed player shows its badge and line, and a tap opens the player in the card's place")
    func allowedPlayerCard() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let first = try Self.post(uri: Self.youTube, postKey: "first")
      let second = try Self.post(uri: Self.youTube, postKey: "second")
      context.show([first, second])
      let content = try context.content(of: first, width: Self.width)
      let layout = try #require(content.externalLayout)
      let line = try #require(layout.playLineFrame)
      let description = try #require(layout.descriptionFrame)
      #expect(line.minY > description.maxY)
      #expect(line.maxY < layout.frame.height)

      let typography = try #require(context.coordinator.typography)
      let cell = NativeFeedPostCell(frame: .zero)
      let row = try #require(context.coordinator.nativeRow(forPostID: first.id))
      Self.configure(cell, content, typography: typography, actions: context.coordinator.actions(for: row))
      let card = try #require(cell.externalEmbedViewForTesting)
      let badge = try #require(card.playBadgeForTesting)
      #expect(!badge.isHidden)
      #expect(badge.frame.size == CGSize(width: ControlHeight.lg, height: ControlHeight.lg))
      #expect(card.playLineForTesting?.isHidden == false)
      #expect(card.accessibilityLabel?.hasSuffix("Play on YouTube") == true)

      var reconfigures = 0
      context.coordinator.onNeedsReconfigure = { reconfigures += 1 }
      #expect(card.accessibilityActivate())
      #expect(card.accessibilityActivate())
      #expect(reconfigures == 1)
      #expect(context.coordinator.takeReconfigureRequest(postID: first.id))
      let playing = try context.content(of: first, width: Self.width)
      guard case .leaf(let leaf, nil)? = playing.embed, case .leaf(let frame, nil)? = playing.layout.embedLayout else {
        Issue.record("Expected the player in place of the card")
        return
      }
      #expect(leaf.id.variant == "player")
      #expect(frame.height > frame.width * 9 / 16, "the player is 16:9 under its bar")
      guard case .external? = try context.content(of: second, width: Self.width).embed else {
        Issue.record("Another row with the same link must keep its card")
        return
      }

      // The same cell draws the player and, once it is closed, the card again.
      Self.configure(cell, playing, typography: typography, actions: context.coordinator.actions(for: row))
      #expect(card.isHidden)
      #expect(cell.leafIDsForTesting == [leaf.id])

      context.show([second])
      context.show([first, second])
      guard case .external? = try context.content(of: first, width: Self.width).embed else {
        Issue.record("A row that left the feed starts with its card")
        return
      }
    }

    @Test("A site not asked about yet has a plain card, and a tap asks instead of playing or opening")
    func undecidedSiteAsks() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try Self.post(uri: Self.youTube)
      context.show([post])
      let content = try context.content(of: post, width: Self.width)
      #expect(content.externalLayout?.playLineFrame == nil)
      guard case .external(let external)? = content.embed else {
        Issue.record("Expected a link card")
        return
      }
      #expect(external.playAttributedText == nil)
      #expect(external.asksToPlay)
      let row = try #require(context.coordinator.nativeRow(forPostID: post.id))
      let play = try #require(context.coordinator.actions(for: row).playExternalForRow)
      play(post.id, .main)
      #expect(context.coordinator.externalMediaQuestion?.provider == .youtube)
      #expect(!context.coordinator.takeReconfigureRequest(postID: post.id))
      guard case .external? = try context.content(of: post, width: Self.width).embed else {
        Issue.record("The card must stay until the reader answers")
        return
      }
    }

    @Test("A reused card drops the badge and line for a plain link, and opens it")
    func reusedCardDropsPlayer() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let video = try Self.post(uri: Self.youTube, postKey: "video")
      let article = try Self.post(uri: "https://example.com/article/1", postKey: "article")
      context.show([video, article])
      let typography = try #require(context.coordinator.typography)
      var opened: [URL] = []
      var played = 0
      let actions = NativeFeedRowActions(
        openPost: { _ in }, openProfile: { _ in }, openLink: { opened.append($0) },
        actionBar: { _ in NativeFeedRowTestFactory.noOpActionBarActions }, optionsMenu: { _ in [] },
        layoutWidthChanged: { _, _ in }, playExternalForRow: { _, _ in played += 1 })
      let cell = NativeFeedPostCell(frame: .zero)
      Self.configure(
        cell, try context.content(of: video, width: Self.width), typography: typography, actions: actions)
      let card = try #require(cell.externalEmbedViewForTesting)
      #expect(card.accessibilityActivate())
      #expect(played == 1)
      #expect(opened.isEmpty)

      cell.prepareForReuse()
      Self.configure(
        cell, try context.content(of: article, width: Self.width), typography: typography, actions: actions)
      #expect(card.playBadgeForTesting?.isHidden == true)
      #expect(card.playLineForTesting?.isHidden == true)
      #expect(card.accessibilityLabel?.contains("Play on") == false)
      #expect(card.accessibilityActivate())
      #expect(played == 1)
      #expect(opened == [URL(string: "https://example.com/article/1")])
    }

    // MARK: - Parity

    private struct ParityCase: CustomTestStringConvertible, Sendable {
      let name: String
      var thumb = true
      var width: CGFloat = 402
      var contentSize = UIContentSizeCategory.large
      var dynamicTypeSize = DynamicTypeSize.large

      var testDescription: String { name }

      static let all: [ParityCase] = [
        ParityCase(name: "thumbnail"),
        ParityCase(name: "no thumbnail", thumb: false),
        ParityCase(
          name: "thumbnail, large text", width: 320, contentSize: .accessibilityMedium,
          dynamicTypeSize: .accessibility1),
        ParityCase(
          name: "no thumbnail, large text", thumb: false, width: 320, contentSize: .accessibilityMedium,
          dynamicTypeSize: .accessibility1)
      ]
    }

    #if DEBUG
      @Test("The card is as tall as the SwiftUI card", arguments: ParityCase.all)
      private func heightMatchesHostedCard(parity: ParityCase) async throws {
        let previousOverride = FontManager.overrideContentSizeCategory
        FontManager.overrideContentSizeCategory = parity.contentSize
        AppUIFont.clearCache()
        defer {
          FontManager.overrideContentSizeCategory = previousOverride
          AppUIFont.clearCache()
        }
        let context = try await PreparedRowContext(consent: .allow, contentSize: parity.contentSize)
        defer { context.tearDown() }
        let post = try Self.post(uri: Self.youTube, thumb: parity.thumb)
        context.show([post])
        let layout = try #require(try context.content(of: post, width: parity.width).externalLayout)
        #expect(layout.playLineFrame != nil)

        guard case .appBskyEmbedExternalView(let view)? = try post.feedViewPost.post.embed else {
          Issue.record("Expected a link embed")
          return
        }
        let host = UIHostingController(
          rootView: ExternalEmbedView(external: view.external, shouldBlur: false, postID: post.id)
            .environment(context.appState)
            .environment(context.sceneContext)
            .environment(\.appSettings, context.appState.appSettings)
            .environment(\.fontManager, context.appState.fontManager)
            .environment(\.dynamicTypeSize, parity.dynamicTypeSize)
            .fixedSize(horizontal: false, vertical: true))
        let hosted = host.sizeThatFits(
          in: CGSize(width: layout.frame.width, height: .greatestFiniteMagnitude)
        ).height
        #expect(abs(hosted - layout.frame.height) < 0.5, "native \(layout.frame.height) hosted \(hosted)")
      }
    #endif

    // MARK: - Fixtures

    private static func configure(
      _ cell: NativeFeedPostCell, _ content: NativeFeedRowContent, typography: FeedRowTypography,
      actions: NativeFeedRowActions
    ) {
      cell.configure(content, typography: typography, actions: actions, shadowUpdates: nil)
      cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
      cell.layoutIfNeeded()
    }
  }

  extension NativeFeedRowContent {
    fileprivate var externalLayout: FeedRowEmbedLayout.ExternalLayout? {
      guard case .external(let external)? = layout.embedLayout else { return nil }
      return external
    }
  }
#endif
