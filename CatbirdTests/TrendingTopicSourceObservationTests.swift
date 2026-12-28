import Foundation
import Observation
import SwiftData
import Testing
import os

@testable import Catbird
@testable import Petrel

@Suite("Trending Topic Source Observation Tests")
struct TrendingTopicSourceObservationTests {
  @MainActor
  @Test("Mutating selectedTrendSource in read-only mode emits @Observable updates")
  func readOnlyTrendSourceMutationEmitsObservableUpdates() async throws {
    let did = "did:plc:readonlytrendsource-\(UUID().uuidString)"
    defer { TrendingTopicsDiskCache.remove(accountDID: did) }

    let (_, viewModel) = try await makeReadOnlyViewModel(for: did)
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)

    let selectedNotifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = viewModel.selectedTrendSource
    } onChange: {
      selectedNotifications.withLock { $0 += 1 }
    }

    let effectiveNotifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = viewModel.effectiveTrendingSource
    } onChange: {
      effectiveNotifications.withLock { $0 += 1 }
    }

    viewModel.selectedTrendSource = .global
    #expect(selectedNotifications.withLock { $0 } == 1)
    #expect(effectiveNotifications.withLock { $0 } == 1)
    #expect(viewModel.selectedTrendSource == .global)
    #expect(viewModel.effectiveTrendingSource == .global)

    let toggleBackNotifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = viewModel.effectiveTrendingSource
    } onChange: {
      toggleBackNotifications.withLock { $0 += 1 }
    }

    viewModel.selectedTrendSource = .communities
    #expect(toggleBackNotifications.withLock { $0 } == 1)
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)
  }

  @MainActor
  @Test("Read-only ephemeral trend source resets when settings become editable or account switches")
  func readOnlyTrendSourceResetsWhenEditableOrAccountSwitches() async throws {
    let did = "did:plc:readonlytrendreset-\(UUID().uuidString)"
    defer { TrendingTopicsDiskCache.remove(accountDID: did) }

    let (appState, viewModel) = try await makeReadOnlyViewModel(for: did)
    viewModel.selectedTrendSource = .global
    #expect(viewModel.selectedTrendSource == .global)

    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(for: AppSettingsModel.self, configurations: config)
    let context = ModelContext(container)
    appState.appSettings.initialize(with: context, accountDID: did)
    #expect(appState.appSettings.canEditPersistedSettings)

    viewModel.syncCachedTrendingContent()
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)

    // Verify stale ephemeral state does not resurface if settings become read-only again.
    #expect(appState.appSettings.suspendLocalChanges(for: did))
    #expect(!appState.appSettings.canEditPersistedSettings)
    #expect(viewModel.selectedTrendSource == .communities)

    // Verify account switch invalidation also clears ephemeral state.
    viewModel.selectedTrendSource = .global
    #expect(viewModel.selectedTrendSource == .global)

    await viewModel.handleStateInvalidation(.accountSwitched)
    #expect(viewModel.selectedTrendSource == .communities)
  }

  @MainActor
  private func makeReadOnlyViewModel(
    for did: String
  ) async throws -> (AppState, RefinedSearchViewModel) {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: did, client: client)
    let sample = makeClusterTrendFixture(
      id: "t-readonly",
      dedupKey: "tok:readonly",
      displayName: "Swift Observation",
      communityLabel: "Swift & Indie Apple"
    )
    _ = try await appState.trendingTopicMediaStore.fetchOrCoalesceClusterTrends(for: did) {
      [sample]
    }

    let viewModel = RefinedSearchViewModel(appState: appState)
    #expect(!appState.appSettings.canEditPersistedSettings)
    #expect(viewModel.isClusterTrendsAvailable)
    return (appState, viewModel)
  }
}
