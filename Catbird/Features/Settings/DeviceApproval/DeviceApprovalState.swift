import Foundation

// MARK: - Device Approval State

/// Where this installation stands in encrypted-chat device approval, worked out from the
/// account's own device list (`blue.catbird.chat.getOwnDevices`).
///
/// The chat server enrolls every device after the first as `pending_approval`. A pending
/// device becomes active in one of two ways:
/// - an approved sibling approves it in Settings > Devices, or
/// - it proves the account's backup. A restore with the passkey or recovery code approves it
///   at once. Starting fresh approves it once its pending notice is `selfApprovalHold` old,
///   unless an approved sibling removes it first. The account's other devices get an alert
///   when it enrolls so they can.
///
/// The evaluation is pure so that every screen (chat list, sign-out, Devices, backup restore)
/// tells the same story from the same rows.
enum DeviceApprovalState: Equatable, Sendable {
  /// This device is approved. `waiting` lists the account's other devices awaiting approval.
  /// `otherApprovedCount` counts approved siblings, so zero means this device is the only
  /// one that can approve the waiting devices.
  case approved(waiting: [DeviceApprovalPeer], otherApprovedCount: Int)
  /// This device waits for approval and an approved sibling was used recently enough to
  /// approve it. After starting fresh, this device approves itself at `selfApprovesAt`.
  case askApprover(approvers: [DeviceApprovalPeer], selfApprovesAt: Date)
  /// This device waits for approval. Approved siblings exist, but none was used recently.
  /// After starting fresh this device approves itself at `selfApprovesAt`.
  case approversQuiet(approvers: [DeviceApprovalPeer], selfApprovesAt: Date)
  /// This device waits for approval and no approved device is left. A backup restore
  /// approves it at once; after starting fresh it approves itself at `holdEndsAt`.
  case noApprover(holdEndsAt: Date)
  /// This device was removed from the account.
  case revoked

  /// The server's deny window: how long after enrolling a device that started fresh waits
  /// before it approves itself. `CHAT_PENDING_DEVICE_HOLD_HOURS` can lengthen it on a server
  /// but never shorten it below this.
  static let selfApprovalHold: TimeInterval = 3600

  /// How recently an approved sibling must have been used for the card to suggest it as the
  /// approver. The server records use by day, and it no longer delays self-approval.
  static let recentApproverWindow: TimeInterval = 72 * 3600

  /// True while this device cannot read or send encrypted chat yet.
  var isPending: Bool {
    switch self {
    case .askApprover, .approversQuiet, .noApprover: true
    case .approved, .revoked: false
    }
  }

  /// When this device approves itself after starting fresh.
  var selfApprovalDate: Date? {
    switch self {
    case .askApprover(_, let date), .approversQuiet(_, let date): date
    case .noApprover(let date): date
    case .approved, .revoked: nil
    }
  }

  /// True when this device is the only approved one and others wait on it, so erasing its
  /// chats would leave them with no approver. A plain sign-out keeps this device approved.
  var erasingChatsStrandsWaitingDevices: Bool {
    if case .approved(let waiting, let otherApproved) = self {
      return otherApproved == 0 && !waiting.isEmpty
    }
    return false
  }

  /// Works out the state for `currentDeviceId` from the account's own device rows.
  static func evaluate(
    currentDeviceId: String,
    rows: [OwnDeviceApprovalRow],
    now: Date = Date()
  ) -> DeviceApprovalState? {
    let currentKey = currentDeviceId.lowercased()
    guard let current = rows.first(where: { $0.deviceId.lowercased() == currentKey }) else {
      return nil
    }
    let siblings = rows.filter {
      $0.deviceId.lowercased() != currentKey && !$0.isFederatedGroupDevice
    }
    let approved = siblings.filter(\.isApproved)
    let waiting = siblings.filter(\.isPendingApproval)

    switch current.status {
    case .revoked:
      return .revoked
    case .active, .dormant:
      return .approved(
        waiting: waiting.map(DeviceApprovalPeer.init),
        otherApprovedCount: approved.count
      )
    case .pendingApproval:
      break
    }

    let selfApprovesAt = (current.createdAt ?? now).addingTimeInterval(selfApprovalHold)
    guard !approved.isEmpty else {
      return .noApprover(holdEndsAt: selfApprovesAt)
    }

    let approvers =
      approved
      .sorted { ($0.lastActiveAt ?? .distantPast) > ($1.lastActiveAt ?? .distantPast) }
      .map(DeviceApprovalPeer.init)
    let latestApproverActivity = approved.compactMap(\.lastActiveAt).max()
    let anyApproverAwake =
      latestApproverActivity
      .map { $0.addingTimeInterval(recentApproverWindow) > now } ?? false
    if anyApproverAwake {
      return .askApprover(approvers: approvers, selfApprovesAt: selfApprovesAt)
    }
    return .approversQuiet(approvers: approvers, selfApprovesAt: selfApprovesAt)
  }
}

// MARK: - Peer

/// Another of the account's devices, as approval copy names it.
struct DeviceApprovalPeer: Equatable, Sendable, Identifiable {
  let deviceId: String
  /// A label that always reads as a name, for buttons and lists.
  let displayName: String
  /// The name the device registered with, or nil when it registered a generic one such as
  /// "Catbird", which reads as the app rather than a device.
  let name: String?
  let addedAt: Date?
  let lastActiveAt: Date?

  var id: String { deviceId }

  init(
    deviceId: String,
    displayName: String,
    name: String? = nil,
    addedAt: Date? = nil,
    lastActiveAt: Date?
  ) {
    self.deviceId = deviceId
    self.displayName = displayName
    self.name = name
    self.addedAt = addedAt
    self.lastActiveAt = lastActiveAt
  }

  init(_ row: OwnDeviceApprovalRow) {
    self.init(
      deviceId: row.deviceId,
      displayName: row.displayName,
      name: row.specificName,
      addedAt: row.createdAt,
      lastActiveAt: row.lastActiveAt
    )
  }
}

// MARK: - Own Device Row

/// One `ownDeviceView` row, reduced to the fields approval needs.
struct OwnDeviceApprovalRow: Equatable, Sendable {
  enum Status: String, Equatable, Sendable {
    case active
    case dormant
    case pendingApproval = "pending_approval"
    case revoked
  }

  let deviceId: String
  let deviceName: String?
  let status: Status
  let createdAt: Date?
  let lastActiveAt: Date?

  init(
    deviceId: String,
    deviceName: String? = nil,
    status: Status,
    createdAt: Date? = nil,
    lastActiveAt: Date? = nil
  ) {
    self.deviceId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedName = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.deviceName = trimmedName.isEmpty ? nil : String(trimmedName.prefix(128))
    self.status = status
    self.createdAt = createdAt
    self.lastActiveAt = lastActiveAt
  }

  /// Decodes the JSON form of a `deviceView`, so new or unknown fields never break it.
  init?(wireDeviceJSON: Data) {
    guard let wire = try? JSONDecoder().decode(WireDevice.self, from: wireDeviceJSON),
      let deviceId = wire.deviceId,
      !deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let rawStatus = wire.status,
      let status = Status(rawValue: rawStatus)
    else {
      return nil
    }
    self.init(
      deviceId: deviceId,
      deviceName: wire.deviceName,
      status: status,
      createdAt: DeviceRowModel.parseISO8601(wire.createdAt),
      lastActiveAt: DeviceRowModel.parseISO8601(wire.lastActiveAt)
    )
  }

  var isApproved: Bool { status == .active || status == .dormant }
  var isPendingApproval: Bool { status == .pendingApproval }

  /// The server's own per-group delivery rows, which never approve anything.
  var isFederatedGroupDevice: Bool { deviceName == "federated-group-device" }

  /// The registered name, unless it is one every install sends, like "Catbird".
  var specificName: String? {
    guard let deviceName else { return nil }
    return Self.genericDeviceNames.contains(deviceName.lowercased()) ? nil : deviceName
  }

  /// "Mac mini", or for a generic name "Device added Nov 20", or "Device 1a2b3c4d".
  var displayName: String {
    if let specificName { return specificName }
    if let createdAt {
      var style = Date.FormatStyle().month(.abbreviated).day()
      style.locale = .current
      return "Device added \(createdAt.formatted(style))"
    }
    return "Device \(deviceId.prefix(8))"
  }

  /// Names that say which app enrolled a device but not which device it is. The chat
  /// engine enrolls with "Catbird" on every platform.
  static let genericDeviceNames: Set<String> = [
    "catbird", "catbird ios", "catbird web", "catbird device", "catmos", "device"
  ]

  private struct WireDevice: Decodable {
    let deviceId: String?
    let deviceName: String?
    let status: String?
    let createdAt: String?
    let lastActiveAt: String?
  }
}

// MARK: - Persistent Device Security Alert (P0 S4)

/// Lightweight, pure input row for `DeviceSecurityAlert.evaluate(...)` so top-level alerting
/// stays unit-testable without requiring FFI fixtures.
struct DeviceSecurityRow: Equatable, Sendable {
  let deviceId: String
  let deviceName: String?
  let status: String
  let isCurrentDevice: Bool
  let unrecognized: Bool

  init(
    deviceId: String,
    deviceName: String? = nil,
    status: String,
    isCurrentDevice: Bool = false,
    unrecognized: Bool = false
  ) {
    self.deviceId = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmed = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    self.deviceName = trimmed.isEmpty ? nil : String(trimmed.prefix(128))
    self.status = status.trimmingCharacters(in: .whitespacesAndNewlines)
    self.isCurrentDevice = isCurrentDevice
    self.unrecognized = unrecognized
  }

  var isFederatedGroupDevice: Bool {
    deviceName == "federated-group-device"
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
        localized: "The public firehose witness observed an active chat device that your account server did not list. Review your devices and revoke any you don’t recognize immediately.",
        comment: "Persistent security banner body for a firehose witness split-view anomaly."
      )
    }
    let nameSummary: String
    if let first = affectedDeviceNames.first, affectedDeviceNames.count == 1 {
      nameSummary = first
    } else if affectedDeviceNames.count > 1 {
      nameSummary = "\(affectedDeviceNames[0]) and \(affectedDeviceNames.count - 1) other"
    } else {
      nameSummary = String(localized: "another device")
    }

    if unrecognizedCount > 0 {
      return String(
        localized: "\(nameSummary) is listed on your encrypted chat account and isn’t recognized by this device. If it isn’t yours, review and revoke it now.",
        comment: "Persistent security banner body for unrecognized sibling devices."
      )
    }
    if pdsOnlyCount > 0 {
      return String(
        localized: "\(nameSummary) exists on your account server without a matching chat server entry. Review and remove it if you don’t recognize it.",
        comment: "Persistent security banner body for PDS-only sibling device records."
      )
    }
    return String(
      localized: "\(nameSummary) recently signed in to your encrypted chats. Approve it if it’s yours, or review and revoke it immediately.",
      comment: "Persistent security banner body for pending-approval sibling devices."
    )
  }

  static func evaluate(
    currentDeviceId: String?,
    rows: [DeviceSecurityRow]
  ) -> DeviceSecurityAlert? {
    let normalizedCurrent = currentDeviceId?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()

    var unrecognizedCount = 0
    var pdsOnlyCount = 0
    var witnessAnomalyCount = 0
    var pendingApprovalCount = 0
    var affectedIds: [String] = []
    var affectedNames: [String] = []
    var seenIds = Set<String>()

    for row in rows {
      let idKey = row.deviceId.lowercased()
      guard !idKey.isEmpty,
            !row.isCurrentDevice,
            idKey != normalizedCurrent,
            !row.isFederatedGroupDevice,
            row.status != "revoked"
      else {
        continue
      }

      let isWitnessAnomaly = row.status == "witness_only"
      let isPdsOnly = row.status == "pds_only"
      let isPending = row.status == "pending_approval"
      let isUnrecognized = row.unrecognized

      guard isWitnessAnomaly || isPdsOnly || isPending || isUnrecognized else {
        continue
      }

      if seenIds.insert(idKey).inserted {
        affectedIds.append(row.deviceId)
        affectedNames.append(row.displayName)
      }
      if isWitnessAnomaly {
        witnessAnomalyCount += 1
      }
      if isPdsOnly {
        pdsOnlyCount += 1
      }
      if isPending {
        pendingApprovalCount += 1
      }
      if isUnrecognized {
        unrecognizedCount += 1
      }
    }

    guard !affectedIds.isEmpty else { return nil }
    return DeviceSecurityAlert(
      unrecognizedCount: unrecognizedCount,
      pdsOnlyCount: pdsOnlyCount,
      witnessAnomalyCount: witnessAnomalyCount,
      pendingApprovalCount: pendingApprovalCount,
      affectedDeviceIds: affectedIds,
      affectedDeviceNames: affectedNames
    )
  }
}
