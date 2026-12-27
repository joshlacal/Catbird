import Foundation
import Petrel

extension PostComposerViewModel {
  enum PreviewTextAction: Equatable {
    case hide
    case append
  }

  func previewTextAction(for url: String) -> PreviewTextAction? {
    guard selectedEmbedURL == url, urlCards[url] != nil, !isPosting, !isSubmissionActive,
      !appState.isAccountSwitchSuspended, editingSession == nil || ownsEditingDraft
    else { return nil }
    if detectedURLs.contains(url) {
      return willBeUsedAsEmbed(for: url) ? .hide : nil
    }
    // A photo or video displaces the card. The link can still go in the caption.
    return urlsKeptForEmbed.contains(url) && Self.isEligibleForURLCard(url) ? .append : nil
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
    guard detectedURLs.contains(url),
      let removal = ComposerLinkEdit.hiddenAddressRange(url, in: postText, bluemoji: bluemoji, links: manualLinkFacets)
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
