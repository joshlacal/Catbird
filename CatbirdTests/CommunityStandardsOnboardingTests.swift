import Foundation
import Testing
@testable import Catbird

@Suite("Community Standards onboarding handoff", .serialized)
struct CommunityStandardsOnboardingTests {
  private struct IsolatedDefaults {
    let suiteName = "CommunityStandardsOnboardingTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
      defaults = UserDefaults(suiteName: suiteName)!
    }

    func cleanup() {
      defaults.removePersistentDomain(forName: suiteName)
    }
  }

  private static func freshDID(_ label: String) -> String {
    let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
    return "did:plc:\(label)\(suffix)"
  }

  @Test("Pre-sign-in acceptance on an already-accepted device records per-account acceptance for the new account")
  func preSignInAcceptanceTransfersToSecondaryAccount() {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let didA = Self.freshDID("primary")
    let didB = Self.freshDID("secondary")

    // Device & Account A already accepted the current version.
    CommunityStandards.recordAcceptanceBeforeSignIn(defaults: store.defaults)
    #expect(CommunityStandards.applyPendingAcceptanceIfNeeded(for: didA, defaults: store.defaults))
    #expect(CommunityStandards.hasDeviceAcceptedCurrentVersion(defaults: store.defaults))
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: didA, defaults: store.defaults))
    #expect(!CommunityStandards.hasAcceptedCurrentVersion(for: didB, defaults: store.defaults))

    // LoginView / StarterPackLandingView records pending acceptance when device meets agreementVersion.
    CommunityStandards.recordAcceptanceBeforeSignIn(defaults: store.defaults)

    // StartupPresentationCoordinator consumes pending acceptance for Account B.
    #expect(CommunityStandards.applyPendingAcceptanceIfNeeded(for: didB, defaults: store.defaults))
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: didB, defaults: store.defaults))
  }

  @Test("An already-accepted account does not consume a pending token intended for an incoming account")
  func alreadyAcceptedAccountDoesNotStealPendingToken() {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let didA = Self.freshDID("active")
    let didB = Self.freshDID("incoming")

    CommunityStandards.recordAcceptance(for: didA, defaults: store.defaults)
    CommunityStandards.recordAcceptanceBeforeSignIn(defaults: store.defaults)

    // Evaluating for Account A while it is still active keeps the token intact for Account B.
    #expect(CommunityStandards.applyPendingAcceptanceIfNeeded(for: didA, defaults: store.defaults))
    #expect(CommunityStandards.applyPendingAcceptanceIfNeeded(for: didB, defaults: store.defaults))
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: didB, defaults: store.defaults))
  }

  @Test("Pending acceptance is single-use and older device versions require re-acceptance")
  func singleUseConsumptionAndVersionEnforcement() {
    let store = IsolatedDefaults()
    defer { store.cleanup() }
    let didB = Self.freshDID("second")
    let didC = Self.freshDID("third")

    // Older version on device must not count as accepted.
    store.defaults.set(CommunityStandards.agreementVersion - 1, forKey: CommunityStandards.acceptedAgreementVersionKey)
    #expect(!CommunityStandards.hasDeviceAcceptedCurrentVersion(defaults: store.defaults))
    #expect(!CommunityStandards.applyPendingAcceptanceIfNeeded(for: didB, defaults: store.defaults))
    #expect(!CommunityStandards.hasAcceptedCurrentVersion(for: didB, defaults: store.defaults))

    // Accepting the new version before sign-in transfers to the next account only once.
    CommunityStandards.recordAcceptanceBeforeSignIn(defaults: store.defaults)
    #expect(CommunityStandards.hasDeviceAcceptedCurrentVersion(defaults: store.defaults))
    #expect(CommunityStandards.applyPendingAcceptanceIfNeeded(for: didB, defaults: store.defaults))
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: didB, defaults: store.defaults))

    // A subsequent account without a new pre-sign-in record still requires acceptance.
    #expect(!CommunityStandards.applyPendingAcceptanceIfNeeded(for: didC, defaults: store.defaults))
    #expect(!CommunityStandards.hasAcceptedCurrentVersion(for: didC, defaults: store.defaults))
  }
}
