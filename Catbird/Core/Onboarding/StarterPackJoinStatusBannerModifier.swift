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
    guard !appState.onboardingManager.showWelcomeSheet,
          let ownedFlowID = sceneContext.ownedStarterPackFlowID,
          case .failed(let flowID, let accountDID, let packTitle, let message, let retryContext) =
            StarterPackOnboardingManager.shared.status,
          flowID == ownedFlowID,
          accountDID == appState.userDID else {
      return nil
    }
    return ActiveFailure(
      flowID: flowID,
      packTitle: packTitle,
      message: message,
      retryContext: retryContext
    )
  }

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        if let failure = activeFailure {
          CatbirdNotice(
            tone: .warning,
            title: Text(failure.packTitle),
            message: Text(failure.message),
            actionTitle: Text("Try Again", comment: "Button retrying a failed starter pack join."),
            action: {
              retry(failure.retryContext)
            },
            onDismiss: {
              Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
                StarterPackOnboardingManager.shared.dismissStatus(for: failure.flowID)
              }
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
      .onChange(of: appState.userDID) { oldDID, newDID in
        if oldDID != newDID {
          StarterPackOnboardingManager.shared.handleAccountSwitch(to: newDID)
        }
      }
  }

  private func retry(_ context: StarterPackPendingContext) {
    guard let client = appState.atProtoClient else { return }
    StarterPackOnboardingManager.shared.startCoordinatedFinalization(
      client: client,
      appState: appState,
      context: context
    )
  }
}
