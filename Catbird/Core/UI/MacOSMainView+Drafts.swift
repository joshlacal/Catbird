#if os(macOS)
  import SwiftUI

  extension MacOSMainView {
    func openDrafts() {
      guard !isContentConcealedByAppLock else { return }
      showingDrafts = true
    }

    func openComposerRestoring(_ draft: DraftPostViewModel) {
      guard !sceneContext.isInvalidated else { return }
      do {
        let session = sceneContext.composerEditingSession
        let claim = try session.restoreSaved(draft)
        showingDrafts = false
        Task { @MainActor in
          // Allow the Drafts sheet dismissal to finish before presenting the composer.
          try? await Task.sleep(for: .milliseconds(250))
          guard !sceneContext.isInvalidated, session.isCurrent(claim) else { return }
          sceneContext.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
        }
      } catch {
        let message =
          UserFacingError.message(
            for: error,
            action: String(
              localized: "open your saved draft",
              comment: "Action phrase when restoring a saved post draft fails."
            )
          )
          ?? String(
            localized: "Couldn’t open this saved draft right now. Please try again.",
            comment: "Fallback error when restoring a saved post draft fails."
          )
        appState.toastManager.show(
          ToastItem(message: message, icon: "exclamationmark.triangle.fill")
        )
      }
    }
  }
#endif
