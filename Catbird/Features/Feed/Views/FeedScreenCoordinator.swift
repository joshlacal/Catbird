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
    if uri.uriString().hasPrefix(ClusterTrendItem.feedURIPrefix) {
      guard let client = appState.atProtoClient else { return }
      let service = LiveCatbirdIntelligenceService(appState: appState, client: client)
      await appState.withTopicPreviewAccountOperation {
        await loadClusterTrendPlaceholder(
          uri: uri, metadata: metadata,
          isCurrent: { service.matches(viewer: appState) },
          fetch: { try await service.getClusterTrendFeed(trendId: $0, limit: 1, cursor: nil) },
          seed: { _ = appState.seedClusterTrendFeedPlaceholder(for: $0) })
      }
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

  /// A seeded title paints the first frame. Only a matching, current response may replace it.
  static func loadClusterTrendPlaceholder(
    uri: ATProtocolURI,
    metadata: FeedScreenMetadata,
    isCurrent: @MainActor () -> Bool,
    fetch: @MainActor (String) async throws -> ClusterTrendFeedOutput,
    seed: @MainActor (ClusterTrendItem) -> Void
  ) async {
    guard let trendID = ClusterTrendItem.parseTrendFeedURI(uri.uriString()), !Task.isCancelled, isCurrent() else {
      return
    }
    metadata.error = nil
    metadata.isLoading = true
    defer { metadata.isLoading = false }
    guard let output = try? await fetch(trendID),
      !Task.isCancelled, isCurrent(), output.unauthenticated != true,
      output.trendId == trendID, let trend = output.trend, trend.verifiedTrendFeedURI == uri,
      !trend.resolvedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    metadata.applyClusterTrendPlaceholder(
      title: trend.resolvedDisplayName, description: TrendingTopicPresentation.description(for: trend))
    seed(trend)
  }
}
