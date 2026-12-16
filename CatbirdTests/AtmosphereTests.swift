import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Atmosphere typed previews and activity")
@MainActor
struct AtmosphereTests {
  private let owner = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
  private let other = "did:plc:og5t4xeyapx5fwjx5hnr2c56"
  private let date = "2026-12-15T12:00:00.000Z"

  private func decode<T: Decodable>(_ type: T.Type, _ payload: [String: Any]) throws -> T {
    try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: payload))
  }

  private func article(_ url: String = "https://example.com/story") -> [String: Any] {
    [
      "$type": "app.bsky.embed.external#viewArticle", "uri": url,
      "title": "Story", "description": "Good news", "readingTime": 4,
      "image": "https://cdn.bsky.app/img/example"
    ]
  }

  private func ref(_ key: String) -> [String: String] {
    ["uri": "at://\(owner)/site.standard.document/\(key)", "cid": CID.fromDAGCBOR(Data(key.utf8)).string]
  }

  private func preview(_ data: [String: Any]) throws -> AtmosphereContent? {
    let view = try decode(
      AppBskyEmbedExternal.View.self,
      [
        "external": ["uri": "https://example.com", "title": "Link", "description": ""],
        "data": data
      ])
    return try AtmosphereContent(#require(view.data), outer: view.external)
  }

  @Test func acceptsOnlyPublicHTTPSAndNeverFetchesArbitraryImages() throws {
    let content = try #require(try preview(article()))
    #expect(content.kind == .article)
    #expect(content.image?.host == "cdn.bsky.app")
    #expect(content.url.absoluteString == "https://example.com/story")
    for url in ["http://example.com", "https://user@example.com", "https://127.0.0.1", "https://example.com:8080"] {
      let blocked = try preview(article(url))
      #expect(blocked == nil)
    }
    var item = article()
    item["image"] = "https://cdn.bsky.app.example.com/tracker"
    let stripped = try #require(try preview(item))
    #expect(stripped.image == nil)
  }

  @Test func typedMetadataRequiresARealGalleryAndDistinguishesEndedStreams() throws {
    let empty = try preview([
      "$type": "app.bsky.embed.external#viewGallery", "uri": "https://example.com/gallery",
      "title": "Gallery", "description": "", "items": []
    ])
    #expect(empty?.kind == .link)
    #expect(empty?.image == nil)
    let stream = try #require(
      try preview([
        "$type": "app.bsky.embed.external#viewLivestream", "uri": "https://example.com/live",
        "title": "Live", "description": "", "active": true, "endedAt": date
      ]))
    #expect(stream.kind == .livestream)
    #expect(stream.detail == String(localized: "Ended"))
  }

  @Test func publisherModerationAndMutedTextApplyToHydratedArticle() throws {
    var data = article()
    let labels = [["src": owner, "uri": "https://example.com", "val": "!hide", "cts": date]]
    data["publisher"] = ["uri": "https://example.com", "title": "News", "description": "", "labels": labels]
    let hidden = try #require(try preview(data))
    #expect(!hidden.allowed(policy: .failClosed, muted: .init(words: [])))
    #expect(ExternalEmbedSystemLabelVisibility.resolve(hidden.labels) == .hide)
    let muted = MutedWord(id: "muted", value: "news", targets: ["content"], actorTarget: nil, expiresAt: nil)
    let story = try #require(try preview(article()))
    #expect(!story.allowed(policy: .failClosed, muted: .init(words: [muted]), embedded: true))
  }

  @Test func groupedActivityJoinsOnlyVisibleActorsAndMatchingCollection() throws {
    let subject: [String: Any] = ["ref": ref("article"), "view": article()]
    let activity: [String: Any] = ["ref": ref("one"), "actor": owner, "indexedAt": date]
    let hidden: [String: Any] = ["ref": ref("two"), "actor": other, "indexedAt": date]
    var group: [String: Any] = [
      "$type": "app.bsky.unspecced.getAtmosphereTimelineV2#activitySubjectGroup",
      "collection": "site.standard.graph.recommend", "indexedAt": date,
      "subject": subject, "activities": [hidden, activity]
    ]
    let related: [[String: Any]] = [
      ["$type": "app.bsky.actor.defs#profileViewBasic", "did": owner, "handle": "alice.example.com"],
      [
        "$type": "app.bsky.actor.defs#profileViewBasic", "did": other, "handle": "bob.example.com",
        "viewer": ["muted": true]
      ]
    ]
    func rows() throws -> [AtmosphereContent] {
      let response = try decode(AtmosphereTimeline.Timeline.Output.self, ["feed": [group], "relatedViews": related])
      return AtmosphereTimeline.rows(response, additional: [:], policy: .failClosed)
    }
    let result = try rows()
    #expect(result.count == 1)
    #expect(result.first?.actors.map(\.handle.value) == ["alice.example.com"])
    group["collection"] = "social.grain.gallery"
    let mismatched = try rows()
    #expect(mismatched.isEmpty)
  }

  @Test func missingRecordsAreDeduplicatedAndHydratedByPositionOnly() throws {
    let missing = try #require(ref("missing")["uri"])
    let loaded = try #require(ref("loaded")["uri"])
    let activities: [[String: Any]] = [missing, loaded, missing].enumerated().map { index, uri in
      ["ref": ref("a\(index)"), "indexedAt": date, "subject": uri]
    }
    let group: [String: Any] = [
      "$type": "app.bsky.unspecced.getAtmosphereTimelineV2#activityActorGroup",
      "collection": "site.standard.document", "indexedAt": date, "actor": owner,
      "subjects": [["ref": ref("loaded"), "view": article()]], "activities": activities
    ]
    let page = try decode(AtmosphereTimeline.Timeline.Output.self, ["feed": [group], "relatedViews": []])
    let requests = AtmosphereTimeline.missingSubjects(page)
    #expect(requests.map { $0.uriString() } == [missing])
    let short = AtmosphereTimeline.Records.Output(views: [])
    #expect(AtmosphereTimeline.hydration(short, for: requests).isEmpty)
    let response = try decode(AtmosphereTimeline.Records.Output.self, ["views": [["view": article()]]])
    #expect(AtmosphereTimeline.hydration(response, for: requests)[missing]?.kind == .article)
  }
}
