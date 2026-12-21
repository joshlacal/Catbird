import SwiftUI

// MARK: - Devices Catalog Surface

/// Offline fixture for the Devices screen's trust states (`-CatbirdCatalog devices`).
///
/// Shows the rows a device sees right after a recovery-code restore: this device, a confirmed
/// sibling, the sibling that added it, a sibling that predates it, and a device that appeared
/// later. Uses the real `DeviceRow` and `DeviceRowModel`; actions are inert.
struct CatalogDevicesSurface: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  private static let now = Date()
  private static let currentId = "a1b2c3d4-1111-4111-8111-111111111111"

  private let rows: [DeviceRowModel] = [
    DeviceRowModel(
      deviceId: currentId, deviceName: "iPhone 17 Pro", lastSeenAt: now, activityState: .active,
      currentDeviceId: currentId, now: now),
    DeviceRowModel(
      deviceId: "b2c3d4e5-2222-4222-8222-222222222222", deviceName: "iPad Pro",
      lastSeenAt: now.addingTimeInterval(-3_600), activityState: .active, currentDeviceId: currentId, now: now),
    DeviceRowModel(
      deviceId: "c3d4e5f6-3333-4333-8333-333333333333", deviceName: "MacBook Pro",
      lastSeenAt: now.addingTimeInterval(-600), activityState: .active, unrecognized: true,
      predatesThisDevice: true, admittedThisDevice: true, currentDeviceId: currentId, now: now),
    DeviceRowModel(
      deviceId: "d4e5f6a7-4444-4444-8444-444444444444", deviceName: "iPhone 15 Pro Max",
      lastSeenAt: now.addingTimeInterval(-86_400 * 2), activityState: .active, unrecognized: true,
      predatesThisDevice: true, currentDeviceId: currentId, now: now),
    DeviceRowModel(
      deviceId: "e5f6a7b8-5555-4555-8555-555555555555", deviceName: "Unknown Browser",
      lastSeenAt: now.addingTimeInterval(-300), activityState: .active, unrecognized: true,
      currentDeviceId: currentId, now: now)
  ]

  private var hasAlarmingRow: Bool { rows.contains { $0.trustState.isAlarming } }

  var body: some View {
    NavigationStack {
      List {
        if hasAlarmingRow {
          Section {
            CatbirdNotice(
              tone: .danger,
              title: "Unrecognized Device Detected",
              message:
                "One or more devices listed on your account are unrecognized or unverified. Remove any device you do not recognize to re-secure your encrypted chats and backup."
            )
          }
        }
        Section("Devices") {
          ForEach(rows, id: \.deviceId) { row in
            DeviceRow(
              device: row,
              isCurrentDevice: row.deviceId == Self.currentId,
              onConfirm: row.trustState.canConfirm ? {} : nil,
              onDelete: {}
            )
          }
        }
      }
      .navigationTitle("Devices")
      .scrollContentBackground(.hidden)
      .background(catbirdTheme.surface(.grouped))
    }
  }
}
