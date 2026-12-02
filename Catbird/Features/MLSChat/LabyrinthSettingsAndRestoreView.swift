import CatbirdMLSCore
import Foundation
import PetrelCatbird
import SwiftUI

/// Scroll targets for the outcome rows at the top of the Encrypted Chat Backups screen.
enum LabyrinthResultAnchor {
  static let error = "labyrinth-result-error"
  static let warning = "labyrinth-result-warning"
  static let success = "labyrinth-result-success"
}

/// Compatibility wrapper preserving the exact struct name, initializer, and static test seams
/// for the redesigned 6-screen Encrypted Chat Backups experience (`Features/MLSChat/Backup/`).
@MainActor
struct LabyrinthSettingsAndRestoreView: View {
  let coordinator: MLSClientCoordinator?
  var currentDeviceId: String? = nil
  var deviceMetadataByID: [String: DeviceRowModel] = [:]
  var initialPresentation: BackupInitialPresentation = .hub

  @State private var viewModel: BackupHubViewModel

  init(
    coordinator: MLSClientCoordinator?,
    currentDeviceId: String? = nil,
    deviceMetadataByID: [String: DeviceRowModel] = [:],
    initialPresentation: BackupInitialPresentation = .hub
  ) {
    self.coordinator = coordinator
    self.currentDeviceId = currentDeviceId
    self.deviceMetadataByID = deviceMetadataByID
    self.initialPresentation = initialPresentation
    _viewModel = State(
      initialValue: BackupHubViewModel(
        coordinator: coordinator,
        currentDeviceId: currentDeviceId,
        deviceMetadataByID: deviceMetadataByID
      )
    )
  }

  var body: some View {
    EncryptedChatBackupsHubView(
      viewModel: viewModel,
      initialPresentation: initialPresentation
    )
  }

  // MARK: - Preserved Static Test Helpers

  /// "On" only once the engine has opened or created this account's archive on the server.
  /// A new account's local default says enabled before anything exists anywhere.
  nonisolated static func backupStatusLabel(enabled: Bool, established: Bool) -> String {
    guard enabled else {
      return String(localized: "Off")
    }
    return established
      ? String(localized: "On", comment: "Labyrinth encrypted backup status when active and established")
      : String(localized: "Setting Up", comment: "Labyrinth encrypted backup status before initial archive creation")
  }

  nonisolated static func canRevokeDevice(
    _ targetDeviceId: String,
    currentDeviceId: String?,
    totalActiveCount: Int
  ) -> Bool {
    let trimmed = targetDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, totalActiveCount > 1 else { return false }
    if DeviceRowModel.matchesDeviceID(trimmed, currentDeviceId) {
      return false
    }
    return true
  }

  nonisolated static func mapOwnDevicesByID(
    _ items: [BlueCatbirdChatDefs.OwnDeviceView],
    currentDeviceId: String?,
    now: Date = Date()
  ) -> [String: DeviceRowModel] {
    var mapped: [String: DeviceRowModel] = [:]
    for item in items {
      let row = DeviceRowModel(item, currentDeviceId: currentDeviceId, now: now)
      let key = row.deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !key.isEmpty {
        mapped[key] = row
      }
    }
    return mapped
  }

  nonisolated static func resolveDeviceMetadata(
    for deviceId: String,
    explicit: [String: DeviceRowModel],
    fetched: [String: DeviceRowModel]
  ) -> DeviceRowModel? {
    let normalized = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return nil }
    if let match = explicit[normalized] {
      return match
    }
    if let caseInsensitiveExplicit = explicit.first(where: { $0.key.lowercased() == normalized })?.value {
      return caseInsensitiveExplicit
    }
    return fetched[normalized]
  }

  /// The banner after a restore: whether this device is approved now, or when it will be.
  nonisolated static func restoreOutcome(
    stillPending: Bool,
    approval: DeviceApprovalState?,
    now: Date = Date()
  ) -> String {
    guard stillPending else {
      return String(
        localized: "Backup restored. This device is approved for encrypted chat.",
        comment: "Banner after a backup restore approved this device"
      )
    }
    if let due = approval?.selfApprovalDate, due > now {
      let when = DeviceApprovalCopy.formatted(due, now: now, locale: .current, timeZone: .current)
      return String(
        localized: "Backup restored. This device approves itself \(when), unless another of your devices approves it sooner.",
        comment: "Banner after a backup restore on a device that waits out the approval hold"
      )
    }
    return String(
      localized: "Backup restored. This device is finishing its approval. Check again in a moment.",
      comment: "Banner after a backup restore whose approval is still publishing"
    )
  }
}
