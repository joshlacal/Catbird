import Foundation
import Petrel
import Testing
#if os(iOS)
  import SwiftUI
  import UIKit
#endif
@testable import Catbird

@Suite("Composer draft restoration")
@MainActor
struct PostComposerDraftRestorationTests {
  private let quoteURI = "at://did:plc:quoteauthor/app.bsky.feed.post/quote"
  private let quoteCID = CID.fromDAGCBOR(Data("draft quote".utf8)).string

  private func makeDraft(quoted: Bool = false, threaded: Bool = false, parentURI: String? = nil) -> PostComposerDraft {
    PostComposerDraft(
      postText: "Saved post", mediaItems: [], videoItem: nil, selectedGif: nil,
      selectedLanguages: [], selectedLabels: [], outlineTags: [],
      threadEntries: threaded ? ["First", "Second"].map { text in
        var entry = ThreadEntry()
        entry.text = text
        return CodableThreadEntry(from: entry, parentPost: nil, quotedPost: nil)
      } : [],
      isThreadMode: threaded, currentThreadIndex: 0, parentPostURI: parentURI,
      quotedPostURI: quoted ? quoteURI : nil,
      quotedPostCID: quoted ? quoteCID : nil,
      hasDraftInteractionSettings: true
    )
  }

  private func makeViewModel() async -> PostComposerViewModel {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: "did:plc:draftrestorationtest", client: client)
    return PostComposerViewModel(appState: state)
  }

  @Test("Older draft JSON decodes without quote CID or interaction fields")
  func legacyDraftDecoding() throws {
    let data = try JSONEncoder().encode(makeDraft())
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json.removeValue(forKey: "hasDraftInteractionSettings")
    let restored = try JSONDecoder().decode(PostComposerDraft.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(restored.quotedPostCID == nil)
    #expect(restored.hasDraftInteractionSettings == nil)
    #expect(restored.draftThreadgateAllow == nil)
    #expect(restored.draftPostgateEmbeddingRules == nil)
    #expect(restored.pendingAudioURLString == nil)
  }

  @Test("An unfinished recording round trips without clearing its file reference")
  func pendingAudioRestoration() async throws {
    let model = await makeViewModel()
    var draft = makeDraft(parentURI: quoteURI)
    let audioURL = URL(fileURLWithPath: "/Documents/composer-recording.m4a")
    draft.pendingAudioURLString = audioURL.absoluteString
    let decoded = try JSONDecoder().decode(PostComposerDraft.self, from: JSONEncoder().encode(draft))
    model.restoreDraftState(decoded)
    #expect(model.pendingAudioURL == audioURL)
    #expect(model.hasMeaningfulDraftContent)
    #expect(model.submitValidationState.reason == .pendingAudio)
    #expect(model.saveDraftState().pendingAudioURLString == audioURL.absoluteString)
    model.clearAll()
    #expect(model.pendingAudioURL == nil)
  }

  @Test("Pending quote survives immediate autosave and is only attached to the root")
  func pendingQuoteSnapshot() async throws {
    let model = await makeViewModel()
    model.restoreDraftState(makeDraft(quoted: true, threaded: true))
    let saved = model.saveDraftState()
    #expect(model.quotedPost == nil)
    #expect(saved.quotedPostURI == quoteURI)
    #expect(saved.quotedPostCID == quoteCID)
    #expect(saved.threadEntries[0].quotedPostURI == quoteURI)
    #expect(saved.threadEntries[0].quotedPostCID == quoteCID)
    #expect(saved.threadEntries[1].quotedPostURI == nil)
    #expect(model.postingQuoteReference()?.uri.uriString() == quoteURI)
    #expect(model.postingQuoteReference()?.cid.string == quoteCID)
    #expect(model.postingQuoteReference(for: model.threadEntries[0])?.cid.string == quoteCID)
    #expect(model.postingQuoteReference(for: model.threadEntries[1]) == nil)
    model.clearAll()
  }

  @Test("A shared Bluesky URL identifies the post independently of query parameters or fragments")
  func sharedPostAddress() throws {
    let link = "https://bsky.app/profile/did%3Aplc%3Abird/post/3abc?ref=share#photo"
    let address = try #require(PostComposerViewModel.blueskyPostAddress(link))
    #expect(address.handle == "did:plc:bird")
    #expect(address.rkey == "3abc")
    for other in [
      "https://bsky.app/profile/bird.test/post/",
      "https://bsky.app/profile/bird.test/post/3a%2Fb",
      "https://bsky.app.example/profile/bird.test/post/3abc",
      "https://bsky.app/profile/bird.test/feed/3abc"
    ] {
      #expect(PostComposerViewModel.blueskyPostAddress(other) == nil)
    }
  }

  @Test("Switching thread entries keeps the pending root quote intact")
  func switchEntryWhileQuoteLoads() async throws {
    let model = await makeViewModel()
    model.restoreDraftState(makeDraft(quoted: true, threaded: true))
    model.currentThreadIndex = 1
    model.loadEntryState()
    let saved = model.saveDraftState()
    #expect(saved.threadEntries[0].quotedPostURI == quoteURI)
    #expect(saved.threadEntries[1].quotedPostURI == nil)
    model.clearAll()
  }

  @Test("Returning to the first post preserves both edits and its pending quote")
  func switchBackBeforeQuoteLoads() async {
    let model = await makeViewModel()
    defer { model.clearAll() }
    model.restoreDraftState(makeDraft(quoted: true, threaded: true))
    model.postText = "Edited first post"
    model.switchToThreadPost(at: 1)
    #expect(model.richAttributedText.string == "Second")
    #expect(model.postingQuoteReference() == nil)

    model.postText = "Edited second post"
    model.switchToThreadPost(at: 0)
    let saved = model.saveDraftState()
    #expect(model.richAttributedText.string == "Edited first post")
    #expect(saved.threadEntries.map(\.text) == ["Edited first post", "Edited second post"])
    #expect(saved.threadEntries[0].quotedPostURI == quoteURI)
    #expect(saved.threadEntries[0].quotedPostCID == quoteCID)
    #expect(saved.threadEntries[1].quotedPostURI == nil)
    #expect(model.postingQuoteReference()?.uri.uriString() == quoteURI)
  }

  @Test("Missing and empty threadgate rules restore different reply permissions")
  func replyPermissionDistinction() {
    var draft = makeDraft()
    #expect(PostComposerViewModel.interactionSettings(fromDraft: draft).threadgate.allowEverybody)
    draft.draftThreadgateAllow = []
    let settings = PostComposerViewModel.interactionSettings(fromDraft: draft)
    #expect(!settings.threadgate.allowEverybody)
    #expect(settings.threadgate.allowNobody)
  }

  @Test("A reply cannot silently become a plain post while its parent is unavailable")
  func pendingReplyBlocksPublication() async {
    let model = await makeViewModel()
    model.restoreDraftState(makeDraft(parentURI: quoteURI))
    #expect(model.parentPost == nil)
    let reason = model.submitValidationState.reason
    #expect(reason == .replyLoading || reason == .replyUnavailable)
    #expect(!model.canSubmitPost)
    #expect(throws: NSError.self) { try model.ensureDraftReferencesReadyForPosting() }
    #expect(model.saveDraftState().parentPostURI == quoteURI)
    #expect(model.saveDraftState().threadEntries.first?.parentPostURI == quoteURI)
    model.clearAll()
  }

  @Test("A legacy quote without a CID waits for hydration instead of publishing without the quote")
  func legacyQuoteBlocksPublication() async {
    var draft = makeDraft(quoted: true)
    draft.quotedPostCID = nil
    let model = await makeViewModel()
    model.restoreDraftState(draft)
    #expect(model.submitValidationState.reason == .quoteLoading)
    #expect(!model.canSubmitPost)
    model.clearAll()
  }

  @Test("Thread identity survives save, decoding and restoration for raw envelope matching")
  func threadIdentityRoundTrip() throws {
    let entry = ThreadEntry()
    let saved = CodableThreadEntry(from: entry, parentPost: nil, quotedPost: nil)
    let decoded = try JSONDecoder().decode(CodableThreadEntry.self, from: JSONEncoder().encode(saved))
    #expect(decoded.toThreadEntry().id == entry.id)
  }

  @Test("Restoring unrestricted settings overwrites a restrictive current composer")
  func explicitUnrestrictedSettings() async {
    let model = await makeViewModel()
    model.interactionSettings.allowQuotes = false
    model.interactionSettings.threadgate.selectOption(.nobody)
    model.restoreDraftState(makeDraft())
    #expect(model.interactionSettings.allowQuotes)
    #expect(model.interactionSettings.threadgate.allowEverybody)
    let saved = model.saveDraftState()
    #expect(saved.hasDraftInteractionSettings == true)
    #expect(saved.draftThreadgateAllow == nil)
    model.clearAll()
  }

  @Test("Editing quote permissions does not drop unknown reply rules")
  func preserveUnknownRules() async throws {
    var draft = makeDraft()
    draft.draftThreadgateAllow = try JSONDecoder().decode(
      [AppBskyDraftDefs.DraftThreadgateAllowUnion].self,
      from: Data(#"[{"$type":"test.example.futureReplyRule","value":"keep"}]"#.utf8)
    )
    draft.draftPostgateEmbeddingRules = []
    let model = await makeViewModel()
    model.restoreDraftState(draft)
    #expect(model.saveDraftState().draftPostgateEmbeddingRules == [])
    model.interactionSettings.allowQuotes = false
    let saved = model.saveDraftState()
    #expect(saved.draftThreadgateAllow == draft.draftThreadgateAllow)
    #expect(saved.draftPostgateEmbeddingRules?.count == 1)
    let publishedRules = try JSONEncoder().encode(model.postingThreadgateRules())
    let originalRules = try JSONEncoder().encode(draft.draftThreadgateAllow)
    #expect(try JSONSerialization.jsonObject(with: publishedRules) as? NSArray
            == JSONSerialization.jsonObject(with: originalRules) as? NSArray)
    #expect(model.postingPostgateRules()?.count == 1)
    model.clearAll()
  }

  @Test("Unknown quote rules survive publication when reply permissions change")
  func preserveUnknownQuoteRulesForPublication() async throws {
    var draft = makeDraft()
    draft.draftPostgateEmbeddingRules = try JSONDecoder().decode(
      [AppBskyDraftDefs.DraftPostgateEmbeddingRulesUnion].self,
      from: Data(#"[{"$type":"test.example.futureQuoteRule","value":"keep"}]"#.utf8)
    )
    let model = await makeViewModel()
    model.restoreDraftState(draft)
    model.interactionSettings.threadgate.selectOption(.nobody)
    let publishedRules = try JSONEncoder().encode(model.postingPostgateRules())
    let originalRules = try JSONEncoder().encode(draft.draftPostgateEmbeddingRules)
    #expect(try JSONSerialization.jsonObject(with: publishedRules) as? NSArray
            == JSONSerialization.jsonObject(with: originalRules) as? NSArray)
    #expect(model.postingThreadgateRules() == [])
    model.clearAll()
  }
}

extension PostComposerDraftRestorationTests {
  @Test("A second address cannot replace a saved quote while its preview is loading", arguments: [true, false])
  func pendingQuoteOwnsEntry(hasCID: Bool) async throws {
    let model = await makeViewModel()
    defer { model.clearAll() }
    var draft = makeDraft(quoted: true, threaded: true)
    if !hasCID { draft.quotedPostCID = nil }
    // Freeze the interval before the saved reference has a display post.
    model.restoreDraftState(draft, hydrateRemoteReferences: false)
    let rootID = model.currentThreadEntry.id
    let secondID = try #require(model.threadEntries.last?.id)
    let address = "https://bsky.app/profile/another.example/post/3abc"
    model.postText = "Also \(address)"
    model.detectedURLs = PostParser.parsePostContent(model.postText, detectLanguage: false).urls
    try #require(model.detectedURLs.contains(address))
    #expect(model.quotedPost == nil)
    #expect(!model.canAutoQuote(address, entryID: rootID))
    let saved = model.saveDraftState()
    #expect(saved.threadEntries.first?.quotedPostURI == quoteURI)
    #expect(saved.threadEntries.first?.quotedPostCID == draft.quotedPostCID)

    // The remove button clears the reference on this entry only.
    model.removeQuotedPost()
    #expect(model.canAutoQuote(address, entryID: rootID))
    #expect(!model.canAutoQuote(address, entryID: secondID))
  }

  @Test(
    "Removing an offline quote keeps its pasted address as text",
    arguments: ["did:plc:quoteauthor", "author.example"]
  )
  func dismissMatchingQuote(author: String) async throws {
    let model = await makeViewModel()
    defer { model.clearAll() }
    model.restoreDraftState(makeDraft(quoted: true), hydrateRemoteReferences: false)
    let address = "https://bsky.app/profile/\(author)/post/quote"
    model.postText = "Also \(address)"
    try #require(model.previewLinks == [address])
    model.removeQuotedPost()
    model.postText += " today"
    await model.textProcessingDebounceTask?.value
    await model.urlEmbedSelectionTask?.value
    #expect(!model.canAutoQuote(address, entryID: model.currentThreadEntry.id))
    #expect(model.selectedEmbedURL == nil)
    #expect(model.postingQuoteReference() == nil)
    #expect(model.detectedURLs == [address])
    #expect(model.postText.contains(address))
    let saved = try #require(model.saveDraftState().threadEntries.first)
    #expect(saved.quotedPostURI == nil)
    #expect(saved.dismissedPreviewURLs == [address])
  }

  @Test("Another author's post with the same record key remains eligible after removing a saved quote")
  func anotherAuthorWithSameRecordKey() async throws {
    let model = await makeViewModel()
    defer { model.clearAll() }
    model.restoreDraftState(makeDraft(quoted: true), hydrateRemoteReferences: false)
    let address = "https://bsky.app/profile/did:plc:otherauthor/post/quote"
    model.postText = address
    model.removeQuotedPost()
    #expect(model.canAutoQuote(address, entryID: model.currentThreadEntry.id))
  }

  @Test("Cutting a post URL before the next scan invalidates its pending quote lookup")
  func cutBeforeAutoQuoteCompletes() async throws {
    let model = await makeViewModel()
    defer { model.clearAll() }
    let entryID = model.currentThreadEntry.id
    let address = "https://bsky.app/profile/another.example/post/3abc"
    model.postText = address
    model.detectedURLs = PostParser.parsePostContent(model.postText, detectLanguage: false).urls
    try #require(model.canAutoQuote(address, entryID: entryID))

    // No suspension here. The lookup returns before the debounced URL scan.
    model.postText = address + "def"
    #expect(model.detectedURLs.contains(address))
    #expect(!model.canAutoQuote(address, entryID: entryID))
    model.postText = ""
    #expect(!model.canAutoQuote(address, entryID: entryID))
  }

  @Test("Removing an unhydrated quote clears its saved reference")
  func removePendingQuote() async throws {
    let model = await makeViewModel()
    model.restoreDraftState(makeDraft(quoted: true))
    model.quotedPost = nil
    let saved = model.saveDraftState()
    #expect(saved.quotedPostURI == nil)
    #expect(saved.quotedPostCID == nil)
    #expect(saved.threadEntries[0].quotedPostURI == nil)
    model.clearAll()
  }
}

#if os(iOS)
  extension PostComposerDraftRestorationTests {
    @Test("A saved quote without a preview can be removed with VoiceOver", arguments: [false, true], [false, true])
    func removeSavedQuote(threaded: Bool, hasCID: Bool) async throws {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let model = await makeViewModel()
      defer { model.clearAll() }
      var draft = makeDraft(quoted: true, threaded: threaded)
      if !hasCID { draft.quotedPostCID = nil }
      model.restoreDraftState(draft, hydrateRemoteReferences: false)
      #expect(model.quotedPost == nil)
      #expect((model.postingQuoteReference() != nil) == hasCID)
      #expect((model.draftReferenceLoadingReason == .quoteLoading) == !hasCID)

      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let host = UIHostingController(rootView: ComposerPendingQuote(editor: model).dynamicTypeSize(.accessibility3))
      window.rootViewController = host
      window.isHidden = false
      defer { window.isHidden = true }

      let deadline = ContinuousClock.now.advanced(by: .seconds(4))
      var elements: [AppAccessibility.Element]
      repeat {
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        elements = AppAccessibility.elements(in: host.view)
      } while !elements.contains(where: { $0.traits.contains(.button) }) && ContinuousClock.now < deadline

      let message =
        hasCID
        ? String(localized: "The quote will be included even without a preview.")
        : String(localized: "Wait for the quote to load or remove it to continue.")
      let notice = try #require(elements.first { $0.label?.contains(message) == true })
      let buttons = elements.filter { $0.traits.contains(.button) }
      #expect(buttons.count == 1)
      let button = try #require(buttons.first)
      #expect(button.label == String(localized: "Remove Quoted Post"))
      #expect(min(button.frame.width, button.frame.height) >= ControlHeight.minHitTarget)
      #expect(!button.frame.intersects(notice.frame))
      #expect(button.object.accessibilityActivate())
      await Task.yield()
      let saved = model.saveDraftState()
      #expect(saved.quotedPostURI == nil)
      #expect(saved.quotedPostCID == nil)
      #expect(saved.threadEntries.first?.quotedPostURI == nil)
      #expect(saved.threadEntries.first?.quotedPostCID == nil)
      #expect(model.postingQuoteReference() == nil)
      #expect(model.draftReferenceLoadingReason == nil)
    }
  }
#endif
