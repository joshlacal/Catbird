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
  @Test("Read-only ephemeral trend source does not resurface or mutate during account switch suspension")
  func readOnlyTrendSourceResetsWhenEditableOrSuspended() async throws {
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
    #expect(viewModel.selectedTrendSource == .communities)

    // Even without an intervening syncCachedTrendingContent(), suspending for an account switch
    // must not resurrect the stale pre-init ephemeral override or accept new mutations.
    #expect(appState.appSettings.suspendLocalChanges(for: did))
    #expect(!appState.appSettings.canEditPersistedSettings)
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)

    viewModel.selectedTrendSource = .global
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)
  }

  @MainActor
  @Test("Account-switched invalidation clears read-only ephemeral trend source")
  func accountSwitchedInvalidationClearsReadOnlyEphemeralTrendSource() async throws {
    let did = "did:plc:readonlytrendswitch-\(UUID().uuidString)"
    defer { TrendingTopicsDiskCache.remove(accountDID: did) }

    let (_, viewModel) = try await makeReadOnlyViewModel(for: did)
    viewModel.selectedTrendSource = .global
    #expect(viewModel.selectedTrendSource == .global)

    await viewModel.handleStateInvalidation(.accountSwitched)
    #expect(viewModel.selectedTrendSource == .communities)
  }

  @MainActor
  @Test("Persisted trend source remains isolated across account switches")
  func persistedTrendSourceStaysIsolatedAcrossAccountSwitches() async throws {
    let didA = "did:plc:trendsource-a-\(UUID().uuidString)"
    let didB = "did:plc:trendsource-b-\(UUID().uuidString)"
    defer {
      TrendingTopicsDiskCache.remove(accountDID: didA)
      TrendingTopicsDiskCache.remove(accountDID: didB)
    }

    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(for: AppSettingsModel.self, configurations: config)
    let context = ModelContext(container)

    let (appStateA, viewModelA) = try await makeReadOnlyViewModel(for: didA)
    appStateA.appSettings.initialize(with: context, accountDID: didA)
    viewModelA.selectedTrendSource = .global
    #expect(appStateA.appSettings.persistPendingChanges())
    #expect(viewModelA.selectedTrendSource == .global)
    #expect(viewModelA.effectiveTrendingSource == .global)

    let (appStateB, viewModelB) = try await makeReadOnlyViewModel(for: didB)
    appStateB.appSettings.initialize(with: context, accountDID: didB)
    #expect(viewModelB.selectedTrendSource == .communities)
    #expect(viewModelB.effectiveTrendingSource == .communities)

    let (reopenedA, reopenedViewModelA) = try await makeReadOnlyViewModel(for: didA)
    reopenedA.appSettings.initialize(with: context, accountDID: didA)
    #expect(reopenedViewModelA.selectedTrendSource == .global)
    #expect(reopenedViewModelA.effectiveTrendingSource == .global)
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
