import Foundation

extension WorkspaceStore {
  /// How old the last discovery may be before a background check looks for new channels again.
  nonisolated static let liveRefreshMaxAge: TimeInterval = 60

  nonisolated static func needsLiveRefresh(
    lastDiscoveredAt: Date?,
    isRefreshing: Bool,
    maxAge: TimeInterval,
    now: Date
  ) -> Bool {
    guard !isRefreshing else { return false }
    guard let lastDiscoveredAt else { return true }
    return now.timeIntervalSince(lastDiscoveredAt) > maxAge
  }

  /// Reloads workspaces in the background when they have gone stale, so channels made elsewhere
  /// appear without a pull to refresh. `appState` must be the account that owns this store.
  /// Returns whether a reload ran and succeeded.
  @discardableResult
  func refreshIfStale(
    appState: AppState,
    maxAge: TimeInterval = WorkspaceStore.liveRefreshMaxAge
  ) async -> Bool {
    guard
      Self.needsLiveRefresh(
        lastDiscoveredAt: lastDiscoveredAt, isRefreshing: isLoading, maxAge: maxAge, now: Date())
    else { return false }

    let previousChannelIDs = allChannelConversationIDs
    let previousBanner = statusBannerError
    let refreshed = await refreshIfPermitted(appState: appState)
    guard refreshed else {
      // Nobody asked for this check, so its failure doesn't replace what is on screen.
      statusBannerError = previousBanner
      return false
    }
    // The conversation list sorts channels out of direct messages and counts their unread
    // messages, so it has to read again once the set of channels changes.
    if allChannelConversationIDs != previousChannelIDs {
      appState.stateInvalidationBus.notify(.mlsConversationListChanged)
    }
    return true
  }
}
