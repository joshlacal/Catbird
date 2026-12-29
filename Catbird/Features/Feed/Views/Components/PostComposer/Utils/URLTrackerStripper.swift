//
//  URLTrackerStripper.swift
//  Catbird
//
//  Strips tracking query parameters from pasted URLs while preserving functional
//  parameters, fragments, and exact UTF-8 byte-slice Petrel rich-text facets.
//

import Foundation
import Petrel

typealias TrackingLinkStrippedCallback =
  @MainActor (URLTrackerStripResult, String, NSRange, [RichTextFacetUtils.LinkFacet]) -> Void

// MARK: - Result & Undo Models

struct URLTrackerStripResult: Equatable, Sendable {
  let originalText: String
  let cleanedText: String
  let strippedParameters: [String]
  let cleanedURLCount: Int

  var didStrip: Bool {
    !strippedParameters.isEmpty && originalText != cleanedText
  }
}

struct CleanedTrackingLinkUndoState: Equatable, Identifiable, Sendable {
  let id: UUID
  let originalPastedText: String
  let cleanedPastedText: String
  // periphery:ignore - Included in undo state equality and checked by URLTrackerStripperTests.
  let strippedParameters: [String]
  let cleanedURLCount: Int
  let originalPostText: String
  let cleanedPostText: String
  let originalLinkFacets: [RichTextFacetUtils.LinkFacet]
  let originalSelectionUTF16: Int

  init(
    id: UUID = UUID(),
    originalPastedText: String,
    cleanedPastedText: String,
    strippedParameters: [String],
    cleanedURLCount: Int,
    originalPostText: String,
    cleanedPostText: String,
    originalLinkFacets: [RichTextFacetUtils.LinkFacet],
    originalSelectionUTF16: Int
  ) {
    self.id = id
    self.originalPastedText = originalPastedText
    self.cleanedPastedText = cleanedPastedText
    self.strippedParameters = strippedParameters
    self.cleanedURLCount = cleanedURLCount
    self.originalPostText = originalPostText
    self.cleanedPostText = cleanedPostText
    self.originalLinkFacets = originalLinkFacets
    self.originalSelectionUTF16 = originalSelectionUTF16
  }
}

struct URLTrackerPasteApplication: Equatable, Sendable {
  let cleanedPostText: String
  let updatedLinkFacets: [RichTextFacetUtils.LinkFacet]
  let caretUTF16: Int
  let undoState: CleanedTrackingLinkUndoState?
  let facets: [AppBskyRichtextFacet]
}

struct URLTrackerUndoRestoration: Equatable, Sendable {
  let restoredPostText: String
  let restoredLinkFacets: [RichTextFacetUtils.LinkFacet]
  let caretUTF16: Int
  let facets: [AppBskyRichtextFacet]
}

private struct URLReplacementMatch {
  let range: Range<String.Index>
  let cleaned: String
  let stripped: [String]
}

// MARK: - Stripper

enum URLTrackerStripper: Sendable {
  private static let linkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
  )

  /// Tracking query parameters stripped across all HTTP(S) URLs.
  static let universalTrackingParameters: Set<String> = [
    "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
    "si", "fbclid", "gclid", "dclid", "igshid", "mc_cid", "mc_eid", "yclid",
    "_hsenc", "_hsmi", "mkt_tok"
  ]

  /// Tracking query parameters stripped ONLY on X/Twitter share URLs.
  static let xTwitterOnlyTrackingParameters: Set<String> = ["s", "t"]

  private static let xTwitterRootDomains: Set<String> = [
    "x.com", "twitter.com", "vxtwitter.com", "fxtwitter.com"
  ]

  /// Returns `true` when `host` is an X/Twitter or vxtwitter/fxtwitter share host.
  static func isXTwitterHost(_ host: String?) -> Bool {
    guard let host else { return false }
    let normalized = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    guard !normalized.isEmpty else { return false }
    return xTwitterRootDomains.contains(normalized)
      || xTwitterRootDomains.contains { normalized.hasSuffix(".\($0)") }
  }

  /// Strips tracking query parameters from a single HTTP(S) URL string.
  static func stripTrackingParameters(
    from urlString: String
  ) -> (cleanedURL: String, strippedParameters: [String]) {
    guard var components = URLComponents(string: urlString),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let queryItems = components.percentEncodedQueryItems,
      !queryItems.isEmpty
    else {
      return (urlString, [])
    }

    let stripXTwitterParams = isXTwitterHost(components.host)
    var kept: [URLQueryItem] = []
    var stripped: [String] = []
    kept.reserveCapacity(queryItems.count)

    for item in queryItems {
      let decodedName = (item.name.removingPercentEncoding ?? item.name).lowercased()
      let shouldStrip =
        universalTrackingParameters.contains(decodedName)
        || (stripXTwitterParams && xTwitterOnlyTrackingParameters.contains(decodedName))
      if shouldStrip {
        stripped.append(decodedName)
      } else {
        kept.append(item)
      }
    }

    guard !stripped.isEmpty else { return (urlString, []) }

    if kept.isEmpty {
      components.percentEncodedQueryItems = nil
      components.query = nil
    } else {
      components.percentEncodedQueryItems = kept
    }

    return (components.string ?? urlString, stripped)
  }

  /// Strips tracking query parameters from every HTTP(S) URL found inside `text`.
  static func stripTrackingParameters(in text: String) -> URLTrackerStripResult {
    let unchanged = URLTrackerStripResult(
      originalText: text, cleanedText: text, strippedParameters: [], cleanedURLCount: 0
    )
    guard !text.isEmpty else { return unchanged }

    if let singleResult = stripSingleURLIfStandalone(in: text) {
      return singleResult
    }

    let replacements = detectURLReplacements(in: text)
    guard !replacements.isEmpty else { return unchanged }

    var cleanedText = text
    for replacement in replacements.reversed() {
      cleanedText.replaceSubrange(replacement.range, with: replacement.cleaned)
    }

    return URLTrackerStripResult(
      originalText: text,
      cleanedText: cleanedText,
      strippedParameters: replacements.flatMap(\.stripped),
      cleanedURLCount: replacements.count
    )
  }

  private static func stripSingleURLIfStandalone(in text: String) -> URLTrackerStripResult? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      !trimmed.contains(where: \.isWhitespace),
      isHTTPURLPrefix(trimmed)
    else { return nil }

    let (cleanedURL, stripped) = stripTrackingParameters(from: trimmed)
    guard !stripped.isEmpty, let range = text.range(of: trimmed) else {
      return URLTrackerStripResult(
        originalText: text, cleanedText: text, strippedParameters: [], cleanedURLCount: 0
      )
    }
    var resultText = text
    resultText.replaceSubrange(range, with: cleanedURL)
    return URLTrackerStripResult(
      originalText: text,
      cleanedText: resultText,
      strippedParameters: stripped,
      cleanedURLCount: 1
    )
  }

  private static func detectURLReplacements(in text: String) -> [URLReplacementMatch] {
    guard let detector = linkDetector else { return [] }
    let fullRange = NSRange(location: 0, length: (text as NSString).length)
    return detector.matches(in: text, options: [], range: fullRange).compactMap { match in
      guard let range = Range(match.range, in: text) else { return nil }
      let rawToken = String(text[range])
      guard isHTTPURLPrefix(rawToken) else { return nil }
      let (cleanedURL, stripped) = stripTrackingParameters(from: rawToken)
      guard !stripped.isEmpty else { return nil }
      return URLReplacementMatch(range: range, cleaned: cleanedURL, stripped: stripped)
    }
  }

  private static func isHTTPURLPrefix(_ candidate: String) -> Bool {
    let lower = candidate.lowercased()
    return lower.hasPrefix("http://") || lower.hasPrefix("https://")
  }
}

// MARK: - Facets, Paste Application & Undo

extension URLTrackerStripper {
  /// Recomputes Petrel UTF-8 byte-slice rich-text facets against `text`.
  static func recomputeFacets(
    in text: String,
    manualLinkFacets: [RichTextFacetUtils.LinkFacet] = [],
    resolvedProfiles: [String: AppBskyActorDefs.ProfileViewBasic] = [:]
  ) -> [AppBskyRichtextFacet] {
    let addedLinks = RichTextFacetUtils.createFacets(from: manualLinkFacets, in: text)
    let (parsedFacets, _) = PostParser.parsePostContent(
      text, addedLinks: addedLinks, resolvedProfiles: resolvedProfiles
    )
    return (parsedFacets + addedLinks).sorted { $0.index.byteStart < $1.index.byteStart }
  }

  /// Applies a pasted string into `existingText` at `replacingUTF16Range`, stripping tracking
  /// parameters, adjusting manual link facets, creating an Undo snapshot, and recomputing facets.
  static func applyPaste(
    originalPastedText: String,
    into existingText: String,
    replacingUTF16Range range: NSRange,
    existingLinkFacets: [RichTextFacetUtils.LinkFacet] = [],
    resolvedProfiles: [String: AppBskyActorDefs.ProfileViewBasic] = [:]
  ) -> URLTrackerPasteApplication {
    let stripResult = stripTrackingParameters(in: originalPastedText)
    let nsExisting = existingText as NSString
    let safeLoc = max(0, min(range.location, nsExisting.length))
    let safeRange = NSRange(location: safeLoc, length: max(0, min(range.length, nsExisting.length - safeLoc)))

    let originalPostText = nsExisting.replacingCharacters(in: safeRange, with: stripResult.originalText)
    let cleanedPostText = nsExisting.replacingCharacters(in: safeRange, with: stripResult.cleanedText)
    let cleanedUTF16Len = (stripResult.cleanedText as NSString).length
    let originalUTF16Len = (stripResult.originalText as NSString).length

    let updatedLinkFacets = adjustedLinkFacets(
      existingLinkFacets, replacingUTF16Range: safeRange,
      replacementUTF16Length: cleanedUTF16Len, in: cleanedPostText
    )
    let originalLinkFacets = adjustedLinkFacets(
      existingLinkFacets, replacingUTF16Range: safeRange,
      replacementUTF16Length: originalUTF16Len, in: originalPostText
    )

    let undoState: CleanedTrackingLinkUndoState? =
      stripResult.didStrip
      ? CleanedTrackingLinkUndoState(
        originalPastedText: stripResult.originalText,
        cleanedPastedText: stripResult.cleanedText,
        strippedParameters: stripResult.strippedParameters,
        cleanedURLCount: stripResult.cleanedURLCount,
        originalPostText: originalPostText,
        cleanedPostText: cleanedPostText,
        originalLinkFacets: originalLinkFacets,
        originalSelectionUTF16: safeLoc + originalUTF16Len
      )
      : nil

    let facets = recomputeFacets(
      in: cleanedPostText, manualLinkFacets: updatedLinkFacets, resolvedProfiles: resolvedProfiles
    )
    return URLTrackerPasteApplication(
      cleanedPostText: cleanedPostText,
      updatedLinkFacets: updatedLinkFacets,
      caretUTF16: safeLoc + cleanedUTF16Len,
      undoState: undoState,
      facets: facets
    )
  }

  /// Restores the exact original pasted URL/text and recomputes Petrel UTF-8 byte-slice facets.
  static func undo(
    _ undoState: CleanedTrackingLinkUndoState,
    currentText: String,
    currentLinkFacets: [RichTextFacetUtils.LinkFacet] = [],
    resolvedProfiles: [String: AppBskyActorDefs.ProfileViewBasic] = [:]
  ) -> URLTrackerUndoRestoration {
    if currentText == undoState.cleanedPostText {
      let facets = recomputeFacets(
        in: undoState.originalPostText,
        manualLinkFacets: undoState.originalLinkFacets,
        resolvedProfiles: resolvedProfiles
      )
      return URLTrackerUndoRestoration(
        restoredPostText: undoState.originalPostText,
        restoredLinkFacets: undoState.originalLinkFacets,
        caretUTF16: undoState.originalSelectionUTF16,
        facets: facets
      )
    }

    let nsCurrent = currentText as NSString
    let cleanedRange = nsCurrent.range(of: undoState.cleanedPastedText)
    guard cleanedRange.location != NSNotFound else {
      let facets = recomputeFacets(
        in: currentText, manualLinkFacets: currentLinkFacets, resolvedProfiles: resolvedProfiles
      )
      return URLTrackerUndoRestoration(
        restoredPostText: currentText, restoredLinkFacets: currentLinkFacets,
        caretUTF16: nsCurrent.length, facets: facets
      )
    }

    let restoredText = nsCurrent.replacingCharacters(in: cleanedRange, with: undoState.originalPastedText)
    let originalUTF16Len = (undoState.originalPastedText as NSString).length
    let restoredLinkFacets = adjustedLinkFacets(
      currentLinkFacets, replacingUTF16Range: cleanedRange,
      replacementUTF16Length: originalUTF16Len, in: restoredText
    )
    let facets = recomputeFacets(
      in: restoredText, manualLinkFacets: restoredLinkFacets, resolvedProfiles: resolvedProfiles
    )
    return URLTrackerUndoRestoration(
      restoredPostText: restoredText,
      restoredLinkFacets: restoredLinkFacets,
      caretUTF16: cleanedRange.location + originalUTF16Len,
      facets: facets
    )
  }

  private static func adjustedLinkFacets(
    _ facets: [RichTextFacetUtils.LinkFacet],
    replacingUTF16Range range: NSRange,
    replacementUTF16Length: Int,
    in newText: String
  ) -> [RichTextFacetUtils.LinkFacet] {
    let delta = replacementUTF16Length - range.length
    let newLength = (newText as NSString).length
    return facets.compactMap { facet in
      let end = facet.range.location + facet.range.length
      if end <= range.location { return facet }
      if facet.range.location >= range.location + range.length {
        let shiftedRange = NSRange(location: facet.range.location + delta, length: facet.range.length)
        let valid = shiftedRange.location >= 0 && shiftedRange.location + shiftedRange.length <= newLength
        return valid
          ? RichTextFacetUtils.LinkFacet(
            id: facet.id, range: shiftedRange, url: facet.url, displayText: facet.displayText
          )
          : nil
      }
      return nil
    }
  }
}
