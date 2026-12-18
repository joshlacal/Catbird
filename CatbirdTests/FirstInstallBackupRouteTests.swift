import Testing

@testable import Catbird

@Suite("First-install backup route")
struct FirstInstallBackupRouteTests {
  private func resolve(
    hasCoordinator: Bool = true,
    health: BackupHealthState,
    pending: Bool = false,
    requiresRecovery: Bool? = false
  ) -> FirstInstallBackupRoute {
    FirstInstallBackupRoute.resolve(
      hasCoordinator: hasCoordinator,
      health: health,
      isPendingDeviceApproval: pending,
      requiresRecovery: requiresRecovery
    )
  }

  @Test("A fresh account with no older backup goes to protection")
  func freshAccountProtects() {
    #expect(resolve(health: .settingUp) == .protect)
    #expect(resolve(health: .needsProtection) == .protect)
    #expect(resolve(health: .settingUp, requiresRecovery: nil) == .protect)
  }

  @Test("An older backup this device can't read offers restore or start fresh, not protection")
  func existingBackupRestores() {
    #expect(resolve(health: .settingUp, requiresRecovery: true) == .existingBackup)
    #expect(resolve(health: .needsProtection, requiresRecovery: true) == .existingBackup)
  }

  @Test("A device waiting for approval restores or links, ahead of every other route")
  func pendingDeviceLinks() {
    #expect(resolve(health: .needsRestore, pending: true, requiresRecovery: true) == .pendingDevice)
    #expect(resolve(health: .settingUp, pending: true, requiresRecovery: false) == .pendingDevice)
    #expect(resolve(health: .awaitingApprovalUnlock, pending: true) == .protected)
  }

  @Test("A protected backup needs nothing more")
  func protectedFinishes() {
    #expect(resolve(health: .healthy) == .protected)
    #expect(resolve(health: .refreshRecommended) == .protected)
  }

  @Test("States onboarding can't fix send the person to Settings instead of protecting")
  func unavailableStates() {
    let states: [BackupHealthState] = [
      .unavailable, .deviceIdentityMismatch, .statusUnavailable, .backupUnsupportedOnServer,
      .attentionRequired(.recoveryCodeReceipt)
    ]
    for state in states {
      guard case .unavailable(let message) = resolve(health: state) else {
        Issue.record("Expected .unavailable for \(state)")
        continue
      }
      #expect(!message.isEmpty)
    }
    guard case .unavailable = resolve(hasCoordinator: false, health: .settingUp) else {
      Issue.record("Expected .unavailable without a coordinator")
      return
    }
  }
}
