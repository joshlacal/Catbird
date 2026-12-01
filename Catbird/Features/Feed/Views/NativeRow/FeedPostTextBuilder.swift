#if os(iOS)
import Foundation
import Petrel
import UIKit

// MARK: - Feed Post Text

extension NSAttributedString.Key {
  /// The destination of a mention, hashtag or link run. A custom key rather than `.link`, so
  /// `UILabel` draws the run with our colors and the row decides how to open it.
  static let feedLink = NSAttributedString.Key("blue.catbird.feedLink")
}

enum FeedPostTextBuilder {
  private static let tagPathAllowed: CharacterSet = {
    var set = CharacterSet.urlPathAllowed
    set.remove(charactersIn: "/%")
    return set
  }()

  static func build(
    post: AppBskyFeedPost, typography: FeedRowTypography, linkStyle: PostLinkPresentationStyle,
    textColor: UIColor, linkColor: UIColor
  ) -> NSAttributedString {
    let baseAttributes: [NSAttributedString.Key: Any] = [
      .font: typography.body,
      .foregroundColor: textColor,
      .kern: typography.kerning,
      .paragraphStyle: typography.bodyParagraphStyle,
    ]
    let text = post.text
    guard let rawFacets = post.facets, !rawFacets.isEmpty, !text.isEmpty else {
      return NSAttributedString(string: text, attributes: baseAttributes)
    }

    // Filter inverted facets and preserve RichText's ascending byteStart order without
    // allocating Swift `AttributedString` or `String.Index` arrays.
    var validFacets: [AppBskyRichtextFacet] = []
    validFacets.reserveCapacity(rawFacets.count)
    var isSorted = true
    var prevStart = Int.min
    for facet in rawFacets where facet.index.byteStart <= facet.index.byteEnd {
      if facet.index.byteStart < prevStart { isSorted = false }
      prevStart = facet.index.byteStart
      validFacets.append(facet)
    }
    guard !validFacets.isEmpty else {
      return NSAttributedString(string: text, attributes: baseAttributes)
    }
    if !isSorted {
      validFacets.sort { $0.index.byteStart < $1.index.byteStart }
    }

    let output = NSMutableAttributedString(string: text, attributes: baseAttributes)
    let utf16Count = output.length
    let utf8Count = text.utf8.count
    let applyColor = (linkStyle == .color || linkStyle == .both)
    let applyUnderline = (linkStyle == .underline || linkStyle == .both)

    // Pure-ASCII without CR (`\r`, 0x0D) has 1-to-1 UTF-8 byte == UTF-16 code-unit == Character
    // boundaries (`\r\n` is the only ASCII multi-byte grapheme cluster).
    let isSimpleASCII = (utf8Count == utf16Count) && !text.utf8.contains(0x0D)

    if isSimpleASCII {
      for facet in validFacets {
        let start = facet.index.byteStart
        let end = facet.index.byteEnd
        guard start >= 0, end <= utf8Count, start < end else { continue }
        let range = NSRange(location: start, length: end - start)
        applyFeatures(
          facet.features, to: output, range: range,
          applyColor: applyColor, linkColor: linkColor, applyUnderline: applyUnderline)
      }
      return output
    }

    // Unicode / CRLF path: single-pass flat `[Int]` character boundary tables matching
    // Petrel's `CharacterBoundaryMap` outward-widening semantics.
    var utf8Offsets: [Int] = []
    var utf16Offsets: [Int] = []
    utf8Offsets.reserveCapacity(utf16Count + 1)
    utf16Offsets.reserveCapacity(utf16Count + 1)
    var u8 = 0
    var u16 = 0
    var index = text.startIndex
    while index < text.endIndex {
      utf8Offsets.append(u8)
      utf16Offsets.append(u16)
      let next = text.index(after: index)
      u8 &+= text.utf8.distance(from: index, to: next)
      u16 &+= text.utf16.distance(from: index, to: next)
      index = next
    }
    utf8Offsets.append(u8)
    utf16Offsets.append(u16)

    for facet in validFacets {
      guard let startU16 = utf16Offset(
              atOrBeforeUTF8: facet.index.byteStart, utf8Offsets: utf8Offsets, utf16Offsets: utf16Offsets),
            let endU16 = utf16Offset(
              atOrAfterUTF8: facet.index.byteEnd, utf8Offsets: utf8Offsets, utf16Offsets: utf16Offsets),
            startU16 < endU16,
            endU16 <= utf16Count
      else { continue }
      let range = NSRange(location: startU16, length: endU16 - startU16)
      applyFeatures(
        facet.features, to: output, range: range,
        applyColor: applyColor, linkColor: linkColor, applyUnderline: applyUnderline)
    }
    return output
  }

  private static func utf16Offset(
    atOrBeforeUTF8 offset: Int, utf8Offsets: [Int], utf16Offsets: [Int]
  ) -> Int? {
    guard let last = utf8Offsets.last, offset >= 0, offset <= last else { return nil }
    var low = 0
    var high = utf8Offsets.count
    while low < high {
      let mid = (low + high) >> 1
      if utf8Offsets[mid] <= offset {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return utf16Offsets[low - 1]
  }

  private static func utf16Offset(
    atOrAfterUTF8 offset: Int, utf8Offsets: [Int], utf16Offsets: [Int]
  ) -> Int? {
    guard let last = utf8Offsets.last, offset >= 0, offset <= last else { return nil }
    var low = 0
    var high = utf8Offsets.count
    while low < high {
      let mid = (low + high) >> 1
      if utf8Offsets[mid] < offset {
        low = mid + 1
      } else {
        high = mid
      }
    }
    return utf16Offsets[low]
  }

  private static func applyFeatures(
    _ features: [AppBskyRichtextFacet.AppBskyRichtextFacetFeaturesUnion],
    to output: NSMutableAttributedString,
    range: NSRange,
    applyColor: Bool,
    linkColor: UIColor,
    applyUnderline: Bool
  ) {
    var resolvedURL: URL?
    for feature in features {
      switch feature {
      case .appBskyRichtextFacetLink(let linkFeature):
        if let url = URL(string: linkFeature.uri.uriString()) {
          resolvedURL = url
        }
      case .appBskyRichtextFacetMention(let mentionFeature):
        let didString = mentionFeature.did.didString()
        let encodedDID = didString.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? didString
        if let url = URL(string: "mention://" + encodedDID) {
          resolvedURL = url
        }
      case .appBskyRichtextFacetTag(let tagFeature):
        if let url = tagURL(tagFeature.tag) {
          resolvedURL = url
        }
      case .unexpected:
        break
      }
    }
    guard let url = resolvedURL else { return }
    output.addAttribute(.feedLink, value: url, range: range)
    if applyColor {
      output.addAttribute(.foregroundColor, value: linkColor, range: range)
    }
    if applyUnderline {
      output.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
    }
  }

  private static func tagURL(_ tag: String) -> URL? {
    let direct = "tag://" + tag
    if !tag.hasPrefix("/"), let url = URL(string: direct), url.absoluteString == direct {
      return url
    }
    guard let encoded = tag.addingPercentEncoding(withAllowedCharacters: tagPathAllowed) else {
      return nil
    }
    return URL(string: "tag:///" + encoded)
  }
}
#endif
