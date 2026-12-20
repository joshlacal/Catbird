import Foundation

// MARK: - Persistent Device Security Alert (P0 S4)

/// Lightweight, pure input row for `DeviceSecurityAlert.evaluate(...)` so top-level alerting
/// stays unit-testable without requiring FFI fixtures.
struct DeviceSecurityRow: Equatable, Sendable {
  let deviceId: String
  let deviceName: String?
  let status: String
  let isCurrentDevice: Bool
  let unrecognized: Bool
  /// The chat library's hint that this sibling was already on the account when this device
  /// joined it. Set only for an active sibling whose keys agree.
  let predatesThisDevice: Bool
  /// The chat library's hint that this sibling added this device to its encrypted chats.
  let admittedThisDevice: Bool

  init(
    deviceId: String,
    deviceName: String? = nil,
    status: String,
    isCurrentDevice: Bool = false,
    unrecognized: Bool = false,
    predatesThisDevice: Bool = false,
    admittedThisDevice: Bool = false
  ) {
    self.deviceId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmed = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.deviceName = trimmed.isEmpty ? nil : String(trimmed.prefix(128))
    self.status = status.trimmingCharacters(in: .whitespacesAndNewlines)
    self.isCurrentDevice = isCurrentDevice
    self.unrecognized = unrecognized
    self.predatesThisDevice = predatesThisDevice
    self.admittedThisDevice = admittedThisDevice
  }

  /// Unrecognized with no sign that the device belongs to the account. A sibling that only
  /// awaits confirmation here is listed on the Devices screen without this alert.
  var isUnrecognizedWithoutHint: Bool {
    unrecognized && !predatesThisDevice && !admittedThisDevice
  }

  var displayName: String {
    if let deviceName, !OwnDeviceApprovalRow.genericDeviceNames.contains(deviceName.lowercased()) {
      return deviceName
    }
    return "Device \(deviceId.prefix(8))"
  }
}

/// Persistent, non-dismissible top-level alert surfaced on Messages whenever any sibling device
/// on the account is unrecognized, `pds_only`, `witness_only` (firehose split-view anomaly), or
/// `pending_approval`.
struct DeviceSecurityAlert: Equatable, Sendable {
  let unrecognizedCount: Int
  let pdsOnlyCount: Int
  let witnessAnomalyCount: Int
  let pendingApprovalCount: Int
  let affectedDeviceIds: [String]
  let affectedDeviceNames: [String]

  var totalAffectedCount: Int {
    affectedDeviceIds.count
  }

  var hasWitnessSplitViewAnomaly: Bool {
    witnessAnomalyCount > 0
  }

  var title: String {
    if hasWitnessSplitViewAnomaly {
      return String(
        localized: "Hidden Device Detected by Witness",
        comment: "Persistent security banner title when the firehose witness sees a device hidden by the PDS."
      )
    }
    if unrecognizedCount > 0 {
      return unrecognizedCount == 1
        ? String(
          localized: "Unrecognized Device on Your Account",
          comment: "Persistent security banner title when one unrecognized sibling device is detected."
        )
        : String(
          localized: "\(unrecognizedCount) Unrecognized Devices on Your Account",
          comment: "Persistent security banner title when multiple unrecognized sibling devices are detected."
        )
    }
    if pdsOnlyCount > 0 {
      return String(
        localized: "Unverified Device Record on Your Account",
        comment: "Persistent security banner title when a PDS-only sibling device record exists."
      )
    }
    return pendingApprovalCount == 1
      ? String(
        localized: "New Device Waiting for Approval",
        comment: "Persistent security banner title when one sibling device is pending approval."
      )
      : String(
        localized: "\(pendingApprovalCount) New Devices Waiting for Approval",
        comment: "Persistent security banner title when multiple sibling devices are pending approval."
      )
  }

  var message: String {
    if hasWitnessSplitViewAnomaly {
      return String(
        localized:
          "The public firehose witness observed an active chat device that your account server did not list. Review your devices and revoke any you don’t recognize immediately.",
        comment: "Persistent security banner body for a firehose witness split-view anomaly."
      )
    }
    let nameSummary = affectedNameSummary

    if unrecognizedCount > 0 {
      return String(
        localized:
          "\(nameSummary) is listed on your encrypted chat account and isn’t recognized by this device. If it isn’t yours, review and revoke it now.",
        comment: "Persistent security banner body for unrecognized sibling devices."
      )
    }
    if pdsOnlyCount > 0 {
      return String(
        localized:
          "\(nameSummary) exists on your account server without a matching chat server entry. Review and remove it if you don’t recognize it.",
        comment: "Persistent security banner body for PDS-only sibling device records."
      )
    }
    return String(
      localized:
        "\(nameSummary) recently signed in to your encrypted chats. Approve it if it’s yours, or review and revoke it immediately.",
      comment: "Persistent security banner body for pending-approval sibling devices."
    )
  }

  private var affectedNameSummary: String {
    if let first = affectedDeviceNames.first, affectedDeviceNames.count == 1 {
      return first
    }
    if affectedDeviceNames.count > 1 {
      return "\(affectedDeviceNames[0]) and \(affectedDeviceNames.count - 1) other"
    }
    return String(localized: "another device")
  }

  private struct EvaluationAccumulator {
    var unrecognizedCount = 0
    var pdsOnlyCount = 0
    var witnessAnomalyCount = 0
    var pendingApprovalCount = 0
    var affectedIds: [String] = []
    var affectedNames: [String] = []
    var seenIds = Set<String>()

    mutating func ingest(_ row: DeviceSecurityRow, idKey: String) {
      let isWitness = row.status == "witness_only"
      let isPdsOnly = row.status == "pds_only"
      let isPending = row.status == "pending_approval"
      let isUnrecognized = row.isUnrecognizedWithoutHint
      guard isWitness || isPdsOnly || isPending || isUnrecognized else { return }

      if seenIds.insert(idKey).inserted {
        affectedIds.append(row.deviceId)
        affectedNames.append(row.displayName)
      }
      if isWitness { witnessAnomalyCount += 1 }
      if isPdsOnly { pdsOnlyCount += 1 }
      if isPending { pendingApprovalCount += 1 }
      if isUnrecognized { unrecognizedCount += 1 }
    }
  }

  static func evaluate(
    currentDeviceId: String?,
    rows: [DeviceSecurityRow]
  ) -> DeviceSecurityAlert? {
    let normalizedCurrent = currentDeviceId?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()

    var acc = EvaluationAccumulator()
    for row in rows {
      let idKey = row.deviceId.lowercased()
      guard !idKey.isEmpty,
        !row.isCurrentDevice,
        idKey != normalizedCurrent,
        row.status != "revoked"
      else {
        continue
      }
      acc.ingest(row, idKey: idKey)
    }

    guard !acc.affectedIds.isEmpty else { return nil }
    return DeviceSecurityAlert(
      unrecognizedCount: acc.unrecognizedCount,
      pdsOnlyCount: acc.pdsOnlyCount,
      witnessAnomalyCount: acc.witnessAnomalyCount,
      pendingApprovalCount: acc.pendingApprovalCount,
      affectedDeviceIds: acc.affectedIds,
      affectedDeviceNames: acc.affectedNames
    )
  }
}
