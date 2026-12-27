import BluemojiKit
import Foundation
import Petrel

#if os(iOS)
  import UIKit
#endif

/// Each selection belongs to one range in one post. Typing the same alias elsewhere
/// must not assign it to the first collection that happened to use that name.
struct BluemojiComposition: Hashable, Codable, Sendable {
  struct Placement: Hashable, Codable, Sendable {
    var location: Int
    let item: BluemojiItem

    var range: NSRange { NSRange(location: location, length: item.name.utf16.count) }

    func matches(_ text: String) -> Bool {
      guard location >= 0, location <= text.utf16.count - range.length,
        let indices = Range(range, in: text)
      else { return false }
      return text[indices].utf8.elementsEqual(item.name.utf8)
    }
  }

  private(set) var placements: [Placement] = []
  var sticker: BluemojiItem?

  var isEmpty: Bool { placements.isEmpty && sticker == nil }

  func publishedText(_ text: String) -> String {
    if let sticker, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return sticker.name
    }
    return text
  }

  /// The editor reports UTF-16 positions. AT Protocol uses UTF-8 byte offsets.
  func facets(in text: String, excluding other: [AppBskyRichtextFacet]) -> [AppBskyRichtextFacet] {
    var end = 0
    return placements.sorted { $0.location < $1.location }.compactMap { placement in
      guard placement.matches(text), let range = Range(placement.range, in: text) else { return nil }
      let start = text[..<range.lowerBound].utf8.count
      let stop = start + placement.item.name.utf8.count
      guard start >= end,
        !other.contains(where: { $0.index.byteStart < stop && $0.index.byteEnd > start })
      else { return nil }
      end = stop
      return placement.item.facet(byteStart: start)
    }
  }

  /// Treat each selected item as a word boundary for automatic tag, mention
  /// and link detection. Offsets still point into the original UTF-8 text,
  /// including after a non-ASCII alias. Manually authored links take priority.
  func textForAutomaticFacets(_ text: String, excluding links: [AppBskyRichtextFacet]) -> String {
    guard !placements.isEmpty else { return text }
    let inline = facets(in: text, excluding: links)
    guard !inline.isEmpty else { return text }
    var bytes = Array(text.utf8)
    for facet in inline {
      let range = facet.index.byteStart..<facet.index.byteEnd
      for index in range { bytes[index] = 0x20 }
    }
    return String(bytes: bytes, encoding: .utf8) ?? text
  }

  /// Preserve only untouched ranges. The caret disambiguates deleting one of two
  /// adjacent identical aliases, which a common-prefix comparison alone cannot do.
  mutating func reconcile(from old: String, to new: String, caret: Int? = nil) {
    guard !placements.isEmpty, !old.utf8.elementsEqual(new.utf8) else { return }
    let before = Array(old.utf16)
    let after = Array(new.utf16)
    let delta = after.count - before.count
    var start = 0
    var limit = min(before.count, after.count)
    if let caret, (0...after.count).contains(caret), (0...before.count).contains(caret - delta),
      before[(caret - delta)...].elementsEqual(after[caret...])
    {
      limit = min(caret, caret - delta)
    }
    while start < limit && before[start] == after[start] { start += 1 }
    var end = before.count
    while end > start && end + delta > start && before[end - 1] == after[end + delta - 1] {
      end -= 1
    }
    placements = placements.compactMap { placement in
      guard placement.matches(old) else { return nil }
      var moved = placement
      if placement.location >= end {
        moved.location += delta
      } else if NSMaxRange(placement.range) > start {
        return nil
      }
      return moved.matches(new) ? moved : nil
    }
  }

  mutating func insert(_ item: BluemojiItem, into text: String, replacing range: NSRange) -> String? {
    guard range.location >= 0, range.length >= 0, range.length <= text.utf16.count,
      range.location <= text.utf16.count - range.length,
      let selected = Range(range, in: text)
    else { return nil }
    let result = text.replacingCharacters(in: selected, with: item.name)
    let inserted = Placement(location: range.location, item: item)
    guard inserted.matches(result) else { return nil }
    let delta = item.name.utf16.count - range.length
    placements = placements.compactMap { placement in
      guard placement.matches(text) else { return nil }
      var moved = placement
      if placement.location >= NSMaxRange(range) {
        moved.location += delta
      } else if NSMaxRange(placement.range) > range.location {
        return nil
      }
      return moved.matches(result) ? moved : nil
    }
    placements.append(inserted)
    return result
  }
}

enum BluemojiInsertion: Equatable {
  case inline(NSRange)
  case sticker
}

struct BluemojiTarget: Identifiable {
  let id: UUID
  let claim: ComposerDraftClaim
  let text: String
  let selection: NSRange
  let canAttachSticker: Bool
}

extension PostComposerViewModel {
  var canPickBluemoji: Bool {
    allowsThreads && !isEditingPollPost && !isPosting && !isSubmissionActive
      && !appState.isAccountSwitchSuspended && ownsEditingDraft
  }

  var canAttachSticker: Bool {
    canPickBluemoji && threadEntries.indices.contains(currentThreadIndex) && bluemoji.sticker == nil
      && !hasAttachedMediaForReplacementPrompt && postingQuoteReference() == nil
      && quotedPost == nil && selectedEmbedURL.flatMap { urlCards[$0] } == nil
      && currentThreadEntry.draftQuotedPostURI == nil
  }

  func bluemojiTarget() -> BluemojiTarget? {
    guard canPickBluemoji, let editingClaim, threadEntries.indices.contains(currentThreadIndex) else { return nil }
    let end = NSRange(location: postText.utf16.count, length: 0)
    #if os(iOS)
      let selection = activeRichTextView?.selectedRange ?? end
    #else
      let selection =
        (0...postText.utf16.count).contains(cursorPosition)
        ? NSRange(location: cursorPosition, length: 0) : end
    #endif
    return BluemojiTarget(
      id: currentThreadEntry.id, claim: editingClaim, text: postText, selection: selection,
      canAttachSticker: canAttachSticker)
  }

  func isCurrentBluemojiTarget(_ target: BluemojiTarget) -> Bool {
    canPickBluemoji && threadEntries.indices.contains(currentThreadIndex)
      && currentThreadEntry.id == target.id && editingClaim == target.claim
      && postText.utf8.elementsEqual(target.text.utf8)
  }

  @discardableResult
  func selectBluemoji(_ item: BluemojiItem, sticker: Bool, target: BluemojiTarget) -> BluemojiInsertion? {
    guard isCurrentBluemojiTarget(target) else { return nil }
    if sticker {
      guard target.canAttachSticker, canAttachSticker, item.stickerEmbed != nil else { return nil }
      urlEmbedSelectionTask?.cancel()
      urlCardDebounceTask?.cancel()
      // A URL without a loaded card can be pending or have failed. Keep its text.
      selectedEmbedURL = nil
      bluemoji.sticker = item
      updateCurrentThreadEntry()
      saveDraftIfNeeded()
      return .sticker
    }

    var updated = bluemoji
    let range = target.selection
    guard let text = updated.insert(item, into: postText, replacing: range) else { return nil }
    // Swift equality can hide a different UTF-16 length after normalization.
    let source =
      richAttributedText.string.utf8.elementsEqual(postText.utf8)
      ? richAttributedText : NSAttributedString(string: postText)
    let rich = NSMutableAttributedString(attributedString: source)
    rich.replaceCharacters(in: range, with: NSAttributedString(string: item.name))
    let caret = range.location + item.name.utf16.count
    let change = item.name.utf16.count - range.length
    let links = activeLinkFacets.compactMap { link -> RichTextFacetUtils.LinkFacet? in
      if link.range.location >= NSMaxRange(range) { return link.moved(by: change) }
      return NSMaxRange(link.range) <= range.location ? link : nil
    }
    guard text.utf8.elementsEqual(rich.string.utf8) else { return nil }
    updateFromAttributedText(rich, cursorPosition: caret)
    updateManualLinkFacets(from: links)
    bluemoji = updated
    richAttributedText = rich
    updateCurrentThreadEntry()
    saveDraftIfNeeded()
    return .inline(NSRange(location: caret, length: 0))
  }

  func removeSticker() {
    bluemoji.sticker = nil
    updatePostContent()
    updateCurrentThreadEntry()
    saveDraftIfNeeded()
  }
}

enum BluemojiIssue: LocalizedError, Equatable {
  case privateDestination
  case competingAttachment
  case missingSticker

  var errorDescription: String? {
    switch self {
    case .privateDestination: String(localized: "Remove the Bluemoji or sticker before posting to a Circle.")
    case .competingAttachment: String(localized: "Keep the sticker or the other attachment. A post can’t have both.")
    case .missingSticker: String(localized: "Remove the unavailable sticker and try again.")
    }
  }
}

extension PostComposerViewModel {
  /// Validate again on queued retries and after late media or link previews arrive.
  var bluemojiIssue: BluemojiIssue? {
    for (index, entry) in threadEntries.enumerated() {
      let active = index == currentThreadIndex
      let selection = active ? bluemoji : entry.bluemoji
      guard !selection.isEmpty else { continue }
      guard allowsThreads else { return .privateDestination }
      guard let sticker = selection.sticker else { continue }
      guard sticker.stickerEmbed != nil else { return .missingSticker }
      let competing =
        active
        ? hasAttachedMediaForReplacementPrompt || postingQuoteReference() != nil || selectedEmbedURL != nil
        : !entry.mediaItems.isEmpty || entry.videoItem != nil || entry.selectedGif != nil
          || postingQuoteReference(for: entry) != nil || entry.draftQuotedPostURI != nil
          || entry.selectedEmbedURL != nil || (pendingAudioURL != nil && pendingAudioThreadEntryID == entry.id)
      if competing { return .competingAttachment }
    }
    return nil
  }
}

extension PostComposerDraft {
  var stickerCount: Int {
    threadEntries.filter { $0.bluemoji?.sticker != nil }.count
  }

  var stickerPreview: String? {
    guard let item = threadEntries.lazy.compactMap({ $0.bluemoji?.sticker }).first else { return nil }
    let alt = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let description = alt.isEmpty ? item.name : alt
    return String(localized: "Sticker · \(description)", comment: "Preview of a sticker without a post caption")
  }
}
