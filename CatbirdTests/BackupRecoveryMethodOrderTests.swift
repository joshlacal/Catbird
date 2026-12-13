import Testing

@testable import Catbird

@Suite("Backup recovery method order and recovery code confirmation")
struct BackupRecoveryMethodOrderTests {
  @Test("Supported app platforms report passkey support")
  func supportedPlatformsReportPasskeySupport() {
    #expect(BackupRecoveryMethodOrder.isPasskeyPlatformSupported)
  }

  // MARK: - Restore Order

  @Test(
    "Restore leads with a passkey unless the account is known to have only a recovery code",
    arguments: [
      (Bool?.none, false, BackupRecoveryMethodOrder.Method.passkey),
      (Bool?.none, true, .passkey),
      (Bool?.some(true), true, .passkey),
      (Bool?.some(true), false, .passkey),
      (Bool?.some(false), false, .passkey),
      (Bool?.some(false), true, .recoveryCode)
    ]
  )
  func restoreOrder(
    accountHasPasskey: Bool?,
    accountHasRecoveryCode: Bool,
    expected: BackupRecoveryMethodOrder.Method
  ) {
    let primary = BackupRecoveryMethodOrder.restorePrimary(
      passkeySupported: true,
      accountHasPasskey: accountHasPasskey,
      accountHasRecoveryCode: accountHasRecoveryCode
    )
    #expect(primary == expected)
  }

  @Test("Restore falls back to the recovery code without passkey support")
  func restoreFallsBackWithoutPasskeySupport() {
    let primary = BackupRecoveryMethodOrder.restorePrimary(
      passkeySupported: false,
      accountHasPasskey: true,
      accountHasRecoveryCode: true
    )
    #expect(primary == .recoveryCode)
  }

  // MARK: - Recovery Code Confirmation

  @Test("Saving to Passwords removes the spot check; copying or writing it down keeps it")
  func spotCheckRequirement() {
    #expect(!RecoveryCodeConfirmationPolicy.requiresSpotCheck(savedToPasswords: true))
    #expect(RecoveryCodeConfirmationPolicy.requiresSpotCheck(savedToPasswords: false))
  }

  @Test("A code saved to Passwords can be acknowledged without the spot check")
  func savedCodeAcknowledgesWithoutSpotCheck() {
    #expect(
      RecoveryCodeConfirmationPolicy.canAcknowledge(
        isWorking: false,
        savedToPasswords: true,
        isSpotCheckComplete: false,
        requiresDeviceSafetyConfirmation: false,
        isDeviceSafetyConfirmed: false
      )
    )
  }

  @Test("A code not saved to Passwords needs the completed spot check")
  func unsavedCodeNeedsSpotCheck() {
    #expect(
      !RecoveryCodeConfirmationPolicy.canAcknowledge(
        isWorking: false,
        savedToPasswords: false,
        isSpotCheckComplete: false,
        requiresDeviceSafetyConfirmation: false,
        isDeviceSafetyConfirmed: false
      )
    )
    #expect(
      RecoveryCodeConfirmationPolicy.canAcknowledge(
        isWorking: false,
        savedToPasswords: false,
        isSpotCheckComplete: true,
        requiresDeviceSafetyConfirmation: false,
        isDeviceSafetyConfirmed: false
      )
    )
  }

  @Test("Saving to Passwords does not skip the device safety confirmation or wait for work")
  func savedCodeStillHonorsOtherGates() {
    #expect(
      !RecoveryCodeConfirmationPolicy.canAcknowledge(
        isWorking: false,
        savedToPasswords: true,
        isSpotCheckComplete: false,
        requiresDeviceSafetyConfirmation: true,
        isDeviceSafetyConfirmed: false
      )
    )
    #expect(
      RecoveryCodeConfirmationPolicy.canAcknowledge(
        isWorking: false,
        savedToPasswords: true,
        isSpotCheckComplete: false,
        requiresDeviceSafetyConfirmation: true,
        isDeviceSafetyConfirmed: true
      )
    )
    #expect(
      !RecoveryCodeConfirmationPolicy.canAcknowledge(
        isWorking: true,
        savedToPasswords: true,
        isSpotCheckComplete: true,
        requiresDeviceSafetyConfirmation: false,
        isDeviceSafetyConfirmed: false
      )
    )
  }
}
