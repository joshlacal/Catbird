//
//  ATProtoRecordTreeBuilder.swift
//  Catbird
//
//  Builds interactive `ATProtoRecordTreeNode` trees and canonical sorted pretty JSON
//  from Petrel `ATProtoData` and raw JSON payloads.
//

import Foundation
import Petrel

enum ATProtoRecordTreeBuilder {
  /// Builds top-level interactive tree nodes from an `ATProtoData` record payload.
  static func buildNodes(
    from data: ATProtoData,
    collection: String? = nil,
    postText: String? = nil
  ) -> [ATProtoRecordTreeNode] {
    let resolvedPostText = postText ?? data["text"]?.stringValue
    let extensionKeys = Set(
      ATProtoPostMetadataExtractor.extensionFields(from: data, collection: collection).keys
    )

    if case .object(let dict) = data {
      return sortedKeys(for: dict).compactMap { key in
        guard let value = dict[key] else { return nil }
        let context = NodeContext(
          path: key,
          key: key,
          postText: resolvedPostText,
          isExtensionField: extensionKeys.contains(key)
        )
        return buildNode(value: value, context: context)
      }
    }

    return [
      buildNode(
        value: data,
        context: NodeContext(path: "$", key: "value", postText: resolvedPostText, isExtensionField: false)
      )
    ]
  }

  /// Builds top-level tree nodes directly from raw JSON `Data`.
  static func buildNodes(
    fromJSON data: Data,
    collection: String? = nil,
    postText: String? = nil
  ) throws -> [ATProtoRecordTreeNode] {
    let decoded = try JSONDecoder().decode(ATProtoData.self, from: data)
    return buildNodes(from: decoded, collection: collection, postText: postText)
  }

  /// Filters a list of root tree nodes using `query`.
  static func filter(_ nodes: [ATProtoRecordTreeNode], query: String) -> [ATProtoRecordTreeNode] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nodes }
    return nodes.compactMap { $0.filtered(by: trimmed) }
  }

  /// Produces deterministic, sorted-key pretty JSON from `ATProtoData`.
  static func prettyJSON(from data: ATProtoData) -> String {
    let jsonObject = toJSONObject(data)
    guard JSONSerialization.isValidJSONObject(jsonObject),
      let serialized = try? JSONSerialization.data(
        withJSONObject: jsonObject,
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      ),
      let string = String(data: serialized, encoding: .utf8)
    else {
      if let encoded = try? JSONEncoder().encode(data),
        let fallback = String(data: encoded, encoding: .utf8)
      {
        return fallback
      }
      return "{}"
    }
    return string
  }

  /// Converts `ATProtoData` to a Foundation JSON-compatible object preserving `$link` and `$bytes`.
  static func toJSONObject(_ data: ATProtoData) -> Any {
    switch data {
    case .null:
      return NSNull()
    case .bool(let value):
      return value
    case .integer(let value):
      return value
    case .float(let value):
      return value
    case .string(let value):
      return value
    case .bytes(let bytes):
      return ["$bytes": bytes.data.base64EncodedString()]
    case .link(let link):
      return ["$link": link.cid.string]
    case .array(let items):
      return items.map { toJSONObject($0) }
    case .object(let dict):
      var result: [String: Any] = [:]
      result.reserveCapacity(dict.count)
      for (key, value) in dict {
        result[key] = toJSONObject(value)
      }
      return result
    }
  }

  /// Detects an in-app navigable `at://` URI or `did:plc:`/`did:web:` target inside a scalar string.
  static func detectLinkTarget(in rawString: String) -> ATProtoInspectorLinkTarget? {
    let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    if trimmed.lowercased().hasPrefix("at://"),
      let uri = try? ATProtocolURI(uriString: trimmed)
    {
      return .record(uri: uri, pinnedCID: nil)
    }

    if isNavigableDID(trimmed) {
      return .did(trimmed)
    }

    return nil
  }
}

// MARK: - Private Node Construction

extension ATProtoRecordTreeBuilder {
  private struct NodeContext {
    let path: String
    let key: String
    let postText: String?
    let isExtensionField: Bool

    var baseBadges: [ATProtoNodeBadge] {
      isExtensionField ? [.extensionField] : []
    }
  }

  private static func buildNode(value: ATProtoData, context: NodeContext) -> ATProtoRecordTreeNode {
    switch value {
    case .array(let elements):
      return buildArrayNode(elements: elements, context: context)
    case .object(let dict):
      return buildObjectNode(dict: dict, context: context)
    default:
      return buildScalarNode(value: value, context: context)
    }
  }

  private static func buildScalarNode(value: ATProtoData, context: NodeContext) -> ATProtoRecordTreeNode {
    var badges = context.baseBadges
    var linkTarget: ATProtoInspectorLinkTarget?
    let kind: ATProtoRecordValueKind
    let copyable: String

    switch value {
    case .null:
      kind = .null
      copyable = "null"
    case .bool(let flag):
      kind = .bool(flag)
      copyable = flag ? "true" : "false"
    case .integer(let number):
      kind = .integer(number)
      copyable = String(number)
    case .float(let number):
      kind = .float(number)
      copyable = String(number)
    case .string(let text):
      kind = .string(text)
      linkTarget = detectLinkTarget(in: text)
      copyable = text
    case .link(let link):
      badges.append(.cidLink(link.cid.string))
      kind = .link(link.cid.string)
      copyable = link.cid.string
    case .bytes(let bytes):
      let encoded = bytes.data.base64EncodedString()
      let preview = encoded.count > 24 ? "\(encoded.prefix(24))…" : encoded
      badges.append(.bytes(count: bytes.data.count))
      kind = .bytes(count: bytes.data.count, base64Preview: preview)
      copyable = encoded
    case .array, .object:
      kind = .null
      copyable = ""
    }

    return ATProtoRecordTreeNode(
      id: context.path,
      key: context.key,
      valueKind: kind,
      badges: badges,
      linkTarget: linkTarget,
      isExtensionField: context.isExtensionField,
      children: [],
      copyableValue: copyable
    )
  }

  private static func buildArrayNode(elements: [ATProtoData], context: NodeContext) -> ATProtoRecordTreeNode {
    let children = elements.enumerated().map { index, element in
      let childContext = NodeContext(
        path: "\(context.path)[\(index)]",
        key: "[\(index)]",
        postText: context.postText,
        isExtensionField: false
      )
      return buildNode(value: element, context: childContext)
    }
    return ATProtoRecordTreeNode(
      id: context.path,
      key: context.key,
      valueKind: .array(count: elements.count),
      badges: context.baseBadges,
      linkTarget: nil,
      isExtensionField: context.isExtensionField,
      children: children,
      copyableValue: nil
    )
  }

  private static func buildObjectNode(dict: [String: ATProtoData], context: NodeContext) -> ATProtoRecordTreeNode {
    var badges = context.baseBadges
    var linkTarget: ATProtoInspectorLinkTarget?

    if let strongRefBadge = detectStrongRef(in: dict) {
      badges.append(strongRefBadge.badge)
      linkTarget = strongRefBadge.link
    } else if let blobBadge = detectBlob(in: dict) {
      badges.append(blobBadge)
    } else if let facetBadge = detectByteSliceFacet(in: dict, postText: context.postText) {
      badges.append(facetBadge)
    } else if let typeTag = dict["$type"]?.stringValue {
      badges.append(.lexiconType(typeTag))
    }

    let nestedText = dict["text"]?.stringValue ?? context.postText
    let children = sortedKeys(for: dict).compactMap { childKey -> ATProtoRecordTreeNode? in
      guard let childValue = dict[childKey] else { return nil }
      let childContext = NodeContext(
        path: "\(context.path).\(childKey)",
        key: childKey,
        postText: nestedText,
        isExtensionField: false
      )
      return buildNode(value: childValue, context: childContext)
    }

    return ATProtoRecordTreeNode(
      id: context.path,
      key: context.key,
      valueKind: .object(count: dict.count),
      badges: badges,
      linkTarget: linkTarget,
      isExtensionField: context.isExtensionField,
      children: children,
      copyableValue: nil
    )
  }

  private static func detectStrongRef(
    in dict: [String: ATProtoData]
  ) -> (badge: ATProtoNodeBadge, link: ATProtoInspectorLinkTarget)? {
    guard let uriString = dict["uri"]?.stringValue,
      let cidString = dict["cid"]?.stringValue,
      !cidString.isEmpty,
      uriString.lowercased().hasPrefix("at://"),
      let uri = try? ATProtocolURI(uriString: uriString)
    else {
      return nil
    }
    return (
      badge: .strongRef(uri: uri.uriString(), cid: cidString),
      link: .record(uri: uri, pinnedCID: cidString)
    )
  }

  private static func detectBlob(in dict: [String: ATProtoData]) -> ATProtoNodeBadge? {
    let isDeclaredBlob = dict["$type"]?.stringValue == "blob"
    let mimeType = dict["mimeType"]?.stringValue
    guard isDeclaredBlob || (mimeType != nil && dict["ref"] != nil) else {
      return nil
    }
    let resolvedMime = mimeType ?? "application/octet-stream"
    let size = dict["size"]?.intValue
    let refCID = dict["ref"]?.linkValue?.cid.string ?? dict["ref"]?["$link"]?.stringValue
    return .blob(mimeType: resolvedMime, size: size, refCID: refCID)
  }

  private static func detectByteSliceFacet(
    in dict: [String: ATProtoData],
    postText: String?
  ) -> ATProtoNodeBadge? {
    guard let index = dict["index"]?.objectValue,
      let byteStart = index["byteStart"]?.intValue,
      let byteEnd = index["byteEnd"]?.intValue
    else {
      return nil
    }
    let featureTypes: [String] =
      dict["features"]?.arrayValue?.compactMap { feature in
        feature["$type"]?.stringValue
      } ?? []
    let highlight = ATProtoByteSliceHighlighter.highlight(
      text: postText ?? "",
      byteStart: byteStart,
      byteEnd: byteEnd
    )
    return .byteSliceFacet(highlight: highlight, featureTypes: featureTypes)
  }

  private static func isNavigableDID(_ candidate: String) -> Bool {
    guard candidate.hasPrefix("did:plc:") || candidate.hasPrefix("did:web:") else {
      return false
    }
    guard !candidate.contains(where: \.isWhitespace), !candidate.contains("/") else {
      return false
    }
    return (try? DID(didString: candidate)) != nil
  }

  private static func sortedKeys(for dict: [String: ATProtoData]) -> [String] {
    dict.keys.sorted { lhs, rhs in
      if lhs == "$type" { return true }
      if rhs == "$type" { return false }
      return lhs < rhs
    }
  }
}
