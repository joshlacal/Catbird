#if os(iOS)
import Foundation
import Petrel
import Testing
@testable import Catbird

// MARK: - Native Feed Row Support Tests

/// One test per reason a post stays on the SwiftUI row. A post that shows a
/// feature the native cell cannot draw must never classify as `.native`.
@MainActor
@Suite("Native feed row support")
struct NativeFeedRowSupportTests {
  private typealias F = RenderingFixtures

  private let settings = NativeFeedRowSupport.Settings(
    isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
    showLanguageIndicators: false, showReadingTimeEstimates: false)

  private func classify(
    _ post: CachedFeedViewPost, moderation: PostModerationPresentation = .empty,
    settings: NativeFeedRowSupport.Settings? = nil
  ) -> NativeFeedRowSupport {
    NativeFeedRowSupport.classify(post, moderation: moderation, settings: settings ?? self.settings)
  }

  /// The presentation the row derives for a post carrying `labels`, from a real policy.
  private func presentation(
    labels: [ComAtprotoLabelDefs.Label]? = nil, author: AppBskyActorDefs.ProfileViewBasic? = nil,
    policy: ModerationPolicy = F.policy()
  ) throws -> PostModerationPresentation {
    PostModerationPresentation.make(post: try F.post(author: author, labels: labels), policy: policy)
  }

  // MARK: - Native

  @Test("A plain English text post renders natively")
  func plainPostIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "hello", langs: ["en"])
    #expect(classify(post) == .native)
  }

  @Test("A post with no declared language renders natively")
  func undeclaredLanguageIsNative() throws {
    #expect(classify(try FeedRowTestPosts.cachedPost(text: "hello")) == .native)
  }

  @Test("A regional variant of the device language renders natively")
  func regionalVariantIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "hello", langs: ["en-GB"])
    #expect(classify(post) == .native)
  }

  @Test("Reading time and language indicators on do not host a short post in a preferred language")
  func enabledExtrasStayNativeWhenNotShown() throws {
    let all = NativeFeedRowSupport.Settings(
      isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
      showLanguageIndicators: true, showReadingTimeEstimates: true)
    let post = try FeedRowTestPosts.cachedPost(text: "hello", langs: ["en"])
    #expect(classify(post, settings: all) == .native)
  }

  @Test("Moderation with nothing to show leaves the post native")
  func emptyModerationPostIsNative() throws {
    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
    #expect(!moderation.hidesRow && !moderation.concealsBody && moderation.chips.isEmpty)
    let post = try FeedRowTestPosts.cachedPost(text: "hello", langs: ["en"])
    #expect(classify(post, moderation: moderation) == .native)
  }

  // MARK: - Disabled and undecodable

  @Test("Turning the switch off hosts every post")
  func disabledHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "hello", langs: ["en"])
    let off = NativeFeedRowSupport.Settings(
      isEnabled: false, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
      showLanguageIndicators: false, showReadingTimeEstimates: false)
    #expect(classify(post, settings: off) == .hosted(.disabled))
  }

  @Test("A post whose stored data cannot be decoded is hosted")
  func decodeFailureHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "hello", langs: ["en"])
    post.serializedPost = Data("not a feed post".utf8)
    #expect(classify(post) == .hosted(.decodeFailed))
  }

  @Test("A record that is not a post is hosted")
  func foreignRecordHosts() throws {
    let post = try FeedRowTestPosts.cachedPostWithForeignRecord()
    #expect(classify(post) == .hosted(.recordNotPost))
  }

  // MARK: - Embeds, replies, reasons, threads

  @Test("Standard 1–4 image embeds render natively")
  func imageEmbedsAreNative() throws {
    for count in 1...4 {
      let post = try FeedRowTestPosts.cachedPost(
        text: "look", langs: ["en"], embed: FeedRowTestPosts.imagesEmbed(count: count))
      #expect(classify(post) == .native)
    }
  }

  @Test("Moderated/blurred image embeds stay hosted")
  func blurredImageEmbedHosts() throws {
    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
    #expect(moderation.concealsMedia)
    let post = try FeedRowTestPosts.cachedPost(text: "look", langs: ["en"], withImageEmbed: true)
    #expect(classify(post, moderation: moderation) == .hosted(.embed))
  }

  @Test("Unmoderated video embeds render natively; moderated video embeds stay hosted")
  func videoEmbedSupport() throws {
    let post = try FeedRowTestPosts.cachedPost(
      text: "watch", langs: ["en"], embed: FeedRowTestPosts.videoEmbed())
    #expect(classify(post) == .native)

    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
    #expect(moderation.concealsMedia)
    #expect(classify(post, moderation: moderation) == .hosted(.embed))
  }

  @Test("Unmoderated gallery embeds (grid and carousel) render natively; moderated galleries stay hosted")
  func galleryEmbedSupport() throws {
    let smallGallery = try FeedRowTestPosts.cachedPost(
      text: "small gallery", langs: ["en"], embed: FeedRowTestPosts.galleryEmbed(count: 3))
    #expect(classify(smallGallery) == .native)

    let carouselGallery = try FeedRowTestPosts.cachedPost(
      text: "big gallery", langs: ["en"], embed: FeedRowTestPosts.galleryEmbed(count: 9))
    #expect(classify(carouselGallery) == .native)

    let moderation = try presentation(labels: [try F.label("porn")], policy: F.policy(labels: ["porn": "warn"]))
    #expect(classify(carouselGallery, moderation: moderation) == .hosted(.embed))
  }

  @Test("Standard web external link cards render natively")
  func standardExternalLinkIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(
      text: "read this", langs: ["en"], embed: FeedRowTestPosts.externalEmbed())
    #expect(classify(post) == .native)
    let noThumb = try FeedRowTestPosts.cachedPost(
      text: "read this", langs: ["en"], embed: FeedRowTestPosts.externalEmbed(thumb: nil))
    #expect(classify(noThumb) == .native)
  }

  @Test("GIF and rich third-party external embeds stay hosted", arguments: [
    "https://media.tenor.com/abc123AAAAC/cat.gif?ww=480&hh=270",
    "https://media.giphy.com/media/abc/giphy.gif",
    "https://static.klipy.com/gifs/abc.gif",
    "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
    "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
  ])
  func specialExternalEmbedsHost(urlString: String) throws {
    let post = try FeedRowTestPosts.cachedPost(
      text: "rich media", langs: ["en"], embed: FeedRowTestPosts.externalEmbed(uri: urlString))
    #expect(classify(post) == .hosted(.embed))
  }

  @Test("Web Tile external links stay hosted")
  func webTileExternalHosts() throws {
    let tilePost = try FeedRowTestPosts.cachedPost(
      text: "play this tile", langs: ["en"],
      embed: FeedRowTestPosts.externalEmbed(uri: "https://appmosphe.re/did:plc:z72i7hdynmk6r22z27h6tvur/3lbx2x2x2x2"))
    #expect(classify(tilePost) == .hosted(.embed))
  }

  @Test("System-labeled external links stay hosted")
  func labeledExternalEmbedHosts() throws {
    let warn = try F.label("!warn")
    let post = try FeedRowTestPosts.cachedPost(
      text: "warned link", langs: ["en"], embed: FeedRowTestPosts.externalEmbed(labels: [warn]))
    #expect(classify(post) == .hosted(.embed))
  }

  @Test("Standard quote posts (with 0, image, video, web link, or nested recordWithMedia) and recordWithMedia render natively")
  func quoteAndRecordWithMediaAreNative() throws {
    let plainQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed())
    #expect(classify(plainQuote) == .native)

    let imageQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting photo", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withImage: true))
    #expect(classify(imageQuote) == .native)

    let externalQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting link", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withExternal: true))
    #expect(classify(externalQuote) == .native)

    let videoQuote = try FeedRowTestPosts.cachedPost(
      text: "quoting video", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withVideo: true))
    #expect(classify(videoQuote) == .native)

    let rwm = try FeedRowTestPosts.cachedPost(
      text: "media + quote", langs: ["en"], embed: try FeedRowTestPosts.recordWithMediaEmbed(imageCount: 2))
    #expect(classify(rwm) == .native)
  }

  @Test("Muted, blocked, or non-post quotes stay hosted")
  func unsupportedQuotesHost() throws {
    let muted = try FeedRowTestPosts.cachedPost(
      text: "muted", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(mutedAuthor: true))
    #expect(classify(muted) == .hosted(.embed))

    let notFound = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedRecordView(
      AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewNotFound(
        AppBskyEmbedRecord.ViewNotFound(
          uri: try ATProtocolURI(uriString: "at://did:plc:gone/app.bsky.feed.post/1"), notFound: true))))
    let notFoundPost = try FeedRowTestPosts.cachedPost(text: "gone", langs: ["en"], embed: notFound)
    #expect(classify(notFoundPost) == .hosted(.embed))

    let blocked = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedRecordView(
      AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewBlocked(
        AppBskyEmbedRecord.ViewBlocked(
          uri: try ATProtocolURI(uriString: "at://did:plc:blk/app.bsky.feed.post/1"),
          blocked: true,
          author: AppBskyFeedDefs.BlockedAuthor(did: try DID(didString: "did:plc:blk"), viewer: nil)))))
    let blockedPost = try FeedRowTestPosts.cachedPost(text: "blk", langs: ["en"], embed: blocked)
    #expect(classify(blockedPost) == .hosted(.embed))
  }

  @Test("Standard 2-post replies (including grandparent reply indicator) render natively")
  func standardTwoPostReplyIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "reply", langs: ["en"], asReply: true)
    #expect(classify(post) == .native)

    let grandparent = try FeedRowTestPosts.cachedPost(
      text: "deep reply", langs: ["en"], asReply: true, replyWithGrandparent: true)
    #expect(classify(grandparent) == .native)

    let parentWithImages = try FeedRowTestPosts.cachedPost(
      text: "reply to photo", langs: ["en"], asReply: true,
      replyParentEmbed: FeedRowTestPosts.imagesEmbed(count: 2))
    #expect(classify(parentWithImages) == .native)
  }

  @Test("Replies with non-post parent or unsupported parent stay hosted")
  func unsupportedReplyContextsHost() throws {
    let notFound = try FeedRowTestPosts.cachedPost(
      text: "orphaned", langs: ["en"], asReply: true, replyParentNotFound: true)
    #expect(classify(notFound) == .hosted(.replyContext))

    let blocked = try FeedRowTestPosts.cachedPost(
      text: "blocked parent", langs: ["en"], asReply: true, replyParentBlocked: true)
    #expect(classify(blocked) == .hosted(.replyContext))

    let videoParent = try FeedRowTestPosts.cachedPost(
      text: "reply to video", langs: ["en"], asReply: true,
      replyParentEmbed: FeedRowTestPosts.videoEmbed())
    #expect(classify(videoParent) == .native)

    let tenorParent = try FeedRowTestPosts.cachedPost(
      text: "reply to gif", langs: ["en"], asReply: true,
      replyParentEmbed: FeedRowTestPosts.externalEmbed(uri: "https://media.tenor.com/abc/cat.gif"))
    #expect(classify(tenorParent) == .hosted(.replyContext))

    let botParent = try FeedRowTestPosts.cachedPost(
      text: "reply to bot", langs: ["en"], asReply: true, replyParentSelfDeclaredBot: true)
    #expect(classify(botParent) == .native)
  }

  @Test("Standard reposts and reposted replies render natively")
  func repostIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "rt", langs: ["en"], asRepost: true)
    #expect(classify(post) == .native)

    let repostedReply = try FeedRowTestPosts.cachedPost(text: "rt", langs: ["en"], asReply: true, asRepost: true)
    #expect(classify(repostedReply) == .native)
  }

  @Test("Pins from the feed are hosted")
  func pinReasonHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "pin", langs: ["en"], asPin: true)
    #expect(classify(post) == .hosted(.reason))
  }

  @Test("A post the viewer pinned is hosted for its Pinned badge")
  func pinnedHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "pin", langs: ["en"], pinned: true)
    #expect(classify(post) == .hosted(.pinned))
  }

  @Test("Consolidated thread slices are hosted", arguments: ["expanded", "collapsed"])
  func threadSliceHosts(mode: String) throws {
    let post = try FeedRowTestPosts.cachedPost(text: "thread", langs: ["en"])
    post.threadDisplayMode = mode
    #expect(classify(post) == .hosted(.threadSlice))
  }

  @Test("A standard thread mode stays native")
  func standardThreadModeIsNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "thread", langs: ["en"])
    post.threadDisplayMode = "standard"
    #expect(classify(post) == .native)
  }

  // MARK: - Row filters

  @Test("Smart Filter collapse rules are hosted")
  func rowFiltersHost() throws {
    let collapsed = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"])
    collapsed.smartFilterCollapseRuleID = "rule"
    #expect(classify(collapsed) == .hosted(.rowFilter))
  }

  @Test("A post awaiting Smart Filter classification is hosted")
  func pendingHosts() throws {
    let pending = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"])
    pending.isSmartFilterPending = true
    #expect(classify(pending) == .hosted(.pendingClassification))
  }

  // MARK: - Moderation

  @Test("A filtered post renders as the hidden row, so it is hosted")
  func hiddenRowHosts() throws {
    let moderation = try presentation(labels: [try F.label("!hide")])
    #expect(moderation.hidesRow)
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"])
    #expect(classify(post, moderation: moderation) == .hosted(.moderation))
  }

  @Test("A blurred body is hosted")
  func bodyBlurHosts() throws {
    let moderation = try presentation(labels: [try F.label("!warn")])
    #expect(moderation.body.blur)
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"])
    #expect(classify(post, moderation: moderation) == .hosted(.moderation))
  }

  @Test("Label chips are hosted")
  func chipsHost() throws {
    let moderation = try presentation(
      labels: [try F.label("custom", src: F.customLabelerDID)],
      policy: F.customLabelerPolicy(blurs: "none", severity: "alert"))
    #expect(!moderation.chips.isEmpty)
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"])
    #expect(classify(post, moderation: moderation) == .hosted(.moderation))
  }

  @Test("An author who blocked the viewer shows the blocked card, so the post is hosted")
  func blockedByAuthorHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], authorBlockedViewer: true)
    #expect(classify(post) == .hosted(.blockedAuthor))
  }

  @Test("A concealed avatar is hosted")
  func avatarConcealmentHosts() throws {
    let author = try F.profile(labels: [try F.accountLabel("porn")])
    let moderation = try presentation(
      author: author, policy: F.policy(labels: ["porn": "warn", "sexual": "warn", "nudity": "warn", "graphic-media": "warn"]))
    #expect(moderation.concealsAvatar)
    #expect(!moderation.hidesRow && !moderation.concealsBody && moderation.chips.isEmpty)
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"])
    #expect(classify(post, moderation: moderation) == .hosted(.avatarConcealment))
  }

  @Test("An author who is live shows the avatar ring, so the post is hosted")
  func liveAuthorHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], authorIsLive: true)
    #expect(classify(post) == .hosted(.liveStatus))
  }

  // MARK: - Custom facets

  /// A `blue.moji.richtext.facet` over `:cat:`, a feature Petrel decodes as `.unexpected`.
  private func bluemojiFacet() -> AppBskyRichtextFacet {
    AppBskyRichtextFacet(
      index: AppBskyRichtextFacet.ByteSlice(byteStart: 3, byteEnd: 8),
      features: [
        .unexpected(.data(.object([
          "$type": .string("blue.moji.richtext.facet"),
          "name": .string(":cat:"),
          "formats": .object(["png_128": .string("bafkreifixture")]),
        ])))
      ])
  }

  @Test("A Bluemoji facet is hosted, since the native text would show its alias")
  func customFacetHosts() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "hi :cat:", langs: ["en"], facets: [bluemojiFacet()])
    #expect(classify(post) == .hosted(.customFacet))
  }

  @Test("A custom facet next to a link facet is still hosted")
  func customFacetBesideLinkHosts() throws {
    let link = AppBskyRichtextFacet(
      index: AppBskyRichtextFacet.ByteSlice(byteStart: 0, byteEnd: 2),
      features: [.appBskyRichtextFacetLink(AppBskyRichtextFacet.Link(uri: URI(uriString: "https://example.test")))])
    let post = try FeedRowTestPosts.cachedPost(text: "hi :cat:", langs: ["en"], facets: [link, bluemojiFacet()])
    #expect(classify(post) == .hosted(.customFacet))
  }

  @Test("Link, mention and tag facets stay native")
  func standardFacetsAreNative() throws {
    let slice = AppBskyRichtextFacet.ByteSlice(byteStart: 0, byteEnd: 2)
    let features: [AppBskyRichtextFacet.AppBskyRichtextFacetFeaturesUnion] = [
      .appBskyRichtextFacetLink(AppBskyRichtextFacet.Link(uri: URI(uriString: "https://example.test"))),
      .appBskyRichtextFacetMention(AppBskyRichtextFacet.Mention(did: try DID(didString: "did:plc:mention"))),
      .appBskyRichtextFacetTag(AppBskyRichtextFacet.Tag(tag: "swift")),
    ]
    for feature in features {
      let facet = AppBskyRichtextFacet(index: slice, features: [feature])
      let post = try FeedRowTestPosts.cachedPost(text: "hi there", langs: ["en"], facets: [facet])
      #expect(classify(post) == .native)
    }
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
      #expect(classify(post) == .native)
      #expect(try languageLine(post) == .translate(from: "fr"))
    }

    @Test("Readable text tagged with another language stays native")
    func mistaggedReadableTextStaysNative() throws {
      let post = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: ["de"])
      #expect(classify(post) == .native)
      let mixed = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: ["en", "fr"])
      #expect(classify(mixed) == .native)
      #expect(try languageLine(post) == nil)
      #expect(try languageLine(mixed) == nil)
    }

    @Test("Foreign text offers translation when its tag is readable or missing", arguments: [["en"], []])
    func foreignTextOffersTranslationWhateverItsTag(langs: [String]) throws {
      let post = try FeedRowTestPosts.cachedPost(text: Self.frenchText, langs: langs)
      #expect(classify(post) == .native)
      #expect(try languageLine(post) == .translate(from: "fr"))
  }

    @Test("The device language and the account's content languages are both readable")
    func readableLanguagesOfferNoTranslation() throws {
    let french = NativeFeedRowSupport.Settings(
        isEnabled: true, deviceLanguageCode: "fr", preferredContentLanguages: ["EN"],
      showLanguageIndicators: false, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: Self.frenchText, langs: ["fr-CA"])
    #expect(classify(post, settings: french) == .native)
      #expect(try languageLine(post, settings: french) == nil)
      let english = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: ["en"])
      #expect(classify(english, settings: french) == .native)
      #expect(try languageLine(english, settings: french) == nil)
  }

  @Test("A blank post offers no translation")
  func blankPostOffersNoTranslation() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "  \n", langs: ["fr"])
    #expect(classify(post) == .native)
      #expect(try languageLine(post) == nil)
  }

    @Test("Text too short to judge shows its declared language natively")
    func languageIndicatorIsNative() throws {
    let indicators = NativeFeedRowSupport.Settings(
      isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
      showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: "ok", langs: ["fr"])
      #expect(classify(post, settings: indicators) == .native)
      #expect(try languageLine(post, settings: indicators) == .label(declaredIndex: 0))
      #expect(try languageLine(post) == nil, "with indicators off the post shows no label")
    }

    @Test("Posts with no words show no indicator", arguments: ["", "👏👏👏😭😭", "#mawile"])
    func wordlessPostShowsNoIndicator(text: String) throws {
      let indicators = NativeFeedRowSupport.Settings(
        isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
        showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: text, langs: ["ja"])
      #expect(classify(post, settings: indicators) == .native)
      #expect(try languageLine(post, settings: indicators) == nil)
    }

    @Test("Readable text shows no indicator for a foreign tag", arguments: [["de"], ["en", "fr"]])
    func readableTextShowsNoIndicator(langs: [String]) throws {
      let indicators = NativeFeedRowSupport.Settings(
        isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
        showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: Self.englishText, langs: langs)
      #expect(classify(post, settings: indicators) == .native)
      #expect(try languageLine(post, settings: indicators) == nil)
      let tooShort = try FeedRowTestPosts.cachedPost(text: "ok", langs: langs)
      #expect(classify(tooShort, settings: indicators) == .native)
      let declaredIndex = try #require(langs.firstIndex { $0 != "en" })
      #expect(try languageLine(tooShort, settings: indicators) == .label(declaredIndex: declaredIndex))
  }

  @Test("A language the account reads shows no indicator")
  func preferredLanguageShowsNoIndicator() throws {
    let indicators = NativeFeedRowSupport.Settings(
      isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["fr"],
      showLanguageIndicators: true, showReadingTimeEstimates: false)
      let post = try FeedRowTestPosts.cachedPost(text: "ok", langs: ["fr"])
    #expect(classify(post, settings: indicators) == .native)
      #expect(try languageLine(post, settings: indicators) == nil)
  }

  // MARK: - Header and footer extras

    @Test("Out-of-band tags stay native and author-selected post topics are hosted")
    func tagsAreNativeAndTopicHosts() throws {
    let tagged = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], tags: ["swift"])
      #expect(classify(tagged) == .native)

      let withTopic = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], topic: "Photography")
      #expect(classify(withTopic) == .hosted(.topic))

      let blankTopic = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], topic: "   ")
      #expect(classify(blankTopic) == .native)
  }

  @Test("A long post is hosted for its reading time when the setting is on")
  func readingTimeHosts() throws {
    let long = try FeedRowTestPosts.cachedPost(text: String(repeating: "word ", count: 220), langs: ["en"])
    let reading = NativeFeedRowSupport.Settings(
      isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
      showLanguageIndicators: false, showReadingTimeEstimates: true)
    #expect(classify(long, settings: reading) == .hosted(.readingTime))
    #expect(classify(long) == .native, "with the setting off the label is not shown")
  }

  @Test("Authors with pronouns render natively")
  func pronounsAreNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], pronouns: "they/them")
    #expect(classify(post) == .native)
  }

  @Test("Empty pronouns show nothing")
  func emptyPronounsAreNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], pronouns: "")
    #expect(classify(post) == .native)
  }

  @Test("Self-declared automated accounts render natively")
  func automatedAreNative() throws {
    let post = try FeedRowTestPosts.cachedPost(text: "x", langs: ["en"], selfDeclaredBot: true)
    #expect(classify(post) == .native)
  }
}
#endif
