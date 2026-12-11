import CatbirdMLSCore
import OSLog
import SwiftUI

/// Coordinates safe account sign-out preflight checks across Settings and Profile:
/// refreshes MLS device approval state, warns about waiting devices or signing out of the
/// sole approved encrypted-chat device, offers inline approval or Device Management review,
/// resolves pending unsaved settings, and performs `AppStateManager.shared.logout()`.
@Observable
@MainActor
final class SignOutPreflightCoordinator {
  struct AlertMessage: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
  }

  private(set) var approvalState: DeviceApprovalState?
  private(set) var isPreparing = false
  private(set) var isApproving = false
  private(set) var isSigningOut = false

  var isBusy: Bool { isPreparing || isApproving || isSigningOut }

  var isConfirmingSignOut = false
  var isShowingDevices = false
  var isConfirmingPendingSettings = false
  var alert: AlertMessage?

  private var signOutDID: String?
  private var signOutRevision: UInt64 = 0
  private var pendingSignOutDID: String?
  private var pendingCompletion: (@MainActor () -> Void)?

  init() {}

  /// Preloads device approval state (e.g. for displaying badges like "Waiting for Approval").
  func refreshApprovalState(using appState: AppState) async {
    let did = appState.userDID
    let revision = AppStateManager.shared.settingsAccountContextRevision
    let refreshed = await appState.loadDeviceApprovalState()
    guard appState.userDID == did, SettingsAccountBoundary.isCurrent(did, revision: revision) else { return }
    approvalState = refreshed
  }

  /// Refreshes the approval state first so the confirmation dialog never describes stale device status.
  func beginSignOut(using appState: AppState, onSignedOut: (@MainActor () -> Void)? = nil) {
    guard !isBusy else { return }
    let did = appState.userDID
    let revision = AppStateManager.shared.settingsAccountContextRevision
    pendingCompletion = onSignedOut
    isPreparing = true
    Task { @MainActor in
      defer { isPreparing = false }
      let refreshed = await appState.loadDeviceApprovalState()
      guard appState.userDID == did, SettingsAccountBoundary.isCurrent(did, revision: revision) else { return }
      approvalState = refreshed
      signOutDID = did
      signOutRevision = revision
      isConfirmingSignOut = true
    }
  }

  /// What signing out does to encrypted chat on this account, from this device's approval.
  nonisolated static func signOutMessage(for approval: DeviceApprovalState?) -> String {
    guard let approval else {
      return String(
        localized: "Signing out removes this device from encrypted chat. You can sign back in later.",
        comment: "Default sign-out confirmation message when device approval state is unknown."
      )
    }
    switch approval {
    case .approved(let waiting, let otherApprovedCount) where otherApprovedCount == 0 && !waiting.isEmpty:
      let names = ListFormatter.localizedString(byJoining: waiting.map(\.displayName))
      let verb = waiting.count == 1 ? "is" : "are"
      return "\(names) \(verb) waiting for approval, and this is your only approved device. If you sign out first, you’ll need your backup passkey or recovery code to get back into encrypted chat."
    case .approved(_, let otherApprovedCount) where otherApprovedCount == 0:
      return "This is your only approved device. When you sign back in, you’ll restore your backup with your passkey or recovery code to use encrypted chat again."
    case .askApprover, .approversQuiet, .noApprover:
      return "This device isn’t approved for encrypted chat yet. Signing out cancels its approval, and signing back in starts it over."
    case .approved, .revoked:
      return "Signing out removes this device from encrypted chat. You can sign back in later."
    }
  }

  fileprivate func confirmSignOut(using appState: AppState, fallbackCompletion: (@MainActor () -> Void)?) {
    guard let did = signOutDID, SettingsAccountBoundary.isCurrent(did, revision: signOutRevision) else { return }
    if let pending = appState.appSettings.pendingChangesSummary {
      pendingSignOutDID = pending.accountDID
      isConfirmingPendingSettings = true
    } else {
      performSignOut(expectedDID: did, using: appState, fallbackCompletion: fallbackCompletion)
    }
  }

  fileprivate func approveThenSignOut(
    _ device: DeviceApprovalPeer,
    using appState: AppState,
    fallbackCompletion: (@MainActor () -> Void)?
  ) {
    guard !isApproving else { return }
    isApproving = true
    Task { @MainActor in
      defer { isApproving = false }
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        alert = AlertMessage(
          title: String(localized: "Couldn’t Sign Out", comment: "Error title when sign-out fails."),
          message: String(
            localized: "Encrypted chat isn’t ready on this device, so \(device.displayName) wasn’t approved. You’re still signed in.",
            comment: "Error when approving a waiting device before sign-out fails because MLS isn't ready."
          )
        )
        return
      }
      do {
        try await coordinator.approveDevice(targetDeviceId: device.deviceId)
      } catch {
        Logger(subsystem: "blue.catbird", category: "SignOutPreflight")
          .error("Failed to approve waiting device before sign-out: \(error.localizedDescription, privacy: .public)")
        if let reason = UserFacingError.message(
          for: error,
          action: String(localized: "approve \(device.displayName)", comment: "Action phrase when approving a waiting device before sign-out fails")
        ) {
          alert = AlertMessage(
            title: String(localized: "Couldn’t Approve Device", comment: "Error title when device approval fails."),
            message: String(
              localized: "\(reason) You’re still signed in.",
              comment: "Error when approving a waiting device before sign-out fails — variable is the plain-language failure sentence."
            )
          )
        }
        return
      }
      confirmSignOut(using: appState, fallbackCompletion: fallbackCompletion)
    }
  }

  fileprivate func resolvePendingSettingsAndSignOut(
    save: Bool,
    using appState: AppState,
    fallbackCompletion: (@MainActor () -> Void)?
  ) {
    guard let did = pendingSignOutDID, SettingsAccountBoundary.isCurrent(did, revision: signOutRevision) else { return }
    let revision = signOutRevision
    pendingSignOutDID = nil
    Task { @MainActor in
      let result = await appState.appSettings.resolvePendingChanges(for: did, decision: save ? .save : .discard)
      if case .resolved = result, SettingsAccountBoundary.isCurrent(did, revision: revision) {
        performSignOut(expectedDID: did, using: appState, fallbackCompletion: fallbackCompletion)
      } else {
        alert = AlertMessage(
          title: String(localized: "Couldn’t Sign Out", comment: "Error title when sign-out fails."),
          message: String(
            localized: "Your settings are still pending. Stay in this account and try again.",
            comment: "Error when pending settings couldn't be resolved before sign-out."
          )
        )
      }
    }
  }

  fileprivate func cancelPendingSettings() {
    pendingSignOutDID = nil
  }

  private func performSignOut(
    expectedDID: String,
    using appState: AppState,
    fallbackCompletion: (@MainActor () -> Void)?
  ) {
    guard appState.userDID == expectedDID,
          SettingsAccountBoundary.isCurrent(expectedDID, revision: signOutRevision),
          !isSigningOut else { return }
    isSigningOut = true
    let completion = pendingCompletion ?? fallbackCompletion
    pendingCompletion = nil
    Task { @MainActor in
      await AppStateManager.shared.logout()
      isSigningOut = false
      completion?()
    }
  }
}

/// Attaches the shared sign-out preflight confirmation dialogs, waiting-device management sheet,
/// unsaved-settings dialog, and error alert to any view (e.g. `AccountSecuritySettingsView`,
/// `UnifiedProfileView`, `AccountSwitcherView`).
struct SignOutPreflightModifier: ViewModifier {
  @Environment(AppState.self) private var environmentAppState: AppState?
  @Bindable var coordinator: SignOutPreflightCoordinator
  let explicitAppState: AppState?
  let onSignedOut: (@MainActor () -> Void)?

  private var resolvedAppState: AppState? {
    explicitAppState ?? environmentAppState
  }

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        "Sign Out of This Account?",
        isPresented: $coordinator.isConfirmingSignOut,
        titleVisibility: .visible
      ) {
        if let approval = coordinator.approvalState,
           approval.signOutStrandsWaitingDevices,
           case .approved(let waiting, _) = approval {
          if waiting.count == 1, let device = waiting.first {
            Button("Approve \(device.displayName), Then Sign Out") {
              guard let appState = resolvedAppState else { return }
              coordinator.approveThenSignOut(device, using: appState, fallbackCompletion: onSignedOut)
            }
          } else {
            Button("Review Waiting Devices") {
              guard resolvedAppState != nil else { return }
              coordinator.isShowingDevices = true
            }
          }
          Button("Sign Out Without Approving", role: .destructive) {
            guard let appState = resolvedAppState else { return }
            coordinator.confirmSignOut(using: appState, fallbackCompletion: onSignedOut)
          }
        } else {
          Button("Sign Out", role: .destructive) {
            guard let appState = resolvedAppState else { return }
            coordinator.confirmSignOut(using: appState, fallbackCompletion: onSignedOut)
          }
        }
        Button("Stay", role: .cancel) {}
      } message: {
        Text(SignOutPreflightCoordinator.signOutMessage(for: coordinator.approvalState))
      }
      .sheet(isPresented: $coordinator.isShowingDevices, onDismiss: {
        guard let appState = resolvedAppState else { return }
        Task { @MainActor in
          await coordinator.refreshApprovalState(using: appState)
        }
      }) {
        if let appState = resolvedAppState {
          NavigationStack {
            DeviceManagementView(showsModalDoneButton: true)
          }
          .environment(appState)
        }
      }
      .confirmationDialog(
        "Unsaved Settings",
        isPresented: $coordinator.isConfirmingPendingSettings,
        titleVisibility: .visible
      ) {
        Button("Save & Sign Out") {
          guard let appState = resolvedAppState else {
            coordinator.cancelPendingSettings()
            return
          }
          coordinator.resolvePendingSettingsAndSignOut(save: true, using: appState, fallbackCompletion: onSignedOut)
        }
        Button("Discard & Sign Out", role: .destructive) {
          guard let appState = resolvedAppState else {
            coordinator.cancelPendingSettings()
            return
          }
          coordinator.resolvePendingSettingsAndSignOut(save: false, using: appState, fallbackCompletion: onSignedOut)
        }
        Button("Stay", role: .cancel) {
          coordinator.cancelPendingSettings()
        }
      } message: {
        Text("Save or discard this account’s pending changes before signing out.")
      }
      .alert(
        coordinator.alert?.title ?? "",
        isPresented: Binding(
          get: { coordinator.alert != nil },
          set: { if !$0 { coordinator.alert = nil } }
        ),
        presenting: coordinator.alert
      ) { _ in
        Button("OK", role: .cancel) {}
      } message: { item in
        Text(item.message)
      }
  }
}

extension View {
  /// Installs the shared sign-out preflight dialogs (waiting devices, sole-approved-device warning,
  /// unsaved settings resolution, and logout execution). Trigger sign-out via
  /// `coordinator.beginSignOut(using: appState)`.
  func signOutPreflight(
    coordinator: SignOutPreflightCoordinator,
    appState: AppState? = nil,
    onSignedOut: (@MainActor () -> Void)? = nil
  ) -> some View {
    modifier(
      SignOutPreflightModifier(
        coordinator: coordinator,
        explicitAppState: appState,
        onSignedOut: onSignedOut
      )
    )
  }
}
