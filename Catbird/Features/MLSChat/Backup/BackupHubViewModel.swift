import CatbirdMLSCore
import CoreTransferable
import Foundation
import OSLog
import PetrelCatbird
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Initial Presentation & Routing

/// Destination launched when opening `LabyrinthSettingsAndRestoreView` from an entry point.
enum BackupInitialPresentation: Equatable, Sendable {
  case hub
  case restore
  case protect
  case linkDevice
}

/// Default flow shown when opening `LinkDeviceWizardSheet`.
/// Computed strictly from `isPendingDeviceApproval` (never `!archiveEstablished`).
enum BackupLinkDefaultRoute: Equatable, Sendable {
  case newDevice
  case authorizedDevice
}

// MARK: - Shared Plain-Language Copy

enum BackupCopy {
  static let protectionUnavailable = String(
    localized: "Restore your history or approve this device first. Creating a new recovery code or passkey now could replace the ones you already saved.",
    comment: "Warning shown when an unapproved device tries to create new backup protection before restoring"
  )

  static let replaceRecoveryCodeConfirm = String(
    localized: "Creating a new recovery code replaces your existing recovery code. Your old code will stop working once you confirm the new one.",
    comment: "Confirmation message before generating a replacement recovery code"
  )

  static let lastMethodRemovalWarning = String(
    localized: "Removing your last recovery method leaves your encrypted chat backup unprotected if you lose access to your devices.",
    comment: "Destructive warning shown before removing the final active recovery method"
  )

  static let passkeyRekeyAttentionSubtitle = String(
    localized: "Your passkey recovery was updated — confirm any removed device is secured.",
    comment: "Plain-language explanation when passkey-only epoch rotation needs user confirmation"
  )
}

// MARK: - Recovery Code & Pairing Formatting

enum RecoveryCodeFormatting {
  /// Strips whitespace and common dash separators and uppercases the recovery code.
  static func cleanInput(_ input: String) -> String {
    var result = ""
    result.reserveCapacity(input.count)
    for scalar in input.unicodeScalars {
      if CharacterSet.whitespacesAndNewlines.contains(scalar)
        || scalar == "-"
        || scalar == "\u{2013}"
        || scalar == "\u{2014}"
      {
        continue
      }
      result.unicodeScalars.append(scalar)
    }
    return result.uppercased()
  }

  /// Formats a recovery code into space-separated 4-character groups (10x4 for a 40-char code).
  static func format10x4(_ raw: String) -> String {
    format10x4Groups(raw).joined(separator: " ")
  }

  /// Splits a cleaned recovery code into 4-character chunks for monospace grid rendering.
  static func format10x4Groups(_ raw: String) -> [String] {
    let cleaned = cleanInput(raw)
    guard !cleaned.isEmpty else { return [] }
    var groups: [String] = []
    groups.reserveCapacity((cleaned.count + 3) / 4)
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
      let next = cleaned.index(index, offsetBy: 4, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
      groups.append(String(cleaned[index..<next]))
      index = next
    }
    return groups
  }

  /// Extracts strictly ASCII decimal digits (`0`...`9`), rejecting non-ASCII Unicode numerals.
  static func asciiDigitsOnly(_ raw: String, maxLength: Int = 6) -> String {
    var digits = ""
    digits.reserveCapacity(min(raw.count, maxLength))
    for scalar in raw.unicodeScalars where scalar.value >= 0x30 && scalar.value <= 0x39 {
      digits.unicodeScalars.append(scalar)
      if digits.count == maxLength { break }
    }
    return digits
  }

  /// Formats up to 6 ASCII digits as `123 456`.
  static func format6Digit(_ raw: String) -> String {
    let digits = asciiDigitsOnly(raw, maxLength: 6)
    guard digits.count > 3 else { return digits }
    let split = digits.index(digits.startIndex, offsetBy: 3)
    return "\(digits[..<split]) \(digits[split...])"
  }

  /// Formats the `.txt` recovery code export aligned with `catmos`.
  static func recoveryFileText(
    code: String,
    handle: String,
    accountDid: String,
    createdAt: Date = Date()
  ) -> String {
    let trimmedHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
    let accountLine: String
    if trimmedHandle.isEmpty {
      accountLine = accountDid
    } else {
      let atHandle = trimmedHandle.hasPrefix("@") ? trimmedHandle : "@\(trimmedHandle)"
      accountLine = "\(atHandle) (\(accountDid))"
    }
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.formatOptions = [.withInternetDateTime]
    let timestamp = formatter.string(from: createdAt)
    let grouped = format10x4(code)

    return """
    Catbird Encrypted Chat Recovery Code
    Account: \(accountLine)
    Created: \(timestamp)

    \(grouped)

    Keep this code in a safe place (such as a password manager or printed copy).
    Anyone with this code can unlock your encrypted chat backup.
    """
  }
}

// MARK: - Pairing QR Payload (`catbird-pair://v1`)

/// Strict QR pairing URI (`catbird-pair://v1?s=<32-lowercase-hex>&c=<6-ascii-digits>`).
/// Redacts `code` in both `description` and `debugDescription` so secrets never leak to logs.
struct PairingQRPayload: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  let sessionIdHex: String
  let code: String

  var description: String {
    "PairingQRPayload(sessionIdHex: \(sessionIdHex.prefix(8))…, code: <redacted>)"
  }

  var debugDescription: String { description }

  init?(sessionIdHex: String, code: String) {
    guard Self.isValidLowercaseHex32(sessionIdHex), Self.isValidAsciiDigits6(code) else {
      return nil
    }
    self.sessionIdHex = sessionIdHex
    self.code = code
  }

  func encode() -> String {
    "catbird-pair://v1?s=\(sessionIdHex)&c=\(code)"
  }

  static func parse(_ raw: String) -> PairingQRPayload? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("catbird-pair://"),
          let components = URLComponents(string: trimmed),
          components.scheme == "catbird-pair",
          components.host == "v1",
          components.path.isEmpty,
          components.port == nil,
          components.user == nil,
          components.password == nil,
          components.fragment == nil,
          let queryItems = components.queryItems,
          queryItems.count == 2
    else {
      return nil
    }

    var sessionId: String?
    var code: String?
    for item in queryItems {
      switch item.name {
      case "s", "session":
        guard sessionId == nil, let value = item.value else { return nil }
        sessionId = value
      case "c", "code":
        guard code == nil, let value = item.value else { return nil }
        code = value
      default:
        return nil
      }
    }

    guard let sessionId, let code else { return nil }
    return PairingQRPayload(sessionIdHex: sessionId, code: code)
  }

  private static func isValidLowercaseHex32(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard scalars.count == 32 else { return false }
    return scalars.allSatisfy { scalar in
      (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x61 && scalar.value <= 0x66)
    }
  }

  private static func isValidAsciiDigits6(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard scalars.count == 6 else { return false }
    return scalars.allSatisfy { scalar in
      scalar.value >= 0x30 && scalar.value <= 0x39
    }
  }
}

// MARK: - Transferable `.txt` Export & Clipboard Helper

struct BackupRecoveryCodeFile: Transferable, Sendable {
  let filename: String
  let text: String

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .plainText) { file in
      Data(file.text.utf8)
    }
    .suggestedFileName { $0.filename }
  }
}

enum BackupClipboard {
  /// How long a copied value stays on the pasteboard.
  static let expiry: TimeInterval = 120

  @MainActor
  static func copy(_ value: String) {
    PlatformApplication.copySensitiveToClipboard(value, expiry: expiry)
  }

  @MainActor
  static func readString() -> String? {
    #if os(iOS)
    return UIPasteboard.general.string
    #elseif os(macOS)
    return NSPasteboard.general.string(forType: .string)
    #endif
  }
}

// MARK: - 10-State Backup Health Machine

/// Pure, unit-tested 10-state health machine evaluated in strict top-to-bottom priority order.
enum BackupHealthState: Equatable, Sendable {
  enum AttentionReason: Equatable, Sendable {
    case revocationReceipt
    case recoveryCodeReceipt
    case passkeyRekey
    case missingRecoveryMaterial
  }

  case unavailable
  case deviceIdentityMismatch
  case needsRestore
  case awaitingApprovalUnlock
  case attentionRequired(AttentionReason)
  case off
  /// The backup status could not be read, so nothing below it can be claimed.
  case statusUnavailable
  /// The account's server / DID document lacks `#atproto_kem` or Spaces backup capability.
  case backupUnsupportedOnServer
  case settingUp
  case needsProtection
  case refreshRecommended
  case healthy

  static func evaluate(
    hasCoordinator: Bool,
    isDeviceIdentityMismatch: Bool,
    isPendingDeviceApproval: Bool,
    status: LabyrinthBackupStatus?,
    serverHasPasskey: Bool,
    revocationReceiptPresent: Bool,
    recoveryCodeReceiptPresent: Bool,
    passkeyRekeyReceiptPresent: Bool,
    hasUnversionedReceipt: Bool,
    hasStaleActiveMethod: Bool,
    backupUnavailableReason: String? = nil
  ) -> BackupHealthState {
    // 1. Encrypted Chat unavailable
    guard hasCoordinator else { return .unavailable }

    // 2. Local signing key diverged from server (beats pending/unestablished states)
    if isDeviceIdentityMismatch {
      return .deviceIdentityMismatch
    }

    let archiveEstablished = status?.archiveEstablished == true

    // 3. Pending device without local backup copy
    if isPendingDeviceApproval && !archiveEstablished {
      return .needsRestore
    }

    // 4. Backup restored, waiting on approval hold/publication
    if isPendingDeviceApproval && archiveEstablished && status?.pendingDirectoryEpoch != nil {
      return .awaitingApprovalUnlock
    }

    // 5. Unacknowledged recovery attention (four explicit sub-cases)
    let hasPasskey = (status?.hasPasskeyPrf == true) || serverHasPasskey
    let hasRecoveryCode = status?.hasRecoveryCode == true
    if revocationReceiptPresent {
      return .attentionRequired(.revocationReceipt)
    }
    if recoveryCodeReceiptPresent {
      return .attentionRequired(.recoveryCodeReceipt)
    }
    if passkeyRekeyReceiptPresent
      || (status?.recoveryNeedsAttention == true && !hasRecoveryCode && hasPasskey)
    {
      return .attentionRequired(.passkeyRekey)
    }
    if hasUnversionedReceipt || status?.recoveryNeedsAttention == true {
      return .attentionRequired(.missingRecoveryMaterial)
    }

    // A status that could not be read is not "ready to back up": say so and offer a retry.
    guard let status else {
      return .statusUnavailable
    }

    // 6a. Account's DID document / PDS lacks `#atproto_kem` or Spaces backup capability.
    // Never claim "Ready to Back Up" when backup storage cannot be opened for this account.
    if !status.archiveEstablished,
       let unavailable = backupUnavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines),
       !unavailable.isEmpty
    {
      return .backupUnsupportedOnServer
    }

    // 6. Read-only defensive fallback when account backup flag is off
    if !status.backupEnabled {
      return .off
    }

    // 7. Backup enabled locally, not yet established on server
    if !status.archiveEstablished {
      return .settingUp
    }

    // 8. Archive established but neither passkey nor recovery code configured
    if !hasPasskey && !hasRecoveryCode {
      return .needsProtection
    }

    // 9. Stale (>180d) method or rotation exclusions
    if status.recoveryMethodStale || hasStaleActiveMethod || !status.rotationExclusions.isEmpty {
      return .refreshRecommended
    }

    // 10. Healthy & protected
    return .healthy
  }

  var tone: CatbirdTone {
    switch self {
    case .unavailable, .off:
      return .neutral
    case .deviceIdentityMismatch:
      return .danger
    case .needsRestore, .needsProtection, .refreshRecommended, .statusUnavailable, .backupUnsupportedOnServer:
      return .warning
    case .awaitingApprovalUnlock, .settingUp:
      return .info
    case .attentionRequired(let reason):
      switch reason {
      case .missingRecoveryMaterial:
        return .danger
      case .revocationReceipt, .recoveryCodeReceipt, .passkeyRekey:
        return .warning
      }
    case .healthy:
      return .success
    }
  }

  var symbolName: String {
    switch self {
    case .unavailable, .off:
      return "lock.slash"
    case .deviceIdentityMismatch:
      return "exclamationmark.shield.fill"
    case .needsRestore:
      return "arrow.counterclockwise.icloud.fill"
    case .awaitingApprovalUnlock:
      return "clock.badge.checkmark"
    case .attentionRequired:
      return "exclamationmark.triangle.fill"
    case .statusUnavailable:
      return "exclamationmark.icloud.fill"
    case .backupUnsupportedOnServer:
      return "icloud.slash"
    case .settingUp:
      return "lock.shield"
    case .needsProtection:
      return "shield.lefthalf.filled.badge.checkmark"
    case .refreshRecommended:
      return "arrow.triangle.2.circlepath.circle.fill"
    case .healthy:
      return "checkmark.shield.fill"
    }
  }

  var headline: String {
    switch self {
    case .unavailable:
      return String(localized: "Encrypted Chat Is Off")
    case .deviceIdentityMismatch:
      return String(localized: "Device Identity Needs Reset")
    case .needsRestore:
      return String(localized: "Restore Backup to Unlock Chat")
    case .awaitingApprovalUnlock:
      return String(localized: "Backup Unlocked — Waiting for Approval")
    case .attentionRequired(let reason):
      switch reason {
      case .passkeyRekey:
        return String(localized: "Action Required — Confirm Passkey Update")
      case .revocationReceipt, .recoveryCodeReceipt, .missingRecoveryMaterial:
        return String(localized: "Action Required — Save Recovery Code")
      }
    case .off:
      return String(localized: "Backups Are Off")
    case .statusUnavailable:
      return String(localized: "Couldn’t Check Backup Status")
    case .backupUnsupportedOnServer:
      return String(localized: "Backups Unavailable for This Account")
    case .settingUp:
      return String(localized: "Backup Not Protected Yet")
    case .needsProtection:
      return String(localized: "Backup Is On, Not Protected Yet")
    case .refreshRecommended:
      return String(localized: "Update Recommended")
    case .healthy:
      return String(localized: "Backup Protected")
    }
  }

  var showsNotReadyBadge: Bool {
    if case .attentionRequired = self { return true }
    return false
  }
}

// MARK: - Recovery Method Removal Result

enum RecoveryMethodRemovalResult: Equatable, Sendable {
  case removed
  case rekeyedRecoveryCode(AppState.PendingMLSRecoveryCodeReceipt)
  case rekeyedPasskeys(AppState.PendingMLSPasskeyRekeyReceipt)
}

// MARK: - Backup Conversation Picker Item

struct BackupConversationOption: Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let title: String
  let isArchived: Bool
}

// MARK: - Hub ViewModel

@MainActor
@Observable
final class BackupHubViewModel {
  let coordinator: MLSClientCoordinator?
  let currentDeviceId: String?
  @ObservationIgnored private let explicitDeviceMetadataByID: [String: DeviceRowModel]
  @ObservationIgnored private let keychainBackend: any KeychainBackend
  @ObservationIgnored private let purgeDefaults: UserDefaults
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "EncryptedChatBackups")
  @ObservationIgnored private let isPreviewFixture: Bool
  @ObservationIgnored private let previewHasCoordinator: Bool
  @ObservationIgnored private let previewAccountHandle: String?

  var status: LabyrinthBackupStatus?
  var hasLoadedInitialStatus: Bool = false
  var recoveryMethods: [LabyrinthRecoveryMethodInfo] = []
  /// Passkey virtual devices filtered to this app's WebAuthn RP ID (`passkey.catbird.blue`).
  /// `nil` before queried (or in offline previews that do not inject RP-filtered bundles).
  var compatiblePasskeyBundles: [PasskeyBundleView]?
  var pendingOtcSessions: [PendingOtcSessionInfo] = []
  var registeredDevices: [RegisteredDeviceInfo] = []
  var fetchedDeviceMetadataByID: [String: DeviceRowModel] = [:]
  var isPendingDeviceApproval: Bool = false
  var approvalState: DeviceApprovalState?
  var isDeviceIdentityMismatch: Bool = false
  var serverHasPasskey: Bool?
  var revocationReceipt: AppState.PendingMLSDeviceRevocationReceipt?
  var recoveryCodeReceipt: AppState.PendingMLSRecoveryCodeReceipt?
  var passkeyRekeyReceipt: AppState.PendingMLSPasskeyRekeyReceipt?
  var hasUnversionedReceipt: Bool = false
  var confirmedRevokedDeviceSecured: Bool = false
  var confirmedPasskeyRekeyDeviceSecured: Bool = false
  var lastFlushOutcome: MLSBackupFlushOutcome?
  var backupUnavailableReason: String?
  var pendingQueueCount: Int = 0
  var isWorking: Bool = false
  var workingMessage: String = String(localized: "Working… this can take up to a minute.")
  var statusBanner: String?
  var warningBanner: String?
  var errorMessage: String?
  var isConfirmingAdditionalPasskey: Bool = false
  var needsRestoreAfterPasskeyPreflight: Bool = false

  @ObservationIgnored private var inFlightMaterialRefreshTask: Task<Void, Never>?
  @ObservationIgnored private var needsTrailingMaterialRefresh: Bool = false
  @ObservationIgnored private(set) var statusRefreshRevision: UInt64 = 0

  init(
    coordinator: MLSClientCoordinator?,
    currentDeviceId: String? = nil,
    deviceMetadataByID: [String: DeviceRowModel] = [:],
    keychainBackend: any KeychainBackend = SystemKeychainBackend(),
    purgeDefaults: UserDefaults = .standard
  ) {
    self.coordinator = coordinator
    self.currentDeviceId = currentDeviceId
    self.explicitDeviceMetadataByID = deviceMetadataByID
    self.keychainBackend = keychainBackend
    self.purgeDefaults = purgeDefaults
    self.isPreviewFixture = false
    self.previewHasCoordinator = coordinator != nil
    self.previewAccountHandle = nil
  }

  /// Offline preview/test initializer for deterministic rendering without a live coordinator.
  init(
    previewHasCoordinator: Bool,
    previewAccountHandle: String? = "@josh.uno",
    status: LabyrinthBackupStatus?,
    isDeviceIdentityMismatch: Bool = false,
    isPendingDeviceApproval: Bool = false,
    approvalState: DeviceApprovalState? = nil,
    recoveryMethods: [LabyrinthRecoveryMethodInfo] = [],
    pendingOtcSessions: [PendingOtcSessionInfo] = [],
    registeredDevices: [RegisteredDeviceInfo] = [],
    revocationReceipt: AppState.PendingMLSDeviceRevocationReceipt? = nil,
    recoveryCodeReceipt: AppState.PendingMLSRecoveryCodeReceipt? = nil,
    passkeyRekeyReceipt: AppState.PendingMLSPasskeyRekeyReceipt? = nil,
    lastFlushOutcome: MLSBackupFlushOutcome? = nil,
    backupUnavailableReason: String? = nil,
    pendingQueueCount: Int = 0,
    keychainBackend: any KeychainBackend = SystemKeychainBackend(),
    purgeDefaults: UserDefaults = .standard
  ) {
    self.coordinator = nil
    self.currentDeviceId = "e2feccc0-7a28-46f9-a0ee-880b4796f320"
    self.explicitDeviceMetadataByID = [:]
    self.keychainBackend = keychainBackend
    self.purgeDefaults = purgeDefaults
    self.isPreviewFixture = true
    self.previewHasCoordinator = previewHasCoordinator
    self.previewAccountHandle = previewAccountHandle
    self.status = status
    self.hasLoadedInitialStatus = true
    self.isDeviceIdentityMismatch = isDeviceIdentityMismatch
    self.isPendingDeviceApproval = isPendingDeviceApproval
    self.approvalState = approvalState
    self.recoveryMethods = recoveryMethods
    self.pendingOtcSessions = pendingOtcSessions
    self.registeredDevices = registeredDevices
    self.revocationReceipt = revocationReceipt
    self.recoveryCodeReceipt = recoveryCodeReceipt
    self.passkeyRekeyReceipt = passkeyRekeyReceipt
    self.lastFlushOutcome = lastFlushOutcome
    self.backupUnavailableReason = backupUnavailableReason
    self.pendingQueueCount = pendingQueueCount
    if recoveryMethods.contains(where: { $0.mechanism == "passkey" && !$0.revoked }) {
      self.serverHasPasskey = true
    }
  }

  // MARK: - Pure Static Helpers

  nonisolated static func defaultLinkRoute(
    isPendingDeviceApproval: Bool,
    archiveEstablished: Bool
  ) -> BackupLinkDefaultRoute {
    _ = archiveEstablished
    return isPendingDeviceApproval ? .newDevice : .authorizedDevice
  }

  // MARK: - Derived State

  var hasActiveCoordinator: Bool {
    isPreviewFixture ? previewHasCoordinator : (coordinator != nil)
  }

  var activeRecoveryMethods: [LabyrinthRecoveryMethodInfo] {
    recoveryMethods.filter { !$0.revoked }
  }

  var revokedRecoveryMethods: [LabyrinthRecoveryMethodInfo] {
    recoveryMethods.filter(\.revoked)
  }

  var hasStaleActiveMethod: Bool {
    activeRecoveryMethods.contains(where: \.staleNow)
  }

  var hasPasskeyConfigured: Bool {
    status?.hasPasskeyPrf == true || serverHasPasskey == true
      || activeRecoveryMethods.contains(where: { $0.mechanism == "passkey" })
  }

  /// Whether the backup has at least one passkey registered for this app's WebAuthn RP ID
  /// (`passkey.catbird.blue`). Falls back to `hasPasskeyConfigured` when RP filtering has not
  /// yet loaded (e.g. offline previews or unreachable mailbox Space).
  var hasCompatiblePasskeyForThisApp: Bool {
    if let compatiblePasskeyBundles {
      return !compatiblePasskeyBundles.isEmpty
    }
    return hasPasskeyConfigured
  }

  /// True when the account has a passkey configured on the backup, but zero passkeys match
  /// Catbird's relying party (`passkey.catbird.blue`) — e.g. created in another ATProto client.
  var hasIncompatibleExternalPasskeyOnly: Bool {
    guard let compatiblePasskeyBundles else { return false }
    return compatiblePasskeyBundles.isEmpty && hasPasskeyConfigured
  }

  /// Credential IDs eligible for passkey assertion on this app (`passkey.catbird.blue`).
  var compatiblePasskeyCredentialIDs: [Data]? {
    guard let compatiblePasskeyBundles else { return nil }
    let ids = compatiblePasskeyBundles.map(\.credentialId).filter { !$0.isEmpty }
    return ids.isEmpty ? nil : ids
  }

  var hasRecoveryCodeConfigured: Bool {
    status?.hasRecoveryCode == true
      || activeRecoveryMethods.contains(where: { $0.mechanism == "recovery_code" || $0.mechanism == "recoveryCode" })
  }

  var generatedRecoveryCode: String? {
    revocationReceipt?.replacementRecoveryCode ?? recoveryCodeReceipt?.recoveryCode
  }

  var needsRestoreFirst: Bool {
    isPendingDeviceApproval && status?.archiveEstablished != true
  }

  /// True when the backup status has been asked for and could not be read. Adding or
  /// replacing a recovery method needs a known status: a pending recovery update that
  /// cannot be seen must not be overwritten.
  var isStatusUnavailable: Bool {
    hasActiveCoordinator && hasLoadedInitialStatus && status == nil
  }

  var hasUnacknowledgedRecoveryAttention: Bool {
    hasUnversionedReceipt
      || revocationReceipt != nil
      || recoveryCodeReceipt != nil
      || passkeyRekeyReceipt != nil
      || status?.recoveryNeedsAttention == true
  }

  var effectiveBackupUnavailableReason: String? {
    if let reason = backupUnavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines),
       !reason.isEmpty
    {
      return reason
    }
    if let failure = lastFlushOutcome?.failure,
       BackupDiagnosticErrorFormatter.isMissingAtprotoKem(failure)
    {
      return failure
    }
    return nil
  }

  var isBackupUnsupportedOnServer: Bool {
    status?.archiveEstablished != true && effectiveBackupUnavailableReason != nil
  }

  var healthState: BackupHealthState {
    BackupHealthState.evaluate(
      hasCoordinator: hasActiveCoordinator,
      isDeviceIdentityMismatch: isDeviceIdentityMismatch,
      isPendingDeviceApproval: isPendingDeviceApproval,
      status: status,
      serverHasPasskey: serverHasPasskey == true,
      revocationReceiptPresent: revocationReceipt != nil,
      recoveryCodeReceiptPresent: recoveryCodeReceipt != nil,
      passkeyRekeyReceiptPresent: passkeyRekeyReceipt != nil,
      hasUnversionedReceipt: hasUnversionedReceipt,
      hasStaleActiveMethod: hasStaleActiveMethod,
      backupUnavailableReason: effectiveBackupUnavailableReason
    )
  }

  var linkDefaultRoute: BackupLinkDefaultRoute {
    Self.defaultLinkRoute(
      isPendingDeviceApproval: isPendingDeviceApproval,
      archiveEstablished: status?.archiveEstablished == true
    )
  }

  /// True once the server has said this device was removed from the account.
  var isDeviceRemoved: Bool { approvalState == .revoked }

  var approvalCopy: DeviceApprovalCopy? {
    guard let approvalState, approvalState.isPending else { return nil }
    return DeviceApprovalCopy.make(
      for: approvalState,
      restoreQueued: status?.pendingDirectoryEpoch != nil
    )
  }

  var activeDeviceCount: Int {
    let activeFromRegistered = registeredDevices.filter { $0.status == "active" }.count
    if activeFromRegistered > 0 { return activeFromRegistered }
    return status?.activeDeviceIds.count ?? 0
  }

  var hasAdvancedBadgeAlert: Bool {
    pendingQueueCount > 0 || lastFlushOutcome?.failure != nil || status?.directoryPublicationStalled == true
  }

  var heroSubtitle: String {
    switch healthState {
    case .unavailable:
      return String(localized: "Turn on Encrypted Chat to manage backups and linked devices.")
    case .deviceIdentityMismatch:
      return String(
        localized: "This device's local encryption key no longer matches your account. Reset local chat identity to reconnect and restore your backup."
      )
    case .needsRestore:
      if let approvalCopy {
        return approvalCopy.message
      }
      return String(
        localized: "Unlock your encrypted backup with a passkey, recovery code, or another approved device."
      )
    case .awaitingApprovalUnlock:
      if let approvalCopy {
        return approvalCopy.message
      }
      return String(
        localized: "Your backup is unlocked. Waiting for another device or the approval timer to finish."
      )
    case .attentionRequired(let reason):
      switch reason {
      case .revocationReceipt:
        return String(localized: "A device was removed. Review the report and save your replacement recovery code.")
      case .recoveryCodeReceipt:
        return String(localized: "Save your 40-character recovery code below and confirm before continuing.")
      case .passkeyRekey:
        return BackupCopy.passkeyRekeyAttentionSubtitle
      case .missingRecoveryMaterial:
        return String(
          localized: "Your backup recovery was rotated, and the previous one-time code is no longer on this device. Create a new recovery code to make recovery ready again."
        )
      }
    case .off:
      return String(localized: "Account backups are currently unavailable. Check Encrypted Chat settings if this persists.")
    case .statusUnavailable:
      return String(
        localized: "Catbird couldn’t read this device’s backup status, so it can’t tell whether your chats are backed up. Nothing was changed. Try again."
      )
    case .backupUnsupportedOnServer:
      return String(
        localized: "Your account’s server doesn’t publish an encryption key (#atproto_kem) yet, so encrypted chat backups can’t be enabled right now. Your encrypted chats still work normally on this device."
      )
    case .settingUp:
      return String(
        localized: """
          Add a passkey or recovery code so you can restore your chats on a new device. \
          Backups start with your first encrypted chat, or as soon as you add one.
          """
      )
    case .needsProtection:
      return String(localized: "Add a passkey or recovery code so you can restore your chats on a new device.")
    case .refreshRecommended:
      return String(
        localized: "One of your recovery methods is out of date or needs to be recreated after a device change."
      )
    case .healthy:
      let protectionSummary: String
      if hasPasskeyConfigured && hasRecoveryCodeConfigured {
        protectionSummary = String(localized: "Protected with Passkey & Recovery Code")
      } else if hasPasskeyConfigured {
        protectionSummary = String(localized: "Protected with Passkey")
      } else {
        protectionSummary = String(localized: "Protected with Recovery Code")
      }
      if let outcome = lastFlushOutcome, outcome.failure == nil {
        let relative = outcome.date.formatted(.relative(presentation: .named))
        return "\(protectionSummary) · \(String(localized: "Last backed up \(relative)"))"
      }
      return protectionSummary
    }
  }

  /// Honest last backup timestamp label — never fabricates "Completed" before a genuine flush.
  var lastBackupAttemptLabel: String {
    if isBackupUnsupportedOnServer {
      return String(
        localized: "Unavailable for this account",
        comment: "Last backup status label when the account's server does not support encrypted backups"
      )
    }
    guard let outcome = lastFlushOutcome else {
      return String(localized: "Not backed up yet")
    }
    let time = outcome.date.formatted(date: .omitted, time: .shortened)
    if outcome.failure == nil {
      return String(localized: "Completed \(time)")
    }
    return String(localized: "Failed \(time)")
  }

  func accountDisplayLabel(appState: AppState?) -> String {
    if let previewAccountHandle { return previewAccountHandle }
    guard let coordinator else { return "" }
    if let appState, appState.userDID == coordinator.accountDid,
       let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty
    {
      return handle.hasPrefix("@") ? handle : "@\(handle)"
    }
    return coordinator.accountDid
  }

  func accountHandleOnly(appState: AppState?) -> String {
    if let previewAccountHandle { return previewAccountHandle }
    guard let coordinator else { return "" }
    if let appState, appState.userDID == coordinator.accountDid,
       let handle = appState.currentUserProfile?.handle.description, !handle.isEmpty
    {
      return handle.hasPrefix("@") ? handle : "@\(handle)"
    }
    return ""
  }

  func resolvedCurrentDeviceId(appState: AppState?) -> String? {
    if let currentDeviceId, !currentDeviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return currentDeviceId
    }
    if let appState, let existing = AppState.existingMLSDeviceID(for: appState.userDID) {
      return existing
    }
    guard let coordinator else { return nil }
    return AppState.existingMLSDeviceID(for: coordinator.accountDid)
  }

  /// Diagnostics text shown exclusively in Advanced & Diagnostics -> Support Details.
  /// Contains zero keys, codes, or tokens.
  func supportDetailsText(appState: AppState?) -> String {
    let account = accountDisplayLabel(appState: appState)
    let did = coordinator?.accountDid ?? (isPreviewFixture ? "did:plc:7nmnou7umkr46rp7u2hbd3nb" : "none")
    let devId = resolvedCurrentDeviceId(appState: appState) ?? "none"
    guard let status else {
      return [
        "Account: \(account) (\(did))",
        "Device ID: \(devId)",
        "Status: unavailable",
        "Identity Mismatch: \(isDeviceIdentityMismatch)",
      ].joined(separator: "\n")
    }
    let directorySync: String
    if let pending = status.pendingDirectoryEpoch {
      directorySync = status.directoryPublicationStalled
        ? "Stalled at epoch \(pending) (retries: \(status.directoryPublicationRetryCount))"
        : "Pending epoch \(pending) (retries: \(status.directoryPublicationRetryCount))"
    } else {
      directorySync = "No pending publication"
    }
    return [
      "Account: \(account) (\(did))",
      "Device ID: \(devId)",
      "Established: \(status.archiveEstablished) · Enabled: \(status.backupEnabled)",
      "Epoch: \(status.epochSeq) · Recovery Gen: \(status.recoveryGeneration)",
      "Attention: \(status.recoveryNeedsAttention) · Pending Approval: \(isPendingDeviceApproval)",
      "Active Devices: \(status.activeDeviceIds.count) · Pending Queue: \(pendingQueueCount)",
      "Mailbox Space (cached): \(status.mailboxSpaceUri)",
      "Directory Sync: \(directorySync)",
      "Directory Error: \(status.directoryPublicationError ?? "none")",
      "Backup Availability: \(effectiveBackupUnavailableReason.map { "Unavailable (\($0))" } ?? "available")",
      "Identity Mismatch: \(isDeviceIdentityMismatch)",
    ].joined(separator: "\n")
  }

  // MARK: - Lifecycle & Refresh

  func cancelPendingTasks() {
    inFlightMaterialRefreshTask?.cancel()
    inFlightMaterialRefreshTask = nil
    needsTrailingMaterialRefresh = false
  }

  func scheduleCoalescedRecoveryMaterialRefresh(appState: AppState?) {
    guard !isPreviewFixture else { return }
    if inFlightMaterialRefreshTask != nil {
      needsTrailingMaterialRefresh = true
      return
    }
    inFlightMaterialRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      repeat {
        guard !Task.isCancelled else { return }
        self.needsTrailingMaterialRefresh = false
        await self.refreshRecoveryMaterial(appState: appState)
      } while self.needsTrailingMaterialRefresh
      guard !Task.isCancelled else { return }
      self.inFlightMaterialRefreshTask = nil
    }
  }

  /// Reads ONLY local SQLite status + persisted Keychain receipts (zero network writes).
  func refreshRecoveryMaterial(appState: AppState?) async {
    guard !isPreviewFixture, let coordinator else { return }
    let refreshRevision = statusRefreshRevision
    lastFlushOutcome = coordinator.lastBackupFlushOutcome
    isDeviceIdentityMismatch = appState?.mlsDeviceIdentityMismatch ?? isDeviceIdentityMismatch
    do {
      let latest = try await coordinator.labyrinthStatus()
      let unavailableReason = try? await coordinator.labyrinthBackupUnavailableReason()
      guard !Task.isCancelled, refreshRevision == statusRefreshRevision else { return }
      backupUnavailableReason = unavailableReason
      applyRecoveryStatus(
        latest,
        accountDid: coordinator.accountDid,
        appState: appState,
        expectedRefreshRevision: refreshRevision
      )
      hasLoadedInitialStatus = true
    } catch {
      guard !Task.isCancelled, refreshRevision == statusRefreshRevision else { return }
      if handlePotentialMismatchError(error, appState: appState) {
        hasLoadedInitialStatus = true
        return
      }
      status = nil
      recoveryCodeReceipt = nil
      revocationReceipt = nil
      passkeyRekeyReceipt = nil
      hasLoadedInitialStatus = true
      errorMessage = BackupDiagnosticErrorFormatter.format(
        error: error,
        approvalState: approvalState,
        isPendingDeviceApproval: isPendingDeviceApproval
      ).summary
    }
  }

  func refreshStatus(appState: AppState?) async {
    guard !isPreviewFixture else { return }
    guard let coordinator else {
      hasLoadedInitialStatus = true
      return
    }
    let refreshRevision = statusRefreshRevision
    errorMessage = nil
    lastFlushOutcome = coordinator.lastBackupFlushOutcome
    if appState?.mlsDeviceIdentityMismatch == true {
      isDeviceIdentityMismatch = true
    }

    async let statusResult: Result<LabyrinthBackupStatus, Error> = {
      do { return .success(try await coordinator.labyrinthStatus()) }
      catch { return .failure(error) }
    }()
    async let pendingResult: Result<Bool, Error> = {
      do { return .success(try await coordinator.isDevicePendingApproval()) }
      catch { return .failure(error) }
    }()
    async let unavailableResult: String? = try? await coordinator.labyrinthBackupUnavailableReason()

    let (statusOutcome, pendingOutcome, unavailableReason) = await (
      statusResult,
      pendingResult,
      unavailableResult
    )
    guard !Task.isCancelled, refreshRevision == statusRefreshRevision else { return }
    backupUnavailableReason = unavailableReason

    switch pendingOutcome {
    case .success(let pending):
      isPendingDeviceApproval = pending
    case .failure(let error):
      _ = handlePotentialMismatchError(error, appState: appState)
    }

    // Fetch the device list once and derive approvalState from it instead of issuing
    // a duplicate `getOwnDevices` call (which consumes shared mls-ds inventory slots).
    await refreshDeviceListDetectingMismatch(
      appState: appState,
      expectedRefreshRevision: refreshRevision
    )
    guard !Task.isCancelled, refreshRevision == statusRefreshRevision else { return }

    if let deviceId = resolvedCurrentDeviceId(appState: appState),
       !registeredDevices.isEmpty
    {
      let rows = registeredDevices.compactMap(OwnDeviceApprovalRow.init(registered:))
      approvalState = rows.isEmpty
        ? nil
        : DeviceApprovalState.evaluate(currentDeviceId: deviceId, rows: rows)
    } else if !isDeviceIdentityMismatch {
      approvalState = await appState?.loadDeviceApprovalState()
      guard !Task.isCancelled, refreshRevision == statusRefreshRevision else { return }
    }

    switch statusOutcome {
    case .success(let latest):
      applyRecoveryStatus(
        latest,
        accountDid: coordinator.accountDid,
        appState: appState,
        expectedRefreshRevision: refreshRevision
      )
      hasLoadedInitialStatus = true

      if !isDeviceIdentityMismatch {
        await refreshCompatiblePasskeyBundles(
          coordinator: coordinator,
          expectedRefreshRevision: refreshRevision
        )
        guard !Task.isCancelled, refreshRevision == statusRefreshRevision else { return }
        if latest.archiveEstablished {
          await refreshEstablishedMetadata(
            coordinator: coordinator,
            expectedRefreshRevision: refreshRevision
          )
        }
      }
    case .failure(let error):
      hasLoadedInitialStatus = true
      if !handlePotentialMismatchError(error, appState: appState) {
        logger.error("Failed to fetch backup status: \(error.localizedDescription, privacy: .public)")
        errorMessage = BackupDiagnosticErrorFormatter.format(
          error: error,
          approvalState: approvalState,
          isPendingDeviceApproval: isPendingDeviceApproval
        ).summary
      }
    }
  }

  private func refreshEstablishedMetadata(
    coordinator: MLSClientCoordinator,
    expectedRefreshRevision: UInt64
  ) async {
    if let queue = try? await coordinator.listPendingLabyrinthQueue(limit: 100) {
      guard !Task.isCancelled, expectedRefreshRevision == statusRefreshRevision else { return }
      pendingQueueCount = queue.count
    }

    // Avoid remote reads during unacknowledged recovery attention to keep ack flows strictly local.
    guard !hasUnacknowledgedRecoveryAttention else { return }

    await refreshRecoveryMethods(expectedRefreshRevision: expectedRefreshRevision)
    guard !Task.isCancelled, expectedRefreshRevision == statusRefreshRevision else { return }

    if !isPendingDeviceApproval,
       let sessions = try? await coordinator.listPendingOtcSessions()
    {
      guard !Task.isCancelled, expectedRefreshRevision == statusRefreshRevision else { return }
      pendingOtcSessions = sessions
    }
  }

  func refreshCompatiblePasskeyBundles(
    coordinator: MLSClientCoordinator,
    expectedRefreshRevision: UInt64? = nil
  ) async {
    let revision = expectedRefreshRevision ?? statusRefreshRevision
    guard !Task.isCancelled, revision == statusRefreshRevision,
      let bundles = try? await coordinator.listPasskeyBundles(
        forRpId: LabyrinthPasskeyPolicy.relyingParty
      ),
      !Task.isCancelled, revision == statusRefreshRevision
    else { return }
    compatiblePasskeyBundles = bundles
  }

  func refreshRecoveryMethods(expectedRefreshRevision: UInt64? = nil) async {
    guard let coordinator else { return }
    let revision = expectedRefreshRevision ?? statusRefreshRevision
    guard !Task.isCancelled, revision == statusRefreshRevision,
          let methods = try? await coordinator.listRecoveryMethods(),
          !Task.isCancelled, revision == statusRefreshRevision
    else { return }
    recoveryMethods = methods
    serverHasPasskey = LabyrinthPasskeyPolicy.hasUsablePasskey(
      methods.map { ($0.mechanism, $0.revoked) }
    )
    await refreshCompatiblePasskeyBundles(
      coordinator: coordinator,
      expectedRefreshRevision: revision
    )
  }

  /// Fetches `coordinator.listDevices()` without masking auth 401 or unenrolled-signer mismatches.
  func refreshDeviceListDetectingMismatch(
    appState: AppState?,
    expectedRefreshRevision: UInt64? = nil
  ) async {
    guard let coordinator else { return }
    let actorDeviceId = resolvedCurrentDeviceId(appState: appState) ?? ""
    do {
      let devices = try await coordinator.listDevices()
      guard !Task.isCancelled else { return }
      if let expectedRefreshRevision, expectedRefreshRevision != statusRefreshRevision { return }
      registeredDevices = devices
      // A signed read just succeeded under this device's key, so its identity is intact.
      if isDeviceIdentityMismatch || appState?.mlsDeviceIdentityMismatch == true {
        appState?.mlsDeviceIdentityMismatch = false
        isDeviceIdentityMismatch = false
      }
      var mapped: [String: DeviceRowModel] = [:]
      for dev in devices {
        let row = DeviceRowModel(dev, currentDeviceId: actorDeviceId)
        let key = row.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !key.isEmpty {
          mapped[key] = row
        }
      }
      fetchedDeviceMetadataByID = mapped.merging(explicitDeviceMetadataByID) { _, explicit in explicit }
    } catch {
      guard !Task.isCancelled else { return }
      if let expectedRefreshRevision, expectedRefreshRevision != statusRefreshRevision { return }
      if handlePotentialMismatchError(error, appState: appState) {
        return
      }
      if AppState.isUnenrolledSignerError(error),
         let appState,
         !actorDeviceId.isEmpty,
         let mlsClient = await appState.getMLSAPIClient(),
         let output = try? await mlsClient.getOwnDevices(actorDeviceId: actorDeviceId)
      {
        guard !Task.isCancelled else { return }
        if let expectedRefreshRevision, expectedRefreshRevision != statusRefreshRevision { return }
        if output.items.contains(where: { DeviceRowModel.matchesDeviceID($0.device.deviceId, actorDeviceId) }) {
          appState.mlsDeviceIdentityMismatch = true
          isDeviceIdentityMismatch = true
          return
        }
      }
      logger.debug("Device metadata refresh deferred: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Flags an identity mismatch only on the SDK's proof. A signed read refused for any other
  /// authentication reason (an expired session, a replayed request, a device still awaiting
  /// approval) is shown as an error and never offers the destructive reset.
  @discardableResult
  private func handlePotentialMismatchError(_ error: Error, appState: AppState?) -> Bool {
    if AppState.isDeviceIdentityMismatchError(error) {
      appState?.mlsDeviceIdentityMismatch = true
      isDeviceIdentityMismatch = true
      return true
    }
    if AppState.isSignedDeviceReadAuthError(error) {
      if AppState.isDeviceRevokedError(error) {
        errorMessage = Self.removedDeviceMessage
      } else if AppState.isDeviceNotRegisteredError(error) {
        errorMessage = String(localized: "The chat server doesn’t recognize this device right now. Open Settings > Messages > Chat Checkup to reconnect.")
      } else {
        errorMessage = String(localized: "Catbird couldn’t verify this device with the chat server. Try again in a moment. If this keeps happening, sign out and sign back in.")
      }
    }
    return false
  }

  /// Applies a freshly fetched status and synchronizes all 3 durable Keychain receipts.
  func applyRecoveryStatus(
    _ latest: LabyrinthBackupStatus,
    accountDid: String,
    appState: AppState?,
    allowGenerationReset: Bool = false,
    expectedRefreshRevision: UInt64? = nil
  ) {
    if let expectedRefreshRevision, expectedRefreshRevision != statusRefreshRevision {
      return
    }
    guard allowGenerationReset || latest.recoveryGeneration >= (status?.recoveryGeneration ?? 0) else { return }
    status = latest
    reloadReceiptsFromStorage(accountDid: accountDid, status: latest, appState: appState)
  }

  /// Loads persisted revocation, recovery-code, and passkey-rekey receipts from AppState / Keychain.
  func reloadReceiptsFromStorage(
    accountDid: String,
    status latest: LabyrinthBackupStatus,
    appState: AppState?
  ) {
    let reported = appState?.pendingMLSDeviceRevocationReceipt
      ?? (try? AppState.loadPendingMLSDeviceRevocationReceipt(
        forDID: accountDid,
        backend: keychainBackend,
        purgeDefaults: purgeDefaults
      ))
    let generated = appState?.pendingMLSRecoveryCodeReceipt
      ?? (try? AppState.loadPendingMLSRecoveryCodeReceipt(
        forDID: accountDid,
        backend: keychainBackend,
        purgeDefaults: purgeDefaults
      ))
    let passkeyRekey = appState?.pendingMLSPasskeyRekeyReceipt
      ?? (try? AppState.loadPendingMLSPasskeyRekeyReceipt(
        forDID: accountDid,
        backend: keychainBackend,
        purgeDefaults: purgeDefaults
      ))
    hasUnversionedReceipt = latest.recoveryGeneration == 0
      && (reported != nil || generated != nil || passkeyRekey != nil)
    revocationReceipt = reported.flatMap { $0.isCurrent(for: latest) ? $0 : nil }
    recoveryCodeReceipt = generated.flatMap { $0.isCurrent(for: latest) ? $0 : nil }
    passkeyRekeyReceipt = passkeyRekey.flatMap { $0.isCurrent(for: latest) ? $0 : nil }
  }

  // MARK: - Device Identity Reset

  func resetLocalChatIdentity(
    appState: AppState?,
    discardingUnsavedRecoveryMaterial: Bool = false
  ) async {
    guard let appState else { return }
    isWorking = true
    workingMessage = String(localized: "Resetting local chat identity…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    let didReset = await appState.resetLocalChatIdentity(
      discardingUnsavedRecoveryMaterial: discardingUnsavedRecoveryMaterial
    )
    isDeviceIdentityMismatch = appState.mlsDeviceIdentityMismatch
    guard didReset else {
      errorMessage = String(
        localized: "Nothing was reset. Save your recovery code first, or confirm that you want to erase it."
      )
      return
    }
    if !isDeviceIdentityMismatch {
      statusBanner = String(
        localized: "Local chat identity reset. You can now restore your backup or link another device."
      )
      await refreshStatus(appState: appState)
    } else {
      errorMessage = String(
        localized: "Could not complete identity reset. Check your connection and try again."
      )
    }
  }

  // MARK: - Recovery Code Generation & Acknowledgement

  func generateRecoveryCode(appState: AppState?) async -> AppState.PendingMLSRecoveryCodeReceipt? {
    guard let coordinator else { return nil }
    guard status != nil, revocationReceipt == nil, recoveryCodeReceipt == nil else {
      errorMessage = String(
        localized: "Save and acknowledge your pending recovery report before generating another recovery code."
      )
      return nil
    }
    let requiresDeviceSafetyConfirmation = hasUnacknowledgedRecoveryAttention
    isWorking = true
    workingMessage = String(localized: "Creating recovery code…")
    statusBanner = nil
    errorMessage = nil
    defer { isWorking = false }

    do {
      let material = try await withEnrolledDeviceSigner(
        appState: appState,
        coordinator: coordinator
      ) {
        try await coordinator.setupRecoveryCodeWithReceipt()
      }
      let receipt: AppState.PendingMLSRecoveryCodeReceipt
      if let appState {
        receipt = try appState.retainGeneratedMLSRecoveryCode(
          material,
          requiresDeviceSafetyConfirmation: requiresDeviceSafetyConfirmation
        )
      } else {
        let didHash = try MLSAppGroupStorage.accountDidHash(for: coordinator.accountDid)
        let pending = AppState.PendingMLSRecoveryCodeReceipt(
          recoveryCode: material.code,
          accountDidHash: didHash,
          requiresDeviceSafetyConfirmation: requiresDeviceSafetyConfirmation,
          recoveryGeneration: material.recoveryGeneration
        )
        try AppState.storePendingMLSRecoveryCodeReceipt(
          pending,
          backend: keychainBackend,
          purgeDefaults: purgeDefaults
        )
        receipt = pending
      }
      let refreshed = try await coordinator.labyrinthStatus()
      applyRecoveryStatus(refreshed, accountDid: coordinator.accountDid, appState: appState)
      guard recoveryCodeReceipt == receipt else { return nil }
      warningBanner = String(
        localized: "Save the new recovery code, then explicitly confirm it below. Recovery remains not ready until confirmation."
      )
      if !refreshed.recoveryNeedsAttention {
        errorMessage = String(
          localized: "The recovery code is stored, but recovery safety status could not be confirmed. Keep the code and retry acknowledgement."
        )
      }
      return receipt
    } catch {
      await refreshRecoveryMaterial(appState: appState)
      warningBanner = String(
        localized: "Recovery remains not ready. If secure code storage failed, retry generation; the previous recovery code may no longer work."
      )
      errorMessage = backupErrorMessage(for: error)
      return nil
    }
  }

  @discardableResult
  func acknowledgeGeneratedRecoveryCode(appState: AppState?) async -> Bool {
    guard let coordinator,
          let receipt = recoveryCodeReceipt,
          let generation = receipt.recoveryGeneration,
          generation > 0
    else {
      return false
    }
    isWorking = true
    workingMessage = String(localized: "Confirming saved recovery code…")
    statusBanner = nil
    errorMessage = nil
    defer { isWorking = false }

    var acknowledgedStatus: LabyrinthBackupStatus?
    if let appState {
      let acknowledged = await appState.acknowledgePendingMLSRecoveryCodeReceipt(
        expected: receipt,
        nativeAcknowledger: {
          acknowledgedStatus = try await coordinator.acknowledgeRecoveryGeneration(expectedGeneration: generation)
        }
      )
      guard acknowledged else {
        await refreshRecoveryMaterial(appState: appState)
        errorMessage = String(
          localized: "Couldn’t finish acknowledgement. The recovery code remains stored on this device; retry after resolving the error."
        )
        return false
      }
    } else {
      do {
        acknowledgedStatus = try await coordinator.acknowledgeRecoveryGeneration(expectedGeneration: generation)
        guard try AppState.loadPendingMLSRecoveryCodeReceipt(
          forDID: coordinator.accountDid,
          backend: keychainBackend,
          purgeDefaults: purgeDefaults
        ) == receipt else {
          throw CancellationError()
        }
        try AppState.clearPendingMLSRecoveryCodeReceipt(
          forDID: coordinator.accountDid,
          backend: keychainBackend
        )
        status = acknowledgedStatus
      } catch {
        await refreshRecoveryMaterial(appState: appState)
        errorMessage = backupErrorMessage(for: error)
        return false
      }
    }

    // Immediately apply acknowledged status synchronously on @MainActor so views clear
    // "Not Ready" without waiting for a trailing async refresh hop.
    if let acknowledgedStatus {
      applyRecoveryStatus(acknowledgedStatus, accountDid: coordinator.accountDid, appState: appState)
    } else {
      recoveryCodeReceipt = nil
    }
    confirmedRevokedDeviceSecured = false
    warningBanner = nil
    statusBanner = String(localized: "Recovery code saved and confirmed.")

    // Strictly local SQLite refresh — zero network writes during acknowledgement.
    await refreshRecoveryMaterial(appState: appState)
    return true
  }

  @discardableResult
  func acknowledgeDeviceRevocationReceipt(
    _ receipt: AppState.PendingMLSDeviceRevocationReceipt,
    appState: AppState?
  ) async -> Bool {
    guard let coordinator else {
      return false
    }
    var acknowledgedStatus: LabyrinthBackupStatus?
    let confirmGeneration: @MainActor () async throws -> LabyrinthBackupStatus? = {
      try await AppState.acknowledgeDeviceRevocationGeneration(
        for: receipt,
        acknowledge: { try await coordinator.acknowledgeRecoveryGeneration(expectedGeneration: $0) },
        currentStatus: { try await coordinator.labyrinthStatus() }
      )
    }
    if let appState {
      guard await appState.acknowledgePendingMLSDeviceRevocationReceipt(
        expected: receipt,
        nativeAcknowledger: {
          acknowledgedStatus = try await confirmGeneration()
        }
      ) else {
        return false
      }
    } else {
      do {
        acknowledgedStatus = try await confirmGeneration()
        guard try AppState.loadPendingMLSDeviceRevocationReceipt(
          forDID: coordinator.accountDid,
          backend: keychainBackend,
          purgeDefaults: purgeDefaults
        ) == receipt else {
          return false
        }
        try AppState.clearPendingMLSDeviceRevocationReceipt(
          forDID: coordinator.accountDid,
          backend: keychainBackend
        )
      } catch {
        return false
      }
    }
    if let acknowledgedStatus {
      status = acknowledgedStatus
    }
    revocationReceipt = nil
    await refreshRecoveryMaterial(appState: appState)
    return true
  }

  // MARK: - Option 2A Passkey-Only Epoch Rotation Receipt Handling

  /// Handles `removeRecoveryMethod` return values, persisting either a 40-char replacement receipt
  /// OR a lightweight `PendingMLSPasskeyRekeyReceipt` (Option 2A) without ever forcing a recovery code.
  ///
  /// The server has already rotated by the time this runs, so a replacement code in `outcome`
  /// is the only copy there is. If it cannot be written to the Keychain it is still returned and
  /// held in memory, with an error telling the user to save it now.
  func handleRecoveryMethodRemovalOutcome(
    _ outcome: LabyrinthRevocationOutcome,
    accountDid: String,
    appState: AppState?
  ) throws -> RecoveryMethodRemovalResult {
    let didHash = try MLSAppGroupStorage.accountDidHash(for: accountDid)
    if let replacementCode = outcome.rekeyedRecoveryCode, !replacementCode.isEmpty {
      let receipt = AppState.PendingMLSRecoveryCodeReceipt(
        recoveryCode: replacementCode,
        accountDidHash: didHash,
        requiresDeviceSafetyConfirmation: true,
        recoveryGeneration: outcome.status.recoveryGeneration
      )
      var storedSecurely = true
      do {
        if let appState {
          let material = GeneratedRecoveryCode(
            code: replacementCode,
            recoveryGeneration: outcome.status.recoveryGeneration
          )
          _ = try appState.retainGeneratedMLSRecoveryCode(
            material,
            requiresDeviceSafetyConfirmation: true,
            keepingInMemoryIfStorageFails: true
          )
        } else {
          try AppState.storePendingMLSRecoveryCodeReceipt(
            receipt,
            backend: keychainBackend,
            purgeDefaults: purgeDefaults
          )
        }
      } catch {
        storedSecurely = false
        logger.error(
          "Couldn’t store the replacement recovery code in Keychain: \(error.localizedDescription, privacy: .public)"
        )
      }
      applyRecoveryStatus(outcome.status, accountDid: accountDid, appState: appState)
      if !storedSecurely {
        recoveryCodeReceipt = receipt
        errorMessage = String(
          localized: "Catbird couldn’t store this recovery code securely on this device. Save it now. It won’t be shown again after you close Catbird."
        )
      }
      return .rekeyedRecoveryCode(receipt)
    }

    if !outcome.rekeyedPasskeyIds.isEmpty {
      let receipt = AppState.PendingMLSPasskeyRekeyReceipt(
        accountDidHash: didHash,
        recoveryGeneration: outcome.status.recoveryGeneration,
        rekeyedPasskeyCount: outcome.rekeyedPasskeyIds.count,
        recordedAtEpochSeconds: Int64(Date().timeIntervalSince1970)
      )
      // The receipt only remembers that a confirmation is owed; the status carries the
      // same fact, so a failed write must not hide the rotation that already happened.
      do {
        if let appState {
          try appState.retainPasskeyRekeyReceipt(receipt)
        } else {
          try AppState.storePendingMLSPasskeyRekeyReceipt(
            receipt,
            backend: keychainBackend,
            purgeDefaults: purgeDefaults
          )
        }
      } catch {
        logger.error(
          "Couldn’t store the passkey update receipt in Keychain: \(error.localizedDescription, privacy: .public)"
        )
      }
      applyRecoveryStatus(outcome.status, accountDid: accountDid, appState: appState)
      return .rekeyedPasskeys(receipt)
    }

    applyRecoveryStatus(outcome.status, accountDid: accountDid, appState: appState)
    return .removed
  }

  func removeRecoveryMethod(
    vdeviceId: Data,
    appState: AppState?
  ) async -> RecoveryMethodRemovalResult? {
    guard let coordinator, !isWorking else { return nil }
    let accountDid = coordinator.accountDid
    if let appState, appState.userDID != accountDid { return nil }
    isWorking = true
    workingMessage = String(localized: "Removing recovery method…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    do {
      let outcome = try await coordinator.removeRecoveryMethod(vdeviceId: vdeviceId)
      // Circle keys the removed method could open are replaced.
      if let appState { Task { await appState.resumeOwnedCircles() } }
      // The removal committed. Discard pre-removal reads before asking for updated inventory.
      statusRefreshRevision &+= 1
      recoveryMethods.removeAll { $0.vdeviceId == vdeviceId }
      serverHasPasskey = outcome.status.hasPasskeyPrf
      let result = try handleRecoveryMethodRemovalOutcome(
        outcome,
        accountDid: accountDid,
        appState: appState
      )
      if case .removed = result {
        statusBanner = String(localized: "Recovery method removed.")
      }
      await refreshRecoveryMethods()
      return result
    } catch {
      errorMessage = backupErrorMessage(for: error)
      return nil
    }
  }

  /// Acknowledges Option 2A passkey-only rotation (`acknowledgeRecoveryGeneration`) and clears
  /// `PendingMLSPasskeyRekeyReceipt`, immediately unblocking replacement passkey registration.
  @discardableResult
  func acknowledgePasskeyRekey(
    accountDid overrideAccountDid: String? = nil,
    appState: AppState?,
    nativeAcknowledger: (@MainActor (UInt64) async throws -> LabyrinthBackupStatus)? = nil
  ) async -> Bool {
    let targetAccountDid = overrideAccountDid ?? coordinator?.accountDid
    guard let targetAccountDid else { return false }

    let generation = passkeyRekeyReceipt?.recoveryGeneration ?? status?.recoveryGeneration ?? 0
    guard generation > 0 else { return false }

    let ackClosure: @MainActor (UInt64) async throws -> LabyrinthBackupStatus
    if let nativeAcknowledger {
      ackClosure = nativeAcknowledger
    } else if let coordinator {
      ackClosure = { expectedGen in
        try await coordinator.acknowledgeRecoveryGeneration(expectedGeneration: expectedGen)
      }
    } else {
      return false
    }

    isWorking = true
    workingMessage = String(localized: "Confirming passkey update…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    var acknowledgedStatus: LabyrinthBackupStatus?
    if let receipt = passkeyRekeyReceipt {
      if let appState {
        let ok = await appState.acknowledgePendingMLSPasskeyRekeyReceipt(
          expected: receipt,
          nativeAcknowledger: {
            acknowledgedStatus = try await ackClosure(receipt.recoveryGeneration)
          }
        )
        guard ok else {
          errorMessage = String(localized: "Couldn’t confirm the passkey update. Please try again.")
          return false
        }
      } else {
        do {
          acknowledgedStatus = try await ackClosure(receipt.recoveryGeneration)
          guard try AppState.loadPendingMLSPasskeyRekeyReceipt(
            forDID: targetAccountDid,
            backend: keychainBackend,
            purgeDefaults: purgeDefaults
          ) == receipt else {
            throw CancellationError()
          }
          try AppState.clearPendingMLSPasskeyRekeyReceipt(
            forDID: targetAccountDid,
            backend: keychainBackend
          )
        } catch {
          errorMessage = backupErrorMessage(for: error)
          return false
        }
      }
    } else {
      do {
        acknowledgedStatus = try await ackClosure(generation)
      } catch {
        errorMessage = backupErrorMessage(for: error)
        return false
      }
    }

    if let acknowledgedStatus {
      applyRecoveryStatus(acknowledgedStatus, accountDid: targetAccountDid, appState: appState)
    } else {
      await refreshRecoveryMaterial(appState: appState)
    }
    confirmedPasskeyRekeyDeviceSecured = false
    warningBanner = nil
    statusBanner = String(
      localized: "Passkey update confirmed. You can now add a replacement passkey."
    )
    return true
  }

  // MARK: - Passkey Registration & Restoration

  func enrollPasskey(
    appState: AppState?,
    allowingAdditional: Bool = false
  ) async -> BackupPasskeyCoordinator.RegistrationOutcome? {
    guard let coordinator else { return nil }
    guard status != nil else {
      errorMessage = String(
        localized: "Catbird couldn’t check your backup status. Try again before adding a passkey."
      )
      return nil
    }
    guard !hasUnacknowledgedRecoveryAttention else {
      errorMessage = String(
        localized: "Finish confirming your pending recovery update before adding a passkey."
      )
      return nil
    }
    guard let anchor = backupPasskeyPresentationAnchor() else {
      errorMessage = UserFacingError.message(for: BackupPasskeyError.missingPresentationAnchor)
      return nil
    }

    isWorking = true
    workingMessage = String(localized: "Preparing your backup…")
    errorMessage = nil
    statusBanner = nil
    needsRestoreAfterPasskeyPreflight = false
    defer { isWorking = false }

    let passkeyService = BackupPasskeyCoordinator(
      archiveClient: coordinator,
      authDriver: SystemBackupPasskeyAuthDriver(anchor: anchor)
    )
    let displayName = accountHandleOnly(appState: appState)

    do {
      let outcome = try await withEnrolledDeviceSigner(
        appState: appState,
        coordinator: coordinator
      ) {
        try await passkeyService.registerPasskey(
          accountDid: coordinator.accountDid,
          displayName: displayName,
          currentStatus: status,
          allowingAdditional: allowingAdditional,
          onNeedsConfirmationStep: { [weak self] in
            self?.workingMessage = String(
              localized: "Confirm once more with Face ID to finish linking your passkey…"
            )
          }
        )
      }
      switch outcome {
      case .registered(let latest):
        applyRecoveryStatus(latest, accountDid: coordinator.accountDid, appState: appState)
        serverHasPasskey = true
        lastFlushOutcome = coordinator.lastBackupFlushOutcome
        if let methods = try? await coordinator.listRecoveryMethods() {
          recoveryMethods = methods
        }
        await refreshCompatiblePasskeyBundles(coordinator: coordinator)
        statusBanner = String(localized: "Passkey added to protect your encrypted chat backup.")
        warningBanner = nil
        errorMessage = nil
      case .confirmationRequiredExistingPasskey:
        isConfirmingAdditionalPasskey = true
      case .needsRestoreFirst:
        needsRestoreAfterPasskeyPreflight = true
        warningBanner = BackupCopy.protectionUnavailable
      }
      return outcome
    } catch let passkeyError as BackupPasskeyError where passkeyError == .cancelled {
      return nil
    } catch {
      errorMessage = backupErrorMessage(for: error)
      return nil
    }
  }

  func restoreWithPasskey(appState: AppState?) async -> String? {
    guard let coordinator else { return nil }
    guard let anchor = backupPasskeyPresentationAnchor() else {
      errorMessage = UserFacingError.message(for: BackupPasskeyError.missingPresentationAnchor)
      return nil
    }

    isWorking = true
    workingMessage = String(localized: "Unlocking your backup with Passkey…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    let passkeyService = BackupPasskeyCoordinator(
      archiveClient: coordinator,
      authDriver: SystemBackupPasskeyAuthDriver(anchor: anchor)
    )

    do {
      let restored = try await passkeyService.restoreWithPasskey(
        accountDid: coordinator.accountDid,
        allowedCredentialIDs: compatiblePasskeyCredentialIDs
      )
      applyRecoveryStatus(restored, accountDid: coordinator.accountDid, appState: appState)
      await refreshApprovalAndOutcome(restored: restored, appState: appState)
      return statusBanner
    } catch let passkeyError as BackupPasskeyError where passkeyError == .cancelled {
      return nil
    } catch {
      guard !(error is CancellationError) else { return nil }
      Logger(subsystem: "blue.catbird", category: "BackupHub")
        .error("Failed to restore backup with passkey: \(error.localizedDescription, privacy: .public)")
      await refreshApprovalStateAfterRefusal(error, appState: appState)
      errorMessage = backupErrorMessage(for: error)
      return nil
    }
  }

  func restoreWithRecoveryCode(_ input: String, appState: AppState?) async -> String? {
    guard let coordinator else { return nil }
    let cleaned = RecoveryCodeFormatting.cleanInput(input)
    guard !cleaned.isEmpty else { return nil }

    isWorking = true
    workingMessage = String(localized: "Restoring your encrypted backup…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    do {
      let restored = try await coordinator.restoreWithRecoveryCode(cleaned)
      applyRecoveryStatus(restored, accountDid: coordinator.accountDid, appState: appState)
      await refreshApprovalAndOutcome(restored: restored, appState: appState)
      return statusBanner
    } catch {
      guard !(error is CancellationError) else { return nil }
      Logger(subsystem: "blue.catbird", category: "BackupHub")
        .error("Failed to restore backup with recovery code: \(error.localizedDescription, privacy: .public)")
      await refreshApprovalStateAfterRefusal(error, appState: appState)
      errorMessage = backupErrorMessage(for: error)
      return nil
    }
  }

  private func refreshApprovalAndOutcome(
    restored: LabyrinthBackupStatus,
    appState: AppState?
  ) async {
    guard let coordinator else { return }
    do {
      isPendingDeviceApproval = try await coordinator.isDevicePendingApproval()
    } catch {
      _ = handlePotentialMismatchError(error, appState: appState)
    }
    approvalState = await appState?.loadDeviceApprovalState()

    let message = LabyrinthSettingsAndRestoreView.restoreOutcome(
      stillPending: isPendingDeviceApproval,
      approval: approvalState
    )
    statusBanner = message
    if restored.recoveryMethodStale {
      warningBanner = String(
        localized: "This recovery method is older than 180 days. It still works, but recreate it when convenient."
      )
    } else if !restored.rotationExclusions.isEmpty {
      warningBanner = String(
        localized: "Some recovery methods were removed during a previous update. Review Recovery Methods to replace them."
      )
    } else {
      warningBanner = nil
    }
    errorMessage = nil
    await refreshDeviceListDetectingMismatch(appState: appState)
  }

  // MARK: - Start Fresh (Clear Old Backup Chain)

  /// Plain copy for a backup step the chat server refused, or `nil` when `error` is not a refusal.
  ///
  /// What a removed device is told wherever a backup step is refused.
  nonisolated static var removedDeviceMessage: String {
    String(
      localized:
        "This device was removed from encrypted chat. Open Settings > Messages > Chat Checkup to set it up again."
    )
  }

  /// True when `error` is the chat server or the PDS Space turning a backup step away,
  /// as opposed to a network failure or a wrong recovery code.
  nonisolated static func isBackupRefusal(_ error: Error) -> Bool {
    let raw = "\(String(describing: error)) \(error.localizedDescription)".lowercased()
    let refusalTerms = [
      "store refused access",
      "notauthorized",
      "not authorized",
      "forbidden",
      "pendingdeviceaccess",
      "devicependingapproval",
      "devicerevoked",
      "devicetombstoned",
    ]
    return refusalTerms.contains(where: { raw.contains($0) })
  }

  /// Asks the server where this device stands after a refused backup step, so the message
  /// that follows describes the device as the server sees it and not as it last saw itself.
  private func refreshApprovalStateAfterRefusal(_ error: Error, appState: AppState?) async {
    guard approvalState != .revoked, Self.isBackupRefusal(error) else { return }
    if let latest = await appState?.loadDeviceApprovalState() {
      approvalState = latest
    }
  }

  /// The chat library reports every refusal (HTTP 401/403 from the chat server or the PDS Space)
  /// as "store refused access" and drops the server's reason. On a device that is still waiting
  /// for approval the usual cause is the one-hour deny window, so say when setup can finish.
  nonisolated static func backupRefusalMessage(
    for error: Error,
    approvalState: DeviceApprovalState?,
    isPendingDeviceApproval: Bool
  ) -> String? {
    let raw = "\(String(describing: error)) \(error.localizedDescription)".lowercased()
    if raw.contains("devicerevoked") || raw.contains("devicetombstoned") {
      return removedDeviceMessage
    }
    guard isBackupRefusal(error) else { return nil }
    // A device removed while it waited keeps its local "pending" flag, so the server's
    // answer wins: a removed device is never told to wait for an approval that cannot come.
    if approvalState == .revoked { return removedDeviceMessage }

    let isPending = approvalState?.isPending == true || isPendingDeviceApproval
    guard isPending else {
      return String(
        localized: "Your chat server didn’t accept this backup request. Check that this device is still listed in Devices, then try again."
      )
    }
    if case .askApprover(let approvers, let date) = approvalState, date > Date() {
      let name = approvers.first?.displayName ?? String(localized: "another device")
      let formatted = date.formatted(date: .omitted, time: .shortened)
      return String(
        localized: "This device is still waiting to be approved. Approve it from \(name), or finish setting up your backup after \(formatted)."
      )
    }
    if let date = approvalState?.selfApprovalDate, date > Date() {
      let formatted = date.formatted(date: .omitted, time: .shortened)
      return String(
        localized: "This device is still in its one-hour waiting period. You can finish setting up your backup after \(formatted), or approve this device from another one now."
      )
    }
    return String(
      localized: "This device is still waiting to be approved. Approve it from another device, or try again once its one-hour waiting period has passed."
    )
  }

  /// The message to show for a failed backup step: clean, human-readable copy without raw
  /// Rust FFI enum debug output.
  func backupErrorMessage(for error: Error) -> String {
    BackupDiagnosticErrorFormatter.format(
      error: error,
      approvalState: approvalState,
      isPendingDeviceApproval: isPendingDeviceApproval
    ).summary
  }

  nonisolated static func startFreshErrorMessage(
    for error: Error,
    approvalState: DeviceApprovalState?
  ) -> String {
    let raw = "\(String(describing: error)) \(error.localizedDescription)".lowercased()
    if let summary = BackupDiagnosticErrorFormatter.unreadableSessionSummary(forLowercased: raw) {
      return summary
    }
    if raw.contains("sibling") || raw.contains("recently active") || raw.contains("active device") {
      return String(
        localized: "Another device on your account was active recently. Approve this device from it, or try starting fresh again in a little while."
      )
    }
    if raw.contains("hold") || raw.contains("notice") || raw.contains("deny window") {
      if let date = approvalState?.selfApprovalDate, date > Date() {
        let formatted = date.formatted(date: .abbreviated, time: .shortened)
        return String(
          localized: "This device is still in its one-hour waiting period. You can approve it from another device now, or it finishes on its own after \(formatted)."
        )
      }
      return String(
        localized: "This device is still in its one-hour waiting period. Approve it from another device, or wait for the hour to pass."
      )
    }
    if approvalState?.isPending == true,
       raw.contains("notauthorized") || raw.contains("not authorized") || raw.contains("401")
       || raw.contains("forbidden") || raw.contains("refused access")
    {
      if case .askApprover(let approvers, let date) = approvalState {
        let name = approvers.first?.displayName ?? String(localized: "another device")
        let formatted = date.formatted(date: .abbreviated, time: .shortened)
        return String(
          localized: "Starting fresh isn’t available yet. Approve this device from \(name), or try again after \(formatted)."
        )
      }
      if let date = approvalState?.selfApprovalDate, date > Date() {
        let formatted = date.formatted(date: .abbreviated, time: .shortened)
        return String(
          localized: "Starting fresh isn’t available until this device’s one-hour waiting period finishes (around \(formatted))."
        )
      }
      return String(
        localized: "Starting fresh isn’t available for this device yet. Try again once its one-hour waiting period has finished."
      )
    }
    let internalTerms = [
      "labyrinth",
      "epoch",
      "ownermailbox",
      "purgemailbox",
      "deletespace",
      "createspace",
      "mlserror",
      "uniffi",
    ]
    let fallback = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackLower = fallback.lowercased()
    if fallback.isEmpty || internalTerms.contains(where: { fallbackLower.contains($0) || raw.contains($0) }) {
      return String(
        localized: "Couldn’t start a fresh backup right now. Check your connection and try again."
      )
    }
    return fallback
  }

  /// Destructively clears the account's old encrypted backup chain and starts a fresh empty backup
  /// on this device, keeping this device's identity intact so a pending device can self-promote
  /// once the one-hour deny window passes.
  func startFreshBackup(
    appState: AppState?,
    accountDid overrideAccountDid: String? = nil,
    runner: (@MainActor () async throws -> LabyrinthBackupStatus)? = nil
  ) async -> String? {
    let targetAccountDid = overrideAccountDid ?? coordinator?.accountDid
    guard let targetAccountDid else { return nil }

    let executeStartFresh: @MainActor () async throws -> LabyrinthBackupStatus
    if let runner {
      executeStartFresh = runner
    } else if let coordinator {
      executeStartFresh = {
        try await coordinator.startFreshLabyrinthBackup()
      }
    } else {
      return nil
    }

    cancelPendingTasks()
    statusRefreshRevision &+= 1
    isWorking = true
    workingMessage = String(localized: "Deleting old backup and starting fresh…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    do {
      let restarted = try await executeStartFresh()
      cancelPendingTasks()
      statusRefreshRevision &+= 1
      let postResetRevision = statusRefreshRevision
      if let appState, appState.userDID == targetAccountDid {
        appState.clearPendingMLSRecoveryReceipts()
      } else if let hash = try? MLSAppGroupStorage.accountDidHash(for: targetAccountDid) {
        AppState.purgeMLSRecoveryReceipts(
          accountDidHash: hash,
          backend: keychainBackend,
          defaults: .standard
        )
      }

      recoveryMethods = []
      pendingOtcSessions = []
      serverHasPasskey = false
      revocationReceipt = nil
      recoveryCodeReceipt = nil
      passkeyRekeyReceipt = nil
      hasUnversionedReceipt = false
      confirmedRevokedDeviceSecured = false
      confirmedPasskeyRekeyDeviceSecured = false
      needsRestoreAfterPasskeyPreflight = false

      applyRecoveryStatus(
        restarted,
        accountDid: targetAccountDid,
        appState: appState,
        allowGenerationReset: true,
        expectedRefreshRevision: postResetRevision
      )
      if let coordinator {
        lastFlushOutcome = coordinator.lastBackupFlushOutcome
        if let pending = try? await coordinator.isDevicePendingApproval() {
          isPendingDeviceApproval = pending
        }
        approvalState = await appState?.loadDeviceApprovalState()
        await refreshDeviceListDetectingMismatch(appState: appState)
        if let queue = try? await coordinator.listPendingLabyrinthQueue(limit: 100) {
          pendingQueueCount = queue.count
        }
      } else {
        isPendingDeviceApproval = false
        approvalState = nil
        pendingQueueCount = 0
      }

      warningBanner = nil
      errorMessage = nil
      let message = String(
        localized: "Started a fresh encrypted backup. Add a passkey or recovery code to protect it."
      )
      statusBanner = message
      return message
    } catch {
      cancelPendingTasks()
      statusRefreshRevision &+= 1
      let postFailureRevision = statusRefreshRevision
      let mappedError = Self.startFreshErrorMessage(for: error, approvalState: approvalState)
      if let coordinator {
        if let refreshed = try? await coordinator.labyrinthStatus() {
          applyRecoveryStatus(
            refreshed,
            accountDid: targetAccountDid,
            appState: appState,
            allowGenerationReset: true,
            expectedRefreshRevision: postFailureRevision
          )
          if !refreshed.archiveEstablished {
            recoveryMethods = []
            serverHasPasskey = false
            pendingOtcSessions = []
          }
        }
        if let methods = try? await coordinator.listRecoveryMethods() {
          recoveryMethods = methods
          serverHasPasskey = methods.contains { $0.mechanism == "passkey" && !$0.revoked }
        }
        if let sessions = try? await coordinator.listPendingOtcSessions() {
          pendingOtcSessions = sessions
        }
        if let pending = try? await coordinator.isDevicePendingApproval() {
          isPendingDeviceApproval = pending
        }
        approvalState = await appState?.loadDeviceApprovalState()
        await refreshDeviceListDetectingMismatch(appState: appState)
        if let queue = try? await coordinator.listPendingLabyrinthQueue(limit: 100) {
          pendingQueueCount = queue.count
        }
      }
      errorMessage = mappedError
      return nil
    }
  }

  // MARK: - Device Friendly Name Lookup for Pending Pairing Sessions

  func friendlyDeviceName(forPendingSession session: PendingOtcSessionInfo) -> String {
    if let match = registeredDevices.first(where: { $0.signaturePublicKey == session.initiatorDeviceKeyPubkey }) {
      let trimmed = match.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !trimmed.isEmpty {
        return trimmed
      }
      return String(localized: "Device \(String(match.deviceId.prefix(8)))")
    }
    return String(localized: "New Catbird device")
  }

  static func retryAfterEnrollingDeviceSigner<T>(
    operation: () async throws -> T,
    enroll: () async -> AppState.MLSDeviceReenrollmentOutcome
  ) async throws -> T {
    do {
      return try await operation()
    } catch {
      guard AppState.isUnenrolledSignerError(error) else {
        throw error
      }
      let outcome = await enroll()
      guard outcome == .reenrolled else {
        throw error
      }
      return try await operation()
    }
  }

  private func withEnrolledDeviceSigner<T>(
    appState: AppState?,
    coordinator: MLSClientCoordinator,
    operation: () async throws -> T
  ) async throws -> T {
    try await Self.retryAfterEnrollingDeviceSigner(
      operation: operation,
      enroll: { [weak self] in
        guard let appState else { return .skipped }
        let outcome = await appState.attemptUnregisteredMLSDeviceReenrollment(
          using: coordinator,
          force: true
        )
        if outcome == .identityMismatch {
          self?.isDeviceIdentityMismatch = true
        }
        return outcome
      }
    )
  }

  // MARK: - Honest Back Up Now (Advanced & Diagnostics)

  func runBackUpNow(appState: AppState?) async -> String? {
    guard let coordinator else { return nil }
    isWorking = true
    workingMessage = String(localized: "Syncing encrypted backup…")
    errorMessage = nil
    statusBanner = nil
    defer { isWorking = false }

    do {
      if status?.archiveEstablished != true {
        let prepared = try await withEnrolledDeviceSigner(
          appState: appState,
          coordinator: coordinator
        ) {
          try await coordinator.prepareLabyrinthArchive()
        }
        guard let prepared else {
          warningBanner = BackupCopy.protectionUnavailable
          return warningBanner
        }
        applyRecoveryStatus(prepared, accountDid: coordinator.accountDid, appState: appState)
      }
      let report = try await withEnrolledDeviceSigner(
        appState: appState,
        coordinator: coordinator
      ) {
        try await coordinator.flushLabyrinthQueueReport()
      }
      lastFlushOutcome = coordinator.lastBackupFlushOutcome
      if let latest = try? await coordinator.labyrinthStatus() {
        applyRecoveryStatus(latest, accountDid: coordinator.accountDid, appState: appState)
      }
      if let queue = try? await coordinator.listPendingLabyrinthQueue(limit: 100) {
        pendingQueueCount = queue.count
      }

      switch report.state {
      case .flushed:
        let message: String
        if report.flushedCount > 0 {
          message = String(localized: "Backed up \(Int(report.flushedCount)) pending items.")
        } else {
          message = String(localized: "Backup synced with your server.")
        }
        statusBanner = message
        return message
      case .idleFresh:
        let message = String(localized: "Everything is already up to date.")
        statusBanner = message
        return message
      case .notEstablished:
        let message = String(
          localized: "No messages to back up yet. Backups begin with your first encrypted chat."
        )
        statusBanner = message
        return message
      case .disabled:
        let message = String(localized: "Account backups are currently off.")
        warningBanner = message
        return message
      }
    } catch {
      lastFlushOutcome = coordinator.lastBackupFlushOutcome
      errorMessage = backupErrorMessage(for: error)
      return nil
    }
  }
}
