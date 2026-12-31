import CatbirdMLSCore
import Foundation

// MARK: - Chat Checkup Actions

extension ChatCheckupModel {
  /// Turns encrypted chat on, then checks again.
  func turnOnChat(
    appState: AppState,
    present: @escaping @MainActor (URL) async throws -> URL
  ) async {
    await act(appState: appState) {
      try await appState.setUpEncryptedChatFromSetup(additionalScopes: [], present: present)
      return nil
    }
  }

  /// Asks the account's server for the permissions encrypted chat needs, then checks again.
  func allowAccess(
    appState: AppState,
    present: @escaping @MainActor (URL) async throws -> URL
  ) async {
    await act(appState: appState) {
      await appState.reauthorizeSpacesForMLS(present: present)?.message
    }
  }

  /// Approves one of the account's devices from this one, then checks again.
  func approve(_ peer: DeviceApprovalPeer, appState: AppState) async {
    await act(appState: appState) {
      let approvalFailure: DeviceApprovalFailure?
      if let customApprover = customApproverForTesting {
        do {
          try await customApprover(peer.deviceId)
          approvalFailure = nil
        } catch {
          approvalFailure = DeviceApprovalFailure(error: error, deviceName: peer.displayName)
        }
      } else {
        guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
          return DeviceApprovalFailure.notReady.message
        }
        do {
          try await coordinator.approveDevice(targetDeviceId: peer.deviceId)
          approvalFailure = nil
        } catch {
          approvalFailure = DeviceApprovalFailure(error: error, deviceName: peer.displayName)
        }
      }
      if let approvalFailure {
        setActionFailureIsDeviceLimit(approvalFailure.isDeviceLimitReached)
        return approvalFailure.message
      }
      return nil
    }
  }

  /// Resets this device's chat identity after the person confirmed it, then checks again.
  func resetThisDevice(appState: AppState, discardingUnsavedRecoveryMaterial: Bool) async {
    await act(appState: appState) {
      let didReset = await appState.resetLocalChatIdentity(
        discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
      )
      guard didReset else {
        return String(
          localized:
            "Nothing was erased. A recovery code on this device hasn’t been saved yet. Save it in Backup, then try again.",
          comment: "Chat Checkup: reset refused because of an unsaved recovery code"
        )
      }
      return nil
    }
  }
}
