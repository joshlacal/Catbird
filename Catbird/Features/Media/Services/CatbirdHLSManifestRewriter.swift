//
//  CatbirdHLSManifestRewriter.swift
//  Catbird
//

import Foundation

/// Parses an HLS multivariant `.m3u8` playlist and sorts `#EXT-X-STREAM-INF` variants descending
/// by bitrate (`AVERAGE-BANDWIDTH` preferred when present, falling back to `BANDWIDTH`),
/// preserving header tags and `#EXT-X-MEDIA` rendition group definitions.
enum CatbirdHLSManifestRewriter {
  struct Variant: Equatable, Sendable {
    let streamInfLine: String
    let uriLine: String
    let bandwidth: Int
    let averageBandwidth: Int?
    let originalIndex: Int

    var effectiveBandwidth: Int {
      averageBandwidth ?? bandwidth
    }
  }

  private struct ParsedPlaylist {
    var headerLines: [String] = ["#EXTM3U"]
    var mediaGroupLines: [String] = []
    var variants: [Variant] = []
    var trailingTagLines: [String] = []
  }

  private static let allowedMultivariantHeaderPrefixes: [String] = [
    "#EXT-X-VERSION:",
    "#EXT-X-START:",
    "#EXT-X-DEFINE:",
    "#EXT-X-SESSION-DATA:",
    "#EXT-X-SESSION-KEY:",
    "#EXT-X-CONTENT-STEERING:"
  ]

  private static let exactMultivariantHeaderTags: Set<String> = [
    "#EXT-X-INDEPENDENT-SEGMENTS"
  ]

  /// Rewrites a multivariant `.m3u8` playlist so the highest-bitrate variant appears first.
  ///
  /// Returns `nil` on malformed or unrecognized playlist syntax to trigger transparent fallback.
  static func prioritize(_ playlist: String, resolvingRelativeTo baseURL: URL? = nil) -> String? {
    let rawLines = normalizedLines(from: playlist)
    guard rawLines.first == "#EXTM3U" else { return nil }

    var parsed = ParsedPlaylist()
    var index = 1
    while index < rawLines.count {
      guard consumeLine(at: &index, in: rawLines, into: &parsed, baseURL: baseURL) else {
        return nil
      }
    }

    guard !parsed.variants.isEmpty else { return nil }
    let sortedVariants = sortVariantsDescending(parsed.variants)
    return assemblePlaylist(parsed: parsed, sortedVariants: sortedVariants)
  }

  private static func normalizedLines(from playlist: String) -> [String] {
    let sanitized = playlist.hasPrefix("\u{FEFF}") ? String(playlist.dropFirst()) : playlist
    let normalized =
      sanitized
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    return
      normalized
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  private static func consumeLine(
    at index: inout Int,
    in lines: [String],
    into parsed: inout ParsedPlaylist,
    baseURL: URL?
  ) -> Bool {
    let line = lines[index]
    if line.hasPrefix("#EXT-X-STREAM-INF:") {
      guard
        let variant = parseVariant(
          at: &index, in: lines, originalIndex: parsed.variants.count, baseURL: baseURL
        )
      else { return false }
      parsed.variants.append(variant)
      return true
    }
    if line.hasPrefix("#EXT-X-MEDIA:") {
      guard let resolved = validateAndResolveURITag(line, prefix: "#EXT-X-MEDIA:", baseURL: baseURL) else {
        return false
      }
      parsed.mediaGroupLines.append(resolved)
      index += 1
      return true
    }
    if line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") {
      guard let resolved = validateAndResolveURITag(line, prefix: "#EXT-X-I-FRAME-STREAM-INF:", baseURL: baseURL) else {
        return false
      }
      parsed.trailingTagLines.append(resolved)
      index += 1
      return true
    }
    if let headerLine = parseHeaderTag(line, baseURL: baseURL) {
      parsed.headerLines.append(headerLine)
      index += 1
      return true
    }
    if line.hasPrefix("#EXT") { return false }
    guard line.hasPrefix("#") else { return false }
    index += 1
    return true
  }

  private static func parseVariant(
    at index: inout Int,
    in lines: [String],
    originalIndex: Int,
    baseURL: URL?
  ) -> Variant? {
    let streamInfLine = lines[index]
    let rawAttributes = streamInfLine.dropFirst("#EXT-X-STREAM-INF:".count)
    guard let attributes = parseAttributeList(rawAttributes),
      let bandwidthString = attributes.first(where: { $0.key == "BANDWIDTH" })?.value,
      let bandwidth = Int(bandwidthString),
      bandwidth > 0
    else {
      return nil
    }

    var averageBandwidth: Int?
    if let avgString = attributes.first(where: { $0.key == "AVERAGE-BANDWIDTH" })?.value {
      guard let parsedAvg = Int(avgString), parsedAvg > 0 else { return nil }
      averageBandwidth = parsedAvg
    }

    let uriIndex = index + 1
    guard uriIndex < lines.count else { return nil }
    let uriLine = lines[uriIndex]
    guard !uriLine.isEmpty, !uriLine.hasPrefix("#"),
      let resolvedURI = resolveURIString(uriLine, relativeTo: baseURL)
    else {
      return nil
    }

    index = uriIndex + 1
    return Variant(
      streamInfLine: streamInfLine,
      uriLine: resolvedURI,
      bandwidth: bandwidth,
      averageBandwidth: averageBandwidth,
      originalIndex: originalIndex
    )
  }

  private static func validateAndResolveURITag(
    _ line: String,
    prefix: String,
    baseURL: URL?
  ) -> String? {
    guard parseAttributeList(line.dropFirst(prefix.count)) != nil else { return nil }
    return resolveQuotedURIAttribute(in: line, attributeName: "URI", relativeTo: baseURL)
  }

  private static func parseHeaderTag(_ line: String, baseURL: URL?) -> String? {
    if exactMultivariantHeaderTags.contains(line) { return line }
    guard let matchedPrefix = allowedMultivariantHeaderPrefixes.first(where: { line.hasPrefix($0) }) else {
      return nil
    }
    if matchedPrefix == "#EXT-X-SESSION-DATA:" || matchedPrefix == "#EXT-X-SESSION-KEY:" {
      return resolveQuotedURIAttribute(in: line, attributeName: "URI", relativeTo: baseURL)
    }
    if matchedPrefix == "#EXT-X-CONTENT-STEERING:" {
      return resolveQuotedURIAttribute(in: line, attributeName: "SERVER-URI", relativeTo: baseURL)
    }
    return line
  }

  private static func sortVariantsDescending(_ variants: [Variant]) -> [Variant] {
    variants.sorted { lhs, rhs in
      if lhs.effectiveBandwidth != rhs.effectiveBandwidth {
        return lhs.effectiveBandwidth > rhs.effectiveBandwidth
      }
      if lhs.bandwidth != rhs.bandwidth {
        return lhs.bandwidth > rhs.bandwidth
      }
      return lhs.originalIndex < rhs.originalIndex
    }
  }

  private static func assemblePlaylist(
    parsed: ParsedPlaylist,
    sortedVariants: [Variant]
  ) -> String {
    var outputLines: [String] = []
    outputLines.reserveCapacity(
      parsed.headerLines.count + parsed.mediaGroupLines.count
        + sortedVariants.count * 2 + parsed.trailingTagLines.count
    )
    outputLines.append(contentsOf: parsed.headerLines)
    outputLines.append(contentsOf: parsed.mediaGroupLines)
    for variant in sortedVariants {
      outputLines.append(variant.streamInfLine)
      outputLines.append(variant.uriLine)
    }
    outputLines.append(contentsOf: parsed.trailingTagLines)
    return outputLines.joined(separator: "\n") + "\n"
  }
}

// MARK: - RFC 8216 Attribute List & URI Helpers

extension CatbirdHLSManifestRewriter {
  /// Quote-aware RFC 8216 attribute-list parser (`KEY=VALUE,KEY="QUOTED,VALUE"`).
  static func parseAttributeList(_ raw: Substring) -> [(key: String, value: String)]? {
    var result: [(key: String, value: String)] = []
    var cursor = raw.startIndex
    let end = raw.endIndex

    while cursor < end {
      skipHorizontalWhitespace(in: raw, cursor: &cursor)
      guard cursor < end else { break }
      guard let pair = parseAttributePair(in: raw, cursor: &cursor) else { return nil }
      result.append(pair)
    }

    return result.isEmpty ? nil : result
  }

  private static func skipHorizontalWhitespace(in raw: Substring, cursor: inout Substring.Index) {
    while cursor < raw.endIndex && (raw[cursor] == " " || raw[cursor] == "\t") {
      cursor = raw.index(after: cursor)
    }
  }

  private static func parseAttributePair(
    in raw: Substring,
    cursor: inout Substring.Index
  ) -> (key: String, value: String)? {
    let keyStart = cursor
    while cursor < raw.endIndex && raw[cursor] != "=" && raw[cursor] != "," {
      cursor = raw.index(after: cursor)
    }
    guard cursor < raw.endIndex, raw[cursor] == "=" else { return nil }
    let key = raw[keyStart..<cursor].trimmingCharacters(in: .whitespaces)
    guard !key.isEmpty else { return nil }

    cursor = raw.index(after: cursor)
    guard cursor < raw.endIndex else { return nil }

    let value: String? =
      raw[cursor] == "\""
      ? parseQuotedAttributeValue(in: raw, cursor: &cursor)
      : parseUnquotedAttributeValue(in: raw, cursor: &cursor)
    guard let value else { return nil }
    return (key: key, value: value)
  }

  private static func parseQuotedAttributeValue(
    in raw: Substring,
    cursor: inout Substring.Index
  ) -> String? {
    cursor = raw.index(after: cursor)
    let valueStart = cursor
    while cursor < raw.endIndex && raw[cursor] != "\"" {
      cursor = raw.index(after: cursor)
    }
    guard cursor < raw.endIndex, raw[cursor] == "\"" else { return nil }
    let value = String(raw[valueStart..<cursor])
    cursor = raw.index(after: cursor)
    skipHorizontalWhitespace(in: raw, cursor: &cursor)
    if cursor < raw.endIndex {
      guard raw[cursor] == "," else { return nil }
      cursor = raw.index(after: cursor)
    }
    return value
  }

  private static func parseUnquotedAttributeValue(
    in raw: Substring,
    cursor: inout Substring.Index
  ) -> String? {
    let valueStart = cursor
    while cursor < raw.endIndex && raw[cursor] != "," {
      if raw[cursor] == "\"" { return nil }
      cursor = raw.index(after: cursor)
    }
    let value = raw[valueStart..<cursor].trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty else { return nil }
    if cursor < raw.endIndex {
      cursor = raw.index(after: cursor)
    }
    return value
  }

  private static func resolveURIString(_ uriString: String, relativeTo baseURL: URL?) -> String? {
    guard let baseURL else { return uriString }
    return URL(string: uriString, relativeTo: baseURL)?.absoluteURL.absoluteString
  }

  private static func resolveQuotedURIAttribute(
    in line: String,
    attributeName: String,
    relativeTo baseURL: URL?
  ) -> String? {
    guard let baseURL else { return line }
    let token = "\(attributeName)=\""
    guard let tokenRange = line.range(of: token) else { return line }

    if tokenRange.lowerBound > line.startIndex {
      let preceding = line[line.index(before: tokenRange.lowerBound)]
      guard preceding == ":" || preceding == "," else { return line }
    }

    let valueStart = tokenRange.upperBound
    guard let closingQuote = line[valueStart...].firstIndex(of: "\"") else { return nil }
    let rawURI = String(line[valueStart..<closingQuote])
    guard let resolvedURI = resolveURIString(rawURI, relativeTo: baseURL) else { return nil }

    var rewritten = line
    rewritten.replaceSubrange(valueStart..<closingQuote, with: resolvedURI)
    return rewritten
  }
}
