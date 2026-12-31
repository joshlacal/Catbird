//
//  FeedTypes.swift
//  Catbird
//
//  Created by Josh LaCalamito on 1/31/25.
//

import CatbirdShared
import Foundation
import Petrel

/// Types of feeds that can be displayed
enum FetchType: Hashable, Sendable, CustomStringConvertible {

  /// Home timeline feed with chronological posts
  case timeline

  /// Custom feed from a feed generator
  case feed(ATProtocolURI)

  /// Feed from a list (curated, moderation, etc.)
  case list(ATProtocolURI)

  /// Posts from a specific author
  case author(String)

  /// Posts liked by a specific author
  case likes(String)

  /// A scoped trend can keep its URI after its eligible posts and page offsets change.
  var isClusterTrend: Bool {
    guard case .feed(let uri) = self else { return false }
    return ClusterTrendItem.isClusterTrendFeedURI(uri)
  }

  /// Unique identifier for this fetch type (used for comparisons)
  var identifier: String {
    switch self {
    case .timeline:
      return "timeline"
    case .list(let uri):
      return "list:\(uri.uriString())"
    case .feed(let uri):
      return "feed:\(uri.uriString())"
    case .author(let did):
      return "author:\(did)"
    case .likes(let did):
      return "likes:\(did)"
    }
  }

  var description: String {
    switch self {
    case .timeline:
      return "Timeline"
    case .list(let uri):
      return "List Feed (\(uri.uriString()))"
    case .feed(let uri):
      return "Custom Feed (\(uri.uriString()))"
    case .author(let did):
      return "Author Feed (\(did))"
    case .likes(let did):
      return "Likes Feed (\(did))"
    }
  }

  /// Human-readable display name for this feed type.
  /// For custom feeds and lists, prefers cached generator names (if available) via shared defaults to avoid network calls.
  var displayName: String {
    switch self {
    case .timeline:
      return String(localized: "Timeline", comment: "Display name for the home chronological timeline feed")
    case .list(let uri):
      // Try cached mapping first
      if let cachedName = FetchType.lookupCachedGeneratorName(for: uri) {
        return cachedName
      }
      // Never surface the record key; it's an opaque identifier
      return String(localized: "List", comment: "Fallback display name for a user list feed")
    case .feed(let uri):
      if let cachedName = FetchType.lookupCachedGeneratorName(for: uri) {
        return cachedName
      }
      return String(localized: "Feed", comment: "Fallback display name for a custom feed")
    case .author(let did):
      // Display handle if available, otherwise DID
      return String(
        localized: "Posts by \(did)",
        comment: "Author feed fallback title — variable is the author's handle or DID"
      )
    case .likes(let did):
      return String(
        localized: "Likes by \(did)",
        comment: "Author likes feed fallback title — variable is the author's handle or DID"
      )
    }
  }

  /// Returns true if this feed type should preserve scroll position during updates
  /// Chronological feeds benefit most from scroll preservation to maintain reading position
  var shouldPreserveScrollPosition: Bool {
    switch self {
    case .timeline:
      // Timeline is chronological and should preserve scroll position
      return true
    case .author:
      // Author feeds are chronological (reverse chronological order)
      return true
    case .feed, .list, .likes:
      // Custom feeds and lists may have non-chronological ordering
      // Still preserve scroll to maintain user position during refresh
      return true
    }
  }

  /// Bluesky explicitly supports startCursor/since on these two feeds. Custom
  /// generators can reorder their results, even if one page looks chronological.
  var supportsReadingPosition: Bool {
    switch self {
    case .timeline, .list: true
    case .feed, .author, .likes: false
    }
  }

  /// Returns true if this feed type displays content in chronological order
  var isChronological: Bool {
    switch self {
    case .timeline, .author:
      return true
    case .feed, .list, .likes:
      // Custom feeds may have algorithmic ordering
      return false
    }
  }

  /// Whether `app.bsky.actor.defs#feedViewPref.hideRepliesByUnfollowed` applies to this feed.
  /// Scoped to Following and list feeds so custom feeds (Discover, topic generators)
  /// and author/likes feeds never hide replies between accounts the viewer does not follow.
  /// Per-account "Hide from timeline" and "Slow down" apply to Following, custom feeds and lists,
  /// never to a profile's own posts or likes.
  var appliesTimelineAuthorChoices: Bool {
    switch self {
    case .timeline, .feed, .list:
      return true
    case .author, .likes:
      return false
    }
  }

  var appliesUnfollowedReplyFilter: Bool {
    switch self {
    case .timeline, .list:
      return true
    case .feed, .author, .likes:
      return false
    }
  }
}

// Extend Equatable for FetchType
extension FetchType: Equatable {
  static func == (lhs: FetchType, rhs: FetchType) -> Bool {
    return lhs.identifier == rhs.identifier
  }
}

// MARK: - Cached Name Lookup (no network)
extension FetchType {
  /// Attempts to resolve a display name for a feed/list using cached generator mapping in shared defaults.
  /// The mapping is maintained elsewhere (e.g., FeedsStartPageViewModel, FeedWidgetDataProvider).
  static func lookupCachedGeneratorName(for uri: ATProtocolURI) -> String? {
    let uriString = uri.uriString()
    // Try shared app group defaults where generators are stored
    guard let defaults = UserDefaults(suiteName: AppGroupConstants.suiteName),
      let data = defaults.data(forKey: "feedGenerators")
    else {
      return nil
    }
    if let mapping = try? JSONDecoder().decode([String: String].self, from: data) {
      return mapping[uriString]
    }
    return nil
  }
}
