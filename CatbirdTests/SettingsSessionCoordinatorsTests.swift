import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Settings session coordinators and screen icons")
@MainActor
struct SettingsSessionCoordinatorsTests {
  private enum TestAction: Equatable {
    case close
    case accounts
    case switchSection(SettingsScreenID)
  }

  // MARK: - SettingsScreenID Icon Metadata

  @Test("Every SettingsScreenID provides a non-empty systemImage and valid iconFamily")
  func screenIconMetadataCoversAllCases() {
    #expect(SettingsScreenID.allCases.count == 46)

    for screen in SettingsScreenID.allCases {
      #expect(!screen.systemImage.isEmpty)
      #expect(SettingsIconFamily.allCases.contains(screen.iconFamily))
    }

    #expect(SettingsScreenID.messages.systemImage == "bubble.left.and.bubble.right")
    #expect(SettingsScreenID.messages.iconFamily == .privacy)
    #expect(SettingsScreenID.askCatbird.systemImage == "sparkles")
    #expect(SettingsScreenID.askCatbird.iconFamily == .feeds)
    #expect(SettingsScreenID.supportCatbird.systemImage == "heart.fill")
    #expect(SettingsScreenID.supportCatbird.iconFamily == .support)

    #expect(SettingsScreenID.accountSecurity.systemImage == "person.fill")
    #expect(SettingsScreenID.notifications.systemImage == "bell.fill")
    #expect(SettingsScreenID.moderation.systemImage == "shield.fill")
    #expect(SettingsScreenID.mediaLinks.systemImage == "play.rectangle.fill")
    #expect(SettingsScreenID.language.systemImage == "character.bubble.fill")
    #expect(SettingsScreenID.appearance.systemImage == "paintbrush.fill")
    #expect(SettingsScreenID.accessibility.systemImage == "accessibility")
    #expect(SettingsScreenID.helpAbout.systemImage == "questionmark.circle.fill")
    #expect(SettingsScreenID.advanced.systemImage == "gearshape.2.fill")
  }

  // MARK: - SettingsDepartureCoordinator

  @Test("requestDeparture completes immediately when there are no staged or pending changes")
  func departureCompletesImmediatelyWithoutChanges() {
    let coordinator = SettingsDepartureCoordinator<TestAction>(
      currentAccountRevision: { 1 },
      isAccountCurrent: { _, _ in true }
    )
    let draftGuard = SettingsDraftGuard()
    let pendingStore = SettingsDeparturePendingStore(
      currentUserDID: { "did:plc:alice" },
      pendingAccountDID: { nil },
      hasPendingChanges: { false },
      resolvePendingChanges: { _, _ in .resolved }
    )

    var completed: [TestAction] = []
    coordinator.requestDeparture(
      .close,
      draftGuard: draftGuard,
      pendingStore: pendingStore
    ) { action in
      completed.append(action)
    }

    #expect(completed == [.close])
    #expect(!coordinator.showingDeparture)
    #expect(coordinator.pendingAction == nil)
    #expect(coordinator.pendingAccountDID == nil)
    #expect(coordinator.pendingAccountRevision == nil)
  }

  @Test("cancelDeparture clears pending action, account DID, revision, and confirmation flag")
  func cancelDepartureClearsPendingState() {
    let coordinator = SettingsDepartureCoordinator<TestAction>(
      currentAccountRevision: { 7 },
      isAccountCurrent: { _, _ in true }
    )
    let draftGuard = SettingsDraftGuard()
    let pendingStore = SettingsDeparturePendingStore(
      currentUserDID: { "did:plc:alice" },
      pendingAccountDID: { "did:plc:alice" },
      hasPendingChanges: { true },
      resolvePendingChanges: { _, _ in .resolved }
    )

    var completed: [TestAction] = []
    coordinator.requestDeparture(
      .accounts,
      draftGuard: draftGuard,
      pendingStore: pendingStore
    ) { completed.append($0) }

    #expect(completed.isEmpty)
    #expect(coordinator.showingDeparture)
    #expect(coordinator.pendingAction == .accounts)
    #expect(coordinator.pendingAccountDID == "did:plc:alice")
    #expect(coordinator.pendingAccountRevision == 7)

    coordinator.cancelDeparture()

    #expect(!coordinator.showingDeparture)
    #expect(coordinator.pendingAction == nil)
    #expect(coordinator.pendingAccountDID == nil)
    #expect(coordinator.pendingAccountRevision == nil)
  }

  @Test("resolveDeparture clears stale pending state when account boundary is no longer current")
  func staleAccountBoundaryClearsPendingState() async {
    var activeDID = "did:plc:alice"
    var activeRevision: UInt64 = 3
    let coordinator = SettingsDepartureCoordinator<TestAction>(
      currentAccountRevision: { activeRevision },
      isAccountCurrent: { did, revision in did == activeDID && revision == activeRevision }
    )
    let draftGuard = SettingsDraftGuard()
    var resolvedCalled = false
    let pendingStore = SettingsDeparturePendingStore(
      currentUserDID: { activeDID },
      pendingAccountDID: { "did:plc:alice" },
      hasPendingChanges: { true },
      resolvePendingChanges: { _, _ in
        resolvedCalled = true
        return .resolved
      }
    )

    coordinator.requestDeparture(
      .switchSection(.appearance),
      draftGuard: draftGuard,
      pendingStore: pendingStore
    ) { _ in }

    #expect(coordinator.showingDeparture)
    #expect(coordinator.pendingAction == .switchSection(.appearance))
    #expect(coordinator.pendingAccountDID == "did:plc:alice")
    #expect(coordinator.pendingAccountRevision == 3)

    // Switch account while confirmation dialog is open.
    activeDID = "did:plc:bob"
    activeRevision = 4

    var completed: [TestAction] = []
    await coordinator.resolveDeparture(
      save: true,
      draftGuard: draftGuard,
      pendingStore: pendingStore
    ) { completed.append($0) }

    #expect(completed.isEmpty)
    #expect(!resolvedCalled)
    #expect(!coordinator.showingDeparture)
    #expect(!coordinator.resolvingDeparture)
    #expect(coordinator.pendingAction == nil)
    #expect(coordinator.pendingAccountDID == nil)
    #expect(coordinator.pendingAccountRevision == nil)
    #expect(coordinator.departureError == nil)
  }

  @Test("resolveDeparture handles save and discard resolution paths", arguments: [true, false])
  func resolveDepartureSaveAndDiscardPaths(shouldSave: Bool) async {
    let coordinator = SettingsDepartureCoordinator<TestAction>(
      currentAccountRevision: { 10 },
      isAccountCurrent: { did, revision in did == "did:plc:alice" && revision == 10 }
    )
    let draftGuard = SettingsDraftGuard()
    draftGuard.accountDID = "did:plc:alice"
    draftGuard.hasChanges = true
    var draftDecision: Bool?
    draftGuard.resolve = { save in
      draftDecision = save
      return true
    }

    var settingsDecision: AppSettings.PendingDecision?
    let pendingStore = SettingsDeparturePendingStore(
      currentUserDID: { "did:plc:alice" },
      pendingAccountDID: { "did:plc:alice" },
      hasPendingChanges: { true },
      resolvePendingChanges: { _, decision in
        settingsDecision = decision
        return .resolved
      }
    )

    var completed: [TestAction] = []
    coordinator.requestDeparture(
      .close,
      draftGuard: draftGuard,
      pendingStore: pendingStore
    ) { completed.append($0) }

    await coordinator.resolveDeparture(
      save: shouldSave,
      draftGuard: draftGuard,
      pendingStore: pendingStore
    ) { completed.append($0) }

    #expect(draftDecision == shouldSave)
    #expect(settingsDecision == (shouldSave ? .save : .discard))
    #expect(completed == [.close])
    #expect(!coordinator.resolvingDeparture)
    #expect(coordinator.departureError == nil)
    #expect(coordinator.pendingAccountDID == nil)
    #expect(coordinator.pendingAccountRevision == nil)
  }

  @Test("resolveDeparture surfaces error when pending settings save fails or becomes unavailable")
  func resolveDepartureSurfacesSaveAndUnavailableErrors() async {
    let coordinator = SettingsDepartureCoordinator<TestAction>(
      currentAccountRevision: { 5 },
      isAccountCurrent: { did, revision in did == "did:plc:alice" && revision == 5 }
    )
    let draftGuard = SettingsDraftGuard()
    var resolutionResult: AppSettings.PendingResolution = .saveFailed
    let pendingStore = SettingsDeparturePendingStore(
      currentUserDID: { "did:plc:alice" },
      pendingAccountDID: { "did:plc:alice" },
      hasPendingChanges: { true },
      resolvePendingChanges: { _, _ in resolutionResult }
    )

    var completed: [TestAction] = []
    coordinator.requestDeparture(.close, draftGuard: draftGuard, pendingStore: pendingStore) {
      completed.append($0)
    }
    await coordinator.resolveDeparture(save: true, draftGuard: draftGuard, pendingStore: pendingStore) {
      completed.append($0)
    }

    #expect(completed.isEmpty)
    #expect(coordinator.departureError != nil)
    #expect(!coordinator.resolvingDeparture)

    coordinator.departureError = nil
    resolutionResult = .accountChanged
    coordinator.requestDeparture(.accounts, draftGuard: draftGuard, pendingStore: pendingStore) {
      completed.append($0)
    }
    await coordinator.resolveDeparture(save: false, draftGuard: draftGuard, pendingStore: pendingStore) {
      completed.append($0)
    }

    #expect(completed.isEmpty)
    #expect(coordinator.departureError != nil)
  }

  // MARK: - SettingsProfileLoader
}

@Suite("Settings profile loader")
@MainActor
struct SettingsProfileLoaderTests {
  private enum TestLoadError: Error {
    case networkFailure
  }

  @Test("SettingsProfileLoader caches fetched profile and clears error on success")
  func profileLoaderSuccessCachesProfile() async throws {
    let loader = SettingsProfileLoader(isAccountCurrent: { did, revision in
      did == "did:plc:alice" && revision == 1
    })
    let fetched = AppBskyActorDefs.ProfileViewDetailed(
      did: try DID(didString: "did:plc:alice"),
      handle: try Handle(handleString: "alice.bsky.social"),
      displayName: "Alice"
    )
    var cachedHandle: String?

    await loader.loadProfile(
      context: .init(did: "did:plc:alice", revision: 1, currentUserDID: { "did:plc:alice" }),
      fetch: { fetched },
      cacheProfile: { cachedHandle = $0.handle.description }
    )

    #expect(loader.profile?.handle.description == "alice.bsky.social")
    #expect(loader.profileError == nil)
    #expect(!loader.isLoadingProfile)
    #expect(cachedHandle == "alice.bsky.social")

    loader.reset()
    #expect(loader.profile == nil)
    #expect(loader.profileError == nil)
    #expect(!loader.isLoadingProfile)
  }

  @Test("SettingsProfileLoader surfaces localized error on non-cancellation failure")
  func profileLoaderSurfacesNonCancellationError() async {
    let loader = SettingsProfileLoader(isAccountCurrent: { did, revision in
      did == "did:plc:alice" && revision == 2
    })

    await loader.loadProfile(
      context: .init(did: "did:plc:alice", revision: 2, currentUserDID: { "did:plc:alice" }),
      fetch: { throw TestLoadError.networkFailure }
    )

    #expect(loader.profile == nil)
    #expect(loader.profileError != nil)
    #expect(!loader.isLoadingProfile)
  }

  @Test("SettingsProfileLoader ignores CancellationError and avoids clobbering newer account state")
  func profileLoaderIgnoresCancellationAndProtectsNewAccount() async {
    var activeDID = "did:plc:alice"
    var activeRevision: UInt64 = 1
    let loader = SettingsProfileLoader(isAccountCurrent: { did, revision in
      did == activeDID && revision == activeRevision
    })

    var aliceContinuation: CheckedContinuation<AppBskyActorDefs.ProfileViewDetailed?, Error>?
    let aliceTask = Task { @MainActor in
      await loader.loadProfile(
        context: .init(did: "did:plc:alice", revision: 1, currentUserDID: { activeDID }),
        fetch: {
          try await withCheckedThrowingContinuation { continuation in
            aliceContinuation = continuation
          }
        }
      )
    }

    await Task.yield()
    #expect(loader.isLoadingProfile)

    // Switch to Bob while Alice's request is still in flight.
    activeDID = "did:plc:bob"
    activeRevision = 2
    loader.reset()

    var bobContinuation: CheckedContinuation<AppBskyActorDefs.ProfileViewDetailed?, Error>?
    let bobTask = Task { @MainActor in
      await loader.loadProfile(
        context: .init(did: "did:plc:bob", revision: 2, currentUserDID: { activeDID }),
        fetch: {
          try await withCheckedThrowingContinuation { continuation in
            bobContinuation = continuation
          }
        }
      )
    }

    await Task.yield()
    #expect(loader.isLoadingProfile)

    // Cancel Alice's stale request; Bob's loading state and error must remain untouched.
    aliceContinuation?.resume(throwing: CancellationError())
    await aliceTask.value

    #expect(loader.isLoadingProfile)
    #expect(loader.profileError == nil)

    // Finish Bob's request cleanly.
    bobContinuation?.resume(returning: nil)
    await bobTask.value

    #expect(!loader.isLoadingProfile)
    #expect(loader.profileError == nil)
  }
}
