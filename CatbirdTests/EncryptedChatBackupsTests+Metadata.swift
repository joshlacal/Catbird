import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

extension EncryptedChatBackupsTests {
  @MainActor
  private final class MetadataReader: BackupMetadataReading {
    var requests: [String] = []
    var failFirstPasskeyRead = false

    func listPasskeyBundles(forRpId rpId: String) async throws -> [PasskeyBundleView] {
      #expect(rpId == LabyrinthPasskeyPolicy.relyingParty)
      requests.append("passkeys")
      if failFirstPasskeyRead {
        failFirstPasskeyRead = false
        throw URLError(.timedOut)
      }
      return []
    }

    func listPendingLabyrinthQueue(conversationId: String?, limit: UInt32) async throws
      -> [QueuedLabyrinthArchivePayload]
    {
      #expect(conversationId == nil && limit == 100)
      requests.append("queue")
      return []
    }

    func listRecoveryMethods() async throws -> [LabyrinthRecoveryMethodInfo] {
      requests.append("methods")
      return [
        LabyrinthRecoveryMethodInfo(
          vdeviceId: Data([1]), mechanism: "passkey", deviceKey: Data([2]), createdAtMs: 10,
          lastUsedAtMs: nil, staleAtMs: 20, staleNow: true, revoked: false
        )
      ]
    }

    func listPendingOtcSessions() async throws -> [PendingOtcSessionInfo] {
      requests.append("pairing")
      return []
    }
  }

  @Test("Backup management reads passkeys once per refresh and retries a failed read after verifying methods")
  @MainActor
  func backupMetadataReads() async {
    let model = BackupHubViewModel(previewHasCoordinator: true, status: Self.makeStatus())
    let reader = MetadataReader()
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: model.statusRefreshRevision)
    #expect(reader.requests == ["passkeys", "queue", "methods", "pairing"])
    #expect(model.compatiblePasskeyBundles == [])
    #expect(model.hasIncompatibleExternalPasskeyOnly)
    #expect(model.healthState == .refreshRecommended)

    reader.requests = []
    reader.failFirstPasskeyRead = true
    model.compatiblePasskeyBundles = nil
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: model.statusRefreshRevision)
    #expect(reader.requests == ["passkeys", "queue", "methods", "passkeys", "pairing"])
    #expect(model.compatiblePasskeyBundles == [])
  }

  @Test("Chat Checkup keeps verified method health and skips management-only reads")
  @MainActor
  func checkupMetadataReads() async {
    let model = BackupHubViewModel(previewHasCoordinator: true, status: Self.makeStatus())
    let reader = MetadataReader()
    await model.refreshMetadata(
      using: reader, scope: .chatCheckup, expectedRefreshRevision: model.statusRefreshRevision)
    #expect(reader.requests == ["methods"])
    #expect(model.compatiblePasskeyBundles == nil)
    #expect(model.serverHasPasskey == true)
    #expect(model.healthState == .refreshRecommended)
  }

  @Test("Backup metadata respects restore, approval, receipt, identity and refresh boundaries")
  @MainActor
  func backupMetadataGates() async {
    let model = BackupHubViewModel(previewHasCoordinator: true, status: Self.makeStatus(archiveEstablished: false))
    let reader = MetadataReader()
    let revision = model.statusRefreshRevision
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: revision)
    #expect(reader.requests == ["passkeys"])

    reader.requests = []
    model.status = Self.makeStatus()
    model.isPendingDeviceApproval = true
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: revision)
    #expect(reader.requests == ["passkeys", "queue", "methods"])

    reader.requests = []
    model.isPendingDeviceApproval = false
    model.status = Self.makeStatus(recoveryNeedsAttention: true)
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: revision)
    #expect(reader.requests == ["passkeys", "queue"])

    reader.requests = []
    await model.refreshMetadata(using: reader, scope: .chatCheckup, expectedRefreshRevision: revision)
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: revision + 1)
    model.isDeviceIdentityMismatch = true
    await model.refreshMetadata(using: reader, scope: .hub, expectedRefreshRevision: revision)
    #expect(reader.requests.isEmpty)
  }
}
