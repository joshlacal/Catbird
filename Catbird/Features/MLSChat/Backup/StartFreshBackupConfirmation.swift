import SwiftUI

/// Confirmation copy for destructively deleting the account's old encrypted chat backup
/// ("Start fresh") and starting a brand-new empty backup on this device.
struct StartFreshBackupPrompt: Equatable, Sendable {
  let isPendingDeviceApproval: Bool
  let approvalState: DeviceApprovalState?

  var title: String {
    String(localized: "Start fresh with a new backup?")
  }

  var message: String {
    if isPendingDeviceApproval {
      switch approvalState {
      case .askApprover(let approvers, _):
        let deviceName = approvers.first?.displayName ?? String(localized: "another device")
        return String(
          localized: "This permanently deletes your old encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history so this device can begin a new backup. This device joins your encrypted chats an hour later unless it’s removed from \(deviceName) first. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
        )
      case .approversQuiet, .noApprover:
        return String(
          localized: "This permanently deletes your old encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history so this device can begin a new backup. It joins your encrypted chats an hour later unless another of your devices removes it first. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
        )
      case .approved, .revoked, .none:
        return String(
          localized: "This permanently deletes your old encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history so this device can begin a new backup. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
        )
      }
    }
    return String(
      localized: "This permanently deletes your existing encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history, then creates a brand-new empty backup on this device. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
    )
  }

  var destructiveTitle: String {
    String(localized: "Delete Old Backup & Start Fresh")
  }
}

extension View {
  /// Confirmation dialog for clearing the account's old backup chain and starting fresh.
  func startFreshBackupConfirmation(
    _ prompt: Binding<StartFreshBackupPrompt?>,
    startFresh: @escaping @MainActor () async -> Void
  ) -> some View {
    confirmationDialog(
      prompt.wrappedValue?.title ?? "",
      isPresented: Binding(
        get: { prompt.wrappedValue != nil },
        set: { isPresented in
          if !isPresented { prompt.wrappedValue = nil }
        }
      ),
      titleVisibility: .visible,
      presenting: prompt.wrappedValue
    ) { presented in
      Button(presented.destructiveTitle, role: .destructive) {
        Task { @MainActor in
          await startFresh()
        }
      }
      Button(String(localized: "Cancel"), role: .cancel) {}
    } message: { presented in
      Text(presented.message)
    }
  }
}
