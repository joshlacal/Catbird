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

/// Errors thrown when fetching a feed generator through `FeedGeneratorInfoCache`.
enum FeedGeneratorFetchError: Error, Sendable, Equatable {
  case invalidResponse(statusCode: Int)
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

  @MainActor
  private final class InFlightFetch {
    let id = UUID()
    var task: Task<Void, Never>?
    var waiters: [UUID: CheckedContinuation<AppBskyFeedDefs.GeneratorView, Error>] = [:]
    var cancelledWaiterIDs: Set<UUID> = []
    var result: Result<AppBskyFeedDefs.GeneratorView, Error>?

    func finish(with result: Result<AppBskyFeedDefs.GeneratorView, Error>) {
      guard self.result == nil else { return }
      self.result = result
      self.task = nil
      let pending = self.waiters
      self.waiters.removeAll()
      self.cancelledWaiterIDs.removeAll()
      for continuation in pending.values {
        continuation.resume(with: result)
      }
    }

    func cancelWaiter(id waiterID: UUID) {
      if let continuation = self.waiters.removeValue(forKey: waiterID) {
        continuation.resume(throwing: CancellationError())
      } else if self.result == nil {
        self.cancelledWaiterIDs.insert(waiterID)
      }
      if self.waiters.isEmpty, self.result == nil {
        self.task?.cancel()
        self.task = nil
      }
    }
  }

  private var entries: [String: Entry] = [:]
  private var placeholders: [String: CachedPlaceholder] = [:]
  private var inFlight: [String: InFlightFetch] = [:]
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

  /// Returns a fresh cached `GeneratorView` within the TTL when `forceRefresh` is `false`,
  /// or coalesces concurrent fetches for the same feed URI into a single in-flight request.
  /// Cancelling one caller does not cancel the shared fetch while other callers still await it;
  /// cancelling the final caller cancels the shared fetch and clears its in-flight state.
  func generator(
    for feedURI: String,
    forceRefresh: Bool = false,
    loader: @escaping @MainActor () async throws -> AppBskyFeedDefs.GeneratorView
  ) async throws -> AppBskyFeedDefs.GeneratorView {
    try Task.checkCancellation()
    if !forceRefresh, let cached = generator(for: feedURI) {
      return cached
    }

    let entry: InFlightFetch
    if let existing = inFlight[feedURI] {
      entry = existing
    } else {
      let created = InFlightFetch()
      inFlight[feedURI] = created
      entry = created
    }

    let waiterID = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        MainActor.assumeIsolated {
          self.registerWaiter(
            continuation,
            waiterID: waiterID,
            for: feedURI,
            entry: entry,
            loader: loader
          )
        }
      }
    } onCancel: {
      Task { @MainActor [weak self, weak entry] in
        guard let entry else { return }
        entry.cancelWaiter(id: waiterID)
        self?.clearInFlightIfEmpty(entry, for: feedURI)
      }
    }
  }

  /// Fetches a feed generator via `app.bsky.feed.getFeedGenerator` using single-flight deduplication
  /// and the 60-minute cache TTL.
  func generator(
    for uri: ATProtocolURI,
    client: ATProtoClient,
    forceRefresh: Bool = false
  ) async throws -> AppBskyFeedDefs.GeneratorView {
    try await generator(for: uri.uriString(), forceRefresh: forceRefresh) {
      let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
      try Task.checkCancellation()
      guard response.responseCode == 200, let data = response.data else {
        throw FeedGeneratorFetchError.invalidResponse(statusCode: response.responseCode)
      }
      return data.view
    }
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

extension FeedGeneratorInfoCache {
  fileprivate func registerWaiter(
    _ continuation: CheckedContinuation<AppBskyFeedDefs.GeneratorView, Error>,
    waiterID: UUID,
    for feedURI: String,
    entry: InFlightFetch,
    loader: @escaping @MainActor () async throws -> AppBskyFeedDefs.GeneratorView
  ) {
    if let result = entry.result {
      continuation.resume(with: result)
      return
    }
    if Task.isCancelled || entry.cancelledWaiterIDs.remove(waiterID) != nil {
      continuation.resume(throwing: CancellationError())
      if entry.waiters.isEmpty, entry.result == nil {
        entry.task?.cancel()
        entry.task = nil
        clearInFlightIfEmpty(entry, for: feedURI)
      }
      return
    }

    entry.waiters[waiterID] = continuation
    if entry.task == nil {
      startInFlightTask(for: feedURI, entry: entry, loader: loader)
    }
  }

  fileprivate func startInFlightTask(
    for feedURI: String,
    entry: InFlightFetch,
    loader: @escaping @MainActor () async throws -> AppBskyFeedDefs.GeneratorView
  ) {
    entry.task = Task { @MainActor [weak self] in
      do {
        let view = try await loader()
        try Task.checkCancellation()
        guard let self else {
          entry.finish(with: .failure(CancellationError()))
          return
        }
        self.store(view, forFeedURI: feedURI)
        if self.inFlight[feedURI]?.id == entry.id {
          self.inFlight[feedURI] = nil
        }
        entry.finish(with: .success(view))
      } catch {
        if let self, self.inFlight[feedURI]?.id == entry.id {
          self.inFlight[feedURI] = nil
        }
        entry.finish(with: .failure(error))
      }
    }
  }

  fileprivate func clearInFlightIfEmpty(_ entry: InFlightFetch, for feedURI: String) {
    if entry.waiters.isEmpty, entry.result == nil, inFlight[feedURI]?.id == entry.id {
      inFlight[feedURI] = nil
    }
  }
}

// MARK: - Environment

extension EnvironmentValues {
  /// Set only by feed cells whose feed accepts feedback. Posts shown anywhere
  /// else (profiles, search, hashtags, threads) see nil and send nothing.
  @Entry var feedInteractionTarget: FeedInteractionTarget? = nil
}
