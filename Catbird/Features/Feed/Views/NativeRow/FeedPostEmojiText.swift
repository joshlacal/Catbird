#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Feed Post Emoji Text

  /// Puts custom emoji into a post's prepared text.
  enum FeedPostEmojiText {
    /// `text` with the emoji of `drawn` in place of their names, or `nil` when `drawn` has none.
    ///
    /// `drawn` is the post's plain text in which the renderer put one glyph in place of each emoji it
    /// could load. The glyphs move to `text`, which keeps its fonts, colors and links.
    static func applying(
      _ drawn: AttributedString, to text: NSAttributedString, facets: [AppBskyRichtextFacet]
    ) -> NSAttributedString? {
      let source = text.string as NSString
      let nameEnds = nameRanges(in: text.string, facets: facets)
      let output = NSMutableAttributedString()
      var position = 0
      var hasGlyph = false
      for run in drawn.runs {
        let words = String(drawn[run.range].characters) as NSString
        if let glyph = run.adaptiveImageGlyph {
          // The same emoji twice in a row is one run of two characters.
          for _ in 0..<words.length {
            guard let end = nameEnds[position], position < source.length else { return nil }
            let attributes = text.attributes(at: position, effectiveRange: nil)
            output.append(NSAttributedString(adaptiveImageGlyph: glyph, attributes: attributes))
            position = end
          }
          hasGlyph = true
        } else {
          let range = NSRange(location: position, length: words.length)
          guard NSMaxRange(range) <= source.length, source.substring(with: range) == words as String else { return nil }
          output.append(text.attributedSubstring(from: range))
          position = NSMaxRange(range)
        }
      }
      return hasGlyph && position == source.length ? output : nil
    }

    /// Where each emoji's name starts and ends in `text`, in UTF-16 units.
    private static func nameRanges(in text: String, facets: [AppBskyRichtextFacet]) -> [Int: Int] {
      let bytes = text.utf8
      var ranges: [Int: Int] = [:]
      for facet in facets where facet.index.byteStart >= 0 && facet.index.byteEnd <= bytes.count {
        let start = bytes.index(bytes.startIndex, offsetBy: facet.index.byteStart)
        let end = bytes.index(bytes.startIndex, offsetBy: facet.index.byteEnd)
        guard start < end, let from = start.samePosition(in: text.utf16), let upTo = end.samePosition(in: text.utf16)
        else { continue }
        ranges[text.utf16.distance(from: text.utf16.startIndex, to: from)] =
          text.utf16.distance(from: text.utf16.startIndex, to: upTo)
      }
      return ranges
    }
  }
#endif
