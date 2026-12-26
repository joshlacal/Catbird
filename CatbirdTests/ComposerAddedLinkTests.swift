import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// A link that someone adds belongs to the words it was put on and opens the address they chose, also when
/// those words read like another address. What the composer finds by itself always follows the text.
@MainActor
@Suite("Links added in the composer", .timeLimit(.minutes(1)))
struct ComposerAddedLinkTests {

  // MARK: - Words that read like an address

  @Test("a long address under its shortened label is posted once, and whole")
  func shortenedLabel() async throws {
    let address = "https://www.example.com/2026/12/25/science/birds-in-winter.html"
    let model = await composer("Worth reading: ")
    try addLink(address, to: model, at: model.postText.utf16.count)

    let posted = try await post(model)
    #expect(posted == [Posted(words: "www.example.com/2026/12/25/sci…", target: address)])
  }

  @Test("words that are an address themselves open the address that was chosen for them")
  func wordsThatAreAnAddress() async throws {
    let model = await composer("Read example.com today")
    try addLink("https://example.org/other", to: model, on: "example.com")

    let posted = try await post(model)
    #expect(posted == [Posted(words: "example.com", target: "https://example.org/other")])
  }

  @Test("a hashtag that was made a link is a link")
  func linkedHashtag() async throws {
    let model = await composer("More about #birds")
    try addLink("https://example.com/birds", to: model, on: "#birds")

    let posted = try await post(model)
    #expect(posted == [Posted(words: "#birds", target: "https://example.com/birds")])
  }

  @Test("a mention inside the words of an added link is part of that link", arguments: [false, true])
  func mentionInsideALink(isResolved: Bool) async throws {
    let alice = try person("alice.test", did: "did:plc:alice")
    let model = await composer("See @alice.test on the web")
    model.mentionSearchForTesting = { _ in alice }
    if isResolved { model.resolvedProfiles["alice.test"] = alice }
    try addLink("https://example.com/alice", to: model, on: "@alice.test on the web")

    let posted = try await post(model)
    #expect(posted == [Posted(words: "@alice.test on the web", target: "https://example.com/alice")])
  }

  @Test("linked words that get another address open that one")
  func anotherAddress() async throws {
    let model = await composer("Read the report")
    try addLink("https://example.com/draft", to: model, on: "report")
    try addLink("https://example.com/final", to: model, on: "report")

    let posted = try await post(model)
    #expect(posted == [Posted(words: "report", target: "https://example.com/final")])
  }

  @Test("an address next to an added link keeps its own link")
  func addressBesideAnAddedLink() async throws {
    let model = await composer("The report, then https://example.org for the rest")
    try addLink("https://example.com/report", to: model, on: "report")

    let posted = try await post(model)
    #expect(
      posted == [
        Posted(words: "report", target: "https://example.com/report"),
        Posted(words: "https://example.org", target: "https://example.org")
      ])
  }

  @Test("the link card belongs to the whole address, not to its shortened label")
  func cardAddress() async throws {
    let address = "https://www.example.com/2026/12/25/science/birds-in-winter.html"
    let editor = Editor(await composer("Worth reading: "))
    try addLink(address, to: editor.model, at: editor.model.postText.utf16.count)
    await editor.pause()

    #expect(editor.model.detectedURLs == [address])
  }

  // MARK: - What the composer finds follows the text

  @Test(
    "an address edited after a pause is posted as it reads now",
    arguments: [
      ("nother", "https://example.com/a", "https://example.com/another-wren"),
      ("s", "https://example.com/a-wren", "https://example.com/a-wrens")
    ])
  func editedAddress(typed: String, after words: String, address: String) async throws {
    let editor = Editor(await composer("Read https://example.com/a-wren today"))
    await editor.pause()
    editor.type(typed, after: words)

    let posted = try await post(editor.model)
    #expect(posted == [Posted(words: address, target: address)])
  }

  @Test("a hashtag finished after a pause is posted once")
  func finishedHashtag() async throws {
    let editor = Editor(await composer("Hello #bird"))
    await editor.pause()
    editor.type("s", after: "#bird")

    let posted = try await post(editor.model)
    #expect(posted == [Posted(words: "#birds", target: "#birds")])
  }

  @Test("an address from a saved draft is posted as it reads now")
  func addressFromASavedDraft() async throws {
    // Earlier versions saved the addresses the composer had found among the added links.
    let address = "https://example.com/a-wren"
    var saved = ThreadEntry()
    saved.text = "Read \(address) today"
    saved.linkFacets = [
      RichTextFacetUtils.LinkFacet(
        range: (saved.text as NSString).range(of: address), url: try #require(URL(string: address)),
        displayText: address)
    ]
    let restored = CodableThreadEntry(from: saved, parentPost: nil, quotedPost: nil).toThreadEntry()
    let editor = Editor(await composer(restored))
    editor.type("nother", after: "https://example.com/a")

    let edited = "https://example.com/another-wren"
    let posted = try await post(editor.model)
    #expect(posted == [Posted(words: edited, target: edited)])
  }

  @Test("a secure link on its own domain name stays secure after a draft is saved")
  func secureLinkFromASavedDraft() async throws {
    var saved = ThreadEntry()
    saved.text = "Read example.com today"
    saved.linkFacets = [
      RichTextFacetUtils.LinkFacet(
        range: (saved.text as NSString).range(of: "example.com"),
        url: try #require(URL(string: "https://example.com")), displayText: "example.com")
    ]
    let model = await composer(CodableThreadEntry(from: saved, parentPost: nil, quotedPost: nil).toThreadEntry())

    let posted = try await post(model)
    #expect(posted == [Posted(words: "example.com", target: "https://example.com")])
  }

  @Test("a mention from a saved draft is posted once")
  func mentionFromASavedDraft() async throws {
    let alice = try person("alice.test", did: "did:plc:alice")
    var saved = ThreadEntry()
    saved.text = "Hello @alice.test"
    saved.linkFacets = [
      RichTextFacetUtils.LinkFacet(
        range: (saved.text as NSString).range(of: "@alice.test"),
        url: try #require(URL(string: "mention://did%3Aplc%3Aalice")), displayText: "@alice.test")
    ]
    let model = await composer(CodableThreadEntry(from: saved, parentPost: nil, quotedPost: nil).toThreadEntry())
    model.mentionSearchForTesting = { _ in alice }

    let posted = try await post(model)
    #expect(posted == [Posted(words: "@alice.test", target: "did:plc:alice")])
  }

  // MARK: - An added link stays on its words

  @Test("typing before an added link leaves the link on its words")
  func typingBeforeALink() async throws {
    let model = await composer("Read the report")
    try addLink("https://example.com/report", to: model, on: "report")
    let editor = Editor(model)
    await editor.pause()
    editor.type(" all of", after: "Read")

    let posted = try await post(model)
    #expect(posted == [Posted(words: "report", target: "https://example.com/report")])
  }

  @Test("picking a mention before an added link leaves the link on its words")
  func mentionBeforeALink() async throws {
    let model = await composer("@al wrote the report")
    try addLink("https://example.com/report", to: model, on: "report")
    let editor = Editor(model)
    editor.textView.selectedRange = NSRange(location: 3, length: 0)
    _ = model.selectMentionSuggestion(try person("alice.test", did: "did:plc:alice"))

    let posted = try await post(model)
    #expect(
      posted == [
        Posted(words: "@alice.test", target: "did:plc:alice"),
        Posted(words: "report", target: "https://example.com/report")
      ])
  }

  @Test("a second link put before the first leaves the first on its words", arguments: ["and the ", ""])
  func secondLinkBeforeTheFirst(between: String) async throws {
    let model = await composer("See \(between)report")
    try addLink("https://example.com/report", to: model, on: "report")
    try addLink("https://example.org/notes", to: model, at: 4, label: "my notes")
    #expect(model.postText == "See my notes \(between)report")

    let posted = try await post(model)
    #expect(
      posted == [
        Posted(words: "my notes", target: "https://example.org/notes"),
        Posted(words: "report", target: "https://example.com/report")
      ])
  }

  @Test(
    "a rewritten text keeps an added link on its words, and loses it with them",
    arguments: [
      ("Please read the report tomorrow.", ["report"]),
      ("Please read it tomorrow.", [])
    ])
  func rewrittenText(suggestion: String, linked: [String]) async throws {
    let model = await composer("Read the report tomorrow")
    try addLink("https://example.com/report", to: model, on: "report")
    ComposerWritingToolsApplier.apply(.singlePost(suggestion, route: .onDevice), to: model, undoManager: nil)

    let posted = try await post(model)
    #expect(posted == linked.map { Posted(words: $0, target: "https://example.com/report") })
  }

  @Test("undoing a rewrite brings back the link whose words it had dropped")
  func undoneRewrite() async throws {
    let model = await composer("Read the report tomorrow")
    try addLink("https://example.com/report", to: model, on: "report")
    let undoManager = UndoManager()
    ComposerWritingToolsApplier.apply(
      .singlePost("Please read it tomorrow.", route: .onDevice), to: model, undoManager: undoManager)
    await model.textProcessingDebounceTask?.value
    undoManager.undo()

    let posted = try await post(model)
    #expect(posted == [Posted(words: "report", target: "https://example.com/report")])
  }

  @Test("a text split into a thread takes its added links to the posts that have their words", arguments: [false, true])
  func splitIntoAThread(isThreadAlready: Bool) async throws {
    let model = await composer("Read the notes first. The report comes after that.")
    model.isThreadMode = isThreadAlready
    try addLink("https://example.org/notes", to: model, on: "notes")
    try addLink("https://example.com/report", to: model, on: "report")
    ComposerWritingToolsApplier.apply(
      .thread(["1. Read the notes first.", "2. The report comes after that."], route: .onDevice), to: model,
      undoManager: nil)

    let posted = try await postThread(model)
    #expect(
      posted == [
        [Posted(words: "notes", target: "https://example.org/notes")],
        [Posted(words: "report", target: "https://example.com/report")]
      ])
  }

  @Test("a text split into a thread leaves the same words in another post alone")
  func splitWithRepeatedWords() async throws {
    let model = await composer("Read it here. Sign up here.")
    let words = (model.postText as NSString).range(of: "here", options: .backwards)
    try addLink("https://example.com/sign-up", to: model, range: words, label: nil)
    ComposerWritingToolsApplier.apply(
      .thread(["Read it here.", "Sign up here."], route: .onDevice), to: model, undoManager: nil)

    let posted = try await postThread(model)
    #expect(posted == [[], [Posted(words: "here", target: "https://example.com/sign-up")]])
  }

  @Test("deleting the same address elsewhere in the text leaves an added link alone")
  func sameAddressDeletedElsewhere() async throws {
    let model = await composer("Read it here, or at https://example.com/report")
    try addLink("https://example.com/report", to: model, on: "here")
    let editor = Editor(model)
    await editor.pause()
    editor.delete(", or at https://example.com/report")
    await editor.pause()

    // A single post, unlike a thread, carries these.
    #expect(model.manualLinkFacets.count == 1)
  }

  @Test("an address taken out of the text, with its card kept, leaves an added link to it alone")
  func addressTakenOutOfTheText() async throws {
    let address = "https://example.com/report"
    let model = await composer("Read it here, or at \(address)")
    try addLink(address, to: model, on: "here")
    let editor = Editor(model)
    await editor.pause()
    model.removeURLFromText(for: address)

    let posted = try await post(model)
    #expect(posted == [Posted(words: "here", target: address)])
  }
}

// MARK: - Composer

extension ComposerAddedLinkTests {
  private func composer(_ text: String) async -> PostComposerViewModel {
    var entry = ThreadEntry()
    entry.text = text
    return await composer(entry)
  }

  private func composer(_ entry: ThreadEntry) async -> PostComposerViewModel {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    let model = PostComposerViewModel(appState: await writableTestAppState(client: client))
    model.isThreadMode = true
    model.threadEntries = [entry]
    model.loadEntryState()
    return model
  }

  /// Makes `words` a link, as the link sheet does for selected words.
  private func addLink(_ address: String, to model: PostComposerViewModel, on words: String) throws {
    try addLink(address, to: model, range: (model.postText as NSString).range(of: words), label: nil)
  }

  /// Inserts a link, as the link sheet does at the caret.
  private func addLink(
    _ address: String, to model: PostComposerViewModel, at location: Int, label: String? = nil
  ) throws {
    try addLink(address, to: model, range: NSRange(location: location, length: 0), label: label)
  }

  private func addLink(
    _ address: String, to model: PostComposerViewModel, range: NSRange, label: String?
  ) throws {
    let text = model.richAttributedText
    let selection = ComposerLinkEdit.selection(requestedRange: range, in: text)
    let url = try #require(URL(string: address))
    model.apply(try #require(ComposerLinkEdit.apply(url: url, displayText: label, selection: selection, to: text)))
  }

  private func person(_ handle: String, did: String) throws -> AppBskyActorDefs.ProfileViewBasic {
    let json = #"{"did": "\#(did)", "handle": "\#(handle)"}"#
    return try JSONDecoder().decode(AppBskyActorDefs.ProfileViewBasic.self, from: Data(json.utf8))
  }
}

// MARK: - What goes out

extension ComposerAddedLinkTests {
  private struct Posted: Equatable {
    let words: String
    let target: String
  }

  private actor Submission {
    private(set) var posts: [(text: String, facets: [AppBskyRichtextFacet])] = []

    func record(_ texts: [String], _ facets: [[AppBskyRichtextFacet]]) {
      posts = Array(zip(texts, facets))
    }
  }

  /// Posts the text and reads back which words link where.
  private func post(_ model: PostComposerViewModel) async throws -> [Posted] {
    let posts = try await postThread(model)
    return try #require(posts.first)
  }

  /// The same for every post of a thread.
  private func postThread(_ model: PostComposerViewModel) async throws -> [[Posted]] {
    // A link card would ask a server.
    model.textProcessingDebounceTask?.cancel()
    model.urlCardDebounceTask?.cancel()

    let submission = Submission()
    model.threadSubmitForTesting = { texts, facets, _ in await submission.record(texts, facets) }
    #expect(try await model.createThread(playFeedback: false))

    return try await submission.posts.map { text, facets in
      let bytes = Array(text.utf8)
      return try facets.sorted { $0.index.byteStart < $1.index.byteStart }.map { facet in
        let range = facet.index.byteStart..<facet.index.byteEnd
        let words = try #require(String(bytes: bytes[range], encoding: .utf8))
        return Posted(words: words, target: target(of: facet))
      }
    }
  }

  private func target(of facet: AppBskyRichtextFacet) -> String {
    switch facet.features.first {
    case .appBskyRichtextFacetLink(let link): link.uri.uriString()
    case .appBskyRichtextFacetTag(let tag): "#" + tag.tag
    case .appBskyRichtextFacetMention(let mention): mention.did.didString()
    default: ""
    }
  }
}
