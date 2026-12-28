//
//  ATProtoRecordTree.swift
//  Catbird
//
//  Pure, unit-testable models for ATProto structured record inspection:
//  UTF-8 byteSlice facet highlighter, `via`/extension-field extractor,
//  typed badges, and tree node definitions.
//

import Foundation
import Petrel

// MARK: - UTF-8 ByteSlice Facet Highlighting

/// Visual highlight slice of a UTF-8 byte range (`byteStart..<byteEnd`) against a post's text.
struct ATProtoByteSliceHighlight: Equatable, Hashable, Sendable {
  let byteStart: Int
  let byteEnd: Int
  let totalUTF8Bytes: Int
  let before: String
  let slice: String
  let after: String
  let isValidRange: Bool
}

enum ATProtoByteSliceHighlighter {
  /// Extracts the exact substring addressed by UTF-8 byte offsets `[byteStart, byteEnd)`
  /// from `text`, safely handling multi-byte UTF-8 scalars (emojis, ZWJ sequences, CJK).
  static func highlight(text: String, byteStart: Int, byteEnd: Int) -> ATProtoByteSliceHighlight {
    let utf8 = text.utf8
    let totalBytes = utf8.count
    guard byteStart >= 0, byteEnd >= byteStart, byteEnd <= totalBytes else {
      return ATProtoByteSliceHighlight(
        byteStart: byteStart,
        byteEnd: byteEnd,
        totalUTF8Bytes: totalBytes,
        before: text,
        slice: "",
        after: "",
        isValidRange: false
      )
    }

    let startUTF8 = utf8.index(utf8.startIndex, offsetBy: byteStart)
    let endUTF8 = utf8.index(utf8.startIndex, offsetBy: byteEnd)

    let beforeBytes = Array(utf8[utf8.startIndex..<startUTF8])
    let sliceBytes = Array(utf8[startUTF8..<endUTF8])
    let afterBytes = Array(utf8[endUTF8..<utf8.endIndex])

    let beforeString = String(bytes: beforeBytes, encoding: .utf8) ?? ""
    let sliceString = String(bytes: sliceBytes, encoding: .utf8) ?? ""
    let afterString = String(bytes: afterBytes, encoding: .utf8) ?? ""

    let isAligned =
      String.Index(startUTF8, within: text) != nil
      && String.Index(endUTF8, within: text) != nil

    return ATProtoByteSliceHighlight(
      byteStart: byteStart,
      byteEnd: byteEnd,
      totalUTF8Bytes: totalBytes,
      before: beforeString,
      slice: sliceString,
      after: afterString,
      isValidRange: isAligned
    )
  }
}

// MARK: - Post `via` & Extension Field Extraction

/// Extracts non-standard / extension metadata (such as client `via` tags) from
/// Petrel `AppBskyFeedPost`, `ATProtocolUnknown`, `ATProtoData`, or raw JSON payloads.
enum ATProtoPostMetadataExtractor {
  /// Standard fields declared by `app.bsky.feed.post`.
  static let knownFeedPostFields: Set<String> = [
    "$type",
    "text",
    "entities",
    "facets",
    "reply",
    "embed",
    "langs",
    "labels",
    "tags",
    "topic",
    "createdAt"
  ]

  /// Returns the trimmed non-empty `via` client tag if present on `post`.
  static func extractVia(from post: AppBskyFeedPost) -> String? {
    normalizedVia(from: post.extraFields["via"])
  }

  /// Returns the trimmed non-empty `via` client tag from an `ATProtocolUnknown` record.
  static func extractVia(from record: ATProtocolUnknown) -> String? {
    if let feedPost = record.decoded(AppBskyFeedPost.self) {
      return extractVia(from: feedPost)
    }
    if let data = try? record.toData() {
      return extractVia(from: data)
    }
    return nil
  }

  /// Returns the trimmed non-empty `via` client tag from untyped `ATProtoData`.
  static func extractVia(from data: ATProtoData) -> String? {
    normalizedVia(from: data["via"])
  }

  /// Returns the trimmed non-empty `via` client tag from raw JSON `Data`.
  static func extractVia(fromJSON data: Data) -> String? {
    guard let decoded = try? JSONDecoder().decode(ATProtoData.self, from: data) else {
      return nil
    }
    return extractVia(from: decoded)
  }

  /// Returns all undeclared top-level extension fields on an `app.bsky.feed.post` payload.
  static func extensionFields(from data: ATProtoData, collection: String? = nil) -> [String: ATProtoData] {
    guard case .object(let dict) = data else { return [:] }
    let recordType = dict["$type"]?.stringValue ?? collection
    guard recordType == AppBskyFeedPost.typeIdentifier else { return [:] }
    var extras: [String: ATProtoData] = [:]
    for (key, value) in dict where !knownFeedPostFields.contains(key) {
      extras[key] = value
    }
    return extras
  }

  /// Returns all undeclared top-level extension fields from raw JSON `Data`.
  static func extensionFields(fromJSON data: Data, collection: String? = nil) -> [String: ATProtoData] {
    guard let decoded = try? JSONDecoder().decode(ATProtoData.self, from: data) else {
      return [:]
    }
    return extensionFields(from: decoded, collection: collection)
  }

  private static func normalizedVia(from value: ATProtoData?) -> String? {
    guard let raw = value?.stringValue else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let singleLine =
      trimmed
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
    return String(singleLine.prefix(64))
  }
}

// MARK: - Record Tree Models

/// Tappable in-app graph target discovered inside a record or DID document tree.
enum ATProtoInspectorLinkTarget: Equatable, Hashable, Sendable {
  case record(uri: ATProtocolURI, pinnedCID: String? = nil)
  case did(String)

  var inspectorTarget: ATProtoInspectorTarget {
    switch self {
    case .record(let uri, let pinnedCID):
      if uri.collection == nil {
        if uri.authority.hasPrefix("did:") {
          return .didDocument(did: uri.authority)
        }
        return .handle(uri.authority)
      }
      return .record(uri: uri, pinnedCID: pinnedCID)
    case .did(let did):
      return .didDocument(did: did)
    }
  }

  var label: String {
    switch self {
    case .record(let uri, _):
      return uri.uriString()
    case .did(let did):
      return did
    }
  }
}

/// Typed semantic badge attached to structured ATProto tree nodes.
enum ATProtoNodeBadge: Equatable, Hashable, Sendable {
  case strongRef(uri: String, cid: String)
  case blob(mimeType: String, size: Int?, refCID: String?)
  case byteSliceFacet(highlight: ATProtoByteSliceHighlight, featureTypes: [String])
  case cidLink(String)
  case bytes(count: Int)
  case lexiconType(String)
  case extensionField

  var shortTitle: String {
    switch self {
    case .strongRef:
      return "strongRef"
    case .blob(let mimeType, _, _):
      return "blob · \(mimeType)"
    case .byteSliceFacet(let highlight, _):
      return "byteSlice [\(highlight.byteStart)..\(highlight.byteEnd)]"
    case .cidLink:
      return "$link"
    case .bytes(let count):
      return "$bytes (\(count)B)"
    case .lexiconType(let typeName):
      return typeName
    case .extensionField:
      return "extension"
    }
  }
}

enum ATProtoRecordValueKind: Equatable, Hashable, Sendable {
  case null
  case bool(Bool)
  case integer(Int)
  case float(Double)
  case string(String)
  case link(String)
  case bytes(count: Int, base64Preview: String)
  case array(count: Int)
  case object(count: Int)

  var isContainer: Bool {
    switch self {
    case .array, .object:
      return true
    default:
      return false
    }
  }

  var scalarDisplayText: String {
    switch self {
    case .null:
      return "null"
    case .bool(let value):
      return value ? "true" : "false"
    case .integer(let value):
      return String(value)
    case .float(let value):
      return String(value)
    case .string(let value):
      return value
    case .link(let cid):
      return cid
    case .bytes(let count, let preview):
      return "\(count) bytes (\(preview))"
    case .array(let count):
      return count == 1 ? "1 item" : "\(count) items"
    case .object(let count):
      return count == 1 ? "1 field" : "\(count) fields"
    }
  }
}

/// One node in the interactive ATProto structured lexicon tree.
struct ATProtoRecordTreeNode: Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let key: String
  let valueKind: ATProtoRecordValueKind
  let badges: [ATProtoNodeBadge]
  let linkTarget: ATProtoInspectorLinkTarget?
  let isExtensionField: Bool
  let children: [ATProtoRecordTreeNode]
  let copyableValue: String?

  var isExpandable: Bool {
    !children.isEmpty
  }

  /// Returns a filtered copy keeping nodes that match `query` or have matching descendants.
  func filtered(by query: String) -> ATProtoRecordTreeNode? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return self }

    let lowered = trimmed.lowercased()
    let matchesSelf =
      key.lowercased().contains(lowered)
      || valueKind.scalarDisplayText.lowercased().contains(lowered)
      || badges.contains(where: { $0.shortTitle.lowercased().contains(lowered) })
      || (linkTarget?.label.lowercased().contains(lowered) ?? false)

    let matchingChildren = children.compactMap { $0.filtered(by: trimmed) }

    if matchesSelf {
      return ATProtoRecordTreeNode(
        id: id,
        key: key,
        valueKind: valueKind,
        badges: badges,
        linkTarget: linkTarget,
        isExtensionField: isExtensionField,
        children: matchingChildren.isEmpty ? children : matchingChildren,
        copyableValue: copyableValue
      )
    }

    guard !matchingChildren.isEmpty else { return nil }
    return ATProtoRecordTreeNode(
      id: id,
      key: key,
      valueKind: valueKind,
      badges: badges,
      linkTarget: linkTarget,
      isExtensionField: isExtensionField,
      children: matchingChildren,
      copyableValue: copyableValue
    )
  }
}
