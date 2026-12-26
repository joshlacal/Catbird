import Foundation
import Petrel

extension BlueskyMessageAdapter {
  private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

  static func addUnmarkedLinks(
    in text: String, excluding facets: [AppBskyRichtextFacet], to result: inout AttributedString
  ) {
    guard ChatTextRenderer.mayContainLink(text), let linkDetector else { return }

    // Reserve all server ranges, including unknown features. If an offset is ambiguous,
    // leave Petrel's rendering intact without inferring any extra destinations.
    var reserved: [Range<String.Index>] = []
    for facet in facets {
      guard let start = text.index(atUTF8Offset: facet.index.byteStart),
        let end = text.index(atUTF8Offset: facet.index.byteEnd), start < end
      else { return }
      reserved.append(start..<end)
    }

    // Detect across the whole string. Splitting on facets could turn part of a URL into a new link.
    let matches = linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text))
    for match in matches {
      guard let url = match.url, let scheme = url.scheme?.lowercased(),
        scheme == "https" || scheme == "http", url.host?.isEmpty == false,
        let range = Range(match.range, in: text), !reserved.contains(where: { $0.overlaps(range) }),
        let target = Range(range, in: result)
      else { continue }
      // The detector can return just the domain after a custom scheme or inside a handle.
      if let previous = text[..<range.lowerBound].last, previous == ":" || previous == "@" { continue }
      result[target].link = url
      result[target].underlineStyle = .single
    }
  }
}
