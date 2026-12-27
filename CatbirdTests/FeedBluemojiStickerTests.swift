import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Public post stickers")
struct FeedBluemojiStickerTests {
  private func record(
    text: String = ":cat:", type: String = "blue.moji.embed.sticker", name: String = ":cat:",
    facets: [AppBskyRichtextFacet]? = nil
  ) -> AppBskyFeedPost {
    AppBskyFeedPost(
      text: text,
      facets: facets,
      embed: .unexpected(
        .data(
          .object([
            "$type": .string(type),
            "sticker": .object(["name": .string(name), "url": .string("https://example.invalid/image")])
          ]))),
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0)))
  }

  @Test("Inline art loads only in a public post with media allowed")
  func inlineVisibility() throws {
    #expect(ModerationUI.empty.allowsInlineBluemoji(in: .public))
    #expect(!ModerationUI.empty.allowsInlineBluemoji(in: nil))
    #expect(!ModerationUI.empty.allowsInlineBluemoji(in: .circle(CircleOpenFixtures.circle)))
    #expect(!ModerationUI(noOverride: true).allowsInlineBluemoji(in: .public))
    let label = try ModerationFixtures.postLabel("porn", name: "alice")
    let post = try ModerationFixtures.post(author: ModerationFixtures.profile("alice"), labels: [label])
    let options = ModerationFixtures.options(adult: true, settings: ["porn": .warn])
    let decision = ModerationSubjects.decidePost(post, options: options)
    let media = decision.ui(.contentMedia)
    #expect(media.blur)
    #expect(!media.allowsInlineBluemoji(in: .public))
    #expect(!ModerationUI(filters: media.blurs).allowsInlineBluemoji(in: .public))
  }

  private func stickerView(_ extra: [String: ATProtoData] = [:]) -> ATProtocolUnknown {
    var fields = extra
    fields["name"] = .string(":cat:")
    fields["fullsize"] = .string("https://example.invalid/untrusted")
    return .data(.object(["$type": .string("blue.moji.embed.sticker#view"), "sticker": .object(fields)]))
  }

  @Test("Only the exact record embed can initiate verification")
  func rawStickerRequired() throws {
    let projection = AppBskyFeedDefs.PostViewEmbedUnion.unexpected(stickerView())
    for type in ["blue.moji.embed.sticker#view", "blue.moji.richtext.facet", "example.test.unknown"] {
      #expect(FeedBluemojiSticker(record: record(type: type), projected: projection, visibility: .public) == nil)
    }
    let raw = record()
    let projected = try #require(FeedBluemojiSticker(record: raw, projected: projection, visibility: .public))
    let omitted = try #require(FeedBluemojiSticker(record: raw, projected: nil, visibility: .public))
    #expect(projected == omitted)
    #expect(projected.embed.typeIdentifier == "blue.moji.embed.sticker")
    #expect(FeedBluemojiSticker(record: raw, projected: nil, visibility: .circle(CircleOpenFixtures.circle)) == nil)
  }

  @Test("The raw sticker cannot bypass warnings on a public projection")
  func projectedWarnings() throws {
    let post = record()
    let original = try #require(FeedBluemojiSticker(record: post, projected: nil, visibility: .public))
    let clean = stickerView(["labels": .array([]), "adultOnly": .bool(false)])
    #expect(FeedBluemojiSticker(record: post, projected: .unexpected(clean), visibility: .public) == original)
    for blocked in [
      stickerView(["labels": .array([.object(["val": .string("sensitive")])])]),
      stickerView(["labels": .string("invalid")]),
      stickerView(["adultOnly": .bool(true)]),
      stickerView(["adultOnly": .integer(0)]),
      .data(.object(["$type": .string("blue.moji.embed.sticker#view")]))
    ] {
      #expect(FeedBluemojiSticker(record: post, projected: .unexpected(blocked), visibility: .public) == nil)
    }
  }

  @Test("Sticker-only posts keep a single alias on failure and never replace a caption")
  func aliasFallback() throws {
    let sticker = try #require(FeedBluemojiSticker(record: record(), projected: nil, visibility: .public))
    #expect(sticker.replacesText)
    #expect(sticker.alias == ":cat:")
    let fallback = try #require(FeedBluemojiSticker(record: record(facets: []), projected: nil, visibility: .public))
    #expect(fallback.replacesText)
    let link = AppBskyRichtextFacet(
      index: .init(byteStart: 0, byteEnd: 5),
      features: [.appBskyRichtextFacetLink(.init(uri: URI(uriString: "https://example.org/cat")))])
    let linked = try #require(
      FeedBluemojiSticker(record: record(facets: [link]), projected: nil, visibility: .public))
    #expect(!linked.replacesText)
    let caption = try #require(
      FeedBluemojiSticker(record: record(text: "Hello :cat:"), projected: nil, visibility: .public))
    #expect(!caption.replacesText)
    for invalid in ["", "::", ":a:b:", ":new\nline:", ":" + String(repeating: "a", count: 257) + ":"] {
      let malformed = try #require(
        FeedBluemojiSticker(record: record(name: invalid), projected: nil, visibility: .public))
      #expect(malformed.alias == nil)
      #expect(!malformed.replacesText)
    }
  }

  #if os(iOS)
    @MainActor
    @Test("Quotes only resolve stickers inside an explicitly public post")
    func quoteVisibility() throws {
      let original = try FeedRowTestPosts.cachedPost().feedViewPost.post
      let view = AppBskyEmbedRecord.ViewRecord(
        uri: original.uri, cid: original.cid, author: original.author,
        value: .record(record()), indexedAt: original.indexedAt)
      #expect(FeedBluemojiSticker(quote: view, visibility: .public)?.replacesText == true)
      #expect(!NativeFeedRowSupport.supportsQuoteRecord(.appBskyEmbedRecordViewRecord(view), policy: nil))
      #expect(FeedBluemojiSticker(quote: view, visibility: nil) == nil)
      #expect(FeedBluemojiSticker(quote: view, visibility: .circle(CircleOpenFixtures.circle)) == nil)
    }

    @MainActor
    @Test("A warning in any quoted sticker projection preserves the text fallback")
    func quotedWarnings() throws {
      let original = try FeedRowTestPosts.cachedPost().feedViewPost.post
      func quoted(_ projection: ATProtocolUnknown) -> AppBskyEmbedRecord.ViewRecord {
        AppBskyEmbedRecord.ViewRecord(
          uri: original.uri, cid: original.cid, author: original.author,
          value: .record(record()), embeds: [.unexpected(stickerView()), .unexpected(projection)],
          indexedAt: original.indexedAt)
      }
      let warning = stickerView(["labels": .array([.object(["val": .string("sensitive")])])])
      #expect(FeedBluemojiSticker(quote: quoted(warning), visibility: .public) == nil)
      let clear = stickerView(["labels": .array([])])
      #expect(FeedBluemojiSticker(quote: quoted(clear), visibility: .public)?.replacesText == true)
    }

    @MainActor
    private func cached(_ body: AppBskyFeedPost, asParent: Bool = false) throws -> CachedFeedViewPost {
      let fixture = try FeedRowTestPosts.cachedPost().feedViewPost.post
      let sticker = AppBskyFeedDefs.PostView(
        uri: try ATProtocolURI(uriString: "at://did:plc:fixture/app.bsky.feed.post/sticker"),
        cid: fixture.cid, author: fixture.author, record: .record(body), indexedAt: fixture.indexedAt)
      let reply = AppBskyFeedDefs.ReplyRef(
        root: .appBskyFeedDefsPostView(sticker), parent: .appBskyFeedDefsPostView(sticker))
      let item = AppBskyFeedDefs.FeedViewPost(post: asParent ? fixture : sticker, reply: asParent ? reply : nil)
      return try #require(CachedFeedViewPost(from: item, feedType: "timeline"))
    }

    @MainActor
    @Test("Native rows defer sticker posts and their reply parents to the moderated renderer")
    func nativeRouting() throws {
      let settings = NativeFeedRowSupport.Settings(
        isEnabled: true, deviceLanguageCode: "en", preferredContentLanguages: ["en"],
        showLanguageIndicators: false, showReadingTimeEstimates: false)
      let post = try cached(record())
      #expect(NativeFeedRowSupport.classify(post, moderation: .empty, settings: settings) == .hosted(.embed))
      let reply = try cached(record(), asParent: true)
      #expect(NativeFeedRowSupport.classify(reply, moderation: .empty, settings: settings) == .hosted(.replyContext))
      let ordinary = try cached(record(type: "example.test.unknown"))
      #expect(NativeFeedRowSupport.classify(ordinary, moderation: .empty, settings: settings) == .native)
      #expect(FeedBluemojiSticker(record: record(), projected: FeedRowTestPosts.imageEmbed, visibility: .public) == nil)
    }
  #endif
}
