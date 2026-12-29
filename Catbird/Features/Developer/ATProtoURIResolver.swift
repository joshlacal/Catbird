//
//  ATProtoURIResolver.swift
//  Catbird
//
//  Parses and resolves `at://...`, `did:plc:...`, and `did:web:...` identifiers
//  from Search paste/submit or URL deep-linking directly to native Catbird routes
//  or `ATProtoRecordInspectorSheet` via Petrel.
//

import Foundation
import OSLog
import Petrel
import SwiftUI

// MARK: - Parsed Input & Resolved Routes

/// Structured representation of a recognized ATProto URI or DID input string.
enum ParsedATProtoInput: Equatable, Hashable, Sendable {
  case atURI(ATProtocolURI)
  case did(String)

  var rawDisplayString: String {
    switch self {
    case .atURI(let uri):
      return uri.uriString()
    case .did(let did):
      return did
    }
  }

  var suggestionTitle: String {
    switch self {
    case .did:
      return String(localized: "Open DID Profile", comment: "Search suggestion title for a pasted DID.")
    case .atURI(let uri):
      switch uri.collection {
      case AppBskyFeedPost.typeIdentifier:
        return String(localized: "Open Post Thread", comment: "Search suggestion title for a pasted post AT-URI.")
      case AppBskyActorProfile.typeIdentifier, nil:
        return String(localized: "Open Profile", comment: "Search suggestion title for a pasted profile AT-URI.")
      case AppBskyFeedGenerator.typeIdentifier:
        return String(localized: "Open Feed Generator", comment: "Search suggestion title for a pasted feed AT-URI.")
      case AppBskyGraphList.typeIdentifier:
        return String(localized: "Open List", comment: "Search suggestion title for a pasted list AT-URI.")
      case AppBskyGraphStarterpack.typeIdentifier:
        return String(
          localized: "Open Starter Pack",
          comment: "Search suggestion title for a pasted starter pack AT-URI."
        )
      default:
        return String(
          localized: "Inspect ATProto Record",
          comment: "Search suggestion title for a pasted non-Bluesky AT-URI."
        )
      }
    }
  }

  var suggestionSymbol: String {
    switch self {
    case .did:
      return "person.text.rectangle"
    case .atURI(let uri):
      switch uri.collection {
      case AppBskyFeedPost.typeIdentifier:
        return "bubble.left.and.text.bubble.right"
      case AppBskyActorProfile.typeIdentifier, nil:
        return "person.crop.circle"
      case AppBskyFeedGenerator.typeIdentifier:
        return "list.bullet.rectangle"
      case AppBskyGraphList.typeIdentifier:
        return "list.bullet"
      case AppBskyGraphStarterpack.typeIdentifier:
        return "person.3"
      default:
        return "curlybraces"
      }
    }
  }
}

/// Destination returned by `ATProtoURIResolver` for native in-app routing.
enum ATProtoResolvedRoute: Equatable, Sendable {
  case navigation(NavigationDestination)
  case recordInspector(ATProtoInspectorTarget)
}

// MARK: - ATProtoURIResolver

enum ATProtoURIResolver {
  private static let logger = Logger(subsystem: "blue.catbird", category: "ATProtoURIResolver")

  /// Detects whether `rawInput` is a valid `at://...`, `did:plc:...`, or `did:web:...` identifier.
  /// Rejects ordinary search text and operator queries (e.g., `from:handle`).
  static func parse(_ rawInput: String) -> ParsedATProtoInput? {
    let cleaned = sanitize(rawInput)
    guard !cleaned.isEmpty, !cleaned.contains(where: \.isWhitespace) else {
      return nil
    }

    if cleaned.lowercased().hasPrefix("at://") {
      let normalizedScheme = "at://" + cleaned.dropFirst(5)
      guard let uri = try? ATProtocolURI(uriString: normalizedScheme) else {
        return nil
      }
      return .atURI(uri)
    }

    if cleaned.hasPrefix("did:plc:") || cleaned.hasPrefix("did:web:") {
      guard !cleaned.contains("/"),
        let did = try? DID(didString: cleaned)
      else {
        return nil
      }
      return .did(did.didString())
    }

    return nil
  }

  /// Synchronously maps a parsed ATProto input (already holding a DID or handle authority)
  /// to its native Catbird `NavigationDestination` or `ATProtoRecordInspectorSheet` target.
  static func route(for parsed: ParsedATProtoInput, resolvedDID: String? = nil) -> ATProtoResolvedRoute {
    switch parsed {
    case .did(let did):
      return .navigation(.profile(resolvedDID ?? did))
    case .atURI(let uri):
      let canonicalURI = canonicalize(uri, resolvedDID: resolvedDID)
      return routeForATURI(canonicalURI)
    }
  }

  private static func routeForATURI(_ canonicalURI: ATProtocolURI) -> ATProtoResolvedRoute {
    let authority = canonicalURI.authority
    guard let collection = canonicalURI.collection, !collection.isEmpty else {
      return .navigation(.profile(authority))
    }

    let hasRKey = !(canonicalURI.recordKey?.isEmpty ?? true)
    if let nativeRoute = nativeDestination(
      forCollection: collection,
      uri: canonicalURI,
      authority: authority,
      hasRKey: hasRKey
    ) {
      return .navigation(nativeRoute)
    }

    if hasRKey {
      return .recordInspector(.record(uri: canonicalURI))
    }
    return authority.hasPrefix("did:")
      ? .recordInspector(.didDocument(did: authority))
      : .recordInspector(.handle(authority))
  }

  private static func nativeDestination(
    forCollection collection: String,
    uri: ATProtocolURI,
    authority: String,
    hasRKey: Bool
  ) -> NavigationDestination? {
    if collection == AppBskyActorProfile.typeIdentifier {
      return .profile(authority)
    }
    guard hasRKey else { return nil }
    switch collection {
    case AppBskyFeedPost.typeIdentifier:
      return .post(uri)
    case AppBskyFeedGenerator.typeIdentifier:
      return .feed(uri)
    case AppBskyGraphList.typeIdentifier:
      return .list(uri)
    case AppBskyGraphStarterpack.typeIdentifier:
      return .starterPack(uri)
    default:
      return nil
    }
  }

  /// Resolves `rawInput` (resolving handle authorities to DIDs via `handleResolver`) into a route.
  static func resolve(
    _ rawInput: String,
    handleResolver: (@Sendable (String) async -> String?)? = nil
  ) async -> ATProtoResolvedRoute? {
    guard let parsed = parse(rawInput) else { return nil }

    switch parsed {
    case .did:
      return route(for: parsed)

    case .atURI(let uri):
      if uri.authority.hasPrefix("did:") {
        return route(for: parsed)
      }
      let resolvedDID = await handleResolver?(uri.authority)
      return route(for: parsed, resolvedDID: resolvedDID)
    }
  }

  /// Resolves `rawInput` through Petrel (`ATProtoClient` / `IdentityResolver`).
  static func resolve(
    _ rawInput: String,
    client: ATProtoClient?
  ) async -> ATProtoResolvedRoute? {
    await resolve(rawInput) { handleString in
      await resolveHandleToDID(handleString, client: client)
    }
  }

  /// Resolves and routes `rawInput` inside the active scene, returning `true` if handled.
  @MainActor
  @discardableResult
  static func open(
    _ rawInput: String,
    appState: AppState,
    sceneContext: SceneNavigationContext,
    tabIndex: Int? = nil
  ) async -> Bool {
    guard let resolved = await resolve(rawInput, client: appState.atProtoClient) else {
      return false
    }
    switch resolved {
    case .navigation(let destination):
      sceneContext.navigationManager.navigate(to: destination, in: tabIndex)
    case .recordInspector(let target):
      sceneContext.presentRecordInspector(target)
    }
    return true
  }

  /// Synchronously detects whether `rawInput` is a recognized ATProto URI/DID and starts
  /// async in-app resolution if so. Returns `true` when claimed by the resolver.
  @MainActor
  static func tryOpen(
    _ rawInput: String,
    appState: AppState,
    sceneContext: SceneNavigationContext,
    tabIndex: Int? = nil
  ) -> Bool {
    guard parse(rawInput) != nil else { return false }
    Task { @MainActor in
      await open(
        rawInput,
        appState: appState,
        sceneContext: sceneContext,
        tabIndex: tabIndex
      )
    }
    return true
  }

  // MARK: - Helpers

  private static func sanitize(_ raw: String) -> String {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("<"), trimmed.hasSuffix(">"), trimmed.count > 2 {
      trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
      || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")),
      trimmed.count > 2
    {
      trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return trimmed
  }

  private static func canonicalize(_ uri: ATProtocolURI, resolvedDID: String?) -> ATProtocolURI {
    guard let resolvedDID,
      !resolvedDID.isEmpty,
      resolvedDID != uri.authority
    else {
      return uri
    }
    var rebuilt = "at://\(resolvedDID)"
    if let collection = uri.collection, !collection.isEmpty {
      rebuilt += "/\(collection)"
      if let rkey = uri.recordKey, !rkey.isEmpty {
        rebuilt += "/\(rkey)"
      }
    }
    return (try? ATProtocolURI(uriString: rebuilt)) ?? uri
  }

  private static func resolveHandleToDID(_ handleString: String, client: ATProtoClient?) async -> String? {
    guard let handle = try? Handle(handleString: handleString) else {
      return nil
    }
    if let client {
      let params = ComAtprotoIdentityResolveHandle.Parameters(handle: handle)
      if let (_, output) = try? await client.com.atproto.identity.resolveHandle(input: params),
        let did = output?.did
      {
        return did.didString()
      }
    }
    let resolver = IdentityResolver()
    if let did = try? await resolver.resolveHandle(handle) {
      return did.didString()
    }
    logger.debug("Could not resolve handle \(handleString, privacy: .private) to DID")
    return nil
  }
}

// MARK: - Search Suggestion Row for Pasted ATProto Identifiers

/// Action row surfaced in Search suggestions whenever the user pastes or types
/// a valid `at://` URI or `did:plc:` / `did:web:` identifier.
struct ATProtoURISuggestionRow: View {
  let parsed: ParsedATProtoInput
  let onActivate: @MainActor () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button {
      PlatformHaptics.selection()
      onActivate()
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: parsed.suggestionSymbol)
          .appFont(AppTextRole.body.weight(.semibold))
          .foregroundStyle(theme.accentChrome)
          .frame(width: Space.xl)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(parsed.suggestionTitle)
            .appFont(AppTextRole.body.weight(.medium))
            .foregroundStyle(theme.accentText)
            .lineLimit(1)
          Text(verbatim: parsed.rawDisplayString)
            .appFont(AppTextRole.caption.monospaced())
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
            .truncationMode(.middle)
        }

        Spacer(minLength: Space.sm)

        Image(systemName: "arrow.forward.circle")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("search.suggestion.atprotoURI")
  }
}
