import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Post editing")
struct PostEditTests {
  #if DEBUG && os(iOS)
    @MainActor
    @Test func lazyRevisionPreservesLanguageTagsAndEmbed() async throws {
      let base = SocialActionsFixtureData.original
      let raw = ATProtoData.object([
        "$type": .string("app.bsky.feed.post"),
        "text": .string("Photo"),
        "langs": .array([.string("pt-BR"), .string("zh-Hant")]),
        "embed": .object(["$type": .string("app.bsky.embed.images")])
      ])
      let post = AppBskyFeedDefs.PostView(
        uri: base.uri, cid: base.cid, author: base.author, record: .data(raw), indexedAt: base.indexedAt
      )
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: post.author.did.didString(), client: client)
      let revision = ComposerRevision(post: post) { _ in }
      let editor = revision.makeEditor(appState: state)
      #expect(!revision.hasChanges(in: editor))
      #expect(editor.selectedLanguages.map(\.languageTag) == ["pt-BR", "zh-Hant"])
      revision.updateText(NSAttributedString(string: ""), in: editor)
      #expect(revision.canSave(editor, now: post.indexedAt.date.addingTimeInterval(30)))
      let updated = try revision.draft(from: editor).applying(to: raw)
      #expect(updated["langs"] == raw["langs"])
      #expect(updated["embed"] == raw["embed"])
    }

    @MainActor
    @Test func publishedRevisionDoesNotClaimADraftAndCannotResubmit() async {
      let post = SocialActionsFixtureData.original
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: post.author.did.didString(), client: client)
      let revision = ComposerRevision(post: post) { _ in }
      let editor = revision.makeEditor(appState: state)
      let opened = post.indexedAt.date.addingTimeInterval(60)
      #expect(editor.editingSession == nil)
      #expect(!editor.ownsEditingDraft)
      #expect(editor.postText == revision.original.text)
      #expect(!revision.hasChanges(in: editor))
      #expect(!revision.canSave(editor, now: opened))

      revision.updateText(NSAttributedString(string: "The kingfisher is back by the river."), in: editor)
      #expect(revision.hasChanges(in: editor))
      #expect(revision.draft(from: editor).text == editor.richAttributedText.string)
      #expect(revision.canSave(editor, now: opened))
      #expect(!revision.canSave(editor, now: post.indexedAt.date.addingTimeInterval(PostEditPolicy.window)))
      revision.unconfirmed = true
      #expect(!revision.canSave(editor, now: opened))
    }
  #endif

  @MainActor
  @Test func mergingEngagementKeepsHistoryAccessible() async throws {
    let base = PostViewModelTestFixtures.testPost
    let edited = AppBskyFeedDefs.PostView(
      uri: base.uri, cid: base.cid, author: base.author, record: base.record,
      indexedAt: base.indexedAt, editedAt: ATProtocolDate(date: Date()))
    let manager = PostShadowManager()
    await manager.updateShadow(forUri: base.uri.uriString()) { $0.bookmarked = true }
    let merged = manager.mergeShadow(post: edited)
    #expect(merged.editedAt == edited.editedAt)
    #expect(!PostEditPolicy.canEdit(merged))
  }

  @Test func eligibilityUsesOriginalIndexDate() {
    let now = Date()
    let weekAgo = now.addingTimeInterval(-604_800)
    let recent = now.addingTimeInterval(-299)
    #expect(PostEditPolicy.eligible(indexed: recent, created: nil, edited: false, now: now))
    #expect(PostEditPolicy.eligible(indexed: recent, created: weekAgo, edited: false, now: now))
    #expect(!PostEditPolicy.eligible(indexed: recent, created: weekAgo.addingTimeInterval(1), edited: false, now: now))
    #expect(!PostEditPolicy.eligible(indexed: recent, created: nil, edited: true, now: now))
    #expect(!PostEditPolicy.eligible(indexed: recent.addingTimeInterval(-1), created: nil, edited: false, now: now))
  }

  private var record: ATProtoData {
    .object([
      "$type": .string("app.bsky.feed.post"),
      "text": .string("See #sky"),
      "future": .object(["enabled": .bool(true)]),
      "createdAt": .string("2025-02-02T02:02:02.000Z"),
      "facets": .array([
        .object([
          "index": .object(["byteStart": .integer(4), "byteEnd": .integer(8)]),
          "features": .array([.object(["$type": .string("app.bsky.richtext.facet#tag"), "tag": .string("sky")])])
        ])
      ])
    ])
  }

  @Test func updatesByteOffsetsButKeepsFacetFeatures() throws {
    var draft = PostEditDraft(record: record)
    draft.text = "🌅 #sky"
    let result = try draft.applying(to: record)
    #expect(result["facets"]?[0]?["index"]?["byteStart"] == .integer(5))
    #expect(result["facets"]?[0]?["index"]?["byteEnd"] == .integer(9))
    #expect(result["facets"]?[0]?["features"] == record["facets"]?[0]?["features"])
    #expect(result["future"] == record["future"])
    #expect(result["createdAt"] == record["createdAt"])
    draft.text = "🌅 #night"
    #expect(throws: PostEditError.self) { try draft.applying(to: record) }
  }

  @Test func nestedGalleryPreservesUnknownItemsQuoteAndWarnings() throws {
    var fields = try #require(record.objectValue)
    fields["embed"] = .object([
      "$type": .string("app.bsky.embed.recordWithMedia"),
      "record": .object(["uri": .string("at://example.com/app.bsky.feed.post/abc")]),
      "media": .object([
        "$type": .string("app.bsky.embed.gallery"),
        "items": .array([.object(["future": .bool(true)]), .object(["alt": .string("Old")])])
      ])
    ])
    fields["labels"] = .object([
      "$type": .string("com.atproto.label.defs#selfLabels"),
      "values": .array([.object(["val": .string("existing")])])
    ])
    let post = ATProtoData.object(fields)
    var draft = PostEditDraft(record: post)
    draft.alts = ["Sunrise"]
    draft.labels = ["nudity"]
    draft.languages = "en, fr"
    let result = try draft.applying(to: post)
    #expect(result["embed"]?["record"] == post["embed"]?["record"])
    #expect(result["embed"]?["media"]?["items"]?[0] == post["embed"]?["media"]?["items"]?[0])
    #expect(result["embed"]?["media"]?["items"]?[1]?["alt"] == .string("Sunrise"))
    #expect(result["labels"]?["values"]?[0]?["val"] == .string("existing"))
    #expect(result["labels"]?["values"]?[1]?["val"] == .string("nudity"))
    #expect(result["langs"] == .array([.string("en"), .string("fr")]))
    draft.languages = "en, de, fr, it"
    #expect(throws: PostEditError.self) { try draft.applying(to: post) }
  }
}
