import Foundation
import Testing

@testable import Catbird

/// The Circle AppView's consent screen is a full sign-in on the account's server. A
/// refusal from the AppView may ask for it again only when asking can change the answer.
@MainActor
@Suite("Circle AppView consent is not requested in a loop")
struct CircleAppViewConsentTests {
  private let did = "did:plc:consentowner"
  private let otherDID = "did:plc:consentother"

  private final class Clock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
  }

  private func makeCoordinator(clock: Clock = Clock()) -> CircleAppViewAuthCoordinator {
    CircleAppViewAuthCoordinator(
      baseURL: URL(string: "https://circles.example")!,
      callbackScheme: "blue.catbird",
      now: { clock.now }
    )
  }

  private func consent(_ coordinator: CircleAppViewAuthCoordinator, as did: String) {
    coordinator.beginAuthorizationForTesting(did: did)
    let callback = URL(string: "blue.catbird://oauth/circle-appview?did=\(did)")!
    #expect(coordinator.complete(callback: callback, expectedDID: did))
  }

  @Test func refusalWithNoGrantOnThisDeviceAsksForConsent() {
    let coordinator = makeCoordinator()

    #expect(coordinator.reportRefusal(for: did) == .consentNeeded)
    #expect(coordinator.needsAuthorization(for: did))
  }

  @Test func refusalRightAfterConsentDoesNotAskAgain() {
    let coordinator = makeCoordinator()
    consent(coordinator, as: did)

    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)
    #expect(coordinator.needsAuthorization(for: did) == false)
    // However often the refused call is retried, the answer is the same.
    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)
    #expect(coordinator.needsAuthorization(for: did) == false)
  }

  @Test func refusalOfAGrantThatWorkedAsksForConsentOnce() {
    let coordinator = makeCoordinator()
    consent(coordinator, as: did)
    coordinator.confirmGrant(for: did)

    #expect(coordinator.reportRefusal(for: did) == .consentNeeded)
    #expect(coordinator.needsAuthorization(for: did))

    consent(coordinator, as: did)
    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)
    #expect(coordinator.needsAuthorization(for: did) == false)
  }

  @Test func consentThatNeverWorkedCanBeRepeatedAfterTheRetryInterval() {
    let clock = Clock()
    let coordinator = makeCoordinator(clock: clock)
    consent(coordinator, as: did)
    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)

    clock.now += CircleAppViewAuthCoordinator.consentRetryInterval - 1
    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)

    clock.now += 1
    #expect(coordinator.reportRefusal(for: did) == .consentNeeded)
    #expect(coordinator.needsAuthorization(for: did))
  }

  @Test func refusalForAnotherAccountLeavesThisAccountsGrantAlone() {
    let coordinator = makeCoordinator()
    consent(coordinator, as: did)
    coordinator.confirmGrant(for: did)

    #expect(coordinator.reportRefusal(for: otherDID) == .consentNeeded)
    #expect(coordinator.needsAuthorization(for: did) == false)
  }

  @Test func confirmingAnotherAccountDoesNotConfirmThisOne() {
    let coordinator = makeCoordinator()
    consent(coordinator, as: did)
    coordinator.confirmGrant(for: otherDID)

    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)
  }

  @Test func accountInvalidationForgetsAnUnconfirmedConsent() {
    let coordinator = makeCoordinator()
    consent(coordinator, as: did)
    coordinator.invalidate(for: did)

    #expect(coordinator.needsAuthorization(for: did))
    #expect(coordinator.reportRefusal(for: did) == .consentNeeded)
  }

  @Test func emptyAccountInvalidationPreservesConfirmedGrants() {
    let coordinator = makeCoordinator()
    coordinator.confirmGrant(for: did)
    coordinator.confirmGrant(for: otherDID)

    NotificationCenter.default.post(name: .circleAccountInvalidated, object: nil)

    #expect(!coordinator.needsAuthorization(for: did))
    #expect(!coordinator.needsAuthorization(for: otherDID))
  }

  @Test func switchingClearsActiveConsentButRemembersOnlyConfirmedAccounts() {
    let suiteName = "blue.catbird.tests.circleSwitch.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let first = CircleAppViewAuthCoordinator(userDefaults: defaults)
    let account = "did:plc:switchconfirmed"
    consent(first, as: account)
    first.confirmGrant(for: account)
    for key in ["accountDID", "did"] {
      NotificationCenter.default.post(
        name: .circleAccountInvalidated, object: nil,
        userInfo: [key: account, "accountSwitch": true]
      )
      #expect(first.state == .idle)
      #expect(first.authorizedDID == nil)
      #expect(first.needsAuthorization(for: otherDID))
      #expect(!first.needsAuthorization(for: account))
    }

    let second = CircleAppViewAuthCoordinator(userDefaults: defaults)
    #expect(!second.needsAuthorization(for: account))
    #expect(second.needsAuthorization(for: otherDID))
    NotificationCenter.default.post(
      name: .circleAccountInvalidated, object: nil, userInfo: ["accountDID": account]
    )
    #expect(second.needsAuthorization(for: account))
    #expect(CircleAppViewAuthCoordinator(userDefaults: defaults).needsAuthorization(for: account))
  }

  @Test func confirmedGrantPersistsAcrossLaunchesAndClearsOnRefusalOrInvalidation() {
    let suiteName = "blue.catbird.tests.circleAppViewConsent.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let clock = Clock()
    let firstLaunch = CircleAppViewAuthCoordinator(
      baseURL: URL(string: "https://circles.example")!,
      callbackScheme: "blue.catbird",
      now: { clock.now },
      userDefaults: defaults
    )
    // Unconfirmed consent must NOT persist across launches.
    consent(firstLaunch, as: did)
    let afterUnconfirmedRestart = CircleAppViewAuthCoordinator(
      baseURL: URL(string: "https://circles.example")!,
      callbackScheme: "blue.catbird",
      now: { clock.now },
      userDefaults: defaults
    )
    #expect(afterUnconfirmedRestart.needsAuthorization(for: did))

    // Once the AppView honors the grant, it persists for that DID only.
    firstLaunch.confirmGrant(for: did)
    let secondLaunch = CircleAppViewAuthCoordinator(
      baseURL: URL(string: "https://circles.example")!,
      callbackScheme: "blue.catbird",
      now: { clock.now },
      userDefaults: defaults
    )
    #expect(secondLaunch.needsAuthorization(for: did) == false)
    #expect(secondLaunch.needsAuthorization(for: otherDID))

    // Refusing a persisted grant clears persistence and asks for consent once.
    #expect(secondLaunch.reportRefusal(for: did) == .consentNeeded)
    #expect(secondLaunch.needsAuthorization(for: did))
    let afterRefusalRestart = CircleAppViewAuthCoordinator(
      baseURL: URL(string: "https://circles.example")!,
      callbackScheme: "blue.catbird",
      now: { clock.now },
      userDefaults: defaults
    )
    #expect(afterRefusalRestart.needsAuthorization(for: did))

    // Re-confirming and then invalidating (logout/account removal) also clears persistence.
    consent(afterRefusalRestart, as: did)
    afterRefusalRestart.confirmGrant(for: did)
    afterRefusalRestart.invalidate(for: did)
    let afterLogoutRestart = CircleAppViewAuthCoordinator(
      baseURL: URL(string: "https://circles.example")!,
      callbackScheme: "blue.catbird",
      now: { clock.now },
      userDefaults: defaults
    )
    #expect(afterLogoutRestart.needsAuthorization(for: did))
  }

  @Test func unsolicitedCallbacksOutsideAuthorizingStateAreIgnored() {
    let clock = Clock()
    let coordinator = makeCoordinator(clock: clock)

    // .idle with an already-confirmed grant: unsolicited success and error callbacks are ignored.
    coordinator.confirmGrant(for: did)
    let successCallback = URL(string: "blue.catbird://oauth/circle-appview?did=\(did)")!
    let errorCallback = URL(string: "blue.catbird://oauth/circle-appview?error=access_denied&did=\(did)")!

    #expect(coordinator.complete(callback: successCallback, expectedDID: did) == false)
    #expect(coordinator.state == .idle)
    #expect(coordinator.authorizedDID == nil)
    #expect(coordinator.needsAuthorization(for: did) == false)

    #expect(coordinator.complete(callback: errorCallback, expectedDID: did) == false)
    #expect(coordinator.state == .idle)
    #expect(coordinator.authorizedDID == nil)
    #expect(coordinator.needsAuthorization(for: did) == false)
    #expect(coordinator.reportRefusal(for: did) == .consentNeeded)

    // .authorized: unsolicited error or other-DID callbacks do not alter state or retry window.
    consent(coordinator, as: did)
    #expect(coordinator.state == .authorized)
    #expect(coordinator.authorizedDID == did)

    let bareErrorCallback = URL(string: "blue.catbird://oauth/circle-appview?error=access_denied")!
    let otherSuccessCallback = URL(string: "blue.catbird://oauth/circle-appview?did=\(otherDID)")!
    #expect(coordinator.complete(callback: bareErrorCallback) == false)
    #expect(coordinator.complete(callback: otherSuccessCallback) == false)
    #expect(coordinator.state == .authorized)
    #expect(coordinator.authorizedDID == did)
    #expect(coordinator.reportRefusal(for: did) == .consentDidNotHelp)

    // .failed: unsolicited success callback is ignored.
    coordinator.beginAuthorizationForTesting(did: did)
    #expect(coordinator.complete(callback: bareErrorCallback, expectedDID: did) == true)
    #expect(coordinator.state == .failed("access_denied"))

    #expect(coordinator.complete(callback: successCallback, expectedDID: did) == false)
    #expect(coordinator.state == .failed("access_denied"))
    #expect(coordinator.authorizedDID == nil)
  }

  @Test func mismatchedDIDCallbacksDuringAuthorizingLeaveActiveFlowUntouched() {
    let coordinator = makeCoordinator()
    coordinator.beginAuthorizationForTesting(did: did)

    let wrongDIDSuccess = URL(string: "blue.catbird://oauth/circle-appview?did=\(otherDID)")!
    let wrongDIDError = URL(string: "blue.catbird://oauth/circle-appview?error=access_denied&did=\(otherDID)")!
    let matchingDIDSuccess = URL(string: "blue.catbird://oauth/circle-appview?did=\(did)")!

    #expect(coordinator.complete(callback: wrongDIDSuccess) == false)
    #expect(coordinator.state == .authorizing)
    #expect(coordinator.authorizingDID == did)
    #expect(coordinator.authorizedDID == nil)

    #expect(coordinator.complete(callback: wrongDIDError) == false)
    #expect(coordinator.state == .authorizing)
    #expect(coordinator.authorizingDID == did)
    #expect(coordinator.authorizedDID == nil)

    #expect(coordinator.complete(callback: matchingDIDSuccess, expectedDID: otherDID) == false)
    #expect(coordinator.state == .authorizing)
    #expect(coordinator.authorizingDID == did)
    #expect(coordinator.authorizedDID == nil)

    // Legitimate callback for the active authorizing DID completes cleanly.
    #expect(coordinator.complete(callback: matchingDIDSuccess, expectedDID: did) == true)
    #expect(coordinator.state == .authorized)
    #expect(coordinator.authorizedDID == did)
    #expect(coordinator.authorizingDID == nil)
  }

  @Test func freshAuthorizationAttemptIsNotRequestedAgain() {
    let clock = Clock()
    let coordinator = makeCoordinator(clock: clock)
    coordinator.beginAuthorizationForTesting(did: did)

    #expect(coordinator.needsAuthorization(for: did) == false)
    clock.now = clock.now.addingTimeInterval(CircleAppViewAuthCoordinator.duplicateRequestWindow - 1)
    #expect(coordinator.needsAuthorization(for: did) == false)
  }

  @Test func unfinishedAuthorizationAttemptCanBeRetried() {
    let clock = Clock()
    let coordinator = makeCoordinator(clock: clock)
    coordinator.beginAuthorizationForTesting(did: did)

    // A browser that was dismissed without a callback leaves the attempt unfinished. Once
    // it is older than a double tap, recovery must offer consent again instead of waiting.
    clock.now = clock.now.addingTimeInterval(CircleAppViewAuthCoordinator.duplicateRequestWindow + 1)
    #expect(coordinator.state == .authorizing)
    #expect(coordinator.needsAuthorization(for: did) == true)

    // A retry replaces the abandoned attempt and completes normally.
    coordinator.beginAuthorizationForTesting(did: did)
    #expect(coordinator.needsAuthorization(for: did) == false)
    let callback = URL(string: "blue.catbird://oauth/circle-appview?did=\(did)")!
    #expect(coordinator.complete(callback: callback, expectedDID: did))
    #expect(coordinator.state == .authorized)
  }
}
