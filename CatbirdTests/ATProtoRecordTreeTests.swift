//
//  ATProtoRecordTreeTests.swift
//  CatbirdTests
//
//  Unit tests for Lane C: UTF-8 multi-byte emoji byteSlice facet highlighting,
//  `via` & unrecognized extension field extraction, structured tree badges,
//  in-app graph traversal link detection, and hierarchical filtering.
//

import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("ATProto Record Tree & UTF-8 ByteSlice Highlighter")
struct ATProtoRecordTreeTests {
  private static let sampleDID = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
  private static let pinnedCID = "bafyreiaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

  private static func samplePostJSONData() throws -> Data {
    let postText = "🎉 Hello @catbird.blue!"
    let mentionStart = "🎉 Hello ".utf8.count
    let mentionEnd = mentionStart + "@catbird.blue".utf8.count

    let rawJSON = """
      {
        "$type": "app.bsky.feed.post",
        "text": "\(postText)",
        "createdAt": "2026-12-28T10:00:00.000Z",
        "via": "Catbird iOS",
        "blue.catbird.clientBuild": 542,
        "facets": [
          {
            "index": {
              "byteStart": \(mentionStart),
              "byteEnd": \(mentionEnd)
            },
            "features": [
              {
                "$type": "app.bsky.richtext.facet#mention",
                "did": "\(sampleDID)"
              }
            ]
          }
        ],
        "embed": {
          "$type": "app.bsky.embed.record",
          "record": {
            "uri": "at://\(sampleDID)/app.bsky.feed.post/3k2quoted",
            "cid": "\(pinnedCID)"
          }
        }
      }
      """
    return try #require(rawJSON.data(using: .utf8))
  }

  @Test("UTF-8 byteSlice highlighter handles multi-byte emoji sequences accurately")
  func utf8ByteSliceHighlighterHandlesMultiByteEmoji() {
    let text = "🚀👨‍👩‍👧‍👦 @alice.bsky.social hello 🌍"
    let prefix = "🚀👨‍👩‍👧‍👦 "
    let mention = "@alice.bsky.social"
    let byteStart = prefix.utf8.count
    let byteEnd = byteStart + mention.utf8.count

    let highlight = ATProtoByteSliceHighlighter.highlight(
      text: text,
      byteStart: byteStart,
      byteEnd: byteEnd
    )

    #expect(highlight.isValidRange == true)
    #expect(highlight.before == prefix)
    #expect(highlight.slice == mention)
    #expect(highlight.after == " hello 🌍")
    #expect(highlight.totalUTF8Bytes == text.utf8.count)

    let outOfBounds = ATProtoByteSliceHighlighter.highlight(
      text: text,
      byteStart: 0,
      byteEnd: text.utf8.count + 10
    )
    #expect(outOfBounds.isValidRange == false)
    #expect(outOfBounds.slice.isEmpty)
  }

  @Test("Extracts via tag and unrecognized extension fields from typed post and raw JSON")
  func extractsViaAndExtensionFields() throws {
    let jsonData = try Self.samplePostJSONData()

    let typedPost = try JSONDecoder().decode(AppBskyFeedPost.self, from: jsonData)
    #expect(ATProtoPostMetadataExtractor.extractVia(from: typedPost) == "Catbird iOS")
    let record = try ATProtocolUnknown(typedPost).toData()
    #expect(ATProtoPostMetadataExtractor.extractVia(from: record) == "Catbird iOS")
    let decoded = try JSONDecoder().decode(ATProtoData.self, from: jsonData)
    #expect(ATProtoPostMetadataExtractor.extractVia(from: decoded) == "Catbird iOS")

    let extras = ATProtoPostMetadataExtractor.extensionFields(from: decoded)
    #expect(Set(extras.keys) == Set(["via", "blue.catbird.clientBuild"]))
    #expect(extras["blue.catbird.clientBuild"]?.intValue == 542)

    let blankViaData = ATProtoData.object(["via": .string("   \n  ")])
    #expect(ATProtoPostMetadataExtractor.extractVia(from: blankViaData) == nil)
  }

  @Test("Structured record tree emits extension, byteSlice facet, and strongRef badges with graph links")
  func structuredTreeBadgesAndGraphTraversal() throws {
    let jsonData = try Self.samplePostJSONData()
    let decoded = try JSONDecoder().decode(ATProtoData.self, from: jsonData)
    let nodes = ATProtoRecordTreeBuilder.buildNodes(from: decoded)

    let viaNode = try #require(nodes.first(where: { $0.key == "via" }))
    #expect(viaNode.isExtensionField == true)
    #expect(viaNode.badges.contains(.extensionField))

    let facetsNode = try #require(nodes.first(where: { $0.key == "facets" }))
    let firstFacet = try #require(facetsNode.children.first)
    let hasFacetBadge = firstFacet.badges.contains { badge in
      if case .byteSliceFacet(let highlight, let features) = badge {
        return highlight.slice == "@catbird.blue"
          && highlight.before == "🎉 Hello "
          && highlight.isValidRange
          && features == ["app.bsky.richtext.facet#mention"]
      }
      return false
    }
    #expect(hasFacetBadge == true)

    let embedNode = try #require(nodes.first(where: { $0.key == "embed" }))
    let recordNode = try #require(embedNode.children.first(where: { $0.key == "record" }))
    let expectedURI = try ATProtocolURI(uriString: "at://\(Self.sampleDID)/app.bsky.feed.post/3k2quoted")
    #expect(recordNode.badges.contains(.strongRef(uri: expectedURI.uriString(), cid: Self.pinnedCID)))
    #expect(recordNode.linkTarget == .record(uri: expectedURI, pinnedCID: Self.pinnedCID))
  }

  @Test("Record tree filters deeply nested DIDs while preserving ancestor paths and pretty JSON")
  func treeFilterAndPrettyJSON() throws {
    let jsonData = try Self.samplePostJSONData()
    let decoded = try JSONDecoder().decode(ATProtoData.self, from: jsonData)
    let nodes = ATProtoRecordTreeBuilder.buildNodes(from: decoded)

    let filtered = ATProtoRecordTreeBuilder.filter(nodes, query: Self.sampleDID)
    #expect(filtered.contains(where: { $0.key == "facets" }))
    #expect(filtered.contains(where: { $0.key == "embed" }))
    #expect(!filtered.contains(where: { $0.key == "via" }))

    let pretty = ATProtoRecordTreeBuilder.prettyJSON(from: decoded)
    #expect(pretty.contains("\"via\" : \"Catbird iOS\""))
    #expect(pretty.contains("\"blue.catbird.clientBuild\" : 542"))
  }
}
