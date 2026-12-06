import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@Suite("Device removal report acknowledgement")
@MainActor
struct DeviceRevocationAcknowledgementTests {
  private struct Refused: Error {}

  private static func status(generation: UInt64) -> LabyrinthBackupStatus {
    LabyrinthBackupStatus(
      backupEnabled: true,
      archiveEstablished: true,
      mailboxSpaceUri: "at:space/did:plc:test/mailbox",
      hasRecoveryCode: true,
      hasPasskeyPrf: false,
      recoveryNeedsAttention: false,
      recoveryGeneration: generation,
      epochSeq: 2,
      activeDeviceIds: ["device-1"],
      recoveryMethodStale: false,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )
  }

  private static func receipt(
    rotated: Bool,
    code: String? = nil,
    generation: UInt64
  ) -> AppState.PendingMLSDeviceRevocationReceipt {
    AppState.PendingMLSDeviceRevocationReceipt(
      report: DeviceRevocationReport(
        targetDeviceId: UUID().uuidString,
        dsRevoked: true,
        recoveryGeneration: generation,
        groupsUpdated: 0,
        labyrinthRotated: rotated,
        newEpochSeq: rotated ? 3 : nil,
        pdsRecordDeleted: true,
        rekeyedRecoveryCode: code,
        rekeyedPasskeyIds: []
      ),
      accountDidHash: String(repeating: "a", count: 64)
    )
  }

  @Test("A removal that re-secured nothing needs no confirmation from the chat library")
  func unrotatedRemovalSkipsNativeAcknowledgement() async throws {
    var acknowledged = false
    let result = try await AppState.acknowledgeDeviceRevocationGeneration(
      for: Self.receipt(rotated: false, generation: 0),
      acknowledge: { _ in acknowledged = true; throw Refused() },
      currentStatus: { throw Refused() }
    )
    #expect(result == nil)
    #expect(!acknowledged)
  }

  @Test("A rotated removal confirms its own generation")
  func rotatedRemovalAcknowledgesGeneration() async throws {
    var seen: UInt64?
    let result = try await AppState.acknowledgeDeviceRevocationGeneration(
      for: Self.receipt(rotated: true, generation: 4),
      acknowledge: { seen = $0; return Self.status(generation: $0) },
      currentStatus: { throw Refused() }
    )
    #expect(seen == 4)
    #expect(result?.recoveryGeneration == 4)
  }

  @Test("A rotated removal replaced by a later rotation counts as confirmed")
  func supersededRemovalIsConfirmed() async throws {
    let result = try await AppState.acknowledgeDeviceRevocationGeneration(
      for: Self.receipt(rotated: true, generation: 4),
      acknowledge: { _ in throw Refused() },
      currentStatus: { Self.status(generation: 6) }
    )
    #expect(result?.recoveryGeneration == 6)
  }

  @Test("A stale report that carries a replacement code still has to be confirmed")
  func supersededReplacementCodeStillFails() async {
    await #expect(throws: Refused.self) {
      _ = try await AppState.acknowledgeDeviceRevocationGeneration(
        for: Self.receipt(rotated: true, code: "ABCD-EFGH", generation: 4),
        acknowledge: { _ in throw Refused() },
        currentStatus: { Self.status(generation: 6) }
      )
    }
  }

  @Test("A rotated removal without a generation is refused")
  func rotatedRemovalWithoutGenerationFails() async {
    await #expect(throws: AppState.MLSDeviceRevocationAcknowledgementError.self) {
      _ = try await AppState.acknowledgeDeviceRevocationGeneration(
        for: Self.receipt(rotated: true, generation: 0),
        acknowledge: { _ in throw Refused() },
        currentStatus: { throw Refused() }
      )
    }
  }

  private static let currentID = "aaaaaaaa-1111-4222-8333-444444444444"

  private static func bulkModel(siblings: [String]) -> DeviceManagementViewModel {
    let now = Date()
    let vm = DeviceManagementViewModel()
    vm.currentDeviceId = currentID
    vm.devices = ([currentID] + siblings).map {
      DeviceRowModel(deviceId: $0, lastSeenAt: now, keyPackageCount: 10, currentDeviceId: currentID, now: now)
    }
    return vm
  }

  @Test("Removing all other devices holds the report until the whole batch finishes")
  func removeAllShowsOneReportAtTheEnd() async {
    let siblings = (1...3).map { "bbbbbbbb-1111-4222-8333-00000000000\($0)" }
    let vm = Self.bulkModel(siblings: siblings)
    var removedWhileBatchRunning: [Bool] = []
    var generation: UInt64 = 0
    vm.customRevokerForTesting = { _ in
      removedWhileBatchRunning.append(vm.isRemovingAllDevices)
      generation += 1
      return Self.receipt(rotated: true, code: "CODE-\(generation)", generation: generation)
    }

    await vm.clearAllOtherDevices()

    #expect(removedWhileBatchRunning == [true, true, true])
    #expect(!vm.isRemovingAllDevices)
    #expect(vm.bulkRemovedCount == 3)
    #expect(vm.devices.map(\.deviceId) == [Self.currentID])
    #expect(vm.deleteError == nil)
    // The report left for the single sheet is the last one, carrying the current code.
    #expect(vm.revocationReceipt?.replacementRecoveryCode == "CODE-3")
  }

  @Test("Removing all other devices stops at the first failure")
  func removeAllStopsAtFirstFailure() async {
    let siblings = (1...3).map { "bbbbbbbb-1111-4222-8333-00000000000\($0)" }
    let vm = Self.bulkModel(siblings: siblings)
    var calls = 0
    vm.customRevokerForTesting = { _ in
      calls += 1
      if calls == 2 { throw Refused() }
      return Self.receipt(rotated: true, generation: UInt64(calls))
    }

    await vm.clearAllOtherDevices()

    #expect(calls == 2)
    #expect(vm.bulkRemovedCount == 1)
    #expect(vm.deleteError != nil)
    #expect(!vm.isRemovingAllDevices)
    #expect(vm.devices.count == 3)
  }
}
