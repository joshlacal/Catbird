import CatbirdMLS
import CatbirdMLSCore
import CryptoKit
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Partridge P0 S4 Alerting, Passkey rpId & P2 QR Login Tests")
struct PartridgeAlertsAndQRLoginTests {

  // MARK: - 1. Persistent Device Security Alert (`DeviceSecurityAlert` + `DeviceRowModel` + `ChatCheckup`)

  @Test("DeviceSecurityAlert ignores healthy and revoked siblings and flags unrecognized siblings")
  func deviceSecurityAlertHealthyAndUnrecognized() {
    let current = "11111111-1111-4111-8111-111111111111"

    let healthy = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(
          deviceId: current, deviceName: "iPhone", status: "active", isCurrentDevice: true, unrecognized: false),
        DeviceSecurityRow(
          deviceId: "22222222-2222-4222-8222-222222222222", deviceName: "MacBook Pro", status: "active",
          isCurrentDevice: false, unrecognized: false),
        DeviceSecurityRow(
          deviceId: "33333333-3333-4333-8333-333333333333", deviceName: "Old iPad", status: "revoked",
          isCurrentDevice: false, unrecognized: true)
      ]
    )
    #expect(healthy == nil)

    let unrecognized = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true, unrecognized: false),
        DeviceSecurityRow(
          deviceId: "44444444-4444-4444-8444-444444444444", deviceName: "Unknown Browser", status: "active",
          isCurrentDevice: false, unrecognized: true)
      ]
    )
    #expect(unrecognized?.unrecognizedCount == 1)
    #expect(unrecognized?.hasWitnessSplitViewAnomaly == false)
    #expect(unrecognized?.affectedDeviceNames == ["Unknown Browser"])
  }

  @Test("DeviceSecurityAlert triggers for pds_only, witness_only, and pending_approval siblings")
  func deviceSecurityAlertPdsWitnessAndPending() {
    let current = "11111111-1111-4111-8111-111111111111"

    let pdsOnly = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(deviceId: "55555555-5555-4555-8555-555555555555", deviceName: "Ghost PDS", status: "pds_only")
      ]
    )
    #expect(pdsOnly?.pdsOnlyCount == 1)

    let witnessOnly = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(
          deviceId: "66666666-6666-4666-8666-666666666666", deviceName: nil, status: "witness_only", unrecognized: true)
      ]
    )
    #expect(witnessOnly?.hasWitnessSplitViewAnomaly == true)
    #expect(witnessOnly?.witnessAnomalyCount == 1)
    #expect(witnessOnly?.title.contains("Witness") == true)

    let pending = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(
          deviceId: "77777777-7777-4777-8777-777777777777", deviceName: "New iPad", status: "pending_approval")
      ]
    )
    #expect(pending?.pendingApprovalCount == 1)
  }

  @Test("DeviceSecurityAlert does not suppress alerts for federated-group-device names")
  func deviceSecurityAlertDoesNotSuppressSpoofedFederatedName() {
    let current = "11111111-1111-4111-8111-111111111111"
    let alert = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(
          deviceId: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
          deviceName: "federated-group-device",
          status: "pending_approval",
          unrecognized: true
        )
      ]
    )
    #expect(alert?.pendingApprovalCount == 1)
    #expect(alert?.unrecognizedCount == 1)
    #expect(alert?.affectedDeviceIds == ["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"])
  }

  @Test("pds_only is upgraded to warning state and witness_only renders danger state on DeviceRowModel")
  func deviceRowModelWarningAndWitnessStates() {
    #expect(MLSDeviceActivityState.leftoverRecord.badgeTone == .warning)
    #expect(MLSDeviceActivityState.leftoverRecord.badgeTitle == "Unverified PDS Record")
    #expect(MLSDeviceActivityState.witnessOnly.badgeTone == .danger)
    #expect(MLSDeviceActivityState.witnessOnly.badgeTitle == "Witness Anomaly")

    let reg = RegisteredDeviceInfo(
      deviceId: "88888888-8888-4888-8888-888888888888",
      deviceName: "Witness Ghost",
      signaturePublicKey: Data([0x01]),
      keyId: "k-witness",
      authGeneration: 1,
      status: "witness_only",
      createdAt: "",
      lastActiveAt: nil,
      dormantAt: nil,
      labyrinthDeviceKeyHex: nil,
      isCurrentDevice: false,
      unrecognized: true
    )
    let row = DeviceRowModel(reg, currentDeviceId: "11111111-1111-4111-8111-111111111111")
    #expect(row.activityState == .witnessOnly)
    #expect(row.unrecognized == true)
    #expect(row.canRevoke(currentDeviceId: "11111111-1111-4111-8111-111111111111"))
  }

  @Test("ChatCheckup surfaces witness anomalies and unrecognized devices ahead of stale devices")
  func chatCheckupWitnessAndUnrecognizedPriority() {
    let peer = DeviceApprovalPeer(
      deviceId: "99999999-9999-4999-8999-999999999999",
      displayName: "Hidden Device",
      lastActiveAt: nil
    )
    var snapshot = ChatCheckupSnapshot(chatEnabled: true)
    snapshot.approval = .approved(waiting: [], otherApprovedCount: 0)
    snapshot.backup = .healthy
    snapshot.keyPackages = 20
    snapshot.witnessAnomalyDevices = [peer]

    let report = ChatCheckup.evaluate(snapshot)
    let devicesResult = report.result(for: .devices)
    #expect(devicesResult?.problem?.title.contains("Firehose witness") == true)
    #expect(devicesResult?.problem?.actions == [.openDevices])

    snapshot.witnessAnomalyDevices = []
    snapshot.unrecognizedDevices = [peer]
    let unrecognizedReport = ChatCheckup.evaluate(snapshot)
    #expect(unrecognizedReport.result(for: .devices)?.problem?.title.contains("unrecognized") == true)
  }

  // MARK: - 2. Inline Leaf/Key-Change System Messages & Repin Helpers

  @Test("MLSSystemMessage formats unexpectedOwnLeafAdded and peerIdentityKeyChanged notices")
  func systemMessageSecurityFormatting() {
    let ownLeaf = MLSSystemMessage(
      id: "sec-1",
      conversationId: "convo-1",
      type: .unexpectedOwnLeafAdded,
      timestamp: Date(),
      targetDID: "did:plc:me",
      infoText: "abcd1234"
    )
    let ownText = ownLeaf.displayText(profiles: [:], currentUserDID: "did:plc:me")
    #expect(ownText.contains("unrecognized device"))
    #expect(ownText.contains("abcd1234"))
    #expect(ownLeaf.iconName == "exclamationmark.shield.fill")

    let peerKey = MLSSystemMessage(
      id: "sec-2",
      conversationId: "convo-1",
      type: .peerIdentityKeyChanged,
      timestamp: Date(),
      targetDID: "did:plc:alice"
    )
    let peerText = peerKey.displayText(profiles: [:], currentUserDID: "did:plc:me")
    #expect(peerText.contains("safety key changed"))
    #expect(peerKey.iconName == "key.viewfinder")

    #expect(MLSPeerRepinFormatting.decodeHeadHex(String(repeating: "ab", count: 32))?.count == 32)
    #expect(MLSPeerRepinFormatting.decodeHeadHex("short") == nil)
    #expect(MLSPeerRepinFormatting.holdRemainingDescription(milliseconds: 0) == nil)
    #expect(MLSPeerRepinFormatting.holdRemainingDescription(milliseconds: 72 * 3600 * 1000) == "3d remaining")
  }

  @Test("MLSPeerRepinFormatting splits safety numbers into 5-digit blocks, diffs changes, and tracks 72h hold")
  func peerRepinSafetyNumberBlocksDiffAndHoldCountdown() {
    let previous = "48291 04921 88302 11920 55432 90876 31245 67890 10293 84756 29384 75610"
    let current = "48291 04921 99104 11920 55432 90876 31245 12345 10293 84756 29384 75610"

    let blocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: current)
    #expect(blocks.count == 12)
    #expect(blocks[0] == "48291")
    #expect(blocks[2] == "99104")
    #expect(blocks[7] == "12345")

    let compactBlocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: current.replacingOccurrences(of: " ", with: ""))
    #expect(compactBlocks == blocks)

    let changed = MLSPeerRepinFormatting.changedBlockIndices(previous: previous, current: current)
    #expect(changed == Set([2, 7]))
    #expect(MLSPeerRepinFormatting.changedBlockIndices(previous: nil, current: current).isEmpty)

    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let remainingMs: Int64 = 18 * 3_600 * 1_000
    let eligibleAtMs = Int64(now.timeIntervalSince1970 * 1_000) + remainingMs
    let proposal = PeerRepinProposalInfo(
      did: "did:plc:alice",
      previousSeq: 2,
      oldSafetyNumber: previous,
      offeredSeq: 3,
      offeredHeadHex: String(repeating: "ab", count: 32),
      safetyNumber: current,
      eligibleAtMs: eligibleAtMs,
      holdRemainingMs: remainingMs
    )
    #expect(MLSPeerRepinFormatting.liveHoldRemainingMs(for: proposal, now: now) == remainingMs)
    #expect(MLSPeerRepinFormatting.holdElapsedFraction(remainingMs: remainingMs) == 0.75)
    #expect(MLSPeerRepinFormatting.holdElapsedFraction(remainingMs: 0) == 1.0)
    #expect(MLSPeerRepinFormatting.unlockTimestampDescription(eligibleAtMs: eligibleAtMs, now: now) != nil)

    let payload = MLSPeerRepinFormatting.qrFingerprintPayload(
      peerDID: "did:plc:alice",
      offeredSeq: 3,
      offeredHeadHex: String(repeating: "AB", count: 32)
    )
    #expect(payload.contains("catbird-mls-key://v1"))
    #expect(payload.contains("did=did:plc:alice"))
    #expect(payload.contains("seq=3"))
    #expect(payload.contains("head=\(String(repeating: "ab", count: 32))"))
    #expect(MLSPeerRepinFormatting.generateQRCode(from: payload) != nil)
  }

  @Test("MLSDiagnosticCategory filters events and MLSDiagnosticInspector pairs newest-first failures with recoveries")
  func diagnosticFilteringAndRecoveryPairing() {
    #expect(MLSDiagnosticCategory.all.matches(.sendFailed))
    #expect(MLSDiagnosticCategory.failures.matches(.sendFailed))
    #expect(!MLSDiagnosticCategory.failures.matches(.streamPaused))
    #expect(MLSDiagnosticCategory.pauses.matches(.streamPaused))
    #expect(MLSDiagnosticCategory.pauses.matches(.rejoinWaiting))
    #expect(MLSDiagnosticCategory.recoveries.matches(.sendRecovered))
    #expect(MLSDiagnosticCategory.recoveries.matches(.streamResumed))

    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let t1 = t0.addingTimeInterval(45)
    let t2 = t0.addingTimeInterval(120)
    let t3 = t0.addingTimeInterval(150)

    // Newest-first order matching MLSDiagnostics.recent(limit:)
    let records = [
      MLSDiagnosticRecord(event: .streamResumed, code: "stream_ok", conversationIDPrefix: nil, occurredAt: t3),
      MLSDiagnosticRecord(event: .streamPaused, code: "stream_drop", conversationIDPrefix: nil, occurredAt: t2),
      MLSDiagnosticRecord(event: .sendRecovered, code: "send_ok", conversationIDPrefix: "convo123", occurredAt: t1),
      MLSDiagnosticRecord(event: .sendFailed, code: "send_timeout", conversationIDPrefix: "convo123", occurredAt: t0),
    ]

    let pairings = MLSDiagnosticInspector.computePairings(for: records)
    #expect(pairings[0]?.role == .recoveryResolution)
    #expect(pairings[0]?.summary.contains("30s") == true)
    #expect(pairings[1]?.role == .recoveredOrigin)
    #expect(pairings[2]?.role == .recoveryResolution)
    #expect(pairings[2]?.summary.contains("45s") == true)
    #expect(pairings[3]?.role == .recoveredOrigin)
  }

  // MARK: - 3. Passkey rpId Filtering & Registration

  @Test(
    "BackupPasskeyCoordinator writes passkey.catbird.blue rpId and constrains restore assertion to matching rpId bundles"
  )
  @MainActor
  func passkeyRegistrationWritesRpIdAndRestoreFiltersByRpId() async throws {
    let archive = RecordingPasskeyArchiveClient()
    let auth = StubPasskeyAuthDriver()
    let coordinator = BackupPasskeyCoordinator(archiveClient: archive, authDriver: auth)

    let establishedStatus = LabyrinthBackupStatus(
      backupEnabled: true,
      archiveEstablished: true,
      mailboxSpaceUri: "at:space/did:plc:alice/blue.catbird.partridge.mailbox/self",
      hasRecoveryCode: true,
      hasPasskeyPrf: false,
      recoveryNeedsAttention: false,
      recoveryGeneration: 1,
      epochSeq: 1,
      activeDeviceIds: ["dev-1"],
      recoveryMethodStale: false,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )

    let outcome = try await coordinator.registerPasskey(
      accountDid: "did:plc:alice",
      displayName: "alice.bsky.social",
      currentStatus: establishedStatus
    )
    if case .registered = outcome {
      #expect(archive.recordedRpId == "passkey.catbird.blue")
    } else {
      Issue.record("Expected .registered outcome")
    }

    let matchingCred = Data([0xAA, 0xBB, 0xCC, 0xDD])
    let externalCred = Data([0x99, 0x88, 0x77, 0x66])
    archive.bundlesToReturn = [
      PasskeyBundleView(
        vdeviceId: Data(repeating: 1, count: 16), credentialId: matchingCred, rpId: "passkey.catbird.blue",
        createdAt: "2026-12-14T00:00:00Z", lastUsedAt: nil),
      PasskeyBundleView(
        vdeviceId: Data(repeating: 2, count: 16), credentialId: externalCred, rpId: "other-app.example",
        createdAt: "2026-12-14T00:00:00Z", lastUsedAt: nil)
    ]
    _ = try await coordinator.restoreWithPasskey(accountDid: "did:plc:alice")
    #expect(auth.lastAllowedCredentialIDs == [matchingCred])

    // ViewModel hides broken passkey choice when only another app's rpId exists
    let viewModel = BackupHubViewModel(
      previewHasCoordinator: true,
      status: establishedStatus
    )
    viewModel.serverHasPasskey = true
    viewModel.compatiblePasskeyBundles = []
    #expect(viewModel.hasCompatiblePasskeyForThisApp == false)
    #expect(viewModel.hasIncompatibleExternalPasskeyOnly == true)
  }
}

// MARK: - Passkey Test Doubles

@MainActor
private final class RecordingPasskeyArchiveClient: BackupPasskeyArchiveClient, @unchecked Sendable {
  var recordedRpId: String?
  var bundlesToReturn: [PasskeyBundleView] = []

  func prepareLabyrinthArchive() async throws -> LabyrinthBackupStatus? { nil }
  func listRecoveryMethods() async throws -> [LabyrinthRecoveryMethodInfo] { [] }
  func registerPasskeyPrf(credentialId: Data, prfOutput32: Data) async throws -> LabyrinthBackupStatus {
    fatalError("Expected 3-argument registerPasskeyPrf(credentialId:prfOutput32:rpId:) to be called")
  }
  func registerPasskeyPrf(credentialId: Data, prfOutput32: Data, rpId: String?) async throws -> LabyrinthBackupStatus {
    recordedRpId = rpId
    return LabyrinthBackupStatus(
      backupEnabled: true,
      archiveEstablished: true,
      mailboxSpaceUri: "at:space/did:plc:alice/blue.catbird.partridge.mailbox/self",
      hasRecoveryCode: false,
      hasPasskeyPrf: true,
      recoveryNeedsAttention: false,
      recoveryGeneration: 1,
      epochSeq: 1,
      activeDeviceIds: ["dev-1"],
      recoveryMethodStale: false,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )
  }
  func listPasskeyBundles(forRpId rpId: String) async throws -> [PasskeyBundleView] {
    bundlesToReturn.filter { $0.rpId == nil || $0.rpId == rpId }
  }
  func restoreWithPasskeyPrf(credentialId: Data, prfOutput32: Data) async throws -> LabyrinthBackupStatus {
    try await registerPasskeyPrf(
      credentialId: credentialId, prfOutput32: prfOutput32, rpId: LabyrinthPasskeyPolicy.relyingParty)
  }
}

@MainActor
private final class StubPasskeyAuthDriver: BackupPasskeyAuthDriver {
  var lastAllowedCredentialIDs: [Data]?

  func register(
    accountDid: String,
    displayName: String,
    userHandle: Data,
    salt: Data
  ) async throws -> BackupPasskeyRegistrationOutput {
    // Build a minimal valid CBOR attestation with BE+UV+UP+AT flags and passkey.catbird.blue rpIdHash.
    let rpHash = Data(SHA256.hash(data: Data(LabyrinthPasskeyPolicy.relyingParty.utf8)))
    var authData = rpHash
    authData.append(0x5D)  // UP(0x01) | UV(0x04) | BE(0x08) | BS(0x10) | AT(0x40)
    authData.append(contentsOf: [0, 0, 0, 0])  // signCount
    authData.append(contentsOf: Array(repeating: UInt8(0), count: 16))  // aaguid
    authData.append(contentsOf: [0, 4])  // credID len = 4
    authData.append(contentsOf: [1, 2, 3, 4])  // credID
    authData.append(0xA0)  // empty CBOR map for COSE key
    // CBOR map {"authData": bstr(authData)}
    var cbor = Data([0xA1, 0x68])
    cbor.append(Data("authData".utf8))
    cbor.append(0x58)
    cbor.append(UInt8(authData.count))
    cbor.append(authData)
    return BackupPasskeyRegistrationOutput(
      credentialID: Data([1, 2, 3, 4]),
      rawAttestationObject: cbor,
      prfSupported: true,
      prfFirst: Data(repeating: 0x42, count: 32)
    )
  }

  func assert(
    accountDid: String,
    salt: Data,
    allowedCredentialIDs: [Data]?
  ) async throws -> BackupPasskeyAssertionOutput {
    lastAllowedCredentialIDs = allowedCredentialIDs
    var authData = Data(SHA256.hash(data: Data(LabyrinthPasskeyPolicy.relyingParty.utf8)))
    authData.append(0x0D)  // UP | UV | BE
    authData.append(contentsOf: [0, 0, 0, 1])
    return BackupPasskeyAssertionOutput(
      credentialID: allowedCredentialIDs?.first ?? Data([1, 2, 3, 4]),
      rawAuthenticatorData: authData,
      prfFirst: Data(repeating: 0x42, count: 32)
    )
  }
}
