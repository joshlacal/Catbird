import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Multi-account onboarding gates and switcher dismissal", .serialized)
@MainActor
struct MultiAccountOnboardingGateTests {
  private let primaryDID = "did:plc:primary0000000000000000"
  private let secondaryDID = "did:plc:second00000000000000000"

  private func makeIsolatedDefaults() -> (defaults: UserDefaults, name: String) {
    let name = "MultiAccountOnboardingGateTests-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
  }

  // MARK: - Community Standards Pre-Sign-In Handoff

  @Test("Already-accepted device records pending acceptance and resolves secondary account without modal")
  func acceptedDeviceResolvesSecondaryAccountWithoutModal() {
    let (defaults, suiteName) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    CommunityStandards.recordAcceptance(for: primaryDID, defaults: defaults)
    #expect(CommunityStandards.hasAcceptedCurrentVersionOnDevice(defaults: defaults))
    #expect(!CommunityStandards.hasAcceptedCurrentVersion(for: secondaryDID, defaults: defaults))

    let canProceed = CommunityStandards.recordPendingAcceptanceIfDeviceAccepted(defaults: defaults)
    #expect(canProceed)

    let resolved = CommunityStandards.resolveAcceptance(for: secondaryDID, defaults: defaults)
    #expect(resolved)
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: secondaryDID, defaults: defaults))
  }

  @Test("Evaluating an already-accepted primary account does not consume pending acceptance meant for a new account")
  func alreadyAcceptedAccountDoesNotConsumePendingToken() {
    let (defaults, suiteName) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    CommunityStandards.recordAcceptance(for: primaryDID, defaults: defaults)
    CommunityStandards.recordAcceptanceBeforeSignIn(defaults: defaults)

    // Primary account already accepted; resolving it must leave the pending token intact.
    #expect(CommunityStandards.resolveAcceptance(for: primaryDID, defaults: defaults))

    // Secondary account then consumes the pending token and records its own acceptance.
    #expect(CommunityStandards.resolveAcceptance(for: secondaryDID, defaults: defaults))
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: secondaryDID, defaults: defaults))
  }

  @Test("Outdated device agreement version requires explicit agreement before sign-in and at startup")
  func outdatedDeviceVersionRequiresAgreement() {
    let (defaults, suiteName) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(CommunityStandards.agreementVersion - 1, forKey: CommunityStandards.acceptedAgreementVersionKey)

    #expect(!CommunityStandards.hasAcceptedCurrentVersionOnDevice(defaults: defaults))
    #expect(!CommunityStandards.recordPendingAcceptanceIfDeviceAccepted(defaults: defaults))
    #expect(!CommunityStandards.resolveAcceptance(for: secondaryDID, defaults: defaults))
    #expect(!CommunityStandards.hasAcceptedCurrentVersion(for: secondaryDID, defaults: defaults))
  }

  @Test("Accepting an updated agreement before sign-in avoids a second post-login prompt")
  func explicitPreSignInAcceptanceAvoidsPostLoginPrompt() {
    let (defaults, suiteName) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(CommunityStandards.agreementVersion - 1, forKey: CommunityStandards.acceptedAgreementVersionKey)
    #expect(!CommunityStandards.hasAcceptedCurrentVersionOnDevice(defaults: defaults))

    // User taps Agree in CommunityStandardsAgreementView before sign-in.
    CommunityStandards.recordAcceptanceBeforeSignIn(defaults: defaults)
    #expect(CommunityStandards.hasAcceptedCurrentVersionOnDevice(defaults: defaults))
    #expect(CommunityStandards.resolveAcceptance(for: secondaryDID, defaults: defaults))
    #expect(CommunityStandards.hasAcceptedCurrentVersion(for: secondaryDID, defaults: defaults))
  }

  // MARK: - AccountSwitcherView Add Account Dismissal Gating

  @Test("Switcher dismisses only after LoginView closes, accounts reload, transition ends, and new DID is active")
  func switcherDismissesOnlyWhenTransitionAndReloadComplete() {
    var state = AccountSwitcherAddAccountCompletionState()
    state.beginAddAccount()

    let detected = state.handleAuthStateChange(
      from: .authenticating(progress: .finalizing),
      to: .authenticated(userDID: secondaryDID)
    )
    #expect(detected == secondaryDID)

    // Still waiting for LoginView sheet to close, account reload, and transition completion.
    #expect(
      !state.shouldDismiss(
        showsDismissButton: true,
        isAddingAccountSheetPresented: true,
        isTransitioning: true,
        isLifecycleAuthenticated: false,
        lifecycleUserDID: primaryDID,
        authStateUserDID: secondaryDID
      )
    )

    state.handleAddAccountSheetDismissed()
    #expect(state.targetDID == secondaryDID)

    // Still waiting for account list reload.
    #expect(
      !state.shouldDismiss(
        showsDismissButton: true,
        isAddingAccountSheetPresented: false,
        isTransitioning: false,
        isLifecycleAuthenticated: true,
        lifecycleUserDID: secondaryDID,
        authStateUserDID: secondaryDID
      )
    )

    state.markAccountsReloaded(for: secondaryDID)

    // Still waiting while AppStateManager is transitioning.
    #expect(
      !state.shouldDismiss(
        showsDismissButton: true,
        isAddingAccountSheetPresented: false,
        isTransitioning: true,
        isLifecycleAuthenticated: true,
        lifecycleUserDID: secondaryDID,
        authStateUserDID: secondaryDID
      )
    )

    // Still waiting if lifecycle is still on the previous account.
    #expect(
      !state.shouldDismiss(
        showsDismissButton: true,
        isAddingAccountSheetPresented: false,
        isTransitioning: false,
        isLifecycleAuthenticated: true,
        lifecycleUserDID: primaryDID,
        authStateUserDID: secondaryDID
      )
    )

    // Ready to dismiss once sheet is closed, accounts reloaded, transition finished, and new DID is active.
    #expect(
      state.shouldDismiss(
        showsDismissButton: true,
        isAddingAccountSheetPresented: false,
        isTransitioning: false,
        isLifecycleAuthenticated: true,
        lifecycleUserDID: secondaryDID,
        authStateUserDID: secondaryDID
      )
    )

    // Embedded signed-out switcher (showsDismissButton == false) must not call dismiss().
    #expect(
      !state.shouldDismiss(
        showsDismissButton: false,
        isAddingAccountSheetPresented: false,
        isTransitioning: false,
        isLifecycleAuthenticated: true,
        lifecycleUserDID: secondaryDID,
        authStateUserDID: secondaryDID
      )
    )
  }

  @Test("Cancelling or failing Add Account keeps AccountSwitcherView open")
  func cancelledOrFailedAddAccountDoesNotDismissSwitcher() {
    var cancelledState = AccountSwitcherAddAccountCompletionState()
    cancelledState.beginAddAccount()
    #expect(
      cancelledState.handleAuthStateChange(
        from: .authenticating(progress: .waitingForCallback),
        to: .unauthenticated
      ) == nil
    )
    cancelledState.handleAddAccountSheetDismissed()
    #expect(cancelledState.targetDID == nil)
    #expect(!cancelledState.isAwaitingAddAccount)
    #expect(
      !cancelledState.shouldDismiss(
        showsDismissButton: true,
        isAddingAccountSheetPresented: false,
        isTransitioning: false,
        isLifecycleAuthenticated: true,
        lifecycleUserDID: primaryDID,
        authStateUserDID: primaryDID
      )
    )

    var failedState = AccountSwitcherAddAccountCompletionState()
    failedState.beginAddAccount()
    #expect(
      failedState.handleAuthStateChange(
        from: .authenticating(progress: .exchangingTokens),
        to: .error(message: "Synthetic OAuth error")
      ) == nil
    )
    failedState.handleAddAccountSheetDismissed()
    #expect(failedState.targetDID == nil)
    #expect(!failedState.isAwaitingAddAccount)
  }

  @Test("Direct LoginView completion callback and auth state observation deduplicate cleanly")
  func directCallbackAndAuthStateChangeDeduplicate() {
    var state = AccountSwitcherAddAccountCompletionState()
    state.beginAddAccount()

    #expect(state.recordAuthenticated(did: secondaryDID))
    #expect(
      state.handleAuthStateChange(
        from: .authenticating(progress: .finalizing),
        to: .authenticated(userDID: secondaryDID)
      ) == nil
    )
    #expect(state.targetDID == secondaryDID)
  }

  // MARK: - SceneNavigationContext Modal Blocking

  @Test("SceneNavigationContext reports open account switcher via binding and host registration")
  func sceneNavigationContextTracksAccountSwitcherPresentation() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: primaryDID, client: client)
    let context = SceneNavigationContext(appState: appState, sceneID: UUID())

    #expect(!context.isAccountSwitcherPresented)

    context.presentAccountSwitcher()
    #expect(context.isAccountSwitcherPresented)

    context.showingAccountSwitcher = false
    #expect(!context.isAccountSwitcherPresented)

    context.registerAccountSwitcherPresented()
    #expect(context.isAccountSwitcherPresented)

    context.unregisterAccountSwitcherPresented()
    #expect(!context.isAccountSwitcherPresented)

    context.registerAccountSwitcherPresented()
    context.presentAccountSwitcher()
    context.invalidate()
    #expect(!context.isAccountSwitcherPresented)
  }
}
