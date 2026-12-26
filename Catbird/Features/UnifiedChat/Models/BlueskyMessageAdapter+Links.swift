import Foundation
import Petrel
import SwiftUI

extension BlueskyMessageAdapter {
  private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  static func addUnmarkedLinks(
    in text: String, excluding facets: [AppBskyRichtextFacet], to result: inout AttributedString
  ) {
    guard ChatTextRenderer.mayContainLink(text), let linkDetector else { return }

    // Keep all server ranges, including unknown features. Valid scalar boundaries inside
    // a composed character still overlap any detector match that includes that character.
    var reserved: [Range<String.Index>] = []
    let bytes = text.utf8
    for facet in facets {
      let slice = facet.index
      guard slice.byteStart >= 0, slice.byteEnd > slice.byteStart, slice.byteEnd <= bytes.count else { return }
      let start = bytes.index(bytes.startIndex, offsetBy: slice.byteStart)
      let end = bytes.index(bytes.startIndex, offsetBy: slice.byteEnd)
      guard start.samePosition(in: text.unicodeScalars) != nil, end.samePosition(in: text.unicodeScalars) != nil
      else { return }
      reserved.append(start..<end)
    }

    // Detect across the whole string. Splitting on facets could turn part of a URL into a new link.
    let matches = linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text))
    for match in matches {
      guard let (range, url) = webLink(match, in: text),
        !reserved.contains(where: { $0.overlaps(range) }), let target = Range(range, in: result)
      else { continue }
      result[target].link = url
      result[target].underlineStyle = .single
    }
  }

  private static func webLink(
    _ match: NSTextCheckingResult, in text: String
  ) -> (Range<String.Index>, URL)? {
    guard let url = match.url, let scheme = url.scheme?.lowercased(),
      scheme == "https" || scheme == "http", url.host?.isEmpty == false,
      let range = Range(match.range, in: text)
    else { return nil }
    let visible = text[range]
    if let previous = text[..<range.lowerBound].last {
      // The detector can report a bare host inside a custom scheme or handle.
      let explicit = visible.prefix(8).lowercased().hasPrefix(scheme + "://")
      if !explicit && (":@/.".contains(previous) || previous.isLetter || previous.isNumber) { return nil }
      // Preserve parentheses in the path, excluding the closing parenthesis of the surrounding prose.
      if previous == "(", visible.last == ")", url.absoluteString.last == ")",
        visible.count(where: { $0 == ")" }) > visible.count(where: { $0 == "(" }),
        let unwrapped = URL(string: String(url.absoluteString.dropLast()))
      {
        return (range.lowerBound..<text.index(before: range.upperBound), unwrapped)
      }
    }
    return (range, url)
  }
}
