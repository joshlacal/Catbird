//
//  RichTextFacetUtils.swift
//  Catbird
//
//  Created by Josh LaCalamito on 12/18/23.
//

import Foundation
import SwiftUI
import os
import Petrel

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// Import cross-platform modifiers for keyboardType compatibility

// MARK: - Facet Management

struct RichTextFacetUtils {
  private static let logger = Logger(subsystem: "blue.catbird", category: "RichText.Utils")
  
  /// Represents a link facet with its range and URL
  struct LinkFacet: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let range: NSRange
    let url: URL
    let displayText: String

    init(id: UUID = UUID(), range: NSRange, url: URL, displayText: String) {
      self.id = id
      self.range = range
      self.url = url
      self.displayText = displayText
    }

    private enum CodingKeys: String, CodingKey {
      case id, location, length, url, displayText
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
      let location = try container.decode(Int.self, forKey: .location)
      let length = try container.decode(Int.self, forKey: .length)
      self.range = NSRange(location: location, length: length)
      self.url = try container.decode(URL.self, forKey: .url)
      self.displayText = try container.decode(String.self, forKey: .displayText)
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(id, forKey: .id)
      try container.encode(range.location, forKey: .location)
      try container.encode(range.length, forKey: .length)
      try container.encode(url, forKey: .url)
      try container.encode(displayText, forKey: .displayText)
    }

    static func == (lhs: LinkFacet, rhs: LinkFacet) -> Bool {
      lhs.id == rhs.id
        && lhs.range.location == rhs.range.location
        && lhs.range.length == rhs.range.length
        && lhs.url == rhs.url
        && lhs.displayText == rhs.displayText
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(id)
      hasher.combine(range.location)
      hasher.combine(range.length)
      hasher.combine(url)
      hasher.combine(displayText)
    }
  }
  
  /// The links someone added. An address or a hashtag that the composer found by itself is marked
  /// with a string instead of a URL.
  static func linkFacets(in attributedText: NSAttributedString) -> [LinkFacet] {
    var facets: [LinkFacet] = []
    let wholeText = NSRange(location: 0, length: attributedText.length)
    attributedText.enumerateAttribute(.link, in: wholeText) { value, range, _ in
      guard let url = value as? URL else { return }
      let words = attributedText.attributedSubstring(from: range).string
      facets.append(LinkFacet(range: range, url: url, displayText: words))
    }
    return facets
  }

  // Petrel’s RichText.swift provides AttributedString.toFacets() which converts
  // linked ranges into AppBskyRichtextFacet using UTF-8 offsets. Prefer that.
  
  /// Add a link facet to attributed text (range must be non-empty)
  static func addLinkFacet(to attributedText: NSAttributedString, url: URL, range: NSRange) -> NSAttributedString {
    logger.debug("Utils.addLinkFacet url=\(url.absoluteString) range=\(range.debugDescription)")
    let mutableText = NSMutableAttributedString(attributedString: attributedText)
    mutableText.addAttribute(.link, value: url, range: range)
    
    #if os(iOS)
    mutableText.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: range)
    #elseif os(macOS)
    mutableText.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: range)
    #endif
    
    mutableText.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
    return mutableText
  }

  /// Add or insert a link at the specified range. If the range length is zero, this will
  /// insert a visible display string and apply link styling to that new range.
  static func addOrInsertLinkFacet(
    to attributedText: NSAttributedString,
    url: URL,
    range: NSRange,
    displayText: String?
  ) -> NSAttributedString {
    let mutable = NSMutableAttributedString(attributedString: attributedText)

    // Determine display text when inserting at caret
    let visible = displayText?.isEmpty == false ? displayText! : shortenForDisplay(url)

    if range.length == 0 {
      // Insert display text at caret
      let insertLocation = max(0, min(range.location, mutable.length))
      let linkRun = NSMutableAttributedString(string: visible)
      #if os(iOS)
      linkRun.addAttribute(.foregroundColor, value: UIColor.systemBlue, range: NSRange(location: 0, length: linkRun.length))
      #elseif os(macOS)
      linkRun.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: NSRange(location: 0, length: linkRun.length))
      #endif
      linkRun.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: linkRun.length))
      linkRun.addAttribute(.link, value: url, range: NSRange(location: 0, length: linkRun.length))
      mutable.insert(linkRun, at: insertLocation)
    } else {
      // Apply link styling to existing range
      return addLinkFacet(to: attributedText, url: url, range: range)
    }

    return mutable
  }

  /// Shorten URL for display (domain + truncated path)
  private static func shortenForDisplay(_ url: URL) -> String {
    let host = url.host ?? url.absoluteString
    let path = url.path
    if path.isEmpty || path == "/" { return host }
    let maxPath = 15
    if path.count > maxPath {
      let truncated = String(path.prefix(maxPath)) + "…"
      return host + truncated
    }
    return host + path
  }
  
  // If you need to translate byte ranges to characters for UI, use Petrel’s
  // String.index(atUTF8Offset:) utilities instead of manual conversions.
  
  /// Create facets using Petrel conversion with proper Unicode handling
  static func createFacets(from linkFacets: [LinkFacet], in text: String) -> [AppBskyRichtextFacet] {
    logger.debug("Utils.createFacets from=\(linkFacets.count) textLen=\(text.count)")
    
    var attributed = AttributedString(text)
    
    for facet in linkFacets.compactMap({ $0.placed(in: text) }) {
      // Link ranges are UTF-16 NSRanges from the text view; convert them, not character offsets.
      guard let range = Range(facet.range, in: attributed) else {
        logger.error("Utils.createFacets: Invalid range \(facet.range.debugDescription) for text length \(text.utf16.count)")
        continue
      }
      
      attributed[range].link = facet.url
      attributed[range].foregroundColor = .accentColor
      attributed[range].underlineStyle = .single
    }
    
    do {
      let facets = try attributed.toFacets() ?? []
      logger.debug("Utils.createFacets toFacets=\(facets.count)")
      return facets
    } catch {
      logger.error("Utils.createFacets failed: \(error.localizedDescription)")
      return []
    }
  }
  
  /// Parse existing facets to edit: use Petrel’s offsets; leave as-is for now,
  /// PostComposer fetches facets elsewhere via Petrel helpers.
  
  /// Generate attributed string with link styling
  static func createAttributedString(from text: String, linkFacets: [LinkFacet], baseAttributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    let attributedString = NSMutableAttributedString(string: text, attributes: baseAttributes)
    
    for linkFacet in linkFacets.compactMap({ $0.placed(in: text) }) {
      attributedString.addAttributes([
        .foregroundColor: PlatformColor.platformSystemBlue,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .link: linkFacet.url
      ], range: linkFacet.range)
    }
    
    return attributedString
  }
  
  /// Validate URL and return a standardized version
  static func validateAndStandardizeURL(_ urlString: String) -> URL? {
    logger.debug("Utils.validateURL input='\(urlString)'")
    var processedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    
    // Add https:// if no scheme is present
    if !processedURL.contains("://") {
      processedURL = "https://" + processedURL
    }
    
    let result = URL(string: processedURL)
    logger.debug("Utils.validateURL result='\(result?.absoluteString ?? "nil")'")
    return result
  }
  
  /// Update link facets when text changes, adjusting ranges as needed with proper Unicode handling
  static func updateFacetsForTextChange(
    linkFacets: [LinkFacet],
    in editedRange: NSRange,
    changeLength: Int,
    originalText: String,
    newText: String
  ) -> [LinkFacet] {
    logger.debug("Utils.updateFacets changeRange=\(editedRange.debugDescription) delta=\(changeLength) originalLen=\(originalText.count) newLen=\(newText.count) currentFacets=\(linkFacets.count)")
    
    // Validate inputs
    guard editedRange.location >= 0,
          editedRange.location <= originalText.count,
          editedRange.location + editedRange.length <= originalText.count else {
      logger.error("Utils.updateFacets: Invalid editedRange \(editedRange.debugDescription) for originalText length \(originalText.count)")
      return []
    }
    
    let updated: [LinkFacet] = linkFacets.compactMap { facet in
      // Validate facet range
      guard facet.range.location >= 0,
            facet.range.location + facet.range.length <= originalText.count else {
        logger.error("Utils.updateFacets: Invalid facet range \(facet.range.debugDescription) for originalText length \(originalText.count)")
        return nil
      }
      
      let facetEndLocation = facet.range.location + facet.range.length
      
      if facetEndLocation <= editedRange.location {
        // Facet is entirely before the edit - no change needed
        return facet
      } else if facet.range.location >= editedRange.location + editedRange.length {
        // Facet is entirely after the edit - adjust location
        let newLocation = facet.range.location + changeLength
        guard newLocation >= 0 && newLocation <= newText.count else { 
          logger.debug("Utils.updateFacets: Adjusted facet location \(newLocation) out of bounds for newText length \(newText.count)")
          return nil 
        }
        
        // Validate adjusted range
        guard newLocation + facet.range.length <= newText.count else {
          logger.debug("Utils.updateFacets: Adjusted facet range exceeds newText bounds")
          return nil
        }
        
        return LinkFacet(
          range: NSRange(location: newLocation, length: facet.range.length),
          url: facet.url,
          displayText: facet.displayText
        )
      } else {
        // Facet overlaps with edit - remove it for now (user can re-add)
        logger.debug("Utils.updateFacets: Removing overlapping facet at range \(facet.range.debugDescription)")
        return nil
      }
    }
    logger.debug("Utils.updateFacets resultCount=\(updated.count)")
    return updated
  }
}

// MARK: - Links and their words

extension RichTextFacetUtils.LinkFacet {
  /// This link, moved along with the text around it.
  func moved(by offset: Int) -> Self {
    Self(
      id: id, range: NSRange(location: range.location + offset, length: range.length), url: url,
      displayText: displayText)
  }

  /// This link where its words are in `text`, or nothing when they are gone.
  func placed(in text: String) -> Self? {
    guard range.location >= 0, range.length > 0 else { return nil }
    if let current = Range(range, in: text), text[current] == displayText { return self }

    let pattern = "\\b" + NSRegularExpression.escapedPattern(for: displayText) + "\\b"
    let matches = try? NSRegularExpression(pattern: pattern, options: .useUnicodeWordBoundaries)
      .matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    let nearest = matches?.map(\.range).min { abs($0.location - range.location) < abs($1.location - range.location) }
    return nearest.map { Self(id: id, range: $0, url: url, displayText: displayText) }
  }

  /// Drafts saved by earlier versions also hold the addresses and hashtags that the composer found by itself.
  /// It finds a bare domain as http, so an https link on one was added by hand.
  var repeatsItsWords: Bool {
    url.scheme == "tag" || [displayText, "http://" + displayText].contains(url.absoluteString)
  }
}

// MARK: - NSRange Debug Description

extension NSRange {
  var debugDescription: String {
    "NSRange(location: \(location), length: \(length))"
  }
}
