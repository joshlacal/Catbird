#if DEBUG
  import BluemojiKit
  import Foundation
  import Petrel
  import Testing

  @testable import Catbird

  extension BluemojiCompositionTests {
    private func hidePreview(_ url: String, in model: PostComposerViewModel) {
      model.postText = url
      model.detectedURLs = [url]
      model.selectedEmbedURL = url
      model.urlCards[url] = URLCardResponse(
        error: "", likelyType: "html", url: url, title: "Birds", description: "A list", image: "")
      model.changePreviewText(.hide, for: url, entryID: model.currentThreadEntry.id)
      model.textProcessingDebounceTask?.cancel()
      model.urlCardDebounceTask?.cancel()
    }

    @Test("A hidden URL still gets a record key and a link card, even next to a quote")
    func publishHiddenPreviewInThread() async throws {
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      let first = "https://example.org/shorebirds"
      let second = "https://example.org/songbirds"
      let source = try FeedRowTestPosts.cachedPost().feedViewPost.post
      let sourceURI = source.uri.uriString()
      hidePreview(first, in: model)
      #expect(model.postText.isEmpty && model.hasContent)
      #expect(model.submitValidationState.canSubmit)
      model.quotedPost = source
      model.enterThreadMode()
      model.addNewThreadEntry()
      hidePreview(second, in: model)
      #expect(model.postText.isEmpty)
      model.switchToThreadPost(at: 0)
      let keys = await model.preassignRecordKeys()
      #expect(keys.count == 2)
      model.threadSubmitForTesting = { texts, _, embeds in
        #expect(texts == ["", ""])
        try #require(embeds.count == 2)
        guard case .appBskyEmbedRecordWithMedia(let quoted)? = embeds[0],
          case .appBskyEmbedExternal(let card) = quoted.media,
          case .appBskyEmbedExternal(let plain)? = embeds[1]
        else {
          Issue.record("The first card belongs with the quote and the second stands alone")
          return
        }
        #expect(quoted.record.record.uri.uriString() == sourceURI)
        #expect(card.external.uri.uriString() == first)
        #expect(plain.external.uri.uriString() == second)
      }
      #expect(try await model.createThread(recordKeys: keys, playFeedback: false))
    }

    @Test("A photo displacing a hidden URL requires a choice in the editor and on retry")
    func recoverLinkBeforePublishingMedia() async throws {
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      let url = "https://example.org/photo"
      hidePreview(url, in: model)
      model.mediaItems = [PostComposerViewModel.MediaItem()]
      let conflict = ComposerPreviewConflict(postNumber: nil)
      #expect(model.submitValidationState.reason == .linkPreview(conflict))
      #expect(model.submitValidationState.shouldShowInlineMessage)
      do {
        try await model.createPost(playFeedback: false)
        Issue.record("The retry bypassed the URL conflict")
      } catch let issue as ComposerPreviewConflict {
        #expect(issue == conflict)
      }
      model.enterThreadMode()
      model.addNewThreadEntry()
      model.postText = "More birds"
      let firstPost = ComposerPreviewConflict(postNumber: 1)
      #expect(model.submitValidationState.reason == .linkPreview(firstPost))
      do {
        try await model.createThread(playFeedback: false)
        Issue.record("The other post's hidden link was ignored")
      } catch let issue as ComposerPreviewConflict {
        #expect(issue == firstPost)
      }
      model.switchToThreadPost(at: 0)
      model.changePreviewText(.append, for: url, entryID: model.currentThreadEntry.id)
      #expect(model.postText == url)
      #expect(model.previewConflict == nil)
      #expect(model.previewTextAction(for: url) == nil)
      #expect(model.mediaItems.count == 1)
    }

    @Test("Switching entries immediately after a cut cannot bypass link recovery")
    func switchBeforeURLScan() async throws {
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      let url = "https://example.org/notes"
      hidePreview(url, in: model)
      model.mediaItems = [PostComposerViewModel.MediaItem()]
      model.changePreviewText(.append, for: url, entryID: model.currentThreadEntry.id)
      #expect(model.previewConflict == nil)
      model.enterThreadMode()
      model.postText = "A different link " + url + "/more"
      model.addNewThreadEntry()
      model.postText = "Second entry"
      #expect(model.previewConflict == ComposerPreviewConflict(postNumber: 1))
      model.switchToThreadPost(at: 0)
      #expect(model.previewTextAction(for: url) == .append)
      model.changePreviewText(.append, for: url, entryID: model.currentThreadEntry.id)
      #expect(model.postText == "A different link " + url + "/more " + url)
      #expect(model.previewConflict == nil)
    }

    @Test("A word linked to the preview address survives even when the photo replaces the card")
    func manuallyLinkedCaption() async throws {
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      let address = try #require(URL(string: "https://example.org/report"))
      hidePreview(address.absoluteString, in: model)
      model.mediaItems = [PostComposerViewModel.MediaItem()]
      model.postText = "Read it here"
      let range = (model.postText as NSString).range(of: "here")
      model.updateManualLinkFacets(from: [.init(range: range, url: address, displayText: "here")])
      #expect(model.manualLinkFacets.count == 1)
      #expect(model.previewConflict == nil)
      model.enterThreadMode()
      model.addNewThreadEntry()
      #expect(model.previewConflict == nil)
      model.switchToThreadPost(at: 0)
      model.updateManualLinkFacets(from: [])
      #expect(model.previewConflict == ComposerPreviewConflict(postNumber: 1))
    }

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

    @Test("Closing a card keeps its link as text across edits and local draft restoration")
    func dismissedCardStaysClosed() async throws {
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      let url = "https://example.org/river"
      hidePreview(url, in: model)
      model.changePreviewText(.append, for: url, entryID: model.currentThreadEntry.id)
      model.removeURLCard(for: url)
      model.postText = "Look here \(url)"
      await model.textProcessingDebounceTask?.value
      await model.urlEmbedSelectionTask?.value
      #expect(model.selectedEmbedURL == nil)
      #expect(model.urlCards[url] == nil)
      #expect(model.detectedURLs == [url])
      let data = try JSONEncoder().encode(model.saveDraftState())
      let draft = try JSONDecoder().decode(PostComposerDraft.self, from: data)
      model.restoreDraftState(draft, hydrateRemoteReferences: false)
      model.postText += " today"
      await model.textProcessingDebounceTask?.value
      await model.urlEmbedSelectionTask?.value
      #expect(model.selectedEmbedURL == nil)
      #expect(model.currentThreadEntry.dismissedPreviewURLs == [url])

      // A save before the next debounced scan must not retain a deleted address.
      model.postText = "Just a caption"
      let saved = model.saveDraftState()
      #expect(saved.threadEntries.first?.dismissedPreviewURLs == nil)
      await model.textProcessingDebounceTask?.value
      #expect(model.currentThreadEntry.dismissedPreviewURLs.isEmpty)
      model.urlCards[url] = URLCardResponse(
        error: "", likelyType: "html", url: url, title: "River", description: "", image: "")
      model.postText += " " + url
      await model.textProcessingDebounceTask?.value
      await model.urlEmbedSelectionTask?.value
      #expect(model.selectedEmbedURL == url)
    }

    @Test("Closing the first card promotes the next link without suppressing another post")
    func dismissedCardBelongsToOneEntry() async throws {
      let (model, session) = try await editor()
      defer { withExtendedLifetime(session) {} }
      let first = "https://example.org/birds"
      let second = "https://example.org/flowers"
      model.postText = first + " " + second
      model.selectedEmbedURL = first
      for url in [first, second] {
        model.urlCards[url] = URLCardResponse(
          error: "", likelyType: "html", url: url, title: "Field notes", description: "", image: "")
      }
      model.removeURLCard(for: first)
      await model.textProcessingDebounceTask?.value
      await model.urlEmbedSelectionTask?.value
      #expect(model.selectedEmbedURL == second)
      model.enterThreadMode()
      model.addNewThreadEntry()
      #expect(model.currentThreadEntry.dismissedPreviewURLs.isEmpty)
      model.switchToThreadPost(at: 0)
      #expect(model.currentThreadEntry.dismissedPreviewURLs == [first])
      #expect(model.selectedEmbedURL == second)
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
      #expect(model.changePreviewText(.append, for: url, entryID: UUID()) == nil)
      #expect(model.postText == item.name)
      let restored = model.changePreviewText(.append, for: url, entryID: entry)
      #expect(restored == NSRange(location: model.postText.utf16.count, length: 0))
      #expect(model.postText == item.name + " " + url)
      #expect(model.previewTextAction(for: url) == .hide)
      #expect(model.bluemoji.placements.first?.item == item)
      #expect(session.currentDraft?.threadEntries.first?.text == model.postText)

      let hidden = model.changePreviewText(.hide, for: url, entryID: entry)
      #expect(hidden == NSRange(location: item.name.utf16.count, length: 0))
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
