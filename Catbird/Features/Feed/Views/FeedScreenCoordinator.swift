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
    isCopilotAvailable: Bool? = nil,
    isDeveloperModeEnabled: Bool? = nil
  ) -> FeedMenuDescriptor {
    FeedMenuDescriptor.overflowMenu(
      context: FeedMenuContext(
        hasShowInHome: hasShowInHome,
        isCopilotAvailable: isCopilotAvailable ?? CopilotAvailability.isAvailable,
        generatorURI: metadata.generator?.uri.uriString(),
        generatorCID: metadata.generator?.cid.string,
        creatorDID: metadata.generator?.creator.did.didString(),
        likeMenuTitle: metadata.likeMenuTitle,
        isLiked: metadata.isLiked,
        isLiking: metadata.isLiking,
        displayedLikeCount: metadata.displayedLikeCount,
        shareURL: metadata.shareURL,
        isDeveloperModeEnabled: isDeveloperModeEnabled ?? ATProtoDeveloperSettings.shared.isEnabled
      )
    )
  }

  #if os(macOS)
    static func hasOverflowMenuItems(
      metadata: FeedScreenMetadata,
      hasShowInHome: Bool,
      isCopilotAvailable: Bool? = nil
    ) -> Bool {
      !Self.overflowMenuDescriptor(
        metadata: metadata,
        hasShowInHome: hasShowInHome,
        isCopilotAvailable: isCopilotAvailable
      ).isEmpty
    }
  #endif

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
      let view = try await appState.feedGeneratorInfoCache.generator(for: uri, client: client)
      try Task.checkCancellation()
      metadata.applyGenerator(view, expectedLikeGeneration: likeGenerationBeforeFetch)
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
        metadata.error = Self.generatorFailureMessage(error)
      }
      logger.error("Failed to load generator for uri=\(uri.uriString()): \(error.localizedDescription)")
    }
  }

  private static func generatorFailureMessage(_ error: Error) -> String? {
    if case FeedGeneratorFetchError.invalidResponse = error {
      return String(
        localized: "Couldn’t load this feed’s details. Try again.",
        comment: "Error message when loading feed details fails"
      )
    }
    return UserFacingError.message(for: error, action: "load this feed’s details")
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
