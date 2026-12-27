import Foundation
import Petrel

enum ComposerLinkEdit {
  struct Selection: Hashable, Identifiable {
    let range: NSRange
    let selectedText: String
    let sourceText: String

    var id: Self { self }
  }

  struct Result {
    let attributedText: NSAttributedString
    /// What the edit added to the text, spaces included. Empty when words that were there became a link.
    let insertedRange: NSRange
    let linkedRange: NSRange
    let caretRange: NSRange
    let linkFacet: RichTextFacetUtils.LinkFacet
  }

  /// Use the preview parser's byte offsets. Masking a selected alias makes it a word boundary
  /// without changing the UTF-8 length, even for aliases whose UTF-16 length is different.
  private static func addressRange(
    _ address: String, in text: String, bluemoji: BluemojiComposition, links: [AppBskyRichtextFacet]
  ) -> Range<String.Index>? {
    let automatic = bluemoji.textForAutomaticFacets(text, excluding: links)
    let (found, _) = PostParser.parsePostContent(automatic, addedLinks: links, resolvedProfiles: [:])
    let bytes = text.utf8
    for facet in found {
      guard case .appBskyRichtextFacetLink(let target) = facet.features.first,
        target.uri.uriString() == address,
        let start = bytes.index(bytes.startIndex, offsetBy: facet.index.byteStart, limitedBy: bytes.endIndex),
        let end = bytes.index(bytes.startIndex, offsetBy: facet.index.byteEnd, limitedBy: bytes.endIndex),
        let lower = start.samePosition(in: text), let upper = end.samePosition(in: text)
      else { continue }
      return lower..<upper
    }
    return nil
  }

  /// Remove one contiguous span so a selected emoji or link elsewhere keeps its identity.
  static func hiddenAddressRange(
    _ address: String, in text: String, bluemoji: BluemojiComposition = .init(), links: [AppBskyRichtextFacet] = []
  ) -> Range<String.Index>? {
    guard var range = addressRange(address, in: text, bluemoji: bluemoji, links: links) else { return nil }
    if text[..<range.lowerBound].last == "(", text[range.upperBound...].first == ")" {
      range = text.index(before: range.lowerBound)..<text.index(after: range.upperBound)
    }
    let before = text[..<range.lowerBound]
    let after = text[range.upperBound...]
    if before.allSatisfy(\.isWhitespace) {
      return text.startIndex..<after.drop(while: \.isWhitespace).startIndex
    }
    if after.allSatisfy(\.isWhitespace), let last = before.lastIndex(where: { !$0.isWhitespace }) {
      return text.index(after: last)..<text.endIndex
    }
    if before.last == " ", let next = after.first, ".,!?;".contains(next) {
      return text.index(before: range.lowerBound)..<range.upperBound
    }
    if before.last == " ", after.first == " " {
      return range.lowerBound..<text.index(after: range.upperBound)
    }
    return range
  }

  static func movingLinks(
    _ links: [RichTextFacetUtils.LinkFacet],
    replacing range: NSRange,
    withLength length: Int
  ) -> [RichTextFacetUtils.LinkFacet] {
    links.compactMap { link in
      if link.range.location >= NSMaxRange(range) { return link.moved(by: length - range.length) }
      return NSMaxRange(link.range) <= range.location ? link : nil
    }
  }

  static func selection(
    requestedRange: NSRange?,
    in attributedText: NSAttributedString
  ) -> Selection {
    let requested = requestedRange.flatMap { validated($0, in: attributedText) }
    let range =
      requested.map { trimmed($0, in: attributedText.string as NSString) }
      ?? NSRange(location: attributedText.length, length: 0)
    let selectedText = attributedText.attributedSubstring(from: range).string

    return Selection(
      range: range,
      selectedText: selectedText,
      sourceText: attributedText.string
    )
  }

  /// Only words become a link. Chosen spaces alone leave a caret behind them.
  private static func trimmed(_ range: NSRange, in text: NSString) -> NSRange {
    let words = CharacterSet.whitespacesAndNewlines.inverted
    let first = text.rangeOfCharacter(from: words, options: [], range: range)
    guard first.location != NSNotFound else { return NSRange(location: NSMaxRange(range), length: 0) }
    let last = text.rangeOfCharacter(from: words, options: .backwards, range: range)
    return NSRange(location: first.location, length: NSMaxRange(last) - first.location)
  }

  static func apply(
    url: URL,
    displayText: String?,
    selection: Selection,
    to attributedText: NSAttributedString
  ) -> Result? {
    guard selection.sourceText == attributedText.string,
      let selected = validated(selection.range, in: attributedText),
      attributedText.attributedSubstring(from: selected).string == selection.selectedText
    else {
      return nil
    }

    let source = NSMutableAttributedString(attributedString: attributedText)
    var range = selected
    // Right next to a word, an address would run into it.
    if range.length == 0 {
      let text = attributedText.string as NSString
      if needsSpace(before: text.substring(from: selected.location)) {
        source.insert(NSAttributedString(string: " "), at: selected.location)
      }
      if needsSpace(after: text.substring(to: selected.location)) {
        source.insert(NSAttributedString(string: " "), at: selected.location)
        range.location += 1
      }
    }

    let updated = RichTextFacetUtils.addOrInsertLinkFacet(
      to: source,
      url: url,
      range: range,
      displayText: displayText
    )
    let linkedRange: NSRange
    if range.length == 0 {
      linkedRange = NSRange(
        location: range.location,
        length: updated.length - source.length
      )
    } else {
      linkedRange = range
    }
    let linkedText = updated.attributedSubstring(from: linkedRange).string
    let caretRange = NSRange(location: NSMaxRange(linkedRange), length: 0)

    return Result(
      attributedText: updated,
      insertedRange: NSRange(location: selected.location, length: updated.length - attributedText.length),
      linkedRange: linkedRange,
      caretRange: caretRange,
      linkFacet: RichTextFacetUtils.LinkFacet(
        range: linkedRange,
        url: url,
        displayText: linkedText
      )
    )
  }

  /// Chinese, Japanese and languages like Thai write words without spaces.
  private static let spaceless = #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Line_Break=Complex_Context}]"#

  private static func needsSpace(after text: String) -> Bool {
    let endOfWord = "(?!\(spaceless))" + #"[\p{L}\p{N}\p{Pf}.,:;!?…)\]}][\p{Mn}\p{Mc}]*\z"#
    return text.range(of: endOfWord, options: .regularExpression) != nil
  }

  private static func needsSpace(before text: String) -> Bool {
    let startOfWord = #"\A"# + "(?!\(spaceless))" + #"[\p{L}\p{N}\p{Pi}(\[{#@]"#
    return text.range(of: startOfWord, options: .regularExpression) != nil
  }

  private static func validated(
    _ range: NSRange,
    in attributedText: NSAttributedString
  ) -> NSRange? {
    guard range.location != NSNotFound,
          range.location >= 0,
          range.length >= 0,
          range.location <= attributedText.length,
          range.length <= attributedText.length - range.location else {
      return nil
    }
    return range
  }
}
