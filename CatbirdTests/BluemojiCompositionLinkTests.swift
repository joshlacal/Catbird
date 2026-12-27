#if DEBUG
  import BluemojiKit
  import Foundation
  import Petrel
  import Testing

  @testable import Catbird

  extension BluemojiCompositionTests {
    @Test("Hiding a URL preserves the selected alias in a restored draft and its outbox copy", arguments: [false, true])
    func hideURLAfterRestoringBluemoji(adjacent: Bool) async throws {
      let (item, _) = try await catalogItems()
      let (model, session) = try await editor()
      defer {
        model.textProcessingDebounceTask?.cancel()
        model.urlCardDebounceTask?.cancel()
        withExtendedLifetime(session) {}
      }
      let url = "https://example.org/post"
      let prefix = "\n💬 :wave:  "
      model.postText = adjacent ? prefix + url : prefix
      model.cursorPosition = model.postText.utf16.count
      let target = try #require(model.bluemojiTarget())
      let inserted = model.selectBluemoji(item, sticker: false, target: target)
      #expect(inserted != nil)
      model.postText += " " + url
      model.detectedURLs = [url]
      model.selectedEmbedURL = url
      model.urlCards[url] = URLCardResponse(
        error: "", likelyType: "html", url: url, title: "Birds", description: "A list", image: "")
      let saved = model.saveDraftState()
      model.restoreDraftState(saved, hydrateRemoteReferences: false)
      #expect(model.bluemoji.placements.first?.item == item)

      model.removeURLFromText(for: url)
      let queued = ComposerOutboxItem(
        accountDID: model.appState.userDID, draft: model.saveDraftState(), recordKeys: ["test"])
      model.restoreDraftState(queued.draft, hydrateRemoteReferences: false)
      let expected = prefix + item.name + (adjacent ? " " + url : "")
      #expect(model.postText == expected)
      #expect(model.selectedEmbedURL == url)
      #expect(model.urlsKeptForEmbed.contains(url))
      #expect(model.bluemoji.placements.map(\.item) == [item])
      #expect(
        model.bluemoji.facets(in: model.postText, excluding: []).map { $0.index.byteStart } == [prefix.utf8.count])
    }

    @Test("Add a hidden URL after an emoji once, even if the editor changed before detection")
    func addAddressBack() async throws {
      let (item, _) = try await catalogItems()
      let (model, session) = try await editor()
      defer {
        model.textProcessingDebounceTask?.cancel()
        model.urlCardDebounceTask?.cancel()
        withExtendedLifetime(session) {}
      }
      let target = try #require(model.bluemojiTarget())
      let insertion = model.selectBluemoji(item, sticker: false, target: target)
      #expect(insertion != nil)
      let url = "https://example.org/post"
      model.selectedEmbedURL = url
      model.urlCards[url] = URLCardResponse(
        error: "", likelyType: "html", url: url, title: "Birds", description: "A list", image: "")
      model.urlsKeptForEmbed = [url]
      let entry = model.currentThreadEntry.id
      #expect(model.previewTextAction(for: url) == .append)
      model.changePreviewText(.append, for: url, entryID: UUID())
      #expect(model.postText == item.name)
      model.changePreviewText(.append, for: url, entryID: entry)
      #expect(model.postText == item.name + " " + url)
      #expect(model.previewTextAction(for: url) == .hide)
      #expect(model.bluemoji.placements.first?.item == item)
      #expect(session.currentDraft?.threadEntries.first?.text == model.postText)

      model.changePreviewText(.hide, for: url, entryID: entry)
      #expect(model.postText == item.name)
      #expect(model.previewTextAction(for: url) == .append)
      model.postText += "\n" + url
      model.changePreviewText(.append, for: url, entryID: entry)
      #expect(model.postText == item.name + "\n" + url)
      #expect(model.selectedEmbedURL == url)
      #expect(model.previewTextAction(for: url) == .hide)
      #expect(model.bluemoji.placements.first?.item == item)
    }
  }
#endif
