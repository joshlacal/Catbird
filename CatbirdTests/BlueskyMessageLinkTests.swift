import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Links in incoming Bluesky messages")
struct BlueskyMessageLinkTests {
  typealias Facet = AppBskyRichtextFacet
  typealias Feature = Facet.AppBskyRichtextFacetFeaturesUnion

  private func message(
    _ text: String, facets: [Facet]?, account: String = "did:plc:reader"
  ) throws -> BlueskyMessageAdapter {
    let view = ChatBskyConvoDefs.MessageView(
      id: "message", rev: "1", text: text, facets: facets,
      sender: .init(did: try DID(didString: "did:plc:author")),
      sentAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)))
    return BlueskyMessageAdapter(messageView: view, currentUserDID: account)
  }

  private func facet(_ feature: Feature, marking substring: String, in text: String) throws -> Facet {
    let range = try #require(text.range(of: substring))
    let start = text[..<range.lowerBound].utf8.count
    return Facet(index: .init(byteStart: start, byteEnd: start + substring.utf8.count), features: [feature])
  }

  private func link(_ url: String) -> Feature {
    .appBskyRichtextFacetLink(.init(uri: URI(uriString: url)))
  }

  private func destination(_ substring: String, in body: AttributedString) throws -> String? {
    let range = try #require(body.range(of: substring))
    return body[range].link?.absoluteString
  }

  @Test("A mention and tag survive alongside an unmarked URL after a multibyte prefix")
  func mixedFacets() throws {
    let text = "👩🏽‍💻 e\u{301} @alice.example #news https://example.com/read."
    let mention: Feature = .appBskyRichtextFacetMention(.init(did: try DID(didString: "did:plc:alice")))
    let facets = try [
      facet(mention, marking: "@alice.example", in: text),
      facet(.appBskyRichtextFacetTag(.init(tag: "news")), marking: "#news", in: text)
    ]
    let body = try message(text, facets: facets).attributedText
    #expect(String(body.characters) == text)
    #expect(try destination("@alice.example", in: body)?.hasPrefix("mention:") == true)
    #expect(try destination("#news", in: body)?.hasPrefix("tag:") == true)
    #expect(try destination("https://example.com/read", in: body) == "https://example.com/read")
    #expect(body.runs.last?.link == nil)
  }

  @Test("Supplied destinations take precedence and changes invalidate the adapter and transcript cell")
  func replacement() throws {
    let text = "https://example.com"
    let first = try message(text, facets: [facet(link("https://example.org/a"), marking: text, in: text)])
    let revised = try message(text, facets: [facet(link("https://example.org/b"), marking: text, in: text)])
    let other = try message(text, facets: nil, account: "did:plc:second")
    #expect(first.diffableID == revised.diffableID)
    #expect(first != revised)
    #expect(first.renderSignature != revised.renderSignature)
    #expect(first.attributedText.link?.absoluteString == "https://example.org/a")
    #expect(revised.attributedText.link?.absoluteString == "https://example.org/b")
    #expect(other.attributedText.link?.absoluteString == text)
    #expect(first.attributedText.link?.absoluteString == "https://example.org/a")
  }

  @Test("Partial and unknown server ranges protect the entire candidate, including overlapping ranges")
  func overlap() throws {
    let text = "https://example.com/path and https://example.org"
    let facets = try [
      facet(.unexpected(.data(.string("custom"))), marking: "example.com", in: text),
      facet(.unexpected(.data(.string("other"))), marking: "com/path", in: text)
    ]
    let body = try message(text, facets: facets).attributedText
    #expect(body.runs.compactMap { $0.link?.absoluteString } == ["https://example.org"])
  }

  @Test("Invalid server offsets cannot turn ambiguous text into an automatic link")
  func malformed() throws {
    let text = "🐦 https://example.com"
    for (start, end) in [(-1, 2), (1, 4), (4, 4), (9, 2), (0, 1000)] {
      let invalid = Facet(index: .init(byteStart: start, byteEnd: end), features: [.unexpected(.data(.null))])
      let body = try message(text, facets: [invalid]).attributedText
      #expect(body.runs.allSatisfy { $0.link == nil })
    }
  }

  @Test("Automatic links in annotated messages cover web addresses only")
  func nonWebLinks() throws {
    let text = "#news someone@example.com ftp://example.com custom:example.com https://example.org"
    let tag = try facet(.appBskyRichtextFacetTag(.init(tag: "news")), marking: "#news", in: text)
    let body = try message(text, facets: [tag]).attributedText
    #expect(body.runs.compactMap { $0.link?.scheme } == ["tag", "https"])
    #expect(try destination("https://example.org", in: body) == "https://example.org")
  }

  @Test("Explicit links after punctuation stay intact without linking custom schemes")
  func punctuation() throws {
    let text =
      "#tag Link:https://example.com at://alice.bsky.social catbird://catbird.blue/x (https://example.org/a_(b))"
    let tag = try facet(.appBskyRichtextFacetTag(.init(tag: "tag")), marking: "#tag", in: text)
    let body = try message(text, facets: [tag]).attributedText
    #expect(body.runs.compactMap { $0.link?.scheme } == ["tag", "https", "https"])
    #expect(try destination("https://example.com", in: body) == "https://example.com")
    #expect(try destination("https://example.org/a_(b)", in: body) == "https://example.org/a_(b)")
    #expect(body.runs.last?.link == nil)
  }

  @Test("A custom facet ending between Unicode scalars protects its character without blocking a separate link")
  func scalarBoundary() throws {
    let text = "e\u{301} https://example.com"
    let custom = Facet(
      index: .init(byteStart: 0, byteEnd: 1),
      features: [.unexpected(.data(.object(["$type": .string("blue.moji.richtext.facet")])))]
    )
    let body = try message(text, facets: [custom]).attributedText
    #expect(try destination("https://example.com", in: body) == "https://example.com")
    #expect(body.runs.first?.link == nil)
  }
}
