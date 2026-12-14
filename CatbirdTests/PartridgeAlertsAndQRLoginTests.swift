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

  @Test("DeviceSecurityAlert triggers for unrecognized, pds_only, witness_only, and pending_approval siblings only")
  func deviceSecurityAlertEvaluation() {
    let current = "11111111-1111-4111-8111-111111111111"

    // Healthy account: current + recognized active sibling + revoked sibling -> nil alert
    let healthy = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, deviceName: "iPhone", status: "active", isCurrentDevice: true, unrecognized: false),
        DeviceSecurityRow(deviceId: "22222222-2222-4222-8222-222222222222", deviceName: "MacBook Pro", status: "active", isCurrentDevice: false, unrecognized: false),
        DeviceSecurityRow(deviceId: "33333333-3333-4333-8333-333333333333", deviceName: "Old iPad", status: "revoked", isCurrentDevice: false, unrecognized: true),
      ]
    )
    #expect(healthy == nil)

    // Unrecognized active sibling -> triggers persistent banner
    let unrecognized = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true, unrecognized: false),
        DeviceSecurityRow(deviceId: "44444444-4444-4444-8444-444444444444", deviceName: "Unknown Browser", status: "active", isCurrentDevice: false, unrecognized: true),
      ]
    )
    #expect(unrecognized?.unrecognizedCount == 1)
    #expect(unrecognized?.hasWitnessSplitViewAnomaly == false)
    #expect(unrecognized?.affectedDeviceNames == ["Unknown Browser"])

    // PDS-only sibling -> triggers persistent banner even if unrecognized == false
    let pdsOnly = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(deviceId: "55555555-5555-4555-8555-555555555555", deviceName: "Ghost PDS", status: "pds_only"),
      ]
    )
    #expect(pdsOnly?.pdsOnlyCount == 1)

    // Witness-only split-view anomaly -> triggers highest-priority witness warning
    let witnessOnly = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(deviceId: "66666666-6666-4666-8666-666666666666", deviceName: nil, status: "witness_only", unrecognized: true),
      ]
    )
    #expect(witnessOnly?.hasWitnessSplitViewAnomaly == true)
    #expect(witnessOnly?.witnessAnomalyCount == 1)
    #expect(witnessOnly?.title.contains("Witness") == true)

    // Pending approval sibling -> triggers persistent banner
    let pending = DeviceSecurityAlert.evaluate(
      currentDeviceId: current,
      rows: [
        DeviceSecurityRow(deviceId: current, status: "active", isCurrentDevice: true),
        DeviceSecurityRow(deviceId: "77777777-7777-4777-8777-777777777777", deviceName: "New iPad", status: "pending_approval"),
      ]
    )
    #expect(pending?.pendingApprovalCount == 1)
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

  // MARK: - 3. Passkey rpId Filtering & Registration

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
      try await registerPasskeyPrf(credentialId: credentialId, prfOutput32: prfOutput32, rpId: LabyrinthPasskeyPolicy.relyingParty)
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
      authData.append(0x5D) // UP(0x01) | UV(0x04) | BE(0x08) | BS(0x10) | AT(0x40)
      authData.append(contentsOf: [0, 0, 0, 0]) // signCount
      authData.append(contentsOf: Array(repeating: UInt8(0), count: 16)) // aaguid
      authData.append(contentsOf: [0, 4]) // credID len = 4
      authData.append(contentsOf: [1, 2, 3, 4]) // credID
      authData.append(0xA0) // empty CBOR map for COSE key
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
      authData.append(0x0D) // UP | UV | BE
      authData.append(contentsOf: [0, 0, 0, 1])
      return BackupPasskeyAssertionOutput(
        credentialID: allowedCredentialIDs?.first ?? Data([1, 2, 3, 4]),
        rawAuthenticatorData: authData,
        prfFirst: Data(repeating: 0x42, count: 32)
      )
    }
  }

  @Test("BackupPasskeyCoordinator writes passkey.catbird.blue rpId and constrains restore assertion to matching rpId bundles")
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
      PasskeyBundleView(vdeviceId: Data(repeating: 1, count: 16), credentialId: matchingCred, rpId: "passkey.catbird.blue", createdAt: "2026-12-14T00:00:00Z", lastUsedAt: nil),
      PasskeyBundleView(vdeviceId: Data(repeating: 2, count: 16), credentialId: externalCred, rpId: "other-app.example", createdAt: "2026-12-14T00:00:00Z", lastUsedAt: nil),
    ]
    _ = try await coordinator.restoreWithPasskey(accountDid: "did:plc:alice")
    #expect(auth.lastAllowedCredentialIDs == [matchingCred])

    // ViewModel hides broken passkey choice when only another app's rpId exists
    let vm = BackupHubViewModel(
      previewHasCoordinator: true,
      status: establishedStatus
    )
    vm.serverHasPasskey = true
    vm.compatiblePasskeyBundles = []
    #expect(vm.hasCompatiblePasskeyForThisApp == false)
    #expect(vm.hasIncompatibleExternalPasskeyOnly == true)
  }

  // MARK: - 4. P2 QR Rendezvous Parsing, Biometric + Check-Code Gate & AS Delegation Fallback

  private actor InMemoryRendezvousRelay: QrRendezvousRelayTransport {
    private var frames: [URL: (etag: String, body: Data)] = [:]
    private(set) var deletedURLs: [URL] = []

    func createChannel(
      relayBaseURL: URL,
      offerBytes: Data
    ) async throws -> MLSQrRendezvousClient.CreatedChannel {
      let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      let url = relayBaseURL.appendingPathComponent("rendezvous/\(id)")
      frames[url] = (etag: "\"1\"", body: offerBytes)
      return MLSQrRendezvousClient.CreatedChannel(id: id, url: url, expiresIn: 180, etag: "\"1\"")
    }

    func fetchChannel(
      url channelURL: URL,
      ifNoneMatch: String?
    ) async throws -> MLSQrRendezvousClient.FetchOutcome {
      guard let entry = frames[channelURL] else {
        return .notFound
      }
      if let ifNoneMatch, ifNoneMatch == entry.etag {
        return .notModified(etag: entry.etag, expiresIn: 180)
      }
      return .payload(data: entry.body, etag: entry.etag, expiresIn: 180)
    }

    func putChannel(
      url channelURL: URL,
      payload: Data,
      ifMatch: String?
    ) async throws -> MLSQrRendezvousClient.PutOutcome {
      guard let entry = frames[channelURL] else {
        throw MLSQrRendezvousClient.RelayError.httpStatus(404)
      }
      if let ifMatch, entry.etag != ifMatch {
        throw MLSQrRendezvousClient.RelayError.preconditionFailed
      }
      let nextNum = (Int(entry.etag.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) ?? 1) + 1
      let nextETag = "\"\(nextNum)\""
      frames[channelURL] = (etag: nextETag, body: payload)
      return MLSQrRendezvousClient.PutOutcome(etag: nextETag, expiresIn: 180)
    }

    func deleteChannel(url channelURL: URL) async {
      frames.removeValue(forKey: channelURL)
      deletedURLs.append(channelURL)
    }
  }

  private struct StubBiometricGate: QRDeviceApprovalBiometricGate {
    let errorToThrow: Error?
    func evaluateApproval(reason: String) async throws {
      if let errorToThrow { throw errorToThrow }
    }
  }

  private struct StubDelegationProvider: DeviceDelegationAuthorizationProvider {
    let supported: Bool
    let response: DeviceDelegationResponse?

    func supportsDeviceDelegation(for did: String?) async -> Bool { supported }

    func requestDeviceDelegation(
      jkt: String,
      scope: String?,
      clientId: String?,
      deviceLabel: String?,
      for did: String?
    ) async throws -> DeviceDelegationResponse {
      guard supported, let response else {
        throw DeviceDelegationError.unsupportedByAuthorizationServer(issuer: "https://bsky.social")
      }
      return response
    }
  }

  @Test("ScannedPairingQR parses canonical catbird-pair://v1, legacy session/code params, and P2 rendezvous JSON")
  func scannedPairingQRClassification() throws {
    let hex = "0123456789abcdef0123456789abcdef"
    if case .ownerMailboxOtc(let canonical)? = ScannedPairingQR.parse("catbird-pair://v1?s=\(hex)&c=654321") {
      #expect(canonical.sessionIdHex == hex)
      #expect(canonical.code == "654321")
    } else {
      Issue.record("Expected canonical catbird-pair://v1 to parse")
    }

    if case .ownerMailboxOtc(let legacy)? = ScannedPairingQR.parse("catbird-pair://v1?session=\(hex)&code=654321") {
      #expect(legacy.sessionIdHex == hex)
      #expect(legacy.code == "654321")
      #expect(legacy.encode() == "catbird-pair://v1?s=\(hex)&c=654321")
    } else {
      Issue.record("Expected legacy session/code catbird-pair://v1 to parse")
    }

    let dpopKey = try ATProtoClient.generateDeviceDelegationDPoPKey()
    let initiator = try QrRendezvousInitiatorHandle.start(
      jktNew: dpopKey.jkt,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "MacBook Pro (macOS)"
    )
    let qrJSON = try initiator.qrPayloadJson(channelUrl: "https://chat.catbird.blue/rendezvous/\(hex)")
    if case .p2Rendezvous(let payload, _)? = ScannedPairingQR.parse(qrJSON) {
      #expect(payload.v == 1)
      #expect(payload.r == "https://chat.catbird.blue/rendezvous/\(hex)")
    } else {
      Issue.record("Expected P2 rendezvous JSON to parse")
    }
  }

  @Test("QRDeviceRendezvousApprover enforces biometric + 2-digit check code, delegates on Swan, and falls back on non-delegating PDS")
  @MainActor
  func qrRendezvousApproverBiometricCheckCodeAndFallback() async throws {
    let relay = InMemoryRendezvousRelay()
    let relayBase = URL(string: "https://chat.catbird.blue")!
    let dpopKey = try ATProtoClient.generateDeviceDelegationDPoPKey()

    // Case A: Delegating PDS (e.g. Swan) succeeds with biometric + matching 2-digit check code.
    let initiatorA = try QrRendezvousInitiatorHandle.start(
      jktNew: dpopKey.jkt,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "iPad Pro (iPadOS)"
    )
    let createdA = try await relay.createChannel(relayBaseURL: relayBase, offerBytes: try initiatorA.offerBytes())
    let qrJSONA = try initiatorA.qrPayloadJson(channelUrl: createdA.url.absoluteString)
    let payloadA = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSONA)

    let swanDelegation = StubDelegationProvider(
      supported: true,
      response: DeviceDelegationResponse(
        code: "swan-code-123",
        expiresIn: 60,
        scope: CatbirdOAuthScopes.scopeString(includeSpaces: true),
        jkt: dpopKey.jkt,
        issuer: "https://swan.catbird.blue",
        tokenEndpoint: "https://swan.catbird.blue/oauth/token"
      )
    )
    let approverA = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil)
    )
    await approverA.beginResponding(
      rawQRJSON: qrJSONA,
      payload: payloadA,
      delegationProvider: swanDelegation,
      accountDID: "did:plc:alice"
    )
    #expect(approverA.phase == .awaitingConfirmation(deviceLabel: "iPad Pro (iPadOS)", supportsDelegation: true))

    guard case .payload(let stage2BodyA, let stage2ETagA, _) = try await relay.fetchChannel(url: createdA.url, ifNoneMatch: createdA.etag) else {
      Issue.record("Expected Stage 2 kem_accept frame")
      return
    }
    let checkCodeA = try initiatorA.acceptKemReply(kemAcceptBytes: stage2BodyA)

    await approverA.confirmAndSeal(
      enteredCheckCode: checkCodeA,
      accountDID: "did:plc:alice",
      delegationProvider: swanDelegation
    )
    if case .completed(let usedDelegation, _) = approverA.phase {
      #expect(usedDelegation == true)
    } else {
      Issue.record("Expected .completed(usedDelegation: true), got \(approverA.phase)")
    }

    guard case .payload(let stage3BodyA, _, _) = try await relay.fetchChannel(url: createdA.url, ifNoneMatch: stage2ETagA) else {
      Issue.record("Expected Stage 3 handoff frame")
      return
    }
    let openedA = try initiatorA.finishHandoff(handoffFrameBytes: stage3BodyA)
    #expect(openedA.delegatedAuthCode == "swan-code-123")
    #expect(openedA.issuer == "https://swan.catbird.blue")

    // Case B: Check code mismatch aborts and DELETEs the relay channel.
    let initiatorB = try QrRendezvousInitiatorHandle.start(
      jktNew: dpopKey.jkt,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "New Mac (macOS)"
    )
    let createdB = try await relay.createChannel(relayBaseURL: relayBase, offerBytes: try initiatorB.offerBytes())
    let qrJSONB = try initiatorB.qrPayloadJson(channelUrl: createdB.url.absoluteString)
    let payloadB = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSONB)

    let approverB = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil)
    )
    await approverB.beginResponding(
      rawQRJSON: qrJSONB,
      payload: payloadB,
      delegationProvider: StubDelegationProvider(supported: false, response: nil),
      accountDID: "did:plc:alice"
    )
    guard case .payload(let stage2BodyB, _, _) = try await relay.fetchChannel(url: createdB.url, ifNoneMatch: createdB.etag) else {
      Issue.record("Expected Stage 2 frame for mismatch case")
      return
    }
    let realCodeB = try initiatorB.acceptKemReply(kemAcceptBytes: stage2BodyB)
    let wrongCodeB = realCodeB == "99" ? "98" : "99"

    await approverB.confirmAndSeal(
      enteredCheckCode: wrongCodeB,
      accountDID: "did:plc:alice",
      delegationProvider: StubDelegationProvider(supported: false, response: nil)
    )
    if case .failed(let msg) = approverB.phase {
      #expect(msg.contains("check code"))
    } else {
      Issue.record("Expected .failed on check code mismatch")
    }
    let deleted = await relay.deletedURLs
    #expect(deleted.contains(createdB.url))

    // Case C: Non-delegating PDS succeeds cleanly with delegatedAuthCode == nil (standard OAuth fallback).
    let initiatorC = try QrRendezvousInitiatorHandle.start(
      jktNew: dpopKey.jkt,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "Work Mac (macOS)"
    )
    let createdC = try await relay.createChannel(relayBaseURL: relayBase, offerBytes: try initiatorC.offerBytes())
    let qrJSONC = try initiatorC.qrPayloadJson(channelUrl: createdC.url.absoluteString)
    let payloadC = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSONC)

    let nonDelegating = StubDelegationProvider(supported: false, response: nil)
    let approverC = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil)
    )
    await approverC.beginResponding(
      rawQRJSON: qrJSONC,
      payload: payloadC,
      delegationProvider: nonDelegating,
      accountDID: "did:plc:alice"
    )
    #expect(approverC.phase == .awaitingConfirmation(deviceLabel: "Work Mac (macOS)", supportsDelegation: false))
    guard case .payload(let stage2BodyC, let stage2ETagC, _) = try await relay.fetchChannel(url: createdC.url, ifNoneMatch: createdC.etag) else {
      Issue.record("Expected Stage 2 frame for fallback case")
      return
    }
    let codeC = try initiatorC.acceptKemReply(kemAcceptBytes: stage2BodyC)
    await approverC.confirmAndSeal(
      enteredCheckCode: codeC,
      accountDID: "did:plc:alice",
      delegationProvider: nonDelegating
    )
    if case .completed(let usedDelegation, _) = approverC.phase {
      #expect(usedDelegation == false)
    } else {
      Issue.record("Expected .completed(usedDelegation: false)")
    }
    guard case .payload(let stage3BodyC, _, _) = try await relay.fetchChannel(url: createdC.url, ifNoneMatch: stage2ETagC) else {
      Issue.record("Expected Stage 3 frame for fallback case")
      return
    }
    let openedC = try initiatorC.finishHandoff(handoffFrameBytes: stage3BodyC)
    #expect(openedC.did == "did:plc:alice")
    #expect(openedC.delegatedAuthCode == nil)

    // After .completed, cancelAndDeleteChannel() (e.g. sheet .onDisappear) must NOT delete Stage 3.
    await approverC.cancelAndDeleteChannel()
    let deletedAfterCompleted = await relay.deletedURLs
    #expect(!deletedAfterCompleted.contains(createdC.url))

    // Case D: Dismissing before approval (swipe-down / error Close) immediately DELETEs the active channel.
    let initiatorD = try QrRendezvousInitiatorHandle.start(
      jktNew: dpopKey.jkt,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "Swipe Dismissed iPad"
    )
    let createdD = try await relay.createChannel(relayBaseURL: relayBase, offerBytes: try initiatorD.offerBytes())
    let qrJSOND = try initiatorD.qrPayloadJson(channelUrl: createdD.url.absoluteString)
    let payloadD = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSOND)
    let approverD = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil)
    )
    await approverD.beginResponding(
      rawQRJSON: qrJSOND,
      payload: payloadD,
      delegationProvider: nonDelegating,
      accountDID: "did:plc:alice"
    )
    #expect(approverD.phase == .awaitingConfirmation(deviceLabel: "Swipe Dismissed iPad", supportsDelegation: false))
    await approverD.cancelAndDeleteChannel()
    let deletedAfterSwipe = await relay.deletedURLs
    #expect(deletedAfterSwipe.contains(createdD.url))
  }

  // MARK: - 5. Direct-OAuth Delegated Session Persistence & Gateway Mode Transitions

  @Test("AuthenticationManager tracks direct-OAuth DIDs, matches client mode on account ops/switches, and restores gateway mode for login")
  @MainActor
  func authManagerDirectOAuthModePersistenceAndTransitions() async throws {
    let suiteName = "blue.catbird.tests.direct-oauth.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let delegatedDID = "did:plc:delegatedalice0000000000"
    let gatewayDID = "did:plc:gatewaybob00000000000000"

    let manager = AuthenticationManager(
      userDefaults: defaults,
      configureBiometrics: false
    )

    // 1. Persisted direct-OAuth DID registry survives cold manager recreation and normalizes case.
    #expect(manager.storedAuthMode(for: delegatedDID) == .gateway)
    manager.markDirectOAuthAccount(did: "  DID:PLC:DELEGATEDALICE0000000000  ")
    #expect(manager.isDirectOAuthAccount(did: delegatedDID))
    #expect(manager.storedAuthMode(for: delegatedDID) == .directPublicOAuth)
    #expect(manager.storedAuthMode(for: gatewayDID) == .gateway)

    let coldRestartManager = AuthenticationManager(
      userDefaults: defaults,
      configureBiometrics: false
    )
    #expect(coldRestartManager.isDirectOAuthAccount(did: delegatedDID))
    #expect(coldRestartManager.storedAuthMode(for: delegatedDID) == .directPublicOAuth)

    // 2. Account operations match target DID auth mode in both directions (cold start -> direct -> gateway -> direct).
    await coldRestartManager.ensureClientInitializedForAccountOperations(preferredDID: delegatedDID)
    let directClient = try #require(coldRestartManager.client)
    #expect(await AuthenticationManager.isPublicOAuthClient(directClient))
    #expect(!(await AuthenticationManager.isGatewayClient(directClient)))

    await coldRestartManager.ensureClientInitializedForAccountOperations(preferredDID: gatewayDID)
    let gatewayClient = try #require(coldRestartManager.client)
    #expect(await AuthenticationManager.isGatewayClient(gatewayClient))
    #expect(!(await AuthenticationManager.isPublicOAuthClient(gatewayClient)))

    await coldRestartManager.ensureClientInitializedForAccountOperations(preferredDID: delegatedDID)
    let switchedBackDirect = try #require(coldRestartManager.client)
    #expect(await AuthenticationManager.isPublicOAuthClient(switchedBackDirect))

    // 3. Starting standard gateway login / Add Account switches away from .publicOAuth to .gateway.
    let loginClient = try await coldRestartManager.ensureClientInitializedForLogin()
    #expect(await AuthenticationManager.isGatewayClient(loginClient))
    #expect(coldRestartManager.client === loginClient)

    // 4. Logout clears the departing DID from the direct-OAuth registry.
    var logoutOverrides = AuthenticationDependencyOverrides()
    logoutOverrides.logoutAccount = { _, _ in }
    let logoutManager = AuthenticationManager(
      userDefaults: defaults,
      dependencyOverrides: logoutOverrides,
      configureBiometrics: false
    )
    logoutManager.setAuthenticatedForTesting(did: delegatedDID, client: switchedBackDirect)
    await logoutManager.logout(isManual: true)
    #expect(!logoutManager.isDirectOAuthAccount(did: delegatedDID))
    #expect(logoutManager.directOAuthAccountDIDs().isEmpty)
  }
}
