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
}
