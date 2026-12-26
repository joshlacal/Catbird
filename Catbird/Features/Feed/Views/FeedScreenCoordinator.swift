import Foundation
import OSLog
import Petrel

// MARK: - FeedScreenCoordinator

/// Shared business logic and menu descriptor factory for `FeedScreenViewController` (iOS)
/// and `FeedScreen` (macOS).
@MainActor
enum FeedScreenCoordinator {
  static func hasActiveFilters(
    appState: AppState,
    syncedFeedViewPref: FeedViewPreference?
  ) -> Bool {
    QuickFilterSheet.hasAnyActiveFeedFilters(
      appState: appState,
      syncedFeedViewPref: syncedFeedViewPref
    )
  }

  static func overflowMenuDescriptor(
    metadata: FeedScreenMetadata,
    hasShowInHome: Bool,
    isCopilotAvailable: Bool = CopilotAvailability.isAvailable
  ) -> FeedMenuDescriptor {
    FeedMenuDescriptor.overflowMenu(
      context: FeedMenuContext(
        hasShowInHome: hasShowInHome,
        isCopilotAvailable: isCopilotAvailable,
        generatorURI: metadata.generator?.uri.uriString(),
        likeMenuTitle: metadata.likeMenuTitle,
        isLiked: metadata.isLiked,
        isLiking: metadata.isLiking,
        displayedLikeCount: metadata.displayedLikeCount,
        shareURL: metadata.shareURL
      )
    )
  }

  static func hasOverflowMenuItems(
    metadata: FeedScreenMetadata,
    hasShowInHome: Bool,
    isCopilotAvailable: Bool = CopilotAvailability.isAvailable
  ) -> Bool {
    !Self.overflowMenuDescriptor(
      metadata: metadata,
      hasShowInHome: hasShowInHome,
      isCopilotAvailable: isCopilotAvailable
    ).isEmpty
  }

  static func executeCopilotConfirmedProposal(
    _ proposal: CopilotProposal,
    feedURI: String,
    feedName: String,
    appState: AppState
  ) async throws {
    try await CopilotProposalCoordinator.executeConfirmed(
      proposal,
      context: .feed(uri: feedURI, name: feedName),
      expectedAccountDID: appState.userDID,
      appState: appState
    )
    await appState.feedLibraryActions.refresh()
  }

  static func loadGenerator(
    uri: ATProtocolURI,
    metadata: FeedScreenMetadata,
    appState: AppState,
    logger: Logger
  ) async {
    guard !metadata.isLoading else { return }
    if let trendId = ClusterTrendItem.parseTrendFeedURI(uri.uriString()) {
      await Self.loadClusterTrendPlaceholder(trendId: trendId, metadata: metadata, appState: appState)
      return
    }

    metadata.isLoading = true
    metadata.error = nil
    let likeGenerationBeforeFetch = metadata.likeMutationGeneration
    defer { metadata.isLoading = false }

    guard let client = appState.atProtoClient else {
      if metadata.generator == nil {
        metadata.error = String(
          localized: "Couldn’t load this feed’s details. Sign in again and try again.",
          comment: "Error message when feed details fail to load due to missing session"
        )
      }
      return
    }

    do {
      let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
      try Task.checkCancellation()
      guard response.responseCode == 200, let data = response.data else {
        if metadata.generator == nil {
          metadata.error = String(
            localized: "Couldn’t load this feed’s details. Try again.",
            comment: "Error message when loading feed details fails"
          )
        }
        return
      }
      metadata.applyGenerator(data.view, expectedLikeGeneration: likeGenerationBeforeFetch)
      appState.feedGeneratorInfoCache.store(data.view, forFeedURI: uri.uriString())
      if metadata.likeMutationGeneration != likeGenerationBeforeFetch {
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: uri.uriString(),
          likeURI: metadata.likeRecordURI,
          likeCount: metadata.displayedLikeCount
        )
      }
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return }
      if metadata.generator == nil {
        metadata.error = UserFacingError.message(for: error, action: "load this feed’s details")
      }
      logger.error("Failed to load generator for uri=\(uri.uriString()): \(error.localizedDescription)")
    }
  }

  private static func loadClusterTrendPlaceholder(
    trendId: String,
    metadata: FeedScreenMetadata,
    appState: AppState
  ) async {
    metadata.error = nil
    guard metadata.initialTitle == nil, let client = appState.atProtoClient else { return }
    metadata.isLoading = true
    defer { metadata.isLoading = false }
    let service = LiveCatbirdIntelligenceService(appState: appState, client: client)
    if let output = try? await service.getClusterTrendFeed(trendId: trendId, limit: 1, cursor: nil),
      let trend = output.trend
    {
      let desc = TrendingTopicPresentation.description(for: trend)
      metadata.applyClusterTrendPlaceholder(title: trend.resolvedDisplayName, description: desc)
      _ = appState.seedClusterTrendFeedPlaceholder(for: trend)
    }
  }
}
