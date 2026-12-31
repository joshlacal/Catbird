import CatbirdMLSCore
import OSLog
import SwiftUI

/// Coordinates safe account sign-out preflight checks across Settings and Profile:
/// refreshes MLS device approval state, explains that a sign-out keeps this device's encrypted
/// chats, offers erasing them instead, warns when erasing the sole approved device would strand
/// waiting devices, offers inline approval or Device Management review, resolves pending
/// unsaved settings, and performs `AppStateManager.shared.logout(erasingChats:)`.
@Observable
@MainActor
final class SignOutPreflightCoordinator {
  struct AlertMessage: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    var offersDeviceReview = false
  }

  private(set) var approvalState: DeviceApprovalState?
  var isPreparing = false
  private(set) var isApproving = false
  private(set) var isSigningOut = false
  var isRemovingInactiveAccount = false

  var isBusy: Bool { isPreparing || isApproving || isSigningOut || isRemovingInactiveAccount }

  var isConfirmingSignOut = false
  var isConfirmingInactiveRemoval = false
  var isShowingDevices = false
  var isConfirmingPendingSettings = false
  var alert: AlertMessage?

  var inactiveRemovalTarget: InactiveRemovalTarget?
  var inactiveApprovalState: DeviceApprovalState?
  var inactiveHasLocalMLSArtifacts = false
  var pendingInactiveRemovalCompletion: (@MainActor () -> Void)?

  private var signOutDID: String?
  private var signOutRevision: UInt64 = 0
  private var pendingSignOutDID: String?
  private var pendingErasesChats = false
  private var pendingCompletion: (@MainActor () -> Void)?
  @ObservationIgnored var customApproverForTesting: (@MainActor (_ targetDeviceId: String) async throws -> Void)?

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

  /// How the sign-out dialog names this device inside a sentence, such as "this iPhone".
  static var thisDeviceName: String { "this \(deviceKind)" }

  /// The erase button's title, such as "Sign Out and Erase Chats from This iPhone".
  static var eraseButtonTitle: String {
    "Sign Out and Erase Chats from This \(namedDeviceKind ?? "Device")"
  }

  private static var deviceKind: String { namedDeviceKind ?? "device" }

  /// The product name for this kind of device, or nil where there is none to show.
  static var namedDeviceKind: String? {
    switch PlatformDeviceInfo.userInterfaceIdiom {
    case .phone, .pad, .mac, .vision:
      return PlatformDeviceInfo.userInterfaceIdiom.description
    case .tv, .carPlay, .unknown:
      return nil
    }
  }

  /// What signing out, and erasing chats instead, does to encrypted chat on this account, from
  /// this device's approval. A sign-out keeps the device's chat identity, so only erasing can
  /// strand waiting devices or require the backup.
  nonisolated static func signOutMessage(
    for approval: DeviceApprovalState?,
    device: String = "this device"
  ) -> String {
    let keeps = "Your encrypted chats stay on \(device) and come back when you sign in again."
    guard let approval else {
      return "\(keeps) If you’re selling or handing off \(device), erase its chats instead."
    }
    switch approval {
    case .approved(let waiting, let otherApprovedCount) where otherApprovedCount == 0 && !waiting.isEmpty:
      let names = ListFormatter.localizedString(byJoining: waiting.map(\.displayName))
      let verb = waiting.count == 1 ? "is" : "are"
      return
        "\(keeps) \(names) \(verb) waiting for approval, and this is your only approved device. If you erase its chats first, you’ll need your backup passkey or recovery code to get back into encrypted chat."
    case .approved(_, let otherApprovedCount) where otherApprovedCount == 0:
      return
        "\(keeps) This is your only approved device, so if you erase its chats you’ll restore your backup with your passkey or recovery code to use encrypted chat again."
    case .askApprover, .approversQuiet, .noApprover:
      return
        "This device isn’t approved for encrypted chat yet. Signing out keeps its request waiting. Erasing its chats cancels the request, and signing back in starts it over."
    case .revoked:
      return
        "This device was removed from encrypted chat. If you’re selling or handing off \(device), erase what’s left of its chats."
    case .approved:
      return "\(keeps) If you’re selling or handing off \(device), erase its chats instead."
    }
  }

  fileprivate func confirmSignOut(
    using appState: AppState,
    erasingChats: Bool,
    fallbackCompletion: (@MainActor () -> Void)?
  ) {
    guard let did = signOutDID, SettingsAccountBoundary.isCurrent(did, revision: signOutRevision) else { return }
    if let pending = appState.appSettings.pendingChangesSummary {
      pendingSignOutDID = pending.accountDID
      pendingErasesChats = erasingChats
      isConfirmingPendingSettings = true
    } else {
      performSignOut(
        expectedDID: did,
        erasingChats: erasingChats,
        using: appState,
        fallbackCompletion: fallbackCompletion
      )
    }
  }

  /// Formats an approval failure before sign-out into a plain-language alert that confirms
  /// the user is still signed in and offers "Review Devices" when the active device limit is hit.
  nonisolated static func approvalFailureAlert(for error: Error, deviceName: String) -> AlertMessage {
    let failure = DeviceApprovalFailure(error: error, deviceName: deviceName)
    let title =
      failure.isDeviceLimitReached
      ? String(localized: "Device Limit Reached", comment: "Error title when sign-out device approval hits the limit.")
      : String(localized: "Couldn’t Approve Device", comment: "Error title when device approval fails.")
    let message = String(
      localized: "\(failure.message) You’re still signed in.",
      comment: "Error when approving a waiting device before sign-out fails — variable is the failure sentence."
    )
    return AlertMessage(title: title, message: message, offersDeviceReview: failure.isDeviceLimitReached)
  }

  func approveThenSignOut(
    _ device: DeviceApprovalPeer,
    using appState: AppState,
    fallbackCompletion: (@MainActor () -> Void)? = nil
  ) {
    guard !isApproving else { return }
    isApproving = true
    Task { @MainActor in
      defer { isApproving = false }
      do {
        if let customApprover = customApproverForTesting {
          try await customApprover(device.deviceId)
        } else {
          guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
            alert = AlertMessage(
              title: String(localized: "Couldn’t Sign Out", comment: "Error title when sign-out fails."),
              message: String(
                localized:
                  "Encrypted chat isn’t ready on this device, so \(device.displayName) wasn’t approved. You’re still signed in.",
                comment: "Error when approving a waiting device before sign-out fails because MLS isn't ready."
              )
            )
            return
          }
          try await coordinator.approveDevice(targetDeviceId: device.deviceId)
        }
      } catch {
        Logger(subsystem: "blue.catbird", category: "SignOutPreflight")
          .error("Failed to approve waiting device before sign-out: \(error.localizedDescription, privacy: .public)")
        alert = Self.approvalFailureAlert(for: error, deviceName: device.displayName)
        return
      }
      confirmSignOut(using: appState, erasingChats: false, fallbackCompletion: fallbackCompletion)
    }
  }

  fileprivate func resolvePendingSettingsAndSignOut(
    save: Bool,
    using appState: AppState,
    fallbackCompletion: (@MainActor () -> Void)?
  ) {
    guard let did = pendingSignOutDID, SettingsAccountBoundary.isCurrent(did, revision: signOutRevision) else { return }
    let revision = signOutRevision
    let erasingChats = pendingErasesChats
    pendingSignOutDID = nil
    pendingErasesChats = false
    Task { @MainActor in
      let result = await appState.appSettings.resolvePendingChanges(for: did, decision: save ? .save : .discard)
      if case .resolved = result, SettingsAccountBoundary.isCurrent(did, revision: revision) {
        performSignOut(
          expectedDID: did,
          erasingChats: erasingChats,
          using: appState,
          fallbackCompletion: fallbackCompletion
        )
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
    pendingErasesChats = false
  }

  private func performSignOut(
    expectedDID: String,
    erasingChats: Bool,
    using appState: AppState,
    fallbackCompletion: (@MainActor () -> Void)?
  ) {
    guard appState.userDID == expectedDID,
      SettingsAccountBoundary.isCurrent(expectedDID, revision: signOutRevision),
      !isSigningOut
    else { return }
    isSigningOut = true
    let completion = pendingCompletion ?? fallbackCompletion
    pendingCompletion = nil
    Task { @MainActor in
      await AppStateManager.shared.logout(erasingChats: erasingChats)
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
          approval.erasingChatsStrandsWaitingDevices,
          case .approved(let waiting, _) = approval
        {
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
          Button("Sign Out") {
            guard let appState = resolvedAppState else { return }
            coordinator.confirmSignOut(using: appState, erasingChats: false, fallbackCompletion: onSignedOut)
          }
        } else {
          Button("Sign Out") {
            guard let appState = resolvedAppState else { return }
            coordinator.confirmSignOut(using: appState, erasingChats: false, fallbackCompletion: onSignedOut)
          }
        }
        Button(SignOutPreflightCoordinator.eraseButtonTitle, role: .destructive) {
          guard let appState = resolvedAppState else { return }
          coordinator.confirmSignOut(using: appState, erasingChats: true, fallbackCompletion: onSignedOut)
        }
        Button("Stay", role: .cancel) {}
      } message: {
        Text(
          SignOutPreflightCoordinator.signOutMessage(
            for: coordinator.approvalState,
            device: SignOutPreflightCoordinator.thisDeviceName
          ))
      }
      .sheet(
        isPresented: $coordinator.isShowingDevices,
        onDismiss: {
          guard let appState = resolvedAppState else { return }
          Task { @MainActor in
            await coordinator.refreshApprovalState(using: appState)
          }
        }
      ) {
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
      ) { item in
        alertActions(for: item)
      } message: { item in
        Text(item.message)
      }
      .modifier(InactiveAccountRemovalPreflightModifier(coordinator: coordinator))
  }

  @ViewBuilder
  private func alertActions(for item: SignOutPreflightCoordinator.AlertMessage) -> some View {
    if item.offersDeviceReview {
      Button("Review Devices") {
        coordinator.isShowingDevices = true
      }
    }
    Button("OK", role: .cancel) {}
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
