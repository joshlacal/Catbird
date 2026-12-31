import SwiftUI

/// Lightweight, non-blocking root-chrome banner that surfaces failed starter pack finalizations
/// outside `WelcomeOnboardingView` with `Try Again` and `Dismiss` actions.
/// Scoped to the receiving window's `ownedStarterPackFlowID` and active `appState.userDID`.
struct StarterPackJoinStatusBannerModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private struct ActiveFailure: Equatable {
    let flowID: UUID
    let packTitle: String
    let message: String
    let retryContext: StarterPackPendingContext
  }

  private var activeFailure: ActiveFailure? {
    guard !appState.onboardingManager.showWelcomeSheet, !sceneContext.isInvalidated,
      sceneContext.accountDID == appState.userDID, appState.ageAccess.allows(.generalContent),
      !appState.isAccountSwitchSuspended, !appState.isTransitioningAccounts,
      let ownedFlowID = sceneContext.ownedStarterPackFlowID,
      case .failed(let flowID, let accountDID, let packTitle, let message, let retryContext) =
        StarterPackOnboardingManager.shared.status,
      flowID == ownedFlowID,
      accountDID == appState.userDID
    else {
      return nil
    }
    return ActiveFailure(
      flowID: flowID,
      packTitle: packTitle,
      message: message,
      retryContext: retryContext
    )
  }

  private var readyJoin: StarterPackPendingContext? {
    StarterPackOnboardingManager.shared.readyJoin(appState: appState, scene: sceneContext)
  }

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        if let failure = activeFailure {
          CatbirdNotice(
            tone: .warning,
            title: Text(failure.packTitle),
            message: Text(failure.message),
            onDismiss: {
              Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
                StarterPackOnboardingManager.shared.dismissStatus(for: failure.flowID)
              }
            },
            actionTitle: Text("Try Again", comment: "Button retrying a failed starter pack join."),
            action: {
              retry(failure.retryContext)
            }
          )
          .catbirdElevation(.floating)
          .catbirdMeasure(.form)
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.sm)
          .transition(.move(edge: .top).combined(with: .opacity))
          .accessibilityIdentifier("starterPack.status.retryBanner")
        }
      }
      .catbirdAnimation(Motion.enter, value: activeFailure?.flowID)
      .onChange(of: readyJoin, initial: true) { _, pending in
        guard let pending else { return }
        StarterPackOnboardingManager.shared.startCoordinatedFinalization(
          appState: appState, scene: sceneContext, context: pending)
      }
      .onChange(of: appState.userDID) { oldDID, newDID in
        if oldDID != newDID {
          StarterPackOnboardingManager.shared.handleAccountSwitch(to: newDID)
        }
      }
  }

  private func retry(_ context: StarterPackPendingContext) {
    StarterPackOnboardingManager.shared.startCoordinatedFinalization(
      appState: appState, scene: sceneContext, context: context, retry: true)
  }
}
