#if DEBUG
import CatbirdMLSCore
import Foundation
import SwiftUI

/// Offline DEBUG preview surface powering `-CatbirdCatalog encrypted-backups` so visual QA
/// can capture all 6 Encrypted Chat Backups screens and key Hub states across Light, Dim,
/// and True Black without requiring live production credentials.
@MainActor
struct BackupCatalogPreviewSurface: View {
  var showsControls: Bool = true

  enum Fixture: String, CaseIterable, Identifiable, Sendable {
    case healthy = "healthy"
    case settingUp = "setting-up"
    case statusUnavailable = "status-unavailable"
    case needsProtection = "needs-protection"
    case attentionRequired = "attention-required"
    case deviceMismatch = "device-mismatch"
    case protect = "protect"
    case protectCode = "protect-code"
    case restore = "restore"
    case restorePending = "restore-pending"
    case restoreCode = "restore-code"
    case linkQR = "link-qr"
    case linkApprove = "link-approve"
    case recoveryMethods = "recovery-methods"
    case advanced = "advanced"
      case onboardingProtect = "onboarding-protect"
      case onboardingExisting = "onboarding-existing"
      case onboardingPending = "onboarding-pending"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .healthy: return "Hub · Healthy"
        case .settingUp: return "Hub · Not Protected Yet"
        case .statusUnavailable: return "Hub · Status Unavailable"
        case .needsProtection: return "Hub · Needs Protection"
        case .attentionRequired: return "Hub · Action Required"
        case .deviceMismatch: return "Hub · Device Mismatch"
        case .protect: return "Protect · Choose"
        case .protectCode: return "Protect · Save Code"
        case .restore: return "Restore · Choose"
        case .restorePending: return "Restore · Pending + Start Fresh"
        case .restoreCode: return "Restore · Enter Code"
        case .linkQR: return "Link · New Device QR"
        case .linkApprove: return "Link · Approve Device"
        case .recoveryMethods: return "Recovery Methods"
        case .advanced: return "Advanced & Diagnostics"
        case .onboardingProtect: return "Setup · Protect"
        case .onboardingExisting: return "Setup · Existing Backup"
        case .onboardingPending: return "Setup · Pending Device"
        }
    }

    static func fromLaunchArguments(
      _ arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Fixture {
      for (index, arg) in arguments.enumerated() {
        if (arg == "-CatbirdBackupFixture" || arg == "--catbird-backup-fixture"),
           index + 1 < arguments.count,
           let parsed = Fixture(rawValue: arguments[index + 1].lowercased())
        {
          return parsed
        }
        if arg.hasPrefix("-CatbirdBackupFixture="),
           let parsed = Fixture(rawValue: String(arg.dropFirst("-CatbirdBackupFixture=".count)).lowercased())
        {
          return parsed
        }
      }
      if let raw = UserDefaults.standard.string(forKey: "CatbirdBackupFixture"),
         let parsed = Fixture(rawValue: raw.lowercased())
      {
        return parsed
      }
      return .healthy
    }
  }

  @Environment(\.catbirdTheme) private var catbirdTheme
  @State private var selectedFixture: Fixture = Fixture.fromLaunchArguments()

  var body: some View {
    VStack(spacing: 0) {
      if showsControls {
        fixtureBar
        CatbirdHairline()
      }
      renderedFixture
        .id(selectedFixture)
    }
    .background(catbirdTheme.surface(.canvas))
    .accessibilityIdentifier("catalog.surface.content.encrypted-backups")
  }

  private var fixtureBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(Fixture.allCases) { fixture in
          CatbirdChip(
            title: Text(verbatim: fixture.label),
            isSelected: selectedFixture == fixture
          ) {
            selectedFixture = fixture
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .background(catbirdTheme.surface(.elevated))
  }

  @ViewBuilder
  private var renderedFixture: some View {
      switch selectedFixture {
      case .healthy:
        NavigationStack {
          EncryptedChatBackupsHubView(viewModel: Self.makeHealthyViewModel())
        }
      case .settingUp:
        NavigationStack {
          EncryptedChatBackupsHubView(viewModel: Self.makeSettingUpViewModel())
        }
      case .statusUnavailable:
        NavigationStack {
          EncryptedChatBackupsHubView(viewModel: Self.makeStatusUnavailableViewModel())
        }
      case .needsProtection:
        NavigationStack {
          EncryptedChatBackupsHubView(viewModel: Self.makeNeedsProtectionViewModel())
        }
      case .attentionRequired:
        NavigationStack {
          EncryptedChatBackupsHubView(viewModel: Self.makeAttentionRequiredViewModel())
        }
      case .deviceMismatch:
        NavigationStack {
          EncryptedChatBackupsHubView(viewModel: Self.makeDeviceMismatchViewModel())
        }
      case .protect:
        ProtectBackupSheet(
          viewModel: Self.makeNeedsProtectionViewModel(),
          onOpenRestore: {},
          initialStep: .chooseMethod
        )
      case .protectCode:
        ProtectBackupSheet(
          viewModel: Self.makeAttentionRequiredViewModel(),
          onOpenRestore: {},
          initialStep: .recoveryCodeDisplay(Self.sampleRecoveryCodeReceipt)
        )
      case .restore:
        RestoreBackupSheet(
          viewModel: Self.makeSettingUpViewModel(),
          initialStep: .chooseMethod
        )
      case .restorePending:
        RestoreBackupSheet(
          viewModel: Self.makePendingRestoreViewModel(),
          initialStep: .chooseMethod
        )
      case .restoreCode:
        RestoreBackupSheet(
          viewModel: Self.makeSettingUpViewModel(),
          initialStep: .enterCode
        )
      case .linkQR:
        LinkDeviceWizardSheet(
          viewModel: Self.makeHealthyViewModel(),
          initialRouteOverride: .newDevice,
          previewPairing: Self.sampleInitiatedPairing
        )
      case .linkApprove:
        LinkDeviceWizardSheet(
          viewModel: Self.makeHealthyViewModel(),
          initialRouteOverride: .authorizedDevice
        )
      case .recoveryMethods:
        NavigationStack {
          RecoveryMethodsView(
            viewModel: Self.makeRecoveryMethodsViewModel(),
            onOpenProtect: {}
          )
        }
      case .advanced:
        NavigationStack {
          BackupAdvancedDiagnosticsView(
            viewModel: Self.makeHealthyViewModel(),
            onOpenManualPairing: {}
          )
        }
      case .onboardingProtect:
        FirstInstallBackupStepView(previewViewModel: Self.makeSettingUpViewModel(), route: .protect)
      case .onboardingExisting:
        FirstInstallBackupStepView(previewViewModel: Self.makeSettingUpViewModel(), route: .existingBackup)
      case .onboardingPending:
        FirstInstallBackupStepView(previewViewModel: Self.makePendingRestoreViewModel(), route: .pendingDevice)
      }
  }

  // MARK: - Deterministic Preview Fixtures

  private static let sampleDidHash = "9f86d081884c7d659a2feaa0c55ad015"
  private static let sampleRecoveryCode = "ABCD2345EFGH6789IJKL2345MNOP6789QRST2345"

  private static var sampleRecoveryCodeReceipt: AppState.PendingMLSRecoveryCodeReceipt {
    AppState.PendingMLSRecoveryCodeReceipt(
      recoveryCode: sampleRecoveryCode,
      accountDidHash: sampleDidHash,
      requiresDeviceSafetyConfirmation: false,
      recoveryGeneration: 3
    )
  }

  private static var sampleInitiatedPairing: OtcInitiatedPairing {
    OtcInitiatedPairing(
      sessionIdHex: "0123456789abcdef0123456789abcdef",
      sixDigitCode: "482915",
      formattedCode: "482 915",
      expiresAtMs: Int64((Date().timeIntervalSince1970 + 278) * 1000),
      initiatorMlkem768EkLen: 1184
    )
  }

  private static var sampleWaitingPubkey: Data {
    Data(repeating: 0x2A, count: 32)
  }

  private static var sampleRegisteredDevices: [RegisteredDeviceInfo] {
    [
      RegisteredDeviceInfo(
        deviceId: "e2feccc0-7a28-46f9-a0ee-880b4796f320",
        deviceName: "iPhone 17 Pro",
        signaturePublicKey: Data(repeating: 0x11, count: 32),
        keyId: "key-local",
        authGeneration: 2,
        status: "active",
        createdAt: "2026-11-12T10:00:00Z",
        lastActiveAt: "2026-12-01T15:58:00Z",
        dormantAt: nil,
        labyrinthDeviceKeyHex: nil,
        isCurrentDevice: true,
        unrecognized: false
      ),
      RegisteredDeviceInfo(
        deviceId: "0d6cc9bc-2141-4a77-94df-8a9b3c10f201",
        deviceName: "MacBook Pro",
        signaturePublicKey: Data(repeating: 0x22, count: 32),
        keyId: "key-mac",
        authGeneration: 1,
        status: "active",
        createdAt: "2026-10-04T09:15:00Z",
        lastActiveAt: "2026-12-01T14:20:00Z",
        dormantAt: nil,
        labyrinthDeviceKeyHex: nil,
        isCurrentDevice: false,
        unrecognized: false
      ),
      RegisteredDeviceInfo(
        deviceId: "53d97eaf-8f12-433e-9a4a-40be89ef1234",
        deviceName: "iPhone 16 Pro",
        signaturePublicKey: sampleWaitingPubkey,
        keyId: "key-pending",
        authGeneration: 1,
        status: "pending_approval",
        createdAt: "2026-12-01T15:59:45Z",
        lastActiveAt: nil,
        dormantAt: nil,
        labyrinthDeviceKeyHex: nil,
        isCurrentDevice: false,
        unrecognized: false
      ),
    ]
  }

  private static var samplePendingSessions: [PendingOtcSessionInfo] {
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
    return [
      PendingOtcSessionInfo(
        sessionIdHex: "fedcba9876543210fedcba9876543210",
        initiatorDeviceKeyPubkey: sampleWaitingPubkey,
        createdAtMs: nowMs - 14_000,
        expiresAtMs: nowMs + 286_000
      )
    ]
  }

  private static var sampleRecoveryMethods: [LabyrinthRecoveryMethodInfo] {
    let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
    let dayMs: UInt64 = 86_400_000
    return [
      LabyrinthRecoveryMethodInfo(
        vdeviceId: Data([1, 2, 3, 4]),
        mechanism: "passkey",
        deviceKey: Data(repeating: 0xAA, count: 32),
        createdAtMs: nowMs - 19 * dayMs,
        lastUsedAtMs: nowMs - 3 * dayMs,
        staleAtMs: nowMs + 161 * dayMs,
        staleNow: false,
        revoked: false
      ),
      LabyrinthRecoveryMethodInfo(
        vdeviceId: Data([5, 6, 7, 8]),
        mechanism: "recovery_code",
        deviceKey: Data(repeating: 0xBB, count: 32),
        createdAtMs: nowMs - 210 * dayMs,
        lastUsedAtMs: nil,
        staleAtMs: nowMs - 30 * dayMs,
        staleNow: true,
        revoked: false
      ),
      LabyrinthRecoveryMethodInfo(
        vdeviceId: Data([9, 10, 11, 12]),
        mechanism: "passkey",
        deviceKey: Data(repeating: 0xCC, count: 32),
        createdAtMs: nowMs - 280 * dayMs,
        lastUsedAtMs: nowMs - 190 * dayMs,
        staleAtMs: nil,
        staleNow: false,
        revoked: true
      ),
    ]
  }

  private static func makeStatus(
    backupEnabled: Bool = true,
    archiveEstablished: Bool = true,
    hasRecoveryCode: Bool = true,
    hasPasskeyPrf: Bool = true,
    recoveryNeedsAttention: Bool = false,
    recoveryGeneration: UInt64 = 3,
    recoveryMethodStale: Bool = false
  ) -> LabyrinthBackupStatus {
    LabyrinthBackupStatus(
      backupEnabled: backupEnabled,
      archiveEstablished: archiveEstablished,
      mailboxSpaceUri: "at:space/did:plc:7nmnou7umkr46rp7u2hbd3nb/mailbox",
      hasRecoveryCode: hasRecoveryCode,
      hasPasskeyPrf: hasPasskeyPrf,
      recoveryNeedsAttention: recoveryNeedsAttention,
      recoveryGeneration: recoveryGeneration,
      epochSeq: 4,
      activeDeviceIds: [
        "e2feccc0-7a28-46f9-a0ee-880b4796f320",
        "0d6cc9bc-2141-4a77-94df-8a9b3c10f201",
      ],
      recoveryMethodStale: recoveryMethodStale,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )
  }

  private static func makeHealthyViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(),
      recoveryMethods: [sampleRecoveryMethods[0]],
      pendingOtcSessions: samplePendingSessions,
      registeredDevices: sampleRegisteredDevices,
      lastFlushOutcome: MLSBackupFlushOutcome(
        failure: nil,
        date: Date().addingTimeInterval(-120)
      ),
      pendingQueueCount: 0
    )
  }

  private static func makeStatusUnavailableViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: nil,
      registeredDevices: sampleRegisteredDevices,
      lastFlushOutcome: nil,
      pendingQueueCount: 0
    )
  }

  private static func makeSettingUpViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(
        archiveEstablished: false,
        hasRecoveryCode: false,
        hasPasskeyPrf: false
      ),
      registeredDevices: sampleRegisteredDevices,
      lastFlushOutcome: nil,
      pendingQueueCount: 0
    )
  }

  private static func makePendingRestoreViewModel() -> BackupHubViewModel {
    let quietApprover = DeviceApprovalPeer(
      deviceId: "0d6cc9bc-2141-4a77-94df-8a9b3c10f201",
      displayName: "MacBook Pro",
      name: "MacBook Pro",
      addedAt: Date().addingTimeInterval(-30 * 86_400),
      lastActiveAt: Date().addingTimeInterval(-96 * 3600)
    )
    return BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(
        archiveEstablished: false,
        hasRecoveryCode: false,
        hasPasskeyPrf: false
      ),
      isPendingDeviceApproval: true,
      approvalState: .approversQuiet(
        approvers: [quietApprover],
        selfApprovesAt: Date().addingTimeInterval(-3600)
      ),
      registeredDevices: sampleRegisteredDevices,
      lastFlushOutcome: nil,
      pendingQueueCount: 0
    )
  }

  private static func makeNeedsProtectionViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(
        archiveEstablished: true,
        hasRecoveryCode: false,
        hasPasskeyPrf: false
      ),
      registeredDevices: sampleRegisteredDevices,
      lastFlushOutcome: MLSBackupFlushOutcome(
        failure: nil,
        date: Date().addingTimeInterval(-300)
      )
    )
  }

  private static func makeAttentionRequiredViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(
        recoveryNeedsAttention: true,
        recoveryGeneration: 3
      ),
      registeredDevices: sampleRegisteredDevices,
      recoveryCodeReceipt: sampleRecoveryCodeReceipt
    )
  }

  private static func makeDeviceMismatchViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(archiveEstablished: false, hasRecoveryCode: false, hasPasskeyPrf: false),
      isDeviceIdentityMismatch: true,
      isPendingDeviceApproval: true,
      registeredDevices: sampleRegisteredDevices
    )
  }

  private static func makeRecoveryMethodsViewModel() -> BackupHubViewModel {
    BackupHubViewModel(
      previewHasCoordinator: true,
      previewAccountHandle: "@josh.uno",
      status: makeStatus(recoveryMethodStale: true),
      recoveryMethods: sampleRecoveryMethods,
      registeredDevices: sampleRegisteredDevices
    )
  }
}
#endif
