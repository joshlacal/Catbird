import SwiftUI

/// What an error view offers when a custom server is not authorized by the session.
extension ErrorStateView {
  var compactTitle: String? {
    guard let title, !title.isEmpty else { return nil }
    return title
  }

  var compactActionTitle: String? {
    switch actionMode {
    case .signInAndRetry, .signInOnly:
      return String(
        localized: "Sign In Again", comment: "Primary recovery button in compact error banner when sign-in is required."
      )
    case .retryOnly:
      return String(localized: "Try Again", comment: "Retry button in compact error banner.")
    case .none:
      return nil
    }
  }

  var compactAction: (() -> Void)? {
    switch actionMode {
    case .signInAndRetry, .signInOnly:
      return {
        Task { @MainActor in
          performSignIn()
        }
      }
    case .retryOnly:
      return retryAction
    case .none:
      return nil
    }
  }

  var compactServerRecovery: some View {
    HStack(spacing: Space.sm) {
      Button("Reset to Bluesky") {
        performResetServersToBluesky()
      }
      .disabled(isResettingServers || isSigningIn)
      .buttonStyle(.catbird(.primary, size: .sm, isLoading: isResettingServers))

      if sceneContext != nil {
        Button("Open Servers Settings") {
          openServersSettings()
        }
        .disabled(isResettingServers || isSigningIn)
        .buttonStyle(.catbird(.tonal, size: .sm))
      }

      if actionMode == .signInAndRetry, let retryAction {
        Button("Try Again") {
          retryAction()
        }
        .disabled(isSigningIn || isResettingServers)
        .buttonStyle(.catbird(.quiet, size: .sm))
      }
    }
  }

  var serverRecoveryButtons: some View {
    VStack(spacing: Space.sm) {
      Button("Reset to Bluesky") {
        performResetServersToBluesky()
      }
      .disabled(isResettingServers || isSigningIn)
      .buttonStyle(.catbird(.primary, size: .md, isLoading: isResettingServers))

      if sceneContext != nil {
        Button("Open Servers Settings") {
          openServersSettings()
        }
        .disabled(isResettingServers || isSigningIn)
        .buttonStyle(.catbird(.tonal, size: .md))
      }

      if actionMode == .signInAndRetry || actionMode == .signInOnly {
        Button("Sign In Again") {
          performSignIn()
        }
        .disabled(isSigningIn || isResettingServers)
        .buttonStyle(.catbird(.tonal, size: .md, isLoading: isSigningIn))
      }

      if let retryAction {
        Button("Try Again") {
          retryAction()
        }
        .disabled(isSigningIn || isResettingServers)
        .buttonStyle(.catbird(.quiet, size: .md))
      }
    }
  }

  @MainActor
  private func openServersSettings() {
    sceneContext?.navigationManager.settingsPresenter?(.servers)
  }

  @MainActor
  private func performResetServersToBluesky() {
    guard !isResettingServers, let appState = appStateManager?.lifecycle.appState else {
      openServersSettings()
      return
    }
    isResettingServers = true
    Task { @MainActor in
      defer { self.isResettingServers = false }
      let didReset = await appState.resetServersToBlueskyDefaults()
      if didReset {
        self.retryAction?()
      }
    }
  }
}
