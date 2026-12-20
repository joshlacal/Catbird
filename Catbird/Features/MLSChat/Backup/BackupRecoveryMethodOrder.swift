import Foundation

// MARK: - Recovery Method Order

/// Decides which recovery method the backup screens lead with.
///
/// A passkey is the primary prompt wherever the platform can create or use one, and the
/// recovery code is the fallback. Restore leads with the recovery code only when the account
/// is known to have no passkey but does have a recovery code.
enum BackupRecoveryMethodOrder {
  enum Method: Equatable, Sendable {
    case passkey
    case recoveryCode
  }

  /// Synced passkeys with the PRF extension back the encrypted chat backup on iOS 18 and
  /// macOS 15, which are the app's minimum deployment targets.
  static var isPasskeyPlatformSupported: Bool {
    #if os(iOS) || os(macOS)
      true
    #else
      false
    #endif
  }

  /// The method to offer first when restoring a backup.
  ///
  /// - Parameters:
  ///   - accountHasPasskey: Whether the server lists a usable passkey, or `nil` when unknown.
  ///   - accountHasRecoveryCode: Whether the backup is known to have a recovery code.
  static func restorePrimary(
    passkeySupported: Bool = isPasskeyPlatformSupported,
    accountHasPasskey: Bool?,
    accountHasRecoveryCode: Bool
  ) -> Method {
    guard passkeySupported else { return .recoveryCode }
    if accountHasPasskey == false && accountHasRecoveryCode {
      return .recoveryCode
    }
    return .passkey
  }
}

// MARK: - Recovery Code Confirmation

/// Decides whether the recovery code screen still asks the person to type two groups back.
///
/// The spot check proves a copied, printed or written-down code was recorded correctly. A code
/// the system confirmed it saved to Apple Passwords needs no such proof.
enum RecoveryCodeConfirmationPolicy {
  static func requiresSpotCheck(savedToPasswords: Bool) -> Bool {
    !savedToPasswords
  }

  static func canAcknowledge(
    isWorking: Bool,
    savedToPasswords: Bool,
    isSpotCheckComplete: Bool,
    requiresDeviceSafetyConfirmation: Bool,
    isDeviceSafetyConfirmed: Bool
  ) -> Bool {
    guard !isWorking else { return false }
    guard !requiresDeviceSafetyConfirmation || isDeviceSafetyConfirmed else { return false }
    return !requiresSpotCheck(savedToPasswords: savedToPasswords) || isSpotCheckComplete
  }
}
