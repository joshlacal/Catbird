import BluemojiKit
import Foundation
import Petrel
import SwiftData
import Testing

@testable import Catbird

/// The same alias in two collections. No network or account access is required.
private final class CompositionCatalogProtocol: URLProtocol {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.lastPathComponent == "blue.moji.collection.searchItems",
      request.httpMethod == "GET", request.value(forHTTPHeaderField: "Authorization") == nil,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let cid = "bafyreigcbejsa3332dexqnqg5t5nx5d46g57u2nndfotuiwjsq3hvsmkfa"
    let asset = "bafkreid2gz6qqan76e5ixrw2tgrwof5aqhulxj2gqptryn7j7s4og5vepm"
    let blob = """
      {"ref":{"$link":"\(asset)"},"size":21278,"$type":"blob","mimeType":"image/png"}
      """
    let items = ["did:plc:w5pfavrjij2ax3ur34tvbkg2", "did:plc:kmzpsik7s5y5fwu7nnkngfx4"].map { did in
      """
      {"uri":"at://\(did)/blue.moji.collection.item/wave","did":"\(did)","name":":wave:","cid":"\(cid)",
      "alt":"A waving hand","formats":{"$type":"blue.moji.collection.item#formats_v1","png_128":\(blob)},
      "stickerFormats":{"$type":"blue.moji.collection.item#stickerFormats_v0","png_512":\(blob)}}
      """
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{\"items\":[\(items.joined(separator: ","))]}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@Suite("Bluemoji composition and draft ownership")
@MainActor
struct BluemojiCompositionTests {
  private func catalogItems() async throws -> (BluemojiItem, BluemojiItem) {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CompositionCatalogProtocol.self]
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    let page = try await BluemojiCatalog(session: session).search(query: "wave")
    try #require(page.items.count == 2)
    return (page.items[0], page.items[1])
  }

  @Test("The exact selected occurrence gets a byte-indexed facet after a Unicode edit")
  func byteOffsetsAndEdits() async throws {
    let (item, _) = try await catalogItems()
    var composition = BluemojiComposition()
    let start = "🌐 :wave: "
    let inserted = composition.insert(item, into: start, replacing: NSRange(location: start.utf16.count, length: 0))
    let text = try #require(inserted)
    let prefix = "👨‍👧 e\u{301} "
    let edited = prefix + text
    composition.reconcile(from: text, to: edited, caret: prefix.utf16.count)
    let facets = composition.facets(in: edited, excluding: [])
    #expect(facets.count == 1)
    #expect(facets.first?.index.byteStart == (prefix + start).utf8.count)
    #expect(facets.first?.index.byteEnd == edited.utf8.count)
    #expect(composition.facets(in: edited, excluding: facets).isEmpty)
    composition.reconcile(from: edited, to: String(edited.dropLast()) + "!")
    #expect(composition.isEmpty)
  }

  @Test("Deleting either duplicate preserves its neighbor's actual collection", arguments: [true, false])
  func deleteDuplicate(first: Bool) async throws {
    let (left, right) = try await catalogItems()
    var composition = BluemojiComposition()
    let firstInsert = composition.insert(left, into: "", replacing: NSRange(location: 0, length: 0))
    let one = try #require(firstInsert)
    let secondInsert = composition.insert(right, into: one, replacing: NSRange(location: one.utf16.count, length: 0))
    let two = try #require(secondInsert)
    composition.reconcile(from: two, to: one, caret: first ? 0 : one.utf16.count)
    #expect(composition.placements.count == 1)
    #expect(composition.placements.first?.location == 0)
    #expect(composition.placements.first?.item.did == (first ? right.did : left.did))
  }

  @Test("An inline selection is preserved beside a different creator’s sticker with the same name")
  func sameAliasCaption() async throws {
    let (inline, sticker) = try await catalogItems()
    try #require(inline.did != sticker.did && inline.name == sticker.name)
    let embed = try #require(sticker.stickerEmbed)
    let post = AppBskyFeedPost(
      text: inline.name, facets: [inline.facet(byteStart: 0)], embed: .unexpected(embed),
      createdAt: ATProtocolDate(date: Date()))
    let rendered = try #require(FeedBluemojiSticker(record: post, projected: nil, visibility: .public))
    #expect(rendered.alias == inline.name)
    #expect(!rendered.replacesText)
  }

  @Test("A selected alias separates neighboring tags and URLs without adding spaces to the draft")
  func neighboringFacets() async throws {
    let (item, _) = try await catalogItems()
    for prefix in ["🌱 #birding", "🌱 https://example.com/post"] {
      var selection = BluemojiComposition()
      let result = selection.insert(
        item, into: prefix + "#朝", replacing: NSRange(location: prefix.utf16.count, length: 0))
      let text = try #require(result)
      let automatic = selection.textForAutomaticFacets(text, excluding: [])
      #expect(automatic.utf8.count == text.utf8.count)
      let parsed = PostParser.parsePostContent(automatic, detectLanguage: false)
      let inline = selection.facets(in: text, excluding: parsed.facets)
      #expect(text == prefix + item.name + "#朝")
      #expect(parsed.facets.count == 2)
      #expect(parsed.facets.contains { $0.index.byteEnd == prefix.utf8.count })
      #expect(parsed.facets.contains { $0.index.byteStart == (prefix + item.name).utf8.count })
      #expect(inline.count == 1)
      #expect(inline.first?.index.byteStart == prefix.utf8.count)
      #expect(selection.textForAutomaticFacets(text, excluding: inline) == text)
    }
  }

  @Test("Invalid selection ranges cannot split a character or change existing metadata")
  func invalidSelection() async throws {
    let (item, _) = try await catalogItems()
    var composition = BluemojiComposition()
    let text = "🌱"
    for range in [NSRange(location: 1, length: 0), NSRange(location: NSNotFound, length: 1)] {
      let changed = composition.insert(item, into: text, replacing: range)
      #expect(changed == nil)
      #expect(composition.isEmpty)
    }
  }

  @Test("A saved draft retains references and older drafts decode without them")
  func localDraft() async throws {
    let (item, sticker) = try await catalogItems()
    var entry = ThreadEntry()
    let old = CodableThreadEntry(from: entry, parentPost: nil, quotedPost: nil)
    let legacy = try JSONEncoder().encode(old)
    let oldRecord = try #require(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
    #expect(oldRecord["bluemoji"] == nil)
    #expect(try JSONDecoder().decode(CodableThreadEntry.self, from: legacy).toThreadEntry().bluemoji.isEmpty)
    let inserted = entry.bluemoji.insert(item, into: "", replacing: NSRange(location: 0, length: 0))
    entry.text = try #require(inserted)
    entry.bluemoji.sticker = sticker
    let archived = try JSONEncoder().encode(CodableThreadEntry(from: entry, parentPost: nil, quotedPost: nil))
    let restored = try JSONDecoder().decode(CodableThreadEntry.self, from: archived).toThreadEntry()
    #expect(restored.bluemoji == entry.bluemoji)
    #expect(restored.bluemoji.publishedText(" \n") == sticker.name)
    #expect(restored.bluemoji.publishedText("hello") == "hello")
    let embed = try #require(restored.bluemoji.sticker?.stickerEmbed)
    let wire = try JSONEncoder().encode(embed)
    let json = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])
    #expect(json["$type"] as? String == "blue.moji.embed.sticker")
    let value = try #require(json["sticker"] as? [String: Any])
    let reference = try #require(value["record"] as? [String: String])
    #expect(reference["uri"] == sticker.uri)
    #expect(reference["cid"] == sticker.cid)
  }

  @Test("The upload permission is separate from reading and publishing regular posts")
  func createPermission() {
    let scope = GatewayPermission.createBluemoji
    #expect(scope.isGranted(by: ["repo:blue.moji.collection.item?action=create"]))
    #expect(scope.isGranted(by: ["transition:generic"]))
    #expect(!scope.isGranted(by: ["repo:app.bsky.feed.post?action=create", "atproto"]))
    #expect(!scope.isGranted(by: ["repo:blue.moji.collection.item?action=delete"]))
  }

}

extension BluemojiCompositionTests {
  #if DEBUG
    private func editor() async throws -> (PostComposerViewModel, SceneComposerEditingSession) {
      let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
      let state = await writableTestAppState(client: client)
      let defaults = try #require(UserDefaults(suiteName: "BluemojiCompositionTests.\(UUID())"))
      let container = try ModelContainer(
        for: DraftPost.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
      )
      let manager = ComposerDraftManager(
        accountDID: state.userDID, modelContext: container.mainContext, defaults: defaults)
      let session = SceneComposerEditingSession(
        manager: manager, accountDID: state.userDID, sceneID: UUID(), defaults: defaults)
      let model = PostComposerViewModel(appState: state, editingSession: session)
      try model.startEditing()
      return (model, session)
    }

    @Test("A link preview arriving while the picker is open still allows inline emoji")
    func liveLinkPreview() async throws {
      let (inline, sticker) = try await catalogItems()
      let (model, session) = try await editor()
      let url = "https://example.org/post"
      model.postText = url
      model.cursorPosition = url.utf16.count
      model.selectedEmbedURL = url
      let target = try #require(model.bluemojiTarget())
      #expect(target.canAttachSticker)
      model.urlCards[url] = URLCardResponse(
        error: "", likelyType: "html", url: url, title: "Birds", description: "A list", image: "")
      #expect(model.isCurrentBluemojiTarget(target))
      #expect(!model.canAttachSticker)
      let blocked = model.selectBluemoji(sticker, sticker: true, target: target)
      #expect(blocked == nil)
      #expect(model.selectedEmbedURL == url)
      let inserted = model.selectBluemoji(inline, sticker: false, target: target)
      #expect(inserted != nil)
      #expect(!model.isCurrentBluemojiTarget(target))
      #expect(model.bluemoji.placements.first?.item == inline)
      #expect(model.bluemoji.sticker == nil)
      #expect(session.currentDraft != nil)
      model.textProcessingDebounceTask?.cancel()
      model.urlCardDebounceTask?.cancel()
    }

    @Test("Bluemoji lock a public audience only until removal", arguments: [false, true])
    func publicAudience(sticker: Bool) async throws {
      let (item, _) = try await catalogItems()
      let (model, session) = try await editor()
      #expect(model.canChangeDestination)
      let target = try #require(model.bluemojiTarget())
      let inserted = model.selectBluemoji(item, sticker: sticker, target: target)
      #expect(inserted != nil)
      #expect(!model.canChangeDestination)
      model.selectDestination(.circle(CircleTestFixtures.family))
      #expect(model.destination == .public)
      if sticker {
        model.removeSticker()
      } else {
        model.updateFromAttributedText(NSAttributedString(string: ""), cursorPosition: 0)
      }
      #expect(model.bluemoji.isEmpty)
      #expect(model.canChangeDestination)
      model.selectDestination(.circle(CircleTestFixtures.family))
      #expect(model.destination == .circle(CircleTestFixtures.family))
      #expect(model.bluemojiTarget() == nil)
      withExtendedLifetime(session) {}
    }

    @Test("Picking a second sticker never silently replaces the first")
    func stickerOwnership() async throws {
      let (first, second) = try await catalogItems()
      let (model, session) = try await editor()
      let target = try #require(model.bluemojiTarget())
      let attached = model.selectBluemoji(first, sticker: true, target: target)
      #expect(attached == .sticker)
      let newTarget = try #require(model.bluemojiTarget())
      #expect(!newTarget.canAttachSticker)
      for selection in [target, newTarget] {
        let blocked = model.selectBluemoji(second, sticker: true, target: selection)
        #expect(blocked == nil)
        #expect(model.bluemoji.sticker == first)
      }
      let inserted = model.selectBluemoji(second, sticker: false, target: newTarget)
      #expect(inserted != nil)
      #expect(model.bluemoji.sticker == first)
      #expect(model.bluemoji.placements.first?.item == second)
      #expect(session.currentDraft?.stickerCount == 1)
    }

    @Test("Quoted inline emoji defer to the hosted renderer even when the feed omits all projected embeds")
    func inlineQuote() async throws {
      let (item, _) = try await catalogItems()
      let source = try FeedRowTestPosts.cachedPost().feedViewPost.post
      let post = AppBskyFeedPost(text: item.name, facets: [item.facet(byteStart: 0)], createdAt: source.indexedAt)
      let quote = AppBskyEmbedRecord.ViewRecord(
        uri: source.uri, cid: source.cid, author: source.author, value: .record(post), indexedAt: source.indexedAt)
      #expect(!NativeFeedRowSupport.supportsQuoteRecord(.appBskyEmbedRecordViewRecord(quote), policy: nil))
    }

    @Test("Public threads preserve independent rich text and stickers through submission")
    func submitThread() async throws {
      let (item, sticker) = try await catalogItems()
      let (model, session) = try await editor()
      model.postText = "💬 "
      model.cursorPosition = model.postText.utf16.count
      let target = try #require(model.bluemojiTarget())
      let inserted = model.selectBluemoji(item, sticker: false, target: target)
      #expect(inserted == .inline(NSRange(location: model.postText.utf16.count, length: 0)))
      #expect(model.postText == "💬 :wave:")
      let stale = model.selectBluemoji(sticker, sticker: true, target: target)
      #expect(stale == nil)
      #expect(model.bluemoji.sticker == nil)
      let snapshot = try #require(session.currentDraft)
      #expect(!DraftSyncTranslator.isSyncable(snapshot))
      model.enterThreadMode()
      model.addNewThreadEntry()
      model.selectedEmbedURL = "https://unavailable.invalid/"
      let second = try #require(model.bluemojiTarget())
      let result = model.selectBluemoji(sticker, sticker: true, target: second)
      #expect(result == .sticker)
      #expect(model.bluemoji.sticker == sticker)
      #expect(model.selectedEmbedURL == nil)
      #expect(model.bluemoji.placements.isEmpty)
      model.textProcessingDebounceTask?.cancel()
      model.urlCardDebounceTask?.cancel()
      let capture = Submission()
      model.threadSubmitForTesting = { texts, facets, embeds in
        await capture.receive(texts, facets, embeds)
      }
      #expect(try await model.createThread(playFeedback: false))
      #expect(await capture.texts == ["💬 :wave:", ":wave:"])
      #expect(await capture.byteOffsets == [["💬 ".utf8.count], []])
      #expect(await capture.stickers == [false, true])
    }

    @Test("Sticker-only drafts show their description and pasted links stay in text")
    func stickerPreviewAndLinks() async throws {
      let (_, sticker) = try await catalogItems()
      let (model, session) = try await editor()
      let target = try #require(model.bluemojiTarget())
      let result = model.selectBluemoji(sticker, sticker: true, target: target)
      #expect(result == .sticker)
      model.selectedEmbedURL = "https://example.org/"
      #expect(model.bluemojiIssue == .competingAttachment)
      model.selectedEmbedURL = nil
      #expect(model.bluemojiIssue == nil)
      model.postText = "https://example.org/"
      model.updatePostContent()
      await model.textProcessingDebounceTask?.value
      #expect(model.detectedURLs.contains("https://example.org/"))
      #expect(model.urlEmbedSelectionTask == nil || model.urlEmbedSelectionTask?.isCancelled == true)
      #expect(model.selectedEmbedURL == nil)
      model.postText = ""
      model.updateCurrentThreadEntry()
      let draft = try #require(session.currentDraft)
      #expect(draft.stickerCount == 1)
      #expect(DraftPost.hasMedia(draft))
      let onlySticker = PostComposerDraft(
        postText: "", mediaItems: [], videoItem: nil, selectedGif: nil, selectedLanguages: [],
        selectedLabels: [], outlineTags: [],
        threadEntries: [CodableThreadEntry(from: model.currentThreadEntry, parentPost: nil, quotedPost: nil)],
        isThreadMode: false, currentThreadIndex: 0, parentPostURI: nil, quotedPostURI: nil)
      #expect(DraftPost.previewText(for: onlySticker).contains("A waving hand"))
      let queued = ComposerOutboxItem(accountDID: model.appState.userDID, draft: onlySticker, recordKeys: ["test"])
      #expect(queued.previewText == DraftPost.previewText(for: onlySticker))
    }

    @Test("Keyboard normalization updates a following emoji’s byte and cursor positions")
    func normalizedPrefix() async throws {
      let (item, _) = try await catalogItems()
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      model.postText = "é "
      model.cursorPosition = model.postText.utf16.count
      let target = try #require(model.bluemojiTarget())
      let result = model.selectBluemoji(item, sticker: false, target: target)
      #expect(result != nil)
      let normalized = "e\u{301} :wave:"
      model.updateFromAttributedText(NSAttributedString(string: normalized), cursorPosition: 2)
      #expect(model.postText.utf8.elementsEqual(normalized.utf8))
      #expect(model.bluemoji.placements.first?.location == 3)
      #expect(model.bluemoji.facets(in: model.postText, excluding: []).first?.index.byteStart == 4)
    }

    @Test("Canonically equal source text with different UTF-16 lengths can receive an emoji")
    func normalizedText() async throws {
      let (item, _) = try await catalogItems()
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      model.postText = "e\u{301}"
      model.richAttributedText = NSAttributedString(string: "é")
      let current = try #require(model.bluemojiTarget())
      let target = BluemojiTarget(
        id: current.id, claim: current.claim, text: current.text, selection: NSRange(location: 2, length: 0),
        canAttachSticker: current.canAttachSticker)
      let result = model.selectBluemoji(item, sticker: false, target: target)
      #expect(result == .inline(NSRange(location: 8, length: 0)))
      #expect(model.postText.utf8.elementsEqual("e\u{301}:wave:".utf8))
    }

    private actor Submission {
      var texts = [String]()
      var byteOffsets = [[Int]]()
      var stickers = [Bool]()

      func receive(
        _ texts: [String], _ facets: [[AppBskyRichtextFacet]], _ embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?]
      ) {
        self.texts = texts
        byteOffsets = facets.map { $0.map(\.index.byteStart) }
        stickers = embeds.map { embed in
          if case .unexpected = embed { return true }
          return false
        }
      }
    }
  #endif
}
