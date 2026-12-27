import Foundation
import Petrel

struct ComposerPreviewConflict: LocalizedError, Equatable {
  let postNumber: Int?

  var errorDescription: String? {
    if let postNumber {
      return String(localized: "Post \(postNumber) would lose its link. Add the URL to the text or remove the preview.")
    }
    return String(localized: "This post would lose its link. Add the URL to the text or remove the preview.")
  }
}

extension PostComposerViewModel {
  enum PreviewTextAction: Equatable {
    case hide
    case append
  }

  /// A thread switch can cancel the last URL scan. Use the actual outgoing
  /// text and links, including links whose label is a word rather than a URL.
  private static func includesLink(
    _ url: String, in text: String, bluemoji: BluemojiComposition, links: [AppBskyRichtextFacet]
  ) -> Bool {
    for facet in links {
      for case .appBskyRichtextFacetLink(let link) in facet.features where link.uri.uriString() == url {
        return true
      }
    }
    return ComposerLinkEdit.hiddenAddressRange(url, in: text, bluemoji: bluemoji, links: links) != nil
  }

  /// The live entry has not necessarily been copied back into the thread yet.
  /// Only block when the displaced preview is the sole remaining copy of a link.
  var previewConflict: ComposerPreviewConflict? {
    if let url = selectedEmbedURL, urlCards[url] != nil, !willBeUsedAsEmbed(for: url),
      !Self.includesLink(url, in: postText, bluemoji: bluemoji, links: manualLinkFacets)
    {
      return ComposerPreviewConflict(postNumber: isThreadMode ? currentThreadIndex + 1 : nil)
    }
    guard isThreadMode else { return nil }
    for (index, entry) in threadEntries.enumerated() where index != currentThreadIndex {
      guard let url = entry.selectedEmbedURL, entry.urlCards[url] != nil,
        !entry.mediaItems.isEmpty || entry.videoItem != nil || entry.selectedGif != nil || entry.bluemoji.sticker != nil
      else { continue }
      let links = RichTextFacetUtils.createFacets(from: entry.linkFacets, in: entry.text)
      if !Self.includesLink(url, in: entry.text, bluemoji: entry.bluemoji, links: links) {
        return ComposerPreviewConflict(postNumber: index + 1)
      }
    }
    return nil
  }

  func previewTextAction(for url: String) -> PreviewTextAction? {
    guard selectedEmbedURL == url, urlCards[url] != nil, !isPosting, !isSubmissionActive,
      !appState.isAccountSwitchSuspended, editingSession == nil || ownsEditingDraft
    else { return nil }
    if ComposerLinkEdit.hiddenAddressRange(url, in: postText, bluemoji: bluemoji, links: manualLinkFacets) != nil {
      return willBeUsedAsEmbed(for: url) ? .hide : nil
    }
    // A photo or video displaces the card. The link can still go in the caption.
    return Self.isEligibleForURLCard(url) ? .append : nil
  }

  func changePreviewText(_ action: PreviewTextAction, for url: String, entryID: UUID) {
    guard currentThreadEntry.id == entryID, previewTextAction(for: url) == action else { return }
    switch action {
    case .hide:
      removeURLFromText(for: url)
    case .append:
      // A paste can arrive before the debounced detector has updated detectedURLs.
      let links = manualLinkFacets
      let automatic = bluemoji.textForAutomaticFacets(postText, excluding: links)
      let parsed = PostParser.parsePostContent(automatic, addedLinks: links, resolvedProfiles: [:])
      detectedURLs = parsed.urls
      urlsKeptForEmbed.remove(url)
      if !detectedURLs.contains(url) {
        let separator = postText.last.map { $0.isWhitespace ? "" : " " } ?? ""
        let next = postText + separator + url
        cursorPosition = next.utf16.count
        postText = next
        detectedURLs.append(url)
      }
    }
    updateCurrentThreadEntry()
    saveDraftIfNeeded()
  }

  func removeURLFromText(for url: String) {
    guard
      let removal = ComposerLinkEdit.hiddenAddressRange(
        url, in: postText, bluemoji: bluemoji, links: manualLinkFacets)
    else {
      return
    }
    let range = NSRange(removal, in: postText)
    let links = ComposerLinkEdit.movingLinks(activeLinkFacets, replacing: range, withLength: 0)
    if let index = detectedURLs.firstIndex(of: url) { detectedURLs.remove(at: index) }
    urlsKeptForEmbed.insert(url)
    isUpdatingText = true
    // Use the deletion boundary for matching repeated aliases, then restore the actual caret.
    let caret = max(0, cursorPosition)
    cursorPosition = range.location
    postText.removeSubrange(removal)
    let removedBeforeCaret = min(range.length, max(0, caret - range.location))
    cursorPosition = min(postText.utf16.count, caret - removedBeforeCaret)
    isUpdatingText = false
    updateManualLinkFacets(from: links)
    syncAttributedTextFromPlainText()
    updatePostContent()
    resetTypingAttributes()
  }
}
