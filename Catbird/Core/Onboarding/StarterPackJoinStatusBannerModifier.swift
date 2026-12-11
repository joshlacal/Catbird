import SwiftUI

/// Lightweight, non-blocking root-chrome banner that surfaces a dismissible `CatbirdNotice`
/// with a `Try Again` action when starter pack finalization fails outside `WelcomeOnboardingView`.
/// Scoped to the receiving window (`sceneContext.ownedStarterPackFlowID`) and active account DID,
/// and cleared automatically on account switch or explicit dismissal.
struct StarterPackJoinStatusBannerModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private struct ActiveFailure: Equatable {
    let flowID: UUID
    let packTitle: String
    let message: String
    let retryContext: StarterPackPendingContext
  }

  private var activeFailure: ActiveFailure? {
    guard !appState.onboardingManager.showWelcomeSheet else { return nil }
    guard case .failed(let flowID, let accountDID, let packTitle, let message, let retryContext) = StarterPackOnboardingManager.shared.status,
          accountDID == appState.userDID,
          sceneContext.ownedStarterPackFlowID == flowID else {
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
            actionTitle: Text("Try Again"),
            action: {
              guard let client = appState.atProtoClient else { return }
              StarterPackOnboardingManager.shared.startCoordinatedFinalization(
                client: client,
                appState: appState,
                context: failure.retryContext
              )
            },
            onDismiss: {
              Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
                StarterPackOnboardingManager.shared.dismissStatus(forFlowID: failure.flowID)
                if sceneContext.ownedStarterPackFlowID == failure.flowID {
                  sceneContext.ownedStarterPackFlowID = nil
                }
              }
            }
          )
          .background(catbirdTheme.surface(.elevated), in: Radius.md.shape)
          .catbirdElevation(.floating)
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.sm)
          .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
          .accessibilityIdentifier("starterPack.rootStatusBanner")
        }
      }
      .catbirdAnimation(Motion.enter, value: activeFailure?.flowID)
      .onChange(of: appState.userDID) { oldDID, newDID in
        if oldDID != newDID {
          StarterPackOnboardingManager.shared.handleAccountChange(to: newDID)
        }
      }
  }
}
