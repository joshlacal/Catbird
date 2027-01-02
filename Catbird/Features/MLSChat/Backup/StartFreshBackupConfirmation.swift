import SwiftUI

/// Confirmation copy for destructively deleting the account's old encrypted chat backup
/// ("Start fresh") and starting a brand-new empty backup on this device.
///
/// A device that still waits for approval can't start fresh until its waiting period ends, so
/// until then this says when it can and offers no delete button.
struct StartFreshBackupPrompt: Equatable, Sendable {
  let isPendingDeviceApproval: Bool
  let approvalState: DeviceApprovalState?
  let now: Date

  init(
    isPendingDeviceApproval: Bool,
    approvalState: DeviceApprovalState?,
    now: Date = Date()
  ) {
    self.isPendingDeviceApproval = isPendingDeviceApproval
    self.approvalState = approvalState
    self.now = now
  }

  /// When this device can start fresh, or nil when it can now or the date isn't known.
  var waitEndsAt: Date? {
    guard isPendingDeviceApproval else { return nil }
    return Self.waitEnd(for: approvalState, now: now)
  }

  var title: String {
    if let waitEndsAt {
      return String(localized: "You can start fresh \(Self.formatted(waitEndsAt, now: now))")
    }
    return String(localized: "Start fresh with a new backup?")
  }

  var message: String {
    if waitEndsAt != nil {
      if case .askApprover(let approvers, _) = approvalState {
        let deviceName = approvers.first?.displayName ?? String(localized: "another device")
        return String(
          localized:
            "A new device waits before it can delete your old backup, so your other devices have time to remove it if it isn’t yours. Your old backup stays as it is until then. To skip the wait, approve this device from \(deviceName)."
        )
      }
      return String(
        localized:
          "A new device waits before it can delete your old backup, so your other devices have time to remove it if it isn’t yours. Your old backup stays as it is until then."
      )
    }
    if isPendingDeviceApproval {
      if approvalState?.isPending == true {
        return String(
          localized:
            "This permanently deletes your old encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history so this device can begin a new backup and join your encrypted chats. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
        )
      }
      return String(
        localized:
          "This permanently deletes your old encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history so this device can begin a new backup. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
      )
    }
    return String(
      localized: "This permanently deletes your existing encrypted chat backup, previous recovery codes and passkeys, and backed-up chat history, then creates a brand-new empty backup on this device. You’ll need to add a new passkey or recovery code afterward. This can’t be undone."
    )
  }

  /// The delete button's title, or nil while this device has to wait.
  var destructiveTitle: String? {
    waitEndsAt == nil ? String(localized: "Delete Old Backup & Start Fresh") : nil
  }

  /// The note beside Start Fresh on a device that waits for approval.
  static func waitingNote(for approvalState: DeviceApprovalState?, now: Date = Date()) -> String {
    if let end = waitEnd(for: approvalState, now: now) {
      return String(
        localized:
          "For your account’s safety, this device can start fresh \(formatted(end, now: now)). Your other devices are alerted so they can remove it before then."
      )
    }
    return String(
      localized:
        "For your account’s safety, a new device waits before it can start fresh: at least 24 hours when another of your devices is active, and at least an hour otherwise. Your other devices are alerted so they can remove it."
    )
  }

  private static func waitEnd(for approvalState: DeviceApprovalState?, now: Date) -> Date? {
    guard let date = approvalState?.selfApprovalDate, date > now else { return nil }
    return date
  }

  private static func formatted(_ date: Date, now: Date) -> String {
    DeviceApprovalCopy.formatted(date, now: now, locale: .current, timeZone: .current)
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
      if let destructiveTitle = presented.destructiveTitle {
        Button(destructiveTitle, role: .destructive) {
          Task { @MainActor in
            await startFresh()
          }
        }
        Button(String(localized: "Cancel"), role: .cancel) {}
      } else {
        Button(String(localized: "OK"), role: .cancel) {}
      }
    } message: { presented in
      Text(presented.message)
    }
  }
}
