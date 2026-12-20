import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

@Suite("Devices screen trust states after a recovery restore")
struct DeviceTrustStateTests {
  private let now = Date(timeIntervalSince1970: 1_750_000_000)
  private let currentId = "11111111-1111-4111-8111-111111111111"
  private let siblingId = "22222222-2222-4222-8222-222222222222"

  private func info(
    _ id: String,
    status: String = "active",
    current: Bool = false,
    unrecognized: Bool,
    predates: Bool = false,
    admitted: Bool = false,
    lastActiveAt: String? = nil
  ) -> RegisteredDeviceInfo {
    RegisteredDeviceInfo(
      deviceId: id,
      deviceName: nil,
      signaturePublicKey: Data([0x01]),
      keyId: "key-\(id)",
      authGeneration: 1,
      status: status,
      createdAt: "2025-06-01T00:00:00Z",
      lastActiveAt: lastActiveAt,
      dormantAt: nil,
      labyrinthDeviceKeyHex: nil,
      isCurrentDevice: current,
      unrecognized: unrecognized,
      predatesThisDevice: predates,
      admittedThisDevice: admitted
    )
  }

  @Test("An unrecognized sibling with no hint is red with Remove only")
  func unrecognizedWithoutHintIsAlarming() {
    let row = DeviceRowModel(info(siblingId, unrecognized: true), currentDeviceId: currentId, now: now)
    #expect(row.trustState == .unrecognized)
    #expect(row.trustState.isAlarming)
    #expect(!row.trustState.canConfirm)
    #expect(row.trustState.badgeTone == .danger)
  }

  @Test("A sibling that predates this device is neutral and can be confirmed")
  func predatingSiblingIsNotConfirmedHere() {
    let row = DeviceRowModel(
      info(siblingId, unrecognized: true, predates: true), currentDeviceId: currentId, now: now)
    #expect(row.trustState == .notConfirmedHere)
    #expect(!row.trustState.isAlarming)
    #expect(row.trustState.canConfirm)
    #expect(row.trustState.badgeTone == .neutral)
  }

  @Test("The sibling that added this device wins over the predates hint")
  func admitterIsAddedThisDevice() {
    let row = DeviceRowModel(
      info(siblingId, unrecognized: true, predates: true, admitted: true), currentDeviceId: currentId, now: now)
    #expect(row.trustState == .addedThisDevice)
    #expect(row.trustState.canConfirm)
  }

  @Test("Hints never soften a pending, leftover or witness-only row")
  func hintsDoNotSoftenNonActiveRows() {
    for status in ["pending_approval", "pds_only", "witness_only", "ds_unavailable"] {
      let row = DeviceRowModel(
        info(siblingId, status: status, unrecognized: true, predates: true, admitted: true),
        currentDeviceId: currentId,
        now: now
      )
      #expect(row.trustState == .unrecognized, "status \(status)")
    }
  }

  @Test("Confirmed siblings, removed devices and this device carry no trust label")
  func trustedRowsHaveNoBadge() {
    let confirmed = DeviceRowModel(info(siblingId, unrecognized: false), currentDeviceId: currentId, now: now)
    let revoked = DeviceRowModel(
      info(siblingId, status: "revoked", unrecognized: true), currentDeviceId: currentId, now: now)
    let current = DeviceRowModel(info(currentId, current: true, unrecognized: false), now: now)
    for row in [confirmed, revoked, current] {
      #expect(row.trustState == .trusted)
      #expect(row.trustState.badgeTitle == nil)
    }
  }

  @Test("This device is active now, whatever the chat server last recorded")
  func currentDeviceLastSeenIsNow() {
    let row = DeviceRowModel(
      info(currentId, current: true, unrecognized: false, lastActiveAt: "2025-06-10T00:00:00Z"),
      now: now
    )
    #expect(row.lastSeenAt == now)
    #expect(row.activityState == .active)
  }

  @Test("The Messages security banner ignores siblings that only await confirmation here")
  func securityAlertIgnoresHintedSiblings() {
    let hintedOnly = DeviceSecurityAlert.evaluate(
      currentDeviceId: currentId,
      rows: [
        DeviceSecurityRow(deviceId: currentId, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(deviceId: siblingId, status: "active", unrecognized: true, predatesThisDevice: true),
        DeviceSecurityRow(
          deviceId: "33333333-3333-4333-8333-333333333333", status: "active", unrecognized: true,
          admittedThisDevice: true)
      ]
    )
    #expect(hintedOnly == nil)

    let laterDevice = DeviceSecurityAlert.evaluate(
      currentDeviceId: currentId,
      rows: [
        DeviceSecurityRow(deviceId: siblingId, status: "active", unrecognized: true, predatesThisDevice: true),
        DeviceSecurityRow(deviceId: "44444444-4444-4444-8444-444444444444", status: "active", unrecognized: true)
      ]
    )
    #expect(laterDevice?.unrecognizedCount == 1)
  }

  @Test("A device added with the recovery code is announced once per account")
  func recoveryNoticeIsDeduplicated() throws {
    let suite = "DeviceTrustStateTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = RecoveryDeviceNoticeStore(defaults: defaults)
    let account = "did:plc:example"

    #expect(store.record(deviceId: siblingId, accountDID: account))
    #expect(!store.record(deviceId: siblingId.uppercased(), accountDID: account))
    #expect(store.pendingDeviceIds(accountDID: account) == [siblingId])

    store.acknowledge(accountDID: account)
    #expect(store.pendingDeviceIds(accountDID: account).isEmpty)
    #expect(!store.record(deviceId: siblingId, accountDID: account))
    #expect(store.record(deviceId: siblingId, accountDID: "did:plc:other"))
  }
}
