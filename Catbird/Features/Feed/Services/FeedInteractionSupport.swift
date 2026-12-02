//
//  FeedInteractionSupport.swift
//  Catbird
//
//  Decides which feeds accept interaction feedback ("Show More/Less Like This",
//  seen/like/repost/reply/quote events) and where that feedback is sent.
//

import Foundation
import Petrel
import SwiftUI

/// The custom feed a piece of interaction feedback belongs to, and the feed
/// generator service that receives it.
struct FeedInteractionTarget: Hashable, Sendable {
  let feedURI: String
  let generatorDID: String
}

/// What a feed generator declares about interaction feedback, as of `fetchedAt`.
struct FeedGeneratorInteractionInfo: Equatable, Sendable {
  let feedURI: String
  let generatorDID: String?
  let acceptsInteractions: Bool
  let fetchedAt: Date
}

enum FeedInteractionPolicy {
  /// Bluesky's own feeds take feedback without declaring `acceptsInteractions`
  /// (Discover and Video, production and staging), matching the official app.
  static let feedbackFeedURIs: Set<String> = [
    "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot",
    "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/thevids",
    "at://did:plc:yofh3kx63drvfljkibw5zuxo/app.bsky.feed.generator/whats-hot",
    "at://did:plc:yofh3kx63drvfljkibw5zuxo/app.bsky.feed.generator/thevids"
  ]

  /// The feedback target for a feed, or nil when the feed does not accept feedback.
  /// Only custom feeds whose generator info is known qualify; timelines, lists,
  /// author feeds and feeds still loading their generator info never do.
  static func target(
    for fetchType: FetchType,
    info: FeedGeneratorInteractionInfo?
  ) -> FeedInteractionTarget? {
    guard case .feed(let uri) = fetchType, let info else { return nil }
    let feedURI = uri.uriString()
    guard info.feedURI == feedURI,
          let generatorDID = info.generatorDID, !generatorDID.isEmpty,
          feedbackFeedURIs.contains(feedURI) || info.acceptsInteractions
    else { return nil }
    return FeedInteractionTarget(feedURI: feedURI, generatorDID: generatorDID)
  }
}

/// Lightweight feed title/description known before `getFeedGenerator` resolves
/// (e.g., from a trending topic card), so `FeedScreen` paints immediately without
/// a fallback "Feed" title or spinner flash.
struct FeedGeneratorPlaceholder: Sendable, Equatable {
  let displayName: String
  let description: String?
}

/// Recently fetched feed generator metadata and interaction info, so revisiting or
/// opening a prefetched feed knows its title, description, like state, and feedback
/// capability immediately without waiting for the network.
@MainActor
final class FeedGeneratorInfoCache {
  static let timeToLive: TimeInterval = 60 * 60

  private struct Entry {
    let info: FeedGeneratorInteractionInfo
    var generator: AppBskyFeedDefs.GeneratorView
  }

  private struct CachedPlaceholder {
    let placeholder: FeedGeneratorPlaceholder
    let seededAt: Date
  }

  private var entries: [String: Entry] = [:]
  private var placeholders: [String: CachedPlaceholder] = [:]
  private let now: () -> Date

  init(now: @escaping () -> Date = Date.init) {
    self.now = now
  }

  /// Fresh info for a feed URI, or nil when it is unknown or older than the TTL.
  func info(for feedURI: String) -> FeedGeneratorInteractionInfo? {
    guard let entry = entries[feedURI] else { return nil }
    guard now().timeIntervalSince(entry.info.fetchedAt) < Self.timeToLive else {
      entries[feedURI] = nil
      return nil
    }
    return entry.info
  }

  /// Fresh full generator view for a feed URI, or nil when unknown or older than the TTL.
  func generator(for feedURI: String) -> AppBskyFeedDefs.GeneratorView? {
    guard let entry = entries[feedURI] else { return nil }
    guard now().timeIntervalSince(entry.info.fetchedAt) < Self.timeToLive else {
      entries[feedURI] = nil
      return nil
    }
    return entry.generator
  }

  /// Records a generator view under the feed URI it was requested with.
  @discardableResult
  func store(
    _ view: AppBskyFeedDefs.GeneratorView,
    forFeedURI feedURI: String? = nil
  ) -> FeedGeneratorInteractionInfo {
    let key = feedURI ?? view.uri.uriString()
    let info = FeedGeneratorInteractionInfo(
      feedURI: key,
      generatorDID: view.did.didString(),
      acceptsInteractions: view.acceptsInteractions ?? false,
      fetchedAt: now()
    )
    entries[key] = Entry(info: info, generator: view)
    placeholders[key] = nil
    return info
  }

  func store(_ views: [AppBskyFeedDefs.GeneratorView]) {
    for view in views {
      store(view)
    }
  }

  /// Seeds a lightweight display name and optional description for a feed URI before its
  /// full `GeneratorView` arrives. Never overwrites a fresh full `GeneratorView`, and never
  /// clobbers an existing non-empty placeholder description with nil or whitespace.
  func seedPlaceholder(_ placeholder: FeedGeneratorPlaceholder, forFeedURI feedURI: String) {
    let trimmedName = placeholder.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else { return }
    guard generator(for: feedURI) == nil else { return }

    let incomingDescription: String? = {
      guard let raw = placeholder.description?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
      else { return nil }
      return raw
    }()

    let existingDescription = self.placeholder(for: feedURI)?.description
    let mergedDescription = incomingDescription ?? existingDescription

    placeholders[feedURI] = CachedPlaceholder(
      placeholder: FeedGeneratorPlaceholder(
        displayName: trimmedName,
        description: mergedDescription
      ),
      seededAt: now()
    )
  }

  /// Fresh lightweight placeholder for a feed URI, or nil when absent or expired.
  func placeholder(for feedURI: String) -> FeedGeneratorPlaceholder? {
    guard let entry = placeholders[feedURI] else { return nil }
    guard now().timeIntervalSince(entry.seededAt) < Self.timeToLive else {
      placeholders[feedURI] = nil
      return nil
    }
    return entry.placeholder
  }

  /// Reconstructs a cached `GeneratorView` with updated viewer like state and like count
  /// so subsequent opens reflect local like/unlike actions immediately.
  func updateLikeState(forFeedURI feedURI: String, likeURI: ATProtocolURI?, likeCount: Int?) {
    guard var entry = entries[feedURI] else { return }
    guard now().timeIntervalSince(entry.info.fetchedAt) < Self.timeToLive else {
      entries[feedURI] = nil
      return
    }
    let existing = entry.generator
    let updatedViewer: AppBskyFeedDefs.GeneratorViewerState?
    if let existingViewer = existing.viewer {
      updatedViewer = AppBskyFeedDefs.GeneratorViewerState(
        like: likeURI,
        extraFields: existingViewer.extraFields
      )
    } else if let likeURI {
      updatedViewer = AppBskyFeedDefs.GeneratorViewerState(like: likeURI)
    } else {
      updatedViewer = nil
    }
    entry.generator = AppBskyFeedDefs.GeneratorView(
      uri: existing.uri,
      cid: existing.cid,
      did: existing.did,
      creator: existing.creator,
      displayName: existing.displayName,
      description: existing.description,
      descriptionFacets: existing.descriptionFacets,
      avatar: existing.avatar,
      likeCount: likeCount,
      acceptsInteractions: existing.acceptsInteractions,
      labels: existing.labels,
      viewer: updatedViewer,
      contentMode: existing.contentMode,
      indexedAt: existing.indexedAt,
      extraFields: existing.extraFields
    )
    entries[feedURI] = entry
  }
}

// MARK: - Environment

struct FeedInteractionTargetKey: EnvironmentKey {
  static let defaultValue: FeedInteractionTarget? = nil
}

extension EnvironmentValues {
  /// Set only by feed cells whose feed accepts feedback. Posts shown anywhere
  /// else (profiles, search, hashtags, threads) see nil and send nothing.
  var feedInteractionTarget: FeedInteractionTarget? {
    get { self[FeedInteractionTargetKey.self] }
    set { self[FeedInteractionTargetKey.self] = newValue }
  }
}
