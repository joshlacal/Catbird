#if os(iOS)
import Foundation
import Petrel
import Testing
@testable import Catbird

// MARK: - Native Feed Row Support Tests

  /// Which embeds the row draws in UIKit and which it leaves to `PostEmbed`, and which language line a post
  /// shows. An embed with something the row cannot draw must never count as one it can.
@MainActor
@Suite("Native feed row support")
struct NativeFeedRowSupportTests {
  private typealias F = RenderingFixtures

  private let settings = NativeFeedRowSupport.Settings(
      deviceLanguageCode: "en", preferredContentLanguages: ["en"],
    showLanguageIndicators: false, showReadingTimeEstimates: false)

    private enum Drawing { case uikit, swiftUI }

    /// How the row draws the post's embed.
    private func drawing(
      of post: CachedFeedViewPost, moderation: PostModerationPresentation = .empty
    ) throws -> Drawing {
      let embed = try #require(try post.feedViewPost.post.embed)
      return NativeFeedRowSupport.supportsEmbed(embed, moderation: moderation, policy: nil) ? .uikit : .swiftUI
  }

  /// The presentation the row derives for a post carrying `labels`, from a real policy.
  private func presentation(
    labels: [ComAtprotoLabelDefs.Label]? = nil, author: AppBskyActorDefs.ProfileViewBasic? = nil,
    policy: ModerationPolicy = F.policy()
  ) throws -> PostModerationPresentation {
    PostModerationPresentation.make(post: try F.post(author: author, labels: labels), policy: policy)
  }

    // MARK: - Embeds

    @Test("Standard 1–4 image embeds are drawn in UIKit")
  func imageEmbedsAreNative() throws {
    for count in 1...4 {
      let post = try FeedRowTestPosts.cachedPost(
        text: "look", langs: ["en"], embed: FeedRowTestPosts.imagesEmbed(count: count))
        #expect(try drawing(of: post) == .uikit)
    }
  }

    @Test("Moderated/blurred image embeds are left to SwiftUI")
  func blurredImageEmbedHosts() throws {
    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
    #expect(moderation.concealsMedia)
    let post = try FeedRowTestPosts.cachedPost(text: "look", langs: ["en"], withImageEmbed: true)
      #expect(try drawing(of: post, moderation: moderation) == .swiftUI)
  }

    @Test("Unmoderated video embeds are drawn in UIKit; moderated ones are not")
  func videoEmbedSupport() throws {
    let post = try FeedRowTestPosts.cachedPost(
      text: "watch", langs: ["en"], embed: FeedRowTestPosts.videoEmbed())
      #expect(try drawing(of: post) == .uikit)

    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
    #expect(moderation.concealsMedia)
      #expect(try drawing(of: post, moderation: moderation) == .swiftUI)
  }

    @Test("Unmoderated gallery embeds (grid and carousel) are drawn in UIKit; moderated ones are not")
  func galleryEmbedSupport() throws {
    let smallGallery = try FeedRowTestPosts.cachedPost(
      text: "small gallery", langs: ["en"], embed: FeedRowTestPosts.galleryEmbed(count: 3))
      #expect(try drawing(of: smallGallery) == .uikit)

    let carouselGallery = try FeedRowTestPosts.cachedPost(
      text: "big gallery", langs: ["en"], embed: FeedRowTestPosts.galleryEmbed(count: 9))
      #expect(try drawing(of: carouselGallery) == .uikit)

    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
      #expect(try drawing(of: carouselGallery, moderation: moderation) == .swiftUI)
  }

    @Test("Standard web external link cards are drawn in UIKit")
  func standardExternalLinkIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(
      text: "read this", langs: ["en"], embed: FeedRowTestPosts.externalEmbed())
      #expect(try drawing(of: post) == .uikit)
    let noThumb = try FeedRowTestPosts.cachedPost(
      text: "read this", langs: ["en"], embed: FeedRowTestPosts.externalEmbed(thumb: nil))
      #expect(try drawing(of: noThumb) == .uikit)
  }

    @Test("Web Tile external links are left to SwiftUI")
  func webTileExternalHosts() throws {
    let tilePost = try FeedRowTestPosts.cachedPost(
      text: "play this tile", langs: ["en"],
      embed: FeedRowTestPosts.externalEmbed(uri: "https://appmosphe.re/did:plc:z72i7hdynmk6r22z27h6tvur/3lbx2x2x2x2"))
      #expect(try drawing(of: tilePost) == .swiftUI)
  }

    @Test("System-labeled external links are left to SwiftUI")
  func labeledExternalEmbedHosts() throws {
    let warn = try F.label("!warn")
    let post = try FeedRowTestPosts.cachedPost(
      text: "warned link", langs: ["en"], embed: FeedRowTestPosts.externalEmbed(labels: [warn]))
      #expect(try drawing(of: post) == .swiftUI)
  }

    @Test("Quotes, with or without media of their own or next to them, are drawn in UIKit")
  func quoteAndRecordWithMediaAreNative() throws {
    let plainQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed())
      #expect(try drawing(of: plainQuote) == .uikit)

    let imageQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting photo", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withImage: true))
      #expect(try drawing(of: imageQuote) == .uikit)

    let externalQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting link", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withExternal: true))
      #expect(try drawing(of: externalQuote) == .uikit)

    let videoQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting video", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withVideo: true))
      #expect(try drawing(of: videoQuote) == .uikit)

    let rwm = try FeedRowTestPosts.cachedPost(
      text: "media + quote", langs: ["en"], embed: try FeedRowTestPosts.recordWithMediaEmbed(imageCount: 2))
      #expect(try drawing(of: rwm) == .uikit)
  }

    @Test("Muted, blocked, or non-post quotes are left to SwiftUI")
  func unsupportedQuotesHost() throws {
    let muted = try FeedRowTestPosts.cachedPost(
      text: "muted", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(mutedAuthor: true))
      #expect(try drawing(of: muted) == .swiftUI)

    let notFound = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedRecordView(
      AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(
          uri: try ATProtocolURI(uriString: "at://did:plc:gone/app.bsky.feed.post/1"), notFound: true))))
    let notFoundPost = try FeedRowTestPosts.cachedPost(text: "gone", langs: ["en"], embed: notFound)
      #expect(try drawing(of: notFoundPost) == .swiftUI)

    let blocked = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedRecordView(
      AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewBlocked(
        AppBskyEmbedRecord.ViewBlocked(
          uri: try ATProtocolURI(uriString: "at://did:plc:blk/app.bsky.feed.post/1"),
          blocked: true,
          author: AppBskyFeedDefs.BlockedAuthor(did: try DID(didString: "did:plc:blk"), viewer: nil)))))
    let blockedPost = try FeedRowTestPosts.cachedPost(text: "blk", langs: ["en"], embed: blocked)
      #expect(try drawing(of: blockedPost) == .swiftUI)
  }

  // MARK: - Language

    private static let frenchText = "Bonjour tout le monde, je suis très content de vous retrouver ce matin."
    private static let englishText = "Good morning everyone, I am very happy to see you all again today."

    /// The line the native row draws under the post's text.
    private func languageLine(
      _ post: CachedFeedViewPost, settings: NativeFeedRowSupport.Settings? = nil
    ) throws -> NativeFeedRowSupport.LanguageLine? {
      let feedPost = try #require(try post.feedViewPost.post.record.decoded(AppBskyFeedPost.self))
      return NativeFeedRowSupport.languageLine(for: feedPost, settings: settings ?? self.settings)
  }

    @Test("Posts offering translation are native and carry the translate line")
    func translationIsNative() throws {
      let post = try FeedRowTestPosts.cachedPost(text: Self.frenchText, langs: ["fr"])
      #expect(try languageLine(post) == .translate(from: "fr"))
    }

    @Test("Readable text tagged with another language stays native")
    func mistaggedReadableTextStaysNative() throws {
      let post = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: ["de"])
      let mixed = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: ["en", "fr"])
      #expect(try languageLine(post) == nil)
      #expect(try languageLine(mixed) == nil)
    }

    @Test("Foreign text offers translation when its tag is readable or missing", arguments: [["en"], []])
    func foreignTextOffersTranslationWhateverItsTag(langs: [String]) throws {
      let post = try FeedRowTestPosts.cachedPost(text: Self.frenchText, langs: langs)
      #expect(try languageLine(post) == .translate(from: "fr"))
  }

    @Test("The device language and the account's content languages are both readable")
    func readableLanguagesOfferNoTranslation() throws {
    let french = NativeFeedRowSupport.Settings(
        deviceLanguageCode: "fr", preferredContentLanguages: ["EN"],
      showLanguageIndicators: false, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: Self.frenchText, langs: ["fr-CA"])
      #expect(try languageLine(post, settings: french) == nil)
      let english = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: ["en"])
      #expect(try languageLine(english, settings: french) == nil)
  }

  @Test("A blank post offers no translation")
  func blankPostOffersNoTranslation() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "  \n", langs: ["fr"])
      #expect(try languageLine(post) == nil)
  }

    @Test("Text too short to judge shows its declared language natively")
    func languageIndicatorIsNative() throws {
    let indicators = NativeFeedRowSupport.Settings(
        deviceLanguageCode: "en", preferredContentLanguages: ["en"],
      showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: "ok", langs: ["fr"])
      #expect(try languageLine(post, settings: indicators) == .label(declaredIndex: 0))
      #expect(try languageLine(post) == nil, "with indicators off the post shows no label")
    }

    @Test("Posts with no words show no indicator", arguments: ["", "👏👏👏😭😭", "#mawile"])
    func wordlessPostShowsNoIndicator(text: String) throws {
      let indicators = NativeFeedRowSupport.Settings(
        deviceLanguageCode: "en", preferredContentLanguages: ["en"],
        showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: text, langs: ["ja"])
      #expect(try languageLine(post, settings: indicators) == nil)
    }

    @Test("Readable text shows no indicator for a foreign tag", arguments: [["de"], ["en", "fr"]])
    func readableTextShowsNoIndicator(langs: [String]) throws {
      let indicators = NativeFeedRowSupport.Settings(
        deviceLanguageCode: "en", preferredContentLanguages: ["en"],
        showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: langs)
      #expect(try languageLine(post, settings: indicators) == nil)
      let tooShort = try FeedRowTestPosts.cachedPost(text: "ok", langs: langs)
      let declaredIndex = try #require(langs.firstIndex { $0 != "en" })
      #expect(try languageLine(tooShort, settings: indicators) == .label(declaredIndex: declaredIndex))
  }

  @Test("A language the account reads shows no indicator")
  func preferredLanguageShowsNoIndicator() throws {
    let indicators = NativeFeedRowSupport.Settings(
        deviceLanguageCode: "en", preferredContentLanguages: ["fr"],
      showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: "ok", langs: ["fr"])
      #expect(try languageLine(post, settings: indicators) == nil)
  }
}
#endif
