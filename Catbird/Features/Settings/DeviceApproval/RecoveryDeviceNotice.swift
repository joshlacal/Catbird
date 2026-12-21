import Foundation
import OSLog
import UserNotifications

// MARK: - Recovery Device Notice Store

/// Remembers, per account, which devices this device has told the person about after it added
/// them to the encrypted chats on the strength of the recovery code alone.
///
/// The chat library reports each such device once per database. This store keeps the
/// in-app notice up until the person acknowledges it, and keeps a reinstalled chat database
/// from announcing the same device twice.
struct RecoveryDeviceNoticeStore {
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  private func announcedKey(_ accountDID: String) -> String {
    "mls.recoveryAddedDevice.announced.\(accountDID)"
  }

  private func pendingKey(_ accountDID: String) -> String {
    "mls.recoveryAddedDevice.pending.\(accountDID)"
  }

  /// Records a device. Returns true the first time this account sees it, when the person
  /// should be told.
  @discardableResult
  func record(deviceId: String, accountDID: String) -> Bool {
    let device = deviceId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !device.isEmpty, !accountDID.isEmpty else { return false }
    var announced = defaults.stringArray(forKey: announcedKey(accountDID)) ?? []
    guard !announced.contains(device) else { return false }
    announced.append(device)
    defaults.set(announced, forKey: announcedKey(accountDID))
    var pending = defaults.stringArray(forKey: pendingKey(accountDID)) ?? []
    pending.append(device)
    defaults.set(pending, forKey: pendingKey(accountDID))
    return true
  }

  /// Devices announced but not yet acknowledged, oldest first.
  func pendingDeviceIds(accountDID: String) -> [String] {
    guard !accountDID.isEmpty else { return [] }
    return defaults.stringArray(forKey: pendingKey(accountDID)) ?? []
  }

  /// Clears the in-app notice. Announced devices stay remembered.
  func acknowledge(accountDID: String) {
    defaults.removeObject(forKey: pendingKey(accountDID))
  }
}

// MARK: - Recovery Device Notifier

/// Tells the person that this device added a new device to their encrypted chats because
/// it held the recovery code, so they can remove it if it isn't theirs.
@MainActor
enum RecoveryDeviceNotifier {
  /// The local notification's `type`. Tapping it opens Messages and the Devices screen.
  nonisolated static let notificationType = "mls_recovery_device_added"
  /// Posted when the person tapped the notification; the Messages list presents Devices.
  nonisolated static let openDevicesNotification = Notification.Name("CatbirdOpenEncryptedChatDevices")

  nonisolated private static let logger = Logger(subsystem: "blue.catbird", category: "DeviceApproval")

  static func handleDeviceAdded(deviceId: String, accountDID: String, store: RecoveryDeviceNoticeStore = .init()) {
    guard store.record(deviceId: deviceId, accountDID: accountDID) else { return }
    let content = UNMutableNotificationContent()
    content.title = String(
      localized: "New Device Added",
      comment: "Title of the notification sent when a device joins encrypted chats with the recovery code."
    )
    content.body = String(
      localized:
        "A new device was added to your encrypted chats using your recovery code. If it isn’t yours, remove it in Devices.",
      comment: "Body of the notification sent when a device joins encrypted chats with the recovery code."
    )
    content.sound = .default
    content.userInfo = [
      "type": notificationType,
      "recipientDid": accountDID,
      "deviceId": deviceId
    ]
    let request = UNNotificationRequest(
      identifier: "\(notificationType).\(accountDID).\(deviceId.lowercased())",
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(request) { error in
      if let error {
        logger.error("Recovery device notice not scheduled: \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}
