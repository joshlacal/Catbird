import Foundation
import Petrel

extension StarterPackOnboardingManager {
  func activateLanding(flowID: UUID) {
    guard joinAccountDID == nil else { return }
    if let pendingContext, pendingContext.flowID != flowID {
      self.pendingContext = nil
    }
    setActiveFlowID(flowID)
  }

  /// A sheet can finish dismissing after a different window has begun a join.
  func dismissLanding(flowID: UUID) {
    guard joinAccountDID == nil else { return }
    if activeFlowID == flowID { setActiveFlowID(nil) }
    if pendingContext?.flowID == flowID { pendingContext = nil }
  }

  /// A stored pack describes the request. The authenticated window supplies
  /// its authority. A fresh window must never pick up another window's pack.
  func pendingJoin(
    flowID: UUID?, viewer: String, signupReady: Bool, retry: Bool = false
  ) -> StarterPackPendingContext? {
    guard let flowID, flowID == activeFlowID, joinAccountDID == viewer,
      let pendingContext, pendingContext.flowID == flowID,
      signupReady || pendingContext.entryIntent == .existingAccountLogin
    else { return nil }
    if retry {
      guard case .failed(_, _, _, _, let failed) = status, failed == pendingContext,
        status.matches(flowID: flowID, accountDID: viewer)
      else { return nil }
    } else if status != .idle {
      return nil
    }
    return pendingContext
  }

  func readyJoin(
    appState: AppState, scene: SceneNavigationContext, retry: Bool = false
  ) -> StarterPackPendingContext? {
    guard !scene.isInvalidated, scene.accountDID == appState.userDID,
      appState.atProtoClient != nil, !appState.isAccountSwitchSuspended, !appState.isTransitioningAccounts,
      appState.ageAccess.allows(.generalContent), !appState.onboardingManager.isSignupQueued
    else { return nil }

    let onboarding = appState.onboardingManager
    // The startup coordinator checks the signup queue before presenting Welcome.
    let ready = onboarding.showWelcomeSheet || onboarding.hasCompletedWelcome(for: scene.accountDID)
    return pendingJoin(
      flowID: scene.ownedStarterPackFlowID, viewer: scene.accountDID, signupReady: ready, retry: retry)
  }

  func startCoordinatedFinalization(
    appState: AppState, scene: SceneNavigationContext, context: StarterPackPendingContext, retry: Bool = false
  ) {
    let viewer = scene.accountDID
    Task { @MainActor [weak self] in
      guard let self, let client = appState.atProtoClient,
        self.readyJoin(appState: appState, scene: scene, retry: retry) == context
      else { return }
      _ = try? await self.finalize(
        context: context, accountDID: viewer,
        operation: {
          // The account switch barrier prevents a shared client's credentials
          // changing during a member follow, pin update or profile write.
          try await appState.performSettingsAccountOperation {
            guard try await client.getDid() == viewer, appState.atProtoClient === client else {
              throw AccountServiceWork.BarrierError.accountChanged
            }
            return try await self.performFinalization(
              client: client, appState: appState, context: context, accountDID: viewer)
          }
        },
        onSuccess: { result, packTitle in
          guard appState.userDID == viewer, !appState.onboardingManager.showWelcomeSheet else { return }
          appState.toastManager.show(
            ToastItem(
              message: Self.completionToastMessage(for: result, packTitle: packTitle),
              icon: "checkmark.circle.fill", duration: 4.0))
        })
    }
  }

  func checkJoin(_ context: StarterPackPendingContext, viewer: String, appState: AppState) throws {
    try Task.checkCancellation()
    guard pendingContext == context, activeFlowID == context.flowID, joinAccountDID == viewer,
      AppStateManager.shared.lifecycle.appState === appState, appState.userDID == viewer,
      !appState.isAccountSwitchSuspended, !appState.isTransitioningAccounts,
      appState.ageAccess.allows(.generalContent), !appState.onboardingManager.isSignupQueued
    else { throw AccountServiceWork.BarrierError.accountChanged }
  }

  func pinStarterFeeds(
    _ feeds: [String], appState: AppState, context: StarterPackPendingContext, accountDID: String
  ) async throws -> Int {
    guard !feeds.isEmpty else { return 0 }
    let preferences = try await appState.preferencesManager.getPreferences()
    var pinned = preferences.pinnedFeeds
    let originalCount = pinned.count
    for uri in feeds where !pinned.contains(uri) {
      pinned.append(uri)
    }
    guard pinned.count != originalCount else { return 0 }
    try checkJoin(context, viewer: accountDID, appState: appState)
    try await appState.preferencesManager.setPinnedFeeds(pinned)
    return pinned.count - originalCount
  }
}
