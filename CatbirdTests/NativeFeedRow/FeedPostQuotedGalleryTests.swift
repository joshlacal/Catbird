#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  /// A quoted gallery of five or more photos: a carousel inside the quote card, as in the SwiftUI row.
  @MainActor
  @Suite("Feed post quoted gallery")
  struct FeedPostQuotedGalleryTests {
    private static let width: CGFloat = 402

    @Test("A quoted gallery stays in the native row however many photos it has", arguments: [1, 4, 5, 12])
    func classifiesNative(count: Int) throws {
      for beside in [false, true] {
        let post = try Self.post(count: count, besideRecord: beside)
        #expect(
          NativeFeedRowSupport.classify(
            post, moderation: .empty,
            settings: NativeFeedRowSupport.Settings(
              isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
              showLanguageIndicators: false, showReadingTimeEstimates: false)) == .native)
      }
    }

    @Test("Five photos or more make a carousel as tall as the SwiftUI one, and up to four a grid")
    func carouselOrGrid() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      for (count, beside) in [(4, false), (5, false), (4, true), (5, true)] {
        let post = try Self.post(count: count, besideRecord: beside, key: "gallery-\(count)-\(beside)")
        context.show([post])
        let content = try context.content(of: post, width: Self.width)
        let (quote, layout) = try Self.quote(in: content)
        if count > 4 {
          let frame = try #require(layout.galleryFrame)
          #expect(quote.gallery?.images.count == count)
          #expect(quote.images == nil)
          #expect(layout.imagesLayout == nil)
          #expect(frame.height == FeedPostGalleryCarouselView.compactCarouselHeight)
          #expect(frame.minX == FeedRowMetrics.quoteCardPadding)
          #expect(abs(layout.frame.width - 2 * frame.minX - frame.width) < 0.01)
          #expect(abs(layout.frame.height - frame.maxY - FeedRowMetrics.quoteCardPadding) < 1)
        } else {
          #expect(quote.gallery == nil)
          #expect(layout.galleryFrame == nil)
          #expect(quote.images?.images.count == count)
          #expect(layout.imagesLayout != nil)
        }
      }
    }

    @Test("The first photos of a quoted carousel are fetched ahead")
    func prefetchesFirstPhotos() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let post = try Self.post(count: 9)
      context.show([post])
      let row = try #require(context.coordinator.nativeRow(forPostID: post.id))
      let content = try #require(context.coordinator.content(for: row, width: Self.width))
      let urls = NativeFeedRowCoordinator.imagePrefetchRequests(for: row, layout: content.layout, scale: 3)
        .compactMap { $0.url?.absoluteString }
      for index in 0..<4 {
        #expect(urls.contains("https://cdn.example.test/gallery-thumb-\(index).jpg"))
      }
    }

    @Test("A photo opens the viewer with the whole gallery, and a reused card drops the carousel")
    func selectionAndReuse() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let gallery = try Self.post(count: 6)
      let plain = try FeedRowTestPosts.cachedPost(
        text: "plain", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(), postKey: "plain")
      context.show([gallery, plain])
      let typography = try #require(context.coordinator.typography)
      let cell = NativeFeedPostCell(frame: .zero)
      func show(_ post: CachedFeedViewPost) throws -> FeedPostQuoteCardView {
        let row = try #require(context.coordinator.nativeRow(forPostID: post.id))
        let content = try context.content(of: post, width: Self.width)
        cell.configure(
          content, typography: typography, actions: context.coordinator.actions(for: row), shadowUpdates: nil)
        cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
        cell.layoutIfNeeded()
        return try #require(cell.quoteCardViewForTesting)
      }

      let card = try show(gallery)
      let carousel = try #require(card.galleryViewForTesting)
      #expect(!carousel.isHidden)
      #expect(carousel.visibleTileCountForTesting == 6)
      #expect(card.imagesViewForTesting?.isHidden ?? true)
      #expect(card.accessibilityElements?.contains { ($0 as? UIView) === carousel } == true)

      var opened: (count: Int, index: Int)?
      var opensWithZoom = false
      card.onSelectQuotedImageWithZoom = { images, index, zoomSource, _ in
        opened = (images.count, index)
        opensWithZoom = zoomSource != nil
      }
      carousel.onSelectImage?(4)
      #expect(opened?.count == 6)
      #expect(opened?.index == 4)
      #expect(opensWithZoom)

      _ = try show(plain)
      #expect(carousel.isHidden)
      #expect(card.accessibilityElements?.contains { ($0 as? UIView) === carousel } == false)
      _ = try show(gallery)
      #expect(!carousel.isHidden)
      cell.prepareForReuse()
      #expect(carousel.isHidden)
    }

    @Test("Touches on the carousel do not open the quoted post, and touches beside it do")
    func carouselTapsStayInCarousel() async throws {
      let context = try await PreparedRowContext(consent: .allow)
      defer { context.tearDown() }
      let post = try Self.post(count: 6)
      context.show([post])
      let content = try context.content(of: post, width: Self.width)
      let (_, layout) = try Self.quote(in: content)
      let row = try #require(context.coordinator.nativeRow(forPostID: post.id))
      let cell = NativeFeedPostCell(frame: .zero)
      cell.configure(
        content, typography: try #require(context.coordinator.typography),
        actions: context.coordinator.actions(for: row), shadowUpdates: nil)
      cell.frame = CGRect(x: 0, y: 0, width: content.layout.width, height: content.layout.height)
      cell.layoutIfNeeded()
      let card = try #require(cell.quoteCardViewForTesting)
      let frame = try #require(layout.galleryFrame)
      #expect(card.nestedMediaContainsForTesting(CGPoint(x: frame.midX, y: frame.midY)))
      #expect(!card.nestedMediaContainsForTesting(CGPoint(x: frame.midX, y: frame.minY - 2)))
    }

    private static func post(
      count: Int, besideRecord: Bool = false, key: String = "quoted-gallery"
    ) throws -> CachedFeedViewPost {
      try FeedRowTestPosts.cachedPost(
        text: "look", langs: ["en"],
        embed: try FeedRowTestPosts.quoteEmbed(galleryCount: count, galleryBesideRecord: besideRecord),
        postKey: key)
    }

    private static func quote(
      in content: NativeFeedRowContent
    ) throws -> (NativeFeedRowEmbedContent.QuoteContent, FeedRowEmbedLayout.QuoteLayout) {
      guard case .quote(let quote)? = content.embed, case .quote(let layout)? = content.layout.embedLayout else {
        throw MissingQuote()
      }
      return (quote, layout)
    }

    private struct MissingQuote: Error {}
  }
#endif
