import Foundation
import Testing
@testable import Catbird

struct CopilotRoutePreferenceTests {
  @Test func unsetAccountDefaultsToPCCWhenSelectableAndOnDeviceWhenUnavailable() throws {
    let suiteName = "CopilotRoutePreferenceTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let pref = CopilotRoutePreference(defaults: suite)
    let selectable = CopilotCloudStatus(unavailableReason: nil, quota: .available, canRequestMoreQuota: false)
    let unavailable = CopilotCloudStatus.unavailable("Needs OS 27")

    #expect(pref.storedRoute(for: "did:plc:a") == nil)
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: selectable) == .privateCloudCompute)
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: unavailable) == .onDevice)
    #expect(pref.resolvedRoute(for: "", cloudStatus: selectable) == .onDevice)
  }

  @Test func explicitOnDeviceOverridePersistsAndBeatsSelectablePCC() throws {
    let suiteName = "CopilotRoutePreferenceTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let pref = CopilotRoutePreference(defaults: suite)
    let selectable = CopilotCloudStatus(unavailableReason: nil, quota: .available, canRequestMoreQuota: false)

    pref.setRoute(.onDevice, for: "did:plc:a")
    #expect(pref.storedRoute(for: "did:plc:a") == .onDevice)
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: selectable) == .onDevice)
    #expect(pref.resolvedRoute(for: "did:plc:b", cloudStatus: selectable) == .privateCloudCompute)

    pref.setRoute(.privateCloudCompute, for: "did:plc:a")
    #expect(pref.storedRoute(for: "did:plc:a") == .privateCloudCompute)
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: selectable) == .privateCloudCompute)

    pref.setRoute(.onDevice, for: "did:plc:a")
    pref.clearOverride(for: "did:plc:a")
    #expect(pref.storedRoute(for: "did:plc:a") == nil)
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: selectable) == .privateCloudCompute)

    pref.setRoute(.privateCloudCompute, for: "")
    #expect(pref.storedRoute(for: "") == nil)
  }

  @Test func quotaLimitReachedKeepsPCCRouteSelectedSoQuotaNoticeShows() throws {
    let suiteName = "CopilotRoutePreferenceTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let pref = CopilotRoutePreference(defaults: suite)
    let limited = CopilotCloudStatus(
      unavailableReason: nil,
      quota: .limitReached(resetDate: nil),
      canRequestMoreQuota: true
    )
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: limited) == .privateCloudCompute)
  }

  @Test func explicitPCCStillResolvesToOnDeviceWhenCloudIsUnavailable() throws {
    let suiteName = "CopilotRoutePreferenceTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let pref = CopilotRoutePreference(defaults: suite)
    let unavailable = CopilotCloudStatus.unavailable("Needs OS 27")
    pref.setRoute(.privateCloudCompute, for: "did:plc:a")
    #expect(pref.storedRoute(for: "did:plc:a") == .privateCloudCompute)
    #expect(pref.resolvedRoute(for: "did:plc:a", cloudStatus: unavailable) == .onDevice)
  }

  @Test @MainActor func askCatbirdSettingsDefaultsAndPersistence() throws {
    let suiteName = "AskCatbirdSettingsTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let accountA = "did:plc:account-a"
    let accountB = "did:plc:account-b"
    let settings = AskCatbirdSettings(defaults: suite)

    #expect(settings.showThreadSummarizePill(for: accountA) == false)
    #expect(settings.showComposerWritingTools(for: accountA) == true)
    #expect(settings.offerCatchUpAfterTimeAway(for: accountA) == false)

    settings.setShowThreadSummarizePill(true, for: accountA)
    settings.setShowComposerWritingTools(false, for: accountA)
    settings.setOfferCatchUpAfterTimeAway(true, for: accountA)

    // Account B retains defaults and is unaffected by Account A's toggles.
    #expect(settings.showThreadSummarizePill(for: accountB) == false)
    #expect(settings.showComposerWritingTools(for: accountB) == true)
    #expect(settings.offerCatchUpAfterTimeAway(for: accountB) == false)

    let reloaded = AskCatbirdSettings(defaults: suite)
    #expect(reloaded.showThreadSummarizePill(for: accountA) == true)
    #expect(reloaded.showComposerWritingTools(for: accountA) == false)
    #expect(reloaded.offerCatchUpAfterTimeAway(for: accountA) == true)
    #expect(reloaded.showThreadSummarizePill(for: accountB) == false)
    #expect(reloaded.showComposerWritingTools(for: accountB) == true)
    #expect(reloaded.offerCatchUpAfterTimeAway(for: accountB) == false)

    reloaded.clear(for: accountA)
    #expect(reloaded.showThreadSummarizePill(for: accountA) == false)
    #expect(reloaded.showComposerWritingTools(for: accountA) == true)
    #expect(reloaded.offerCatchUpAfterTimeAway(for: accountA) == false)
  }

  @Test @MainActor func catchUpAbsenceWindowRequires8Hours20ItemsAndRespectsDismissal() throws {
    let suiteName = "AskCatbirdSettingsTests.\(UUID().uuidString)"
    let suite = try #require(UserDefaults(suiteName: suiteName))
    defer { suite.removePersistentDomain(forName: suiteName) }

    let settings = AskCatbirdSettings(defaults: suite)
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // Off by default even when away long enough with enough unread items.
    settings.recordFeedVisit(for: "did:plc:a", at: t0)
    #expect(!settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 25, now: t0.addingTimeInterval(9 * 3600)))

    settings.setOfferCatchUpAfterTimeAway(true, for: "did:plc:a")
    #expect(!settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 25, now: t0.addingTimeInterval(7 * 3600)))
    #expect(!settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 19, now: t0.addingTimeInterval(9 * 3600)))
    #expect(settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 25, now: t0.addingTimeInterval(9 * 3600)))

    // Account isolation: account B has neither opt-in nor recorded visit.
    settings.recordFeedVisit(for: "did:plc:b", at: t0)
    #expect(!settings.shouldOfferCatchUp(for: "did:plc:b", unreadCount: 40, now: t0.addingTimeInterval(9 * 3600)))

    // Dismissing suppresses until a newer feed visit + another 8h gap.
    settings.dismissCatchUp(for: "did:plc:a", at: t0.addingTimeInterval(9 * 3600 + 10))
    #expect(!settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 40, now: t0.addingTimeInterval(10 * 3600)))

    let t1 = t0.addingTimeInterval(10 * 3600 + 60)
    settings.recordFeedVisit(for: "did:plc:a", at: t1)
    #expect(!settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 40, now: t1.addingTimeInterval(4 * 3600)))
    #expect(settings.shouldOfferCatchUp(for: "did:plc:a", unreadCount: 20, now: t1.addingTimeInterval(8 * 3600)))
  }
}
