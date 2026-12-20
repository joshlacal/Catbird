import Foundation

// MARK: - Device Trust State

/// How the Devices screen presents one of the account's other devices.
///
/// The chat library flags a sibling `unrecognized` until this device explicitly confirms it.
/// On a device restored with the recovery code that is every sibling, including the ones the
/// person has used for months. Two hints from the chat library, both checked against the
/// account's signed device records, separate those from a device that appeared later:
/// - `predatesThisDevice`: the sibling was already on the account when this device joined.
/// - `admittedThisDevice`: the sibling added this device to its encrypted chats.
///
/// Neither hint is confirmation. Only Confirm (`approveDevice`) makes this device trust the
/// sibling, which also lets it add the sibling to further conversations automatically.
enum DeviceTrustState: Equatable, Sendable {
  /// This device, a confirmed sibling, or a removed device: no trust label.
  case trusted
  /// Not confirmed here and with no hint that it belongs: red badge, Remove only.
  case unrecognized
  /// Already on the account when this device joined, not yet confirmed here.
  case notConfirmedHere
  /// Added this device to its encrypted chats, not yet confirmed here.
  case addedThisDevice

  static func evaluate(
    isCurrentDevice: Bool,
    activityState: MLSDeviceActivityState,
    unrecognized: Bool,
    predatesThisDevice: Bool,
    admittedThisDevice: Bool
  ) -> DeviceTrustState {
    guard !isCurrentDevice, activityState != .revoked, unrecognized else { return .trusted }
    // The chat library sets the hints only for an active device whose chat-server and
    // account-record keys agree. A row the chat server didn't confirm stays red regardless.
    guard activityState == .active || activityState == .dormant else { return .unrecognized }
    if admittedThisDevice { return .addedThisDevice }
    if predatesThisDevice { return .notConfirmedHere }
    return .unrecognized
  }

  /// A device that warrants the red warning banner.
  var isAlarming: Bool { self == .unrecognized }

  /// A device the person can confirm from this screen.
  var canConfirm: Bool { self == .notConfirmedHere || self == .addedThisDevice }

  var badgeTitle: String? {
    switch self {
    case .trusted:
      nil
    case .unrecognized:
      String(localized: "Unrecognized", comment: "Danger badge for an unrecognized sibling device.")
    case .notConfirmedHere:
      String(
        localized: "Not confirmed on this device",
        comment: "Neutral badge for a device that was already on the account before this device joined."
      )
    case .addedThisDevice:
      String(
        localized: "Added this device",
        comment: "Neutral badge for the device that added this device to encrypted chats."
      )
    }
  }

  var badgeTone: CatbirdTone {
    self == .unrecognized ? .danger : .neutral
  }

  var accessibilityIdentifier: String {
    switch self {
    case .trusted: "device-trusted"
    case .unrecognized: "device-unrecognized-badge"
    case .notConfirmedHere: "device-not-confirmed-badge"
    case .addedThisDevice: "device-added-this-device-badge"
    }
  }
}
