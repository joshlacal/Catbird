import Foundation
import OSLog

// MARK: - Share Extension URL Handoff

extension CatbirdApp {
  /// Handles `blue.catbird://share` and `blue.catbird://share?account=<did>` deep links from
  /// the Share Extension. When the staged payload belongs to another known signed-in account,
  /// switches to that account before importing the draft into the composer.
  @MainActor
  func handleShareURL(_ url: URL, components: URLComponents, in scene: SceneWindowState) {
    guard !appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle) else {
      return
    }
    guard let appState = self.appState else {
      scene.retainLaunchURL(url)
      return
    }

    let requestedAccountDID = components.queryItems?.first(where: { $0.name == "account" })?.value
    if let targetDID = IncomingSharedDraftHandler.pendingShareAccountSwitchTarget(
      requestedAccountDID: requestedAccountDID,
      activeAccountDID: appState.userDID
    ) {
      Task { @MainActor in
        let outcome = await appStateManager.switchAccount(to: targetDID)
        if case .failed = outcome {
          logger.error("Share deep link could not switch to the requested account")
        }
        appStateManager.presentAccountSwitchOutcome(outcome)
        if appStateManager.lifecycle.appState?.userDID == targetDID {
          IncomingSharedDraftHandler.importIfAvailable(preferredSceneID: scene.sceneID)
        }
      }
      return
    }

    IncomingSharedDraftHandler.importIfAvailable(preferredSceneID: scene.sceneID)
  }
}
