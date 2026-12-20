import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Account switcher add-account completion and modal blocking", .serialized)
@MainActor
struct AccountSwitcherAddAccountCompletionTests {
  private let accountA = "did:plc:alice000000000000000000"
  private let accountB = "did:plc:bob00000000000000000000"

  // MARK: - Add Account Auto-Dismiss Policy

  @Test("Dismisses only after LoginView closes, accounts reload, transition finishes, and the new account is active")
  func dismissesOnlyWhenFullyReady() {
    // Still presenting modal LoginView.
    #expect(!AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: true,
      pendingAddedAccountDID: accountB,
      reloadedAddedAccountDID: accountB,
      isAddingAccount: true,
      isTransitioning: false,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountB,
      authStateUserDID: accountB
    ))

    // Account list has not finished reloading for the new account.
    #expect(!AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: true,
      pendingAddedAccountDID: accountB,
      reloadedAddedAccountDID: nil,
      isAddingAccount: false,
      isTransitioning: false,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountB,
      authStateUserDID: accountB
    ))

    // AppStateManager is still transitioning to the new account.
    #expect(!AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: true,
      pendingAddedAccountDID: accountB,
      reloadedAddedAccountDID: accountB,
      isAddingAccount: false,
      isTransitioning: true,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountB,
      authStateUserDID: accountB
    ))

    // Lifecycle is still showing the previous account.
    #expect(!AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: true,
      pendingAddedAccountDID: accountB,
      reloadedAddedAccountDID: accountB,
      isAddingAccount: false,
      isTransitioning: false,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountA,
      authStateUserDID: accountB
    ))

    // All conditions met -> dismisses the switcher.
    #expect(AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: true,
      pendingAddedAccountDID: accountB,
      reloadedAddedAccountDID: accountB,
      isAddingAccount: false,
      isTransitioning: false,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountB,
      authStateUserDID: accountB
    ))
  }

  @Test("Does not dismiss when embedded without a dismiss button or when add-account was cancelled or failed")
  func doesNotDismissWhenEmbeddedOrCancelled() {
    // Embedded signed-out switcher (showsDismissButton == false).
    #expect(!AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: false,
      pendingAddedAccountDID: accountB,
      reloadedAddedAccountDID: accountB,
      isAddingAccount: false,
      isTransitioning: false,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountB,
      authStateUserDID: accountB
    ))

    // Cancelled or failed add-account never sets pendingAddedAccountDID.
    #expect(!AccountSwitcherAddAccountCompletionPolicy.shouldDismiss(
      showsDismissButton: true,
      pendingAddedAccountDID: nil,
      reloadedAddedAccountDID: nil,
      isAddingAccount: false,
      isTransitioning: false,
      lifecycleIsAuthenticated: true,
      lifecycleUserDID: accountA,
      authStateUserDID: accountA
    ))
  }

  // MARK: - SceneNavigationContext Account Switcher Modal Blocking

  @Test("SceneNavigationContext reports open account switchers from both scene sheets and local sheets")
  func sceneContextTracksAccountSwitcherPresentation() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: accountA, client: client)
    let context = SceneNavigationContext(appState: appState, sceneID: UUID())

    #expect(!context.isAccountSwitcherPresented)

    // Scene-level switcher sheet.
    context.presentAccountSwitcher()
    #expect(context.showingAccountSwitcher)
    #expect(context.isAccountSwitcherPresented)

    context.showingAccountSwitcher = false
    #expect(!context.isAccountSwitcherPresented)

    // Local switcher sheet (e.g. MacOSMainView or SettingsView).
    let localID = UUID()
    context.registerPresentedAccountSwitcher(localID)
    #expect(context.isAccountSwitcherPresented)

    context.unregisterPresentedAccountSwitcher(localID)
    #expect(!context.isAccountSwitcherPresented)

    // Invalidating the scene clears all presentation state and rejects new registrations.
    context.presentAccountSwitcher()
    context.registerPresentedAccountSwitcher(localID)
    context.invalidate()
    #expect(!context.showingAccountSwitcher)
    #expect(!context.isAccountSwitcherPresented)

    context.registerPresentedAccountSwitcher(UUID())
    #expect(!context.isAccountSwitcherPresented)
  }
}
