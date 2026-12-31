import Foundation
import Petrel

// MARK: - Trending Feed Placeholders

/// Synchronous title placeholders and batched generator metadata for trending topic feeds.
extension AppState {
  /// Synchronously seeds a lightweight title/description placeholder for a trending topic
  /// and returns its resolved feed generator `ATProtocolURI` if known without network I/O.
  @MainActor
  @discardableResult
  func seedTrendingFeedPlaceholder(for trend: AppBskyUnspeccedDefs.TrendView) -> ATProtocolURI? {
    guard let uri = TrendingTopicPreviewPolicy.feedURI(for: trend.link) else { return nil }
    let trimmedDisplayName = trend.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = trimmedDisplayName.isEmpty ? trend.topic : trimmedDisplayName
    let description = TrendingTopicPresentation.description(for: trend)
    feedGeneratorInfoCache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: title, description: description),
      forFeedURI: uri.uriString()
    )
    return uri
  }

  /// Synchronously seeds a title/description placeholder for a localized cluster trend feed
  /// (`at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-<id>`) and returns its URI.
  @MainActor
  @discardableResult
  func seedClusterTrendFeedPlaceholder(for trend: ClusterTrendItem) -> ATProtocolURI? {
    #if os(iOS)
      guard let uri = trend.verifiedTrendFeedURI else { return nil }
    #else
      guard let uri = trend.resolvedFeedURI else { return nil }
    #endif
    let title = trend.resolvedDisplayName
    let description = TrendingTopicPresentation.description(for: trend)
    feedGeneratorInfoCache.seedPlaceholder(
      FeedGeneratorPlaceholder(displayName: title, description: description),
      forFeedURI: uri.uriString()
    )
    return uri
  }

  @MainActor
  func seedTrendingFeedPlaceholders(_ trends: [AppBskyUnspeccedDefs.TrendView]) {
    for trend in trends {
      _ = seedTrendingFeedPlaceholder(for: trend)
    }
  }

  /// Seeds lightweight placeholders synchronously and prefetches full `GeneratorView`
  /// metadata for all trending topic feeds in a single batched `getFeedGenerators` call.
  @MainActor
  func prefetchTrendingFeedGenerators(for trends: [AppBskyUnspeccedDefs.TrendView]) {
    guard !trends.isEmpty else { return }
    seedTrendingFeedPlaceholders(trends)
    guard trendingTopicMediaStore.isActive,
      !isAccountSwitchSuspended,
      appSettings.showTrendingTopics,
      let client = atProtoClient
    else { return }

    let candidateURIs = trends.compactMap { TrendingTopicPreviewPolicy.feedURI(for: $0.link) }
    let missingURIs = trendingTopicMediaStore.beginGeneratorPrefetch(
      uris: candidateURIs,
      alreadyCached: { [weak self] uriString in
        self?.feedGeneratorInfoCache.generator(for: uriString) != nil
      }
    )
    guard !missingURIs.isEmpty else { return }

    let viewerDID = userDID
    let taskID = UUID()
    let task = Task { @MainActor [weak self] in
      defer {
        self?.trendingTopicMediaStore.finishGeneratorPrefetch(uris: missingURIs, taskID: taskID)
      }
      guard let self,
        !Task.isCancelled,
        self.trendingTopicMediaStore.isActive,
        !self.isAccountSwitchSuspended,
        self.userDID == viewerDID
      else { return }

      await self.withTopicPreviewAccountOperation {
        do {
          let (status, output) = try await client.app.bsky.feed.getFeedGenerators(
            input: .init(feeds: missingURIs)
          )
          guard !Task.isCancelled,
            self.trendingTopicMediaStore.isActive,
            !self.isAccountSwitchSuspended,
            self.userDID == viewerDID,
            status == 200,
            let feeds = output?.feeds
          else { return }
          self.feedGeneratorInfoCache.store(feeds)
        } catch {
          // Non-fatal: placeholder title/description remains cached and FeedScreen fetches on open.
        }
      }
    }
    trendingTopicMediaStore.registerGeneratorPrefetchTask(task, id: taskID)
  }
}
