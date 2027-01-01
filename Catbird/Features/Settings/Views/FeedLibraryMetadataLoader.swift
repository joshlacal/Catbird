import Foundation
import OSLog
import Petrel

struct FeedLibraryMetadata: Equatable, Sendable {
  var names: [String: String] = [:]
  var creators: [String: String] = [:]

  mutating func merge(_ other: FeedLibraryMetadata) {
    names.merge(other.names) { _, new in new }
    creators.merge(other.creators) { _, new in new }
  }
}

/// Resolves feed generator and list display metadata for Feed Library Settings using
/// `FeedGeneratorInfoCache` and `ListManager` with concurrent batch and list fetching.
@MainActor
struct FeedLibraryMetadataLoader {
  static let feedBatchSize = 25

  private static let logger = Logger(subsystem: "blue.catbird", category: "FeedLibraryMetadataLoader")

  struct Preparation: Equatable, Sendable {
    let cachedMetadata: FeedLibraryMetadata
    let uncachedFeedURIs: [ATProtocolURI]
    let listURIs: [String]

    var hasPendingFetches: Bool {
      !uncachedFeedURIs.isEmpty || !listURIs.isEmpty
    }
  }

  typealias FetchFeedBatch = @MainActor ([ATProtocolURI]) async throws -> [AppBskyFeedDefs.GeneratorView]
  typealias FetchListDetails = @MainActor (String) async throws -> AppBskyGraphDefs.ListView

  private enum TaskOutcome: Sendable {
    case feeds([AppBskyFeedDefs.GeneratorView])
    case list(uri: String, view: AppBskyGraphDefs.ListView)
    case failed
  }

  private let cache: FeedGeneratorInfoCache
  private let fetchFeedBatch: FetchFeedBatch
  private let fetchListDetails: FetchListDetails

  init(
    cache: FeedGeneratorInfoCache,
    fetchFeedBatch: @escaping FetchFeedBatch,
    fetchListDetails: @escaping FetchListDetails
  ) {
    self.cache = cache
    self.fetchFeedBatch = fetchFeedBatch
    self.fetchListDetails = fetchListDetails
  }

  init(
    cache: FeedGeneratorInfoCache,
    client: ATProtoClient,
    listManager: ListManager
  ) {
    self.init(
      cache: cache,
      fetchFeedBatch: { batch in
        let response = try await client.app.bsky.feed.getFeedGenerators(input: .init(feeds: batch))
        return response.data?.feeds ?? []
      },
      fetchListDetails: { listURI in
        try await listManager.getListDetails(listURI)
      }
    )
  }

  /// Deduplicates library URIs, hydrates cached feed generator metadata synchronously,
  /// and splits remaining valid entries into uncached feed generator URIs and list URIs.
  static func prepare(
    libraryURIs: [String],
    cache: FeedGeneratorInfoCache
  ) -> Preparation {
    var seen = Set<String>()
    var cachedMetadata = FeedLibraryMetadata()
    var uncachedFeedURIs: [ATProtocolURI] = []
    var listURIs: [String] = []

    for raw in libraryURIs where seen.insert(raw).inserted {
      if raw.contains("/app.bsky.feed.generator/") {
        guard let uri = try? ATProtocolURI(uriString: raw) else { continue }
        if let generator = Self.cachedGenerator(for: raw, uri: uri, in: cache) {
          cachedMetadata.names[raw] = generator.displayName
          cachedMetadata.creators[raw] = Self.feedCreatorLabel(for: generator)
        } else {
          uncachedFeedURIs.append(uri)
        }
      } else if raw.contains("/app.bsky.graph.list/") {
        guard (try? ATProtocolURI(uriString: raw)) != nil else { continue }
        listURIs.append(raw)
      }
    }

    return Preparation(
      cachedMetadata: cachedMetadata,
      uncachedFeedURIs: uncachedFeedURIs,
      listURIs: listURIs
    )
  }

  /// Fetches uncached feed generator batches (25 URIs per batch) and list details concurrently,
  /// storing fetched generators into `cache` and emitting incremental updates while
  /// `shouldContinue()` remains true.
  @discardableResult
  func loadRemaining(
    feedURIs: [ATProtocolURI],
    listURIs: [String],
    shouldContinue: @escaping @MainActor () -> Bool = { !Task.isCancelled },
    onUpdate: @escaping @MainActor (FeedLibraryMetadata) -> Void = { _ in }
  ) async -> FeedLibraryMetadata {
    guard shouldContinue(), !feedURIs.isEmpty || !listURIs.isEmpty else {
      return FeedLibraryMetadata()
    }

    let feedBatches = Self.chunked(feedURIs, size: Self.feedBatchSize)
    var collected = FeedLibraryMetadata()

    await withTaskGroup(of: TaskOutcome.self) { group in
      for batch in feedBatches {
        group.addTask {
          await self.loadFeedBatch(batch)
        }
      }

      for listURI in listURIs {
        group.addTask {
          await self.loadList(listURI)
        }
      }

      for await outcome in group {
        guard shouldContinue() else {
          group.cancelAll()
          break
        }
        guard let delta = apply(outcome) else { continue }
        collected.merge(delta)
        onUpdate(delta)
      }
    }

    return collected
  }

  private func loadFeedBatch(_ batch: [ATProtocolURI]) async -> TaskOutcome {
    do {
      let feeds = try await fetchFeedBatch(batch)
      return .feeds(feeds)
    } catch {
      if !Self.isCancellation(error) {
        Self.logger.error("Failed to fetch feed generator batch (\(batch.count) URIs): \(error.localizedDescription)")
      }
      return .failed
    }
  }

  private func loadList(_ listURI: String) async -> TaskOutcome {
    do {
      let view = try await fetchListDetails(listURI)
      return .list(uri: listURI, view: view)
    } catch {
      if !Self.isCancellation(error) {
        Self.logger.error("Failed to fetch list details for \(listURI): \(error.localizedDescription)")
      }
      return .failed
    }
  }

  private func apply(_ outcome: TaskOutcome) -> FeedLibraryMetadata? {
    switch outcome {
    case .feeds(let feeds):
      cache.store(feeds)
      var delta = FeedLibraryMetadata()
      for feed in feeds {
        let key = feed.uri.uriString()
        delta.names[key] = feed.displayName
        delta.creators[key] = Self.feedCreatorLabel(for: feed)
      }
      return delta.names.isEmpty ? nil : delta
    case .list(let uri, let view):
      return FeedLibraryMetadata(
        names: [uri: view.name],
        creators: [uri: Self.listCreatorLabel(for: view)]
      )
    case .failed:
      return nil
    }
  }

  private static func cachedGenerator(
    for raw: String,
    uri: ATProtocolURI,
    in cache: FeedGeneratorInfoCache
  ) -> AppBskyFeedDefs.GeneratorView? {
    cache.generator(for: raw) ?? cache.generator(for: uri.uriString())
  }

  private static func feedCreatorLabel(for feed: AppBskyFeedDefs.GeneratorView) -> String {
    "By @" + feed.creator.handle.description
  }

  private static func listCreatorLabel(for list: AppBskyGraphDefs.ListView) -> String {
    "List by @" + list.creator.handle.description
  }

  private static func chunked(_ uris: [ATProtocolURI], size: Int) -> [[ATProtocolURI]] {
    guard !uris.isEmpty, size > 0 else { return [] }
    return stride(from: 0, to: uris.count, by: size).map { start in
      Array(uris[start..<min(start + size, uris.count)])
    }
  }

  private static func isCancellation(_ error: Error) -> Bool {
    if Task.isCancelled || error.isCancellation {
      return true
    }
    if case .unknown(let underlying)? = error as? ListError {
      return isCancellation(underlying)
    }
    return false
  }
}
