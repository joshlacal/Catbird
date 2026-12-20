//
//  FirstInstallBackupRoute.swift
//  Catbird
//
//  Chooses which backup page first-install setup shows after encrypted chat is turned on.
//

import Foundation

// MARK: - Route

/// What the backup page of first-install setup asks the person to do.
enum FirstInstallBackupRoute: Equatable, Sendable {
  /// Reading the account's backup state.
  case checking
  /// No older backup: add a passkey (recommended) or a recovery code.
  case protect
  /// The account already has an older backup that this device can't read yet.
  case existingBackup
  /// This device is waiting for approval: restore the backup or link from another device.
  case pendingDevice
  /// The backup is protected (or restored); nothing left to do.
  case protected
  /// Backup can't be set up right now. The message says why; Settings can finish later.
  case unavailable(String)

  /// Chooses the page from the backup state, highest priority first: a device waiting for
  /// approval restores or links, an account with older backup history restores or starts
  /// fresh, and only then does a new backup get protected.
  static func resolve(
    hasCoordinator: Bool,
    health: BackupHealthState,
    isPendingDeviceApproval: Bool,
    requiresRecovery: Bool?
  ) -> FirstInstallBackupRoute {
    guard hasCoordinator else {
      return .unavailable(Copy.encryptedChatNotReady)
    }
    if let blocking = blockingRoute(for: health) {
      return blocking
    }
    if isPendingDeviceApproval {
      return .pendingDevice
    }
    if requiresRecovery == true {
      return .existingBackup
    }
    return settledRoute(for: health)
  }

  /// States that decide the page before approval or older history are considered.
  private static func blockingRoute(for health: BackupHealthState) -> FirstInstallBackupRoute? {
    switch health {
    case .unavailable:
      return .unavailable(Copy.encryptedChatNotReady)
    case .deviceIdentityMismatch:
      return .unavailable(Copy.finishInSettings)
    case .needsRestore:
      return .pendingDevice
    case .awaitingApprovalUnlock:
      return .protected
    default:
      return nil
    }
  }

  private static func settledRoute(for health: BackupHealthState) -> FirstInstallBackupRoute {
    switch health {
    case .healthy, .refreshRecommended:
      return .protected
    case .settingUp, .needsProtection, .off:
      return .protect
    case .attentionRequired:
      return .unavailable(Copy.finishInSettings)
    case .statusUnavailable:
      return .unavailable(Copy.statusUnavailable)
    case .backupUnsupportedOnServer:
      return .unavailable(Copy.unsupported)
    case .unavailable, .deviceIdentityMismatch, .needsRestore, .awaitingApprovalUnlock:
      return .unavailable(Copy.finishInSettings)
    }
  }

  enum Copy {
    static let encryptedChatNotReady = String(
      localized:
        "Encrypted chat is still getting ready on this device. You can protect your backup later in Settings → Account → Chat Backup & Recovery."
    )
    static let finishInSettings = String(
      localized:
        "Your encrypted chat backup needs attention. Finish setting it up in Settings → Account → Chat Backup & Recovery."
    )
    static let statusUnavailable = String(
      localized:
        "Catbird couldn’t check your backup right now. You can protect it later in Settings → Account → Chat Backup & Recovery."
    )
    static let unsupported = String(
      localized: "Encrypted chat backups aren’t available for this account’s server yet."
    )
  }
}
