import CatbirdMLSCore
import OSLog
import SwiftUI

// MARK: - Inactive Account Removal Preflight

extension SignOutPreflightCoordinator {
  /// Identifies the inactive account being confirmed for removal from the switcher.
  struct InactiveRemovalTarget: Equatable, Sendable {
    let did: String
    let handle: String
  }

  /// Injectable dependencies for inactive-account removal preflight, allowing unit tests to
  /// exercise cached state, unloaded secondary lookups, and timeout fallbacks deterministically.
  struct InactiveRemovalPreflightDependencies {
    var timeoutSeconds: TimeInterval
    var lookupCachedAppState: @MainActor (String) -> AppState?
    var hasLocalArtifacts: @Sendable (String) -> Bool
    var loadSecondaryApprovalState: @MainActor (String) async -> DeviceApprovalState?

    init(
      storageRoot: URL? = nil,
      timeoutSeconds: TimeInterval = 3.0,
      lookupCachedAppState: (@MainActor (String) -> AppState?)? = nil,
      hasLocalArtifacts: (@Sendable (String) -> Bool)? = nil,
      loadSecondaryApprovalState: (@MainActor (String) async -> DeviceApprovalState?)? = nil
    ) {
      let clampedTimeout = min(max(0.05, timeoutSeconds), 3.0)
      self.timeoutSeconds = clampedTimeout
      self.lookupCachedAppState = lookupCachedAppState ?? { AppStateManager.shared.getState(for: $0) }
      self.hasLocalArtifacts =
        hasLocalArtifacts ?? {
          AccountDeletionCoordinator.hasLocalMLSArtifacts(forDID: $0, storageRoot: storageRoot)
        }
      self.loadSecondaryApprovalState =
        loadSecondaryApprovalState ?? { targetDID in
          await AppState.loadSecondaryAccountDeviceApprovalState(
            for: targetDID,
            timeoutSeconds: clampedTimeout,
            context: AppState.SecondaryApprovalLookupContext(storageRoot: storageRoot)
          )
        }
    }
  }

  /// The destructive erase button's title for inactive account removal, such as
  /// "Remove and Erase Chats from This iPhone".
  static var removeAndEraseButtonTitle: String {
    "Remove and Erase Chats from This \(namedDeviceKind ?? "Device")"
  }

  /// Explains what removing an inactive account — versus removing and erasing its chats — does
  /// to encrypted chats, Circle keys, and Ask Catbird history on this device.
  nonisolated static func removeAccountMessage(
    for approval: DeviceApprovalState?,
    device: String = "this device",
    hasLocalMLSArtifacts: Bool = true
  ) -> String {
    let keeps = "Your encrypted chats stay on \(device) and come back when you sign in again."
    guard let approval else {
      if hasLocalMLSArtifacts {
        return
          "\(keeps) Catbird couldn’t check your other devices right now. Erasing chats from \(device) permanently removes local encrypted chats, Circle keys, and Ask Catbird history, and may require your backup passkey or recovery code to use encrypted chat again."
      }
      return
        "\(keeps) Erasing chats permanently removes any local encrypted chats, Circle keys, and Ask Catbird history from \(device)."
    }
    switch approval {
    case .approved(let waiting, let otherApprovedCount) where otherApprovedCount == 0 && !waiting.isEmpty:
      let names = ListFormatter.localizedString(byJoining: waiting.map(\.displayName))
      let verb = waiting.count == 1 ? "is" : "are"
      return
        "\(keeps) \(names) \(verb) waiting for approval, and this is your only approved device. Switch to this account to review waiting devices. If you erase its chats first, you’ll need your backup passkey or recovery code to get back into encrypted chat."
    case .approved(_, let otherApprovedCount) where otherApprovedCount == 0:
      return
        "\(keeps) This is your only approved device, so if you erase its chats you’ll need your backup passkey or recovery code to use encrypted chat again."
    case .askApprover, .approversQuiet, .noApprover:
      return
        "This device isn’t approved for encrypted chat yet. Removing the account keeps its request waiting. Erasing its chats cancels the request, removes local encrypted chat data, and signing back in starts it over."
    case .revoked:
      return
        "This device was removed from encrypted chat. Removing the account keeps any local data on \(device). If you’re selling or handing off \(device), erase its chats and local history instead."
    case .approved:
      return "\(keeps) If you’re selling or handing off \(device), erase its chats and local history instead."
    }
  }

  /// Runs a bounded (<= 3s), read-only device-approval preflight for an inactive account,
  /// then opens the multi-choice removal confirmation dialog.
  func beginInactiveAccountRemoval(
    did: String,
    handle: String,
    dependencies: InactiveRemovalPreflightDependencies = InactiveRemovalPreflightDependencies(),
    onRemoved: (@MainActor () -> Void)? = nil
  ) {
    guard !isBusy else { return }
    pendingInactiveRemovalCompletion = onRemoved
    isPreparing = true
    Task { @MainActor in
      defer { isPreparing = false }
      let localArtifacts = dependencies.hasLocalArtifacts(did)
      let refreshed = await Self.resolveInactiveApprovalState(
        for: did,
        hasLocalArtifacts: localArtifacts,
        dependencies: dependencies
      )
      inactiveRemovalTarget = InactiveRemovalTarget(did: did, handle: handle)
      inactiveApprovalState = refreshed
      inactiveHasLocalMLSArtifacts = localArtifacts
      isConfirmingInactiveRemoval = true
    }
  }

  /// Executes the user's chosen removal action for the pending inactive account.
  func confirmInactiveAccountRemoval(
    erasingChats: Bool,
    removeAccountAction: (@MainActor (String, Bool) async throws -> Void)? = nil
  ) {
    guard let target = inactiveRemovalTarget, !isRemovingInactiveAccount else { return }
    inactiveRemovalTarget = nil
    isConfirmingInactiveRemoval = false
    isRemovingInactiveAccount = true
    let completion = pendingInactiveRemovalCompletion
    pendingInactiveRemovalCompletion = nil
    let action =
      removeAccountAction ?? { did, erase in
        try await AppStateManager.shared.authentication.removeAccount(did: did, erasingChats: erase)
      }
    Task { @MainActor in
      defer { isRemovingInactiveAccount = false }
      do {
        try await action(target.did, erasingChats)
        completion?()
      } catch {
        Logger(subsystem: "blue.catbird", category: "SignOutPreflight")
          .error("Failed to remove inactive account \(target.did): \(error.localizedDescription, privacy: .public)")
        alert = AlertMessage(
          title: String(
            localized: "Couldn’t Remove Account",
            comment: "Error title when removing an inactive account fails."
          ),
          message: String(
            localized: "Couldn’t remove this account. Try again.",
            comment: "Error message when removing an inactive account from the switcher fails."
          )
        )
      }
    }
  }

  func cancelInactiveAccountRemoval() {
    inactiveRemovalTarget = nil
    inactiveApprovalState = nil
    inactiveHasLocalMLSArtifacts = false
    pendingInactiveRemovalCompletion = nil
    isConfirmingInactiveRemoval = false
  }

  static func resolveInactiveApprovalState(
    for did: String,
    hasLocalArtifacts: Bool,
    dependencies: InactiveRemovalPreflightDependencies
  ) async -> DeviceApprovalState? {
    if let cachedAppState = dependencies.lookupCachedAppState(did) {
      return await runPreflightWithTimeout(timeoutSeconds: dependencies.timeoutSeconds) {
        await cachedAppState.loadDeviceApprovalState()
      }
    }
    guard hasLocalArtifacts else { return nil }
    return await runPreflightWithTimeout(timeoutSeconds: dependencies.timeoutSeconds) {
      await dependencies.loadSecondaryApprovalState(did)
    }
  }

  static func runPreflightWithTimeout(
    timeoutSeconds: TimeInterval,
    operation: @escaping @MainActor () async -> DeviceApprovalState?
  ) async -> DeviceApprovalState? {
    let clampedSeconds = min(max(0.05, timeoutSeconds), 3.0)
    let nanoseconds = UInt64(clampedSeconds * 1_000_000_000)
    return await withCheckedContinuation { continuation in
      let gate = OneShotPreflightGate(continuation)
      gate.workTask = Task { @MainActor in
        let value = await operation()
        gate.resolve(value)
      }
      gate.timerTask = Task { @MainActor in
        try? await Task.sleep(nanoseconds: nanoseconds)
        gate.resolve(nil)
      }
    }
  }
}

@MainActor
private final class OneShotPreflightGate {
  private var continuation: CheckedContinuation<DeviceApprovalState?, Never>?
  var workTask: Task<Void, Never>?
  var timerTask: Task<Void, Never>?

  init(_ continuation: CheckedContinuation<DeviceApprovalState?, Never>) {
    self.continuation = continuation
  }

  func resolve(_ value: DeviceApprovalState?) {
    guard let continuation else { return }
    self.continuation = nil
    workTask?.cancel()
    timerTask?.cancel()
    workTask = nil
    timerTask = nil
    continuation.resume(returning: value)
  }
}

/// Presents the multi-choice confirmation dialog for removing an inactive account from the
/// account switcher, separating chat-retaining removal from destructive chat erasure.
struct InactiveAccountRemovalPreflightModifier: ViewModifier {
  @Bindable var coordinator: SignOutPreflightCoordinator

  private var dialogTitle: String {
    guard let handle = coordinator.inactiveRemovalTarget?.handle, !handle.isEmpty else {
      return String(
        localized: "Remove This Account?",
        comment: "Confirmation dialog title when removing an inactive account without a known handle."
      )
    }
    return String(
      localized: "Remove @\(handle)?",
      comment: "Confirmation dialog title when removing an inactive account. Placeholder is the account handle."
    )
  }

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        dialogTitle,
        isPresented: $coordinator.isConfirmingInactiveRemoval,
        titleVisibility: .visible
      ) {
        Button("Remove Account") {
          coordinator.confirmInactiveAccountRemoval(erasingChats: false)
        }
        Button(SignOutPreflightCoordinator.removeAndEraseButtonTitle, role: .destructive) {
          coordinator.confirmInactiveAccountRemoval(erasingChats: true)
        }
        Button("Cancel", role: .cancel) {
          coordinator.cancelInactiveAccountRemoval()
        }
      } message: {
        Text(
          SignOutPreflightCoordinator.removeAccountMessage(
            for: coordinator.inactiveApprovalState,
            device: SignOutPreflightCoordinator.thisDeviceName,
            hasLocalMLSArtifacts: coordinator.inactiveHasLocalMLSArtifacts
          )
        )
      }
  }
}
