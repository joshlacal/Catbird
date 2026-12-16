import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

// MARK: - Chat Checkup

@Suite("Chat Checkup")
struct ChatCheckupTests {
  private let now = Date(timeIntervalSince1970: 1_795_000_000)
  private let me = "11111111-1111-4111-8111-111111111111"
  private let mac = "22222222-2222-4222-8222-222222222222"
  private let ipad = "33333333-3333-4333-8333-333333333333"

  private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
  private func daysAgo(_ days: Double) -> Date { hoursAgo(days * 24) }

  /// A device that passes every check.
  private var healthy: ChatCheckupSnapshot {
    var snapshot = ChatCheckupSnapshot(chatEnabled: true)
    snapshot.approval = .approved(waiting: [], otherApprovedCount: 1)
    snapshot.backup = .healthy
    snapshot.backupMessage = "Protected with Recovery Code"
    snapshot.keyPackages = 50
    return snapshot
  }

  private func evaluate(_ snapshot: ChatCheckupSnapshot) -> ChatCheckupReport {
    ChatCheckup.evaluate(
      snapshot,
      now: now,
      locale: Locale(identifier: "en_US"),
      timeZone: TimeZone(identifier: "America/New_York")!
    )
  }

  private func isNotChecked(_ result: ChatCheckupResult?) -> Bool {
    if case .notChecked = result { return true }
    return false
  }

  @Test("A healthy device passes every check, in order")
  func allClear() {
    let report = evaluate(healthy)
    #expect(report.entries.map(\.item) == ChatCheckupItem.allCases)
    #expect(report.isAllClear)
    #expect(report.problemCount == 0)
    #expect(report.firstProblem == nil)
    #expect(report.headline == "Encrypted chat is working")
  }

  @Test("Fixes show as fixed and still count as clear")
  func fixesReported() {
    var snapshot = healthy
    snapshot.fixes[.approval] = "Your restored backup finished approving this device."
    snapshot.fixes[.keyPackages] = "Catbird made more keys for new chats. 50 are ready."
    let report = evaluate(snapshot)
    #expect(report.isAllClear)
    #expect(report.fixedCount == 2)
    #expect(report.result(for: .approval) == .fixed("Your restored backup finished approving this device."))
  }

  @Test("Encrypted chat turned off offers to turn it on and stops there")
  func chatOff() {
    let report = evaluate(ChatCheckupSnapshot(chatEnabled: false))
    let problem = report.result(for: .connection)?.problem
    #expect(problem?.actions == [.turnOnChat])
    #expect(problem?.blocksLaterChecks == true)
    #expect(ChatCheckupItem.allCases.dropFirst().allSatisfy { isNotChecked(report.result(for: $0)) })
  }

  @Test("An unreachable chat server stops the checkup with Check Again")
  func chatServerUnreachable() {
    var snapshot = healthy
    snapshot.connection = .chatServerUnreachable
    let report = evaluate(snapshot)
    #expect(report.firstProblem?.item == .connection)
    #expect(report.firstProblem?.problem.actions == [.checkAgain])
    #expect(isNotChecked(report.result(for: .permissions)))
  }

  @Test("Missing permissions offer Allow Access and stop later checks")
  func missingPermissions() {
    var snapshot = healthy
    snapshot.permissions = .missing
    let report = evaluate(snapshot)
    #expect(report.result(for: .connection) == .ok("Catbird reached your account’s server."))
    #expect(report.firstProblem?.item == .permissions)
    #expect(report.firstProblem?.problem.actions == [.allowAccess])
    #expect(isNotChecked(report.result(for: .identity)))
  }

  @Test("A key mismatch offers the reset, which is destructive")
  func identityMismatch() {
    var snapshot = healthy
    snapshot.identityMismatch = true
    let report = evaluate(snapshot)
    let problem = report.result(for: .identity)?.problem
    #expect(problem?.actions == [.resetThisDevice])
    #expect(problem?.actions.first?.isDestructive == true)
    #expect(isNotChecked(report.result(for: .approval)))
  }

  @Test("A removed device offers to set chat up again")
  func revokedDevice() {
    var snapshot = healthy
    snapshot.approval = .revoked
    let report = evaluate(snapshot)
    #expect(report.firstProblem?.item == .identity)
    #expect(report.firstProblem?.problem.actions == [.resetThisDevice])
  }

  @Test("A pending device with no restore asks for the backup and blocks later checks")
  func pendingWithoutRestore() {
    var snapshot = healthy
    snapshot.approval = .noApprover(holdEndsAt: now.addingTimeInterval(1800))
    let report = evaluate(snapshot)
    let problem = report.result(for: .approval)?.problem
    #expect(problem?.title == "Restore your backup to use encrypted chat")
    #expect(problem?.actions == [.restoreBackup, .checkAgain])
    #expect(problem?.blocksLaterChecks == true)
    #expect(isNotChecked(report.result(for: .backup)))
  }

  @Test("A pending device with a queued restore says when it unlocks")
  func pendingWithQueuedRestore() {
    var snapshot = healthy
    snapshot.approval = .noApprover(holdEndsAt: now.addingTimeInterval(1800))
    snapshot.restoreQueued = true
    let problem = evaluate(snapshot).result(for: .approval)?.problem
    #expect(problem?.title.hasPrefix("Encrypted chat unlocks today at") == true)
    #expect(problem?.actions == [.checkAgain])
  }

  @Test("A sibling waiting for approval is offered but doesn't stop later checks")
  func siblingWaiting() {
    var snapshot = healthy
    let peer = DeviceApprovalPeer(
      deviceId: ipad, displayName: "iPad", name: "iPad", addedAt: hoursAgo(1), lastActiveAt: nil)
    snapshot.approval = .approved(waiting: [peer], otherApprovedCount: 1)
    let report = evaluate(snapshot)
    let problem = report.result(for: .approval)?.problem
    #expect(problem?.title == "iPad is waiting for approval")
    #expect(problem?.actions == [.approve(peer), .openDevices])
    #expect(problem?.blocksLaterChecks == false)
    #expect(report.result(for: .backup) == .ok("Protected with Recovery Code"))
  }

  @Test("Approved devices unused for over a month are offered for removal")
  func staleDevices() {
    let rows = [
      OwnDeviceApprovalRow(
        deviceId: me, deviceName: "iPhone", status: .active, createdAt: daysAgo(90), lastActiveAt: hoursAgo(1)),
      OwnDeviceApprovalRow(
        deviceId: mac, deviceName: "Old Mac", status: .dormant, createdAt: daysAgo(200), lastActiveAt: daysAgo(45)),
      OwnDeviceApprovalRow(
        deviceId: ipad, deviceName: "iPad", status: .active, createdAt: daysAgo(100), lastActiveAt: daysAgo(3)),
      OwnDeviceApprovalRow(
        deviceId: "44444444-4444-4444-8444-444444444444", deviceName: "federated-group-device", status: .active,
        createdAt: daysAgo(300)),
      OwnDeviceApprovalRow(
        deviceId: "55555555-5555-4555-8555-555555555555", deviceName: "Wiped phone", status: .revoked,
        createdAt: daysAgo(300))
    ]
    let stale = ChatCheckup.staleDevices(currentDeviceId: me.uppercased(), rows: rows, now: now)
    #expect(stale.map(\.deviceId) == [mac])

    var snapshot = healthy
    snapshot.staleDevices = stale
    let problem = evaluate(snapshot).result(for: .devices)?.problem
    #expect(problem?.title == "Old Mac hasn’t been used in over a month")
    #expect(problem?.actions == [.openDevices])
    #expect(problem?.blocksLaterChecks == false)
  }

  @Test("A backup without protection points to Backup")
  func backupNeedsProtection() {
    var snapshot = healthy
    snapshot.backup = .needsProtection
    snapshot.backupMessage = "Add a passkey or recovery code so you can restore your chats on a new device."
    let problem = evaluate(snapshot).result(for: .backup)?.problem
    #expect(problem?.title == BackupHealthState.needsProtection.headline)
    #expect(problem?.actions == [.openBackup])
  }

  @Test("A backup change that still won't publish is reported")
  func backupStalled() {
    var snapshot = healthy
    snapshot.backupPublicationStalled = true
    let problem = evaluate(snapshot).result(for: .backup)?.problem
    #expect(problem?.actions == [.checkAgain, .openBackup])
  }

  @Test("No keys for new chats needs a look; a few is fine")
  func keyPackages() {
    var snapshot = healthy
    snapshot.keyPackages = 0
    #expect(evaluate(snapshot).result(for: .keyPackages)?.problem?.actions == [.checkAgain])
    snapshot.keyPackages = 4
    #expect(
      evaluate(snapshot).result(for: .keyPackages) == .ok("4 keys are ready for new chats, and Catbird is making more.")
    )
    snapshot.keyPackages = nil
    if case .couldntCheck = evaluate(snapshot).result(for: .keyPackages) {
    } else {
      Issue.record("An unread key count should be reported as couldn't check")
    }
  }

  @Test("Conversations that still won't update are counted")
  func unsyncedConversations() {
    var snapshot = healthy
    snapshot.unsyncedConversations = 3
    let report = evaluate(snapshot)
    #expect(report.result(for: .conversations)?.problem?.title == "3 conversations couldn’t update")
    #expect(report.headline == "1 thing needs you")
  }

  @Test("A check that couldn't run isn't all clear but needs nothing")
  func couldntCheck() {
    var snapshot = healthy
    snapshot.backup = nil
    let report = evaluate(snapshot)
    #expect(!report.isAllClear)
    #expect(report.problemCount == 0)
    #expect(report.headline == "Some checks couldn’t run")
  }

  @Test("A chat server that refuses this device's sign-in says so instead of calling it unreachable")
  func deviceRefused() {
    var snapshot = healthy
    snapshot.connection = .deviceRefused
    let report = evaluate(snapshot)
    #expect(report.firstProblem?.item == .connection)
    #expect(report.firstProblem?.problem.title == "The chat server didn’t accept this device")
    #expect(report.firstProblem?.problem.actions == [.openDevices, .checkAgain])
    #expect(isNotChecked(report.result(for: .permissions)))
  }

  @Test("A device with no chat identity yet is not reported as a server outage")
  func deviceNotSetUp() {
    var snapshot = healthy
    snapshot.connection = .deviceNotSetUp
    let report = evaluate(snapshot)
    #expect(report.firstProblem?.problem.title == "This device isn’t set up for encrypted chat yet")
    #expect(report.firstProblem?.problem.actions == [.checkAgain])
  }

  @Test("An unregistered device explains that the chat server does not recognize it and offers Check Again or Reset")
  func deviceNotRegistered() {
    var snapshot = healthy
    snapshot.connection = .deviceNotRegistered
    let report = evaluate(snapshot)
    #expect(report.firstProblem?.item == .connection)
    #expect(report.firstProblem?.problem.actions == [.checkAgain, .resetThisDevice])
    #expect(report.firstProblem?.problem.blocksLaterChecks == true)
    #expect(isNotChecked(report.result(for: .permissions)))
  }
}

extension ChatCheckupTests {
  @Test("The signed device list keeps the rows the chat server reported")
  func signedDeviceRows() {
    func registered(_ id: String, status: String) -> RegisteredDeviceInfo {
      RegisteredDeviceInfo(
        deviceId: id,
        deviceName: "Phone",
        signaturePublicKey: Data(repeating: 0x11, count: 32),
        keyId: "key",
        authGeneration: 1,
        status: status,
        createdAt: "2026-11-12T10:00:00Z",
        lastActiveAt: "2026-12-01T15:58:00Z",
        dormantAt: nil,
        labyrinthDeviceKeyHex: nil,
        isCurrentDevice: id == me,
        unrecognized: false
      )
    }
    let rows = [
      registered(me, status: "pending_approval"),
      registered(mac, status: "active"),
      registered(ipad, status: "pds_only"),
      registered("44444444-4444-4444-8444-444444444444", status: "ds_unavailable")
    ].compactMap(OwnDeviceApprovalRow.init(registered:))
    #expect(rows.map(\.deviceId) == [me, mac])
    #expect(rows.first?.status == .pendingApproval)
    #expect(rows.first?.createdAt != nil)
  }

  @Test("Security anomaly classification does not suppress federated-group-device names")
  func securityAnomaliesIncludeSpoofedFederatedName() {
    func reg(_ id: String, status: String, unrecognized: Bool) -> RegisteredDeviceInfo {
      RegisteredDeviceInfo(
        deviceId: id,
        deviceName: "federated-group-device",
        signaturePublicKey: Data(repeating: 0x22, count: 32),
        keyId: "key-\(status)",
        authGeneration: 1,
        status: status,
        createdAt: "2026-11-12T10:00:00Z",
        lastActiveAt: nil,
        dormantAt: nil,
        labyrinthDeviceKeyHex: nil,
        isCurrentDevice: false,
        unrecognized: unrecognized
      )
    }
    let anomalies = ChatCheckupModel.securityAnomalyDevices(
      currentDeviceId: me,
      registered: [
        reg("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", status: "witness_only", unrecognized: true),
        reg("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", status: "pds_only", unrecognized: false),
        reg("cccccccc-cccc-4ccc-8ccc-cccccccccccc", status: "active", unrecognized: true)
      ]
    )
    #expect(anomalies.witnessAnomaly.map(\.deviceId) == ["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"])
    #expect(anomalies.pdsOnly.map(\.deviceId) == ["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"])
    #expect(anomalies.unrecognized.map(\.deviceId) == ["cccccccc-cccc-4ccc-8ccc-cccccccccccc"])
  }
}
