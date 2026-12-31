#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  /// Tenor, Giphy and Klipy links in a native row: which ones it takes, the video each link means, the
  /// space the GIF gets, which must be the SwiftUI row's, and what happens when it does not load.
  @MainActor
  @Suite("Feed post linked GIF")
  struct FeedPostLinkedGifTests {
    private typealias MediaSettings = NativeFeedRowSupport.ExternalMediaSettings

    private static let tenor = "https://media.tenor.com/abc123AAAAC/cat.gif?ww=480&hh=270"
    private static let giphy = "https://media.giphy.com/media/abc123/giphy.gif"
    private static let klipy = "https://static.klipy.com/ii/a1/b2/cat.gif?ww=300&hh=600&mp4=catvideo"
    private static let stillKlipy = "https://static.klipy.com/ii/a1/b2/cat.gif"
    private static let links = [tenor, giphy, klipy]
    private static let width: CGFloat = 402

    // MARK: - The Link

    @Test("A Tenor link names its video and size")
    func tenorLink() throws {
      let url = try #require(URL(string: Self.tenor))
      let gif = try #require(ExternalGif(url: url))
      #expect(gif.source == .tenor)
      #expect(gif.videoURL.absoluteString == "https://media.tenor.com/abc123AAAPo/video.mp4")
      #expect(abs(gif.aspectRatio - 480.0 / 270.0) < 0.0001)
      #expect(gif.videoURLIsGuessed)
      #expect(gif.videoID(postID: "post") == "post-tenor-\(Self.tenor)")
    }

    @Test(
      "Every form of a Giphy link names the same video",
      arguments: [
        "https://media.giphy.com/media/abc123/giphy.gif", "https://giphy.com/gifs/happy-cat-abc123",
        "https://giphy.com/embed/abc123"
      ])
    func giphyLink(link: String) throws {
      let url = try #require(URL(string: link))
      let gif = try #require(ExternalGif(url: url))
      #expect(gif.source == .giphy)
      #expect(gif.videoURL.absoluteString == "https://media.giphy.com/media/abc123/giphy.mp4")
      #expect(gif.aspectRatio == 1)
      #expect(gif.videoID(postID: "post") == "post-giphy-abc123")
    }

    @Test("A Klipy link names its video, or has none")
    func klipyLink() throws {
      let url = try #require(URL(string: Self.klipy))
      let gif = try #require(ExternalGif(url: url))
      #expect(gif.source == .klipy)
      #expect(gif.videoURL.path == "/ii/a1/b2/catvideo.mp4")
      #expect(gif.aspectRatio == 0.5)
      #expect(!gif.videoURLIsGuessed)
      let direct = try #require(URL(string: "https://static.klipy.com/ii/a1/b2/cat.mp4"))
      #expect(ExternalGif(url: direct)?.videoURL == direct)
      #expect(ExternalGif(url: try #require(URL(string: Self.stillKlipy))) == nil)
    }

    @Test("Other links are no GIF, and a size that makes no sense counts as square")
    func otherLinks() throws {
      #expect(ExternalGif(url: try #require(URL(string: "https://example.com/cat.gif"))) == nil)
      let flat = try #require(URL(string: "https://media.tenor.com/abc123AAAAC/cat.gif?ww=480&hh=0"))
      #expect(ExternalGif(url: flat)?.aspectRatio == 1)
    }

    // MARK: - Which Posts

    @Test("The reader's choice for the site decides what a GIF link does", arguments: FeedPostLinkedGifTests.links)
    func treatmentFollowsConsent(link: String) throws {
      let url = try #require(URL(string: link))
      let provider = try #require(ExternalMediaSite.provider(for: url))
      #expect(MediaSettings().treatment(for: url) == .consent)
      #expect(MediaSettings(consents: [provider: .hide]).treatment(for: url) == .hosted)
      #expect(MediaSettings(consents: [provider: .allow]).treatment(for: url) == .gif)
      #expect(MediaSettings(playsInPosts: false, consents: [provider: .allow]).treatment(for: url) == .gif)
    }

    @Test("Only a GIF with a video, outside a quoted post, is native")
    func whichPostsAreNative() throws {
      func support(_ embed: AppBskyFeedDefs.PostViewEmbedUnion) throws -> NativeFeedRowSupport {
        let consents = Dictionary(
          uniqueKeysWithValues: ExternalMediaProvider.allCases.map { ($0, ExternalMediaConsent.allow) })
        return NativeFeedRowSupport.classify(
          try FeedRowTestPosts.cachedPost(text: "look", langs: ["en"], embed: embed), moderation: .empty,
          settings: NativeFeedRowSupport.Settings(
            deviceLanguageCode: "en", preferredContentLanguages: ["en"],
            showLanguageIndicators: false, showReadingTimeEstimates: false,
            externalMedia: MediaSettings(consents: consents)))
      }
      #expect(try support(FeedRowTestPosts.externalEmbed(uri: Self.tenor)) == .native)
      #expect(try support(FeedRowTestPosts.recordWithExternalEmbed(uri: Self.tenor)) == .native)
      #expect(try support(FeedRowTestPosts.externalEmbed(uri: Self.stillKlipy)) == .hosted(.embed))
      let quoted = try FeedRowTestPosts.quoteEmbed(withExternal: true, externalURI: Self.tenor)
      #expect(try support(quoted) == .hosted(.embed))
    }

    // MARK: - The Space It Gets

    @Test("A GIF keeps its own shape under the limit, centred when the limit makes it narrower")
    func layoutKeepsShape() {
      let origin = CGPoint(x: 10, y: 20)
      let wide = FeedRowLayoutEngine.layoutVideo(origin: origin, width: 300, aspectRatio: 3, maximumHeight: 500)
      #expect(wide == CGRect(x: 10, y: 20, width: 300, height: 100))
      let tall = FeedRowLayoutEngine.layoutVideo(origin: origin, width: 300, aspectRatio: 0.5, maximumHeight: 400)
      #expect(tall == CGRect(x: 60, y: 20, width: 200, height: 400))
      let postVideo = FeedRowLayoutEngine.layoutVideo(origin: origin, width: 300, aspectRatio: 0.5)
      #expect(postVideo == CGRect(x: 10, y: 20, width: 300, height: 400))
    }

    // MARK: - The Row

    @Test("An allowed GIF is a looping video in the row, under the player the SwiftUI row uses")
    func allowedGifIsVideo() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let post = try Self.post(uri: Self.tenor)
      context.show([post])
      let content = try context.content(of: post, width: Self.width)
      guard case .video(let video)? = content.embed, case .video(let frame)? = content.layout.embedLayout else {
        Issue.record("Expected a video")
        return
      }
      #expect(video.isGif)
      #expect(video.cid == nil)
      #expect(video.modelID.hasSuffix("-tenor-\(Self.tenor)"))
      #expect(video.playlistURL.absoluteString == "https://media.tenor.com/abc123AAAPo/video.mp4")
      guard case .tenorGif(let uri)? = video.playerType else {
        Issue.record("Expected a Tenor player")
        return
      }
      #expect(uri.uriString() == Self.tenor)
      #expect(abs(frame.width / frame.height - 480.0 / 270.0) < 0.01)
    }

    @Test("A GIF beside a quoted post is a video above the quote")
    func gifWithQuote() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(
        text: "look", langs: ["en"], embed: try FeedRowTestPosts.recordWithExternalEmbed(uri: Self.klipy))
      context.show([post])
      let content = try context.content(of: post, width: Self.width)
      guard case .recordWithVideo(let video, _)? = content.embed,
        case .recordWithVideo(let frame, let quote)? = content.layout.embedLayout
      else {
        Issue.record("Expected a video and a quote")
        return
      }
      #expect(video.linkedGif != nil)
      #expect(frame.height <= 500)
      #expect(abs(frame.width / frame.height - 0.5) < 0.01)
      #expect(quote.frame.minY > frame.maxY)
    }

    @Test("A site not asked about yet has a plain card, and a tap asks")
    func undecidedSiteAsks() async throws {
      let context = try await PreparedRowContext(consent: .undecided)
      defer { context.tearDown() }
      let post = try Self.post(uri: Self.tenor)
      context.show([post])
      guard case .external(let external)? = try context.content(of: post, width: Self.width).embed else {
        Issue.record("Expected a link card")
        return
      }
      #expect(external.asksToPlay)
      #expect(external.playAttributedText == nil)
    }

    @Test("A GIF that does not load says so in its own row, and another row keeps its GIF")
    func failedGifSaysSo() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let first = try Self.post(uri: Self.tenor, postKey: "first")
      let second = try Self.post(uri: Self.tenor, postKey: "second")
      context.show([first, second])
      var reconfigures = 0
      context.coordinator.onNeedsReconfigure = { reconfigures += 1 }
      let content = try context.content(of: first, width: Self.width)
      let typography = try #require(context.coordinator.typography)
      let row = try #require(context.coordinator.nativeRow(forPostID: first.id))
      let cell = NativeFeedPostCell(frame: .zero)
      cell.configure(
        content, typography: typography, actions: context.coordinator.actions(for: row), shadowUpdates: nil)
      cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
      cell.layoutIfNeeded()
      let videoView = try #require(cell.videoEmbedViewForTesting)
      #expect(videoView.isGifBadgeVisibleForTesting)

      let failed = try #require(videoView.onLinkedGifFailed)
      failed()
      failed()
      #expect(reconfigures == 1)
      guard case .leaf(let leaf, nil)? = try context.content(of: first, width: Self.width).embed else {
        Issue.record("Expected the notice in place of the GIF")
        return
      }
      #expect(leaf.id.variant == "failedGif")
      guard case .video? = try context.content(of: second, width: Self.width).embed else {
        Issue.record("The other row must keep its GIF")
        return
      }
      cell.prepareForReuse()
    }

    private static func post(uri: String, postKey: String = "gif") throws -> CachedFeedViewPost {
      try FeedRowTestPosts.cachedPost(
        text: "look", langs: ["en"], embed: FeedRowTestPosts.externalEmbed(uri: uri), postKey: postKey)
    }
  }
#endif
