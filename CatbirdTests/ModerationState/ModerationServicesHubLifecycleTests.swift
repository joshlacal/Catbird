import CatbirdShared
import Foundation
import SwiftData
import Testing

@testable import Catbird
@testable import Petrel

@Suite("Moderation services hub lifecycle", .serialized)
@MainActor
struct ModerationServicesHubLifecycleTests {
  private typealias Fixtures = ModerationStateFixtures

  @Test("Switching from a populated account to an offline account clears prior state and invalidates loads")
  func accountSwitchToOfflineAccountClearsStateImmediately() async throws {
    let harness = try ModerationStateHarness()
    defer { harness.tearDown() }

    let unreachableDID = "did:plc:hubunreachablelabeler"
    let accountA = try await makePopulatedAccount(in: harness, unreachableDID: unreachableDID)
    let accountB = try await harness.makeAccount(did: Fixtures.uniqueDID("huboffline"))
    accountB.server.setPreferencesStatus(503)
    accountB.server.setServicesStatus(503)

    let viewModel = ModerationServicesHubViewModel()
    await viewModel.load(in: accountA.appState)
    await viewModel.loadSuggestions(in: accountA.appState)
    viewModel.searchText = "aimod"
    viewModel.actionError = "Stale action error"
    expectPopulatedAccountState(viewModel, in: accountA.appState, unreachableDID: unreachableDID)

    // Start a slow reload on account A, then switch accounts before it completes.
    accountA.server.setServicesDelay(0.4)
    let staleLoad = Task { await viewModel.load(in: accountA.appState) }
    await Task.yield()

    viewModel.resetForAccountChange()
    expectClearedState(viewModel, in: accountB.appState)
    #expect(viewModel.errorMessage == nil)
    #expect(viewModel.suggestionsError == nil)

    // Account B's refresh fails offline; prior account A state stays absent.
    await viewModel.load(in: accountB.appState)
    await viewModel.loadSuggestions(in: accountB.appState)
    await staleLoad.value
    expectClearedState(viewModel, in: accountB.appState)
    #expect(viewModel.errorMessage != nil)
    #expect(viewModel.suggestionsError != nil)
  }

  @Test("Delayed Catbird Anti-Spam toggle across pull-to-refresh clears busy state and reconciles result")
  func delayedCatbirdToggleSurvivesRefresh() async throws {
    let harness = try ModerationStateHarness()
    defer { harness.tearDown() }

    let did = Fixtures.uniqueDID("hubtoggle")
    let suiteName = "hub-toggle-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fakeNotifService = HubTestNotificationService(accountDID: did)
    let account = try await makeToggleAccount(
      in: harness, did: did, defaults: defaults, fakeService: fakeNotifService
    )

    let viewModel = ModerationServicesHubViewModel()
    await viewModel.load(in: account.appState)
    #expect(viewModel.canToggleCatbirdAntiSpam(in: account.appState))
    #expect(!viewModel.catbirdAntiSpamEnabled(in: account.appState))

    let saveGate = HubSuspendedResponse<AppBskyNotificationDefs.Preferences?>()
    fakeNotifService.heldSave = saveGate
    let requestBeforeRefresh = viewModel.request

    viewModel.toggleCatbirdAntiSpam(true, in: account.appState)
    #expect(viewModel.isUpdatingCatbirdAntiSpam)
    try await waitUntil { saveGate.isSuspended }

    await viewModel.load(in: account.appState)
    #expect(viewModel.request != requestBeforeRefresh)
    #expect(viewModel.isUpdatingCatbirdAntiSpam)

    var confirmed = fakeNotifService.snapshot
    confirmed.filterSuspectedSpam = true
    saveGate.resume(returning: confirmed.toServerPreferences())

    try await waitUntil { !viewModel.isUpdatingCatbirdAntiSpam }
    #expect(viewModel.actionError == nil)
    #expect(account.appState.notificationManager.preferences.filterSuspectedSpam)
    #expect(account.appState.preferencesManager.includeCatbirdSpamLabelerInHeader)
    #expect(viewModel.catbirdAntiSpamEnabled(in: account.appState))
  }

  @Test("Delayed subscription across pull-to-refresh clears busy state and reconciles confirmed result")
  func delayedSubscriptionSurvivesRefresh() async throws {
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    TestSettingsStores.retain(container)

    let server = HubDelayedPutProtocol.makeServer()
    defer { HubDelayedPutProtocol.release(server) }
    let did = Fixtures.uniqueDID("hubsubscribe")
    let client = try await ModerationStateNetworkHook.withProtocol(HubDelayedPutProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    container.mainContext.insert(AppSettingsModel(accountDID: did))
    try container.mainContext.save()
    let appState = AppState(userDID: did, client: client, regulatoryChecker: ModerationStateNoAgePrompt())
    defer { appState.cleanup() }
    appState.initializePreferencesManager(with: container.mainContext)
    appState.preferencesManager.updateClient(client)
    await appState.ageAccess.refreshRequirements()

    let viewModel = ModerationServicesHubViewModel()
    await viewModel.load(in: appState)
    #expect(viewModel.hasConfirmedPreferences)

    let target = try decodeLabelerView(did: Fixtures.customLabelerDID, handle: "custom.labeler.test")
    server.holdNextPutPreferences()
    let requestBeforeRefresh = viewModel.request

    viewModel.subscribe(to: target, in: appState)
    #expect(viewModel.subscribingDIDs.contains(Fixtures.customLabelerDID))
    try await waitUntil { server.hasHeldPutPreferences }

    let refreshTask = Task { await viewModel.load(in: appState) }
    try await waitUntil { viewModel.request != requestBeforeRefresh && viewModel.isLoading }
    #expect(viewModel.subscribingDIDs.contains(Fixtures.customLabelerDID))

    server.releaseHeldPutPreferences()
    await refreshTask.value
    try await waitUntil { !viewModel.subscribingDIDs.contains(Fixtures.customLabelerDID) }
    #expect(viewModel.actionError == nil)
    #expect(viewModel.subscribedDIDs.contains(Fixtures.customLabelerDID))
    #expect(viewModel.labelers.contains { $0.creator.did.didString() == Fixtures.customLabelerDID })
  }

  @Test("Subscribed Catbird labeler with spam filter off reads on and turning it off removes the subscription")
  func subscribedCatbirdWithSpamFilterOffTurnsOffSubscription() async throws {
    let harness = try ModerationStateHarness()
    defer { harness.tearDown() }

    let did = Fixtures.uniqueDID("hubcatbirdsub")
    let suiteName = "hub-catbird-sub-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fakeNotifService = HubTestNotificationService(accountDID: did)
    let account = try await makeToggleAccount(
      in: harness,
      did: did,
      defaults: defaults,
      fakeService: fakeNotifService,
      labelerDIDs: [AutomatedFunnelLabelPolicy.primaryLabelerDID]
    )

    let viewModel = ModerationServicesHubViewModel()
    await viewModel.load(in: account.appState)
    #expect(!account.appState.notificationManager.preferences.filterSuspectedSpam)
    #expect(!account.appState.preferencesManager.includeCatbirdSpamLabelerInHeader)
    #expect(viewModel.thirdPartyLabelers.isEmpty)
    #expect(viewModel.catbirdAntiSpamEnabled(in: account.appState))
    #expect(viewModel.activeServiceCount(in: account.appState) == 2)

    viewModel.toggleCatbirdAntiSpam(false, in: account.appState)
    try await waitUntil { !viewModel.isUpdatingCatbirdAntiSpam }
    #expect(viewModel.actionError == nil)
    #expect(!viewModel.subscribedDIDs.contains(AutomatedFunnelLabelPolicy.primaryLabelerDID))
    #expect(!viewModel.catbirdAntiSpamEnabled(in: account.appState))
    #expect(viewModel.activeServiceCount(in: account.appState) == 1)

    await viewModel.load(in: account.appState)
    #expect(!viewModel.subscribedDIDs.contains(AutomatedFunnelLabelPolicy.primaryLabelerDID))
    #expect(!viewModel.catbirdAntiSpamEnabled(in: account.appState))
  }

  @Test("Failed removal of subscribed Catbird labeler shows an error and leaves the switch on")
  func failedCatbirdUnsubscribeLeavesSwitchOn() async throws {
    let harness = try ModerationStateHarness()
    defer { harness.tearDown() }

    let did = Fixtures.uniqueDID("hubcatbirdfail")
    let suiteName = "hub-catbird-fail-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let fakeNotifService = HubTestNotificationService(accountDID: did)
    let account = try await makeToggleAccount(
      in: harness,
      did: did,
      defaults: defaults,
      fakeService: fakeNotifService,
      labelerDIDs: [AutomatedFunnelLabelPolicy.primaryLabelerDID]
    )

    let viewModel = ModerationServicesHubViewModel()
    await viewModel.load(in: account.appState)
    #expect(viewModel.catbirdAntiSpamEnabled(in: account.appState))

    account.server.setPreferencesStatus(400)
    viewModel.toggleCatbirdAntiSpam(false, in: account.appState)
    try await waitUntil { !viewModel.isUpdatingCatbirdAntiSpam }
    #expect(viewModel.actionError != nil)
    #expect(viewModel.subscribedDIDs.contains(AutomatedFunnelLabelPolicy.primaryLabelerDID))
    #expect(viewModel.catbirdAntiSpamEnabled(in: account.appState))
    #expect(viewModel.activeServiceCount(in: account.appState) == 2)
  }
}

// MARK: - Helpers

extension ModerationServicesHubLifecycleTests {
  private func makePopulatedAccount(
    in harness: ModerationStateHarness,
    unreachableDID: String
  ) async throws -> ModerationStateAccount {
    let starterDID = try #require(ModerationServicesHub.starterLabelerDIDs.first)
    let account = try await harness.makeAccount(did: Fixtures.uniqueDID("hubpopulated"))
    account.server.publishLabeler(did: Fixtures.blueskyModerationDID, name: "Bluesky Moderation")
    account.server.publishLabeler(did: AutomatedFunnelLabelPolicy.primaryLabelerDID, name: "Catbird Anti-Spam")
    account.server.publishLabeler(did: Fixtures.customLabelerDID, name: "Custom Labeler")
    account.server.publishLabeler(did: starterDID, name: "Starter Labeler")
    account.server.setPreferences(
      adultContentEnabled: false,
      labelerDIDs: [Fixtures.customLabelerDID, unreachableDID]
    )
    return account
  }

  private func makeToggleAccount(
    in harness: ModerationStateHarness,
    did: String,
    defaults: UserDefaults,
    fakeService: HubTestNotificationService,
    labelerDIDs: [String] = []
  ) async throws -> ModerationStateAccount {
    let notifManager = NotificationManager(
      notificationServiceDIDString: "did:web:hub-notif-test.invalid",
      notificationDefaults: defaults,
      preferencesService: fakeService.operations,
      accountDIDProvider: { did },
      seedsDebugWidgetData: false
    )
    let account = try await harness.makeAccount(did: did)
    account.appState.installNotificationManagerForTesting(notifManager)
    account.server.publishLabeler(did: Fixtures.blueskyModerationDID, name: "Bluesky Moderation")
    account.server.publishLabeler(did: AutomatedFunnelLabelPolicy.primaryLabelerDID, name: "Catbird Anti-Spam")
    account.server.setPreferences(adultContentEnabled: false, labelerDIDs: labelerDIDs)
    await notifManager.updateClient(account.client)
    return account
  }

  private func expectPopulatedAccountState(
    _ viewModel: ModerationServicesHubViewModel,
    in appState: AppState,
    unreachableDID: String
  ) {
    #expect(viewModel.hasConfirmedPreferences)
    #expect(viewModel.hasLoadedOnce)
    #expect(viewModel.blueskyLabeler != nil)
    #expect(viewModel.catbirdLabeler != nil)
    #expect(viewModel.thirdPartyLabelers.map { $0.creator.did.didString() } == [Fixtures.customLabelerDID])
    #expect(viewModel.subscribedDIDs == [Fixtures.customLabelerDID, unreachableDID])
    #expect(viewModel.unavailable.map { $0.didString() } == [unreachableDID])
    #expect(!viewModel.suggestions.isEmpty)
    #expect(viewModel.activeServiceCount(in: appState) == 3)
  }

  private func expectClearedState(_ viewModel: ModerationServicesHubViewModel, in appState: AppState) {
    #expect(viewModel.labelers.isEmpty)
    #expect(viewModel.blueskyLabeler == nil)
    #expect(viewModel.thirdPartyLabelers.isEmpty)
    #expect(viewModel.catbirdLabeler == nil)
    #expect(viewModel.subscribedDIDs.isEmpty)
    #expect(viewModel.unavailable.isEmpty)
    #expect(viewModel.suggestions.isEmpty)
    #expect(viewModel.visibleSuggestions.isEmpty)
    #expect(!viewModel.hasConfirmedPreferences)
    #expect(!viewModel.hasLoadedOnce)
    #expect(viewModel.searchText.isEmpty)
    #expect(viewModel.search.isIdle)
    #expect(viewModel.actionError == nil)
    #expect(viewModel.activeServiceCount(in: appState) == 1)
  }

  private func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting for expected moderation hub state")
        return
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private func decodeLabelerView(
    did: String,
    handle: String
  ) throws -> AppBskyLabelerDefs.LabelerViewDetailed {
    let cid = CID.fromDAGCBOR(Data("hub-lifecycle-\(did)".utf8)).string
    let payload: [String: Any] = [
      "$type": "app.bsky.labeler.defs#labelerViewDetailed",
      "uri": "at://\(did)/app.bsky.labeler.service/self",
      "cid": cid,
      "creator": ["did": did, "handle": handle, "displayName": handle],
      "policies": ["labelValues": []],
      "indexedAt": "2026-01-01T00:00:00.000Z"
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    return try JSONDecoder().decode(AppBskyLabelerDefs.LabelerViewDetailed.self, from: data)
  }
}
