import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

// MARK: - 5. PartridgeAppHandoff Sealing, Fail-Closed Guards & Proof Storage Retries

extension PartridgeAlertsAndQRLoginTests {
  @Test("QRDeviceRendezvousApprover fails closed without sealing Stage 3 when MLS coordinator is unavailable")
  @MainActor
  func qrRendezvousApproverFailsClosedWhenCoordinatorUnavailable() async throws {
    let relay = InMemoryHandoffRelay()
    let initiator = try QrRendezvousInitiatorHandle.start(
      jktNew: QRDeviceRendezvousConfig.generateBindingNonceBase64URL(),
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "iPad Air (iPadOS)"
    )
    let created = try await relay.createChannel(
      relayBaseURL: URL(string: "https://chat.catbird.blue")!,
      offerBytes: try initiator.offerBytes()
    )
    let qrJSON = try initiator.qrPayloadJson(channelUrl: created.url.absoluteString)
    let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)

    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: PassingBiometricGate()
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

    guard
      case .payload(let stage2Body, let stage2ETag, _) = try await relay.fetchChannel(
        url: created.url,
        ifNoneMatch: created.etag
      )
    else {
      Issue.record("Expected Stage 2 KEM reply")
      return
    }
    let checkCode = try initiator.acceptKemReply(kemAcceptBytes: stage2Body)

    await approver.confirmAndSeal(
      enteredCheckCode: checkCode,
      accountDID: "did:plc:alice"
    ) { _ in
      throw QRDeviceRendezvousError.encryptedChatUnavailable
    }

    if case .failed(let msg) = approver.phase {
      #expect(msg.contains("Encrypted chat"))
    } else {
      Issue.record("Expected .failed when coordinator is unavailable, got \(approver.phase)")
    }
    let deleted = await relay.deletedURLs
    #expect(deleted.contains(created.url))
    let pollAfterFail = try await relay.fetchChannel(url: created.url, ifNoneMatch: stage2ETag)
    #expect(pollAfterFail == .notFound)
  }

  @Test("QRDeviceRendezvousInitiatorController surfaces hasEncryptedChatHandoff == false for DID-only approval")
  @MainActor
  func qrRendezvousInitiatorSurfacesMissingHandoffTruthfully() async throws {
    PendingPartridgeHandoffStore.shared.clearAll()
    defer { PendingPartridgeHandoffStore.shared.clearAll() }

    let relay = InMemoryHandoffRelay()
    let initiatorController = QRDeviceRendezvousInitiatorController(
      relay: relay,
      relayBaseURL: URL(string: "https://chat.catbird.blue")!,
      pollInterval: .milliseconds(25)
    )
    await initiatorController.start()

    guard case .showingQR(let qrJSON, _) = initiatorController.phase else {
      Issue.record("Expected .showingQR, got \(initiatorController.phase)")
      return
    }
    let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)
    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: PassingBiometricGate()
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

    var checkCode: String?
    for _ in 0..<40 {
      if case .showingCheckCode(let code, _) = initiatorController.phase {
        checkCode = code
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    let resolvedCode = try #require(checkCode)
    await approver.confirmAndSealDIDOnly(enteredCheckCode: resolvedCode, accountDID: "did:plc:alice")

    for _ in 0..<40 {
      if case .readyForStandardSignIn = initiatorController.phase {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    #expect(
      initiatorController.phase
        == .readyForStandardSignIn(did: "did:plc:alice", hasEncryptedChatHandoff: false)
    )
    #expect(PendingPartridgeHandoffStore.shared.take(forDID: "did:plc:alice") == nil)
  }

  @Test("PartridgeHandoffProofApplier re-stages handoff and succeeds on retry when approved and enrolled keys match")
  @MainActor
  func partridgeHandoffProofApplierReStagesAndRecoversOnRetry() async {
    PendingPartridgeHandoffStore.shared.clearAll()
    defer { PendingPartridgeHandoffStore.shared.clearAll() }

    let did = "did:plc:alice"
    let stagedIdentity = QRDeviceRendezvousPreStagedIdentity.generate()
    let enrolledKey = stagedIdentity.deviceIdentity.signaturePublicKey
    let handoff = PartridgeAppHandoff(
      partridgeEpochRoot: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
      siblingApproveSig: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
      siblingLeafCertJson: "{\"deviceId\":\"sample-device-1\"}"
    )
    let didHash = String(repeating: "a", count: 64)

    let firstAttempt = await PartridgeHandoffProofApplier.apply(
      handoff,
      keyBinding: .init(
        approvedPublicKey: stagedIdentity.deviceIdentity.signaturePublicKey,
        enrolledPublicKey: enrolledKey
      ),
      forDID: did,
      accountDidHash: didHash
    ) { _ in
      throw QRDeviceRendezvousError.handoffBuildFailed("disk busy")
    }
    #expect(!firstAttempt)

    let reStaged = PendingPartridgeHandoffStore.shared.take(forDID: did)
    let reStagedKey = PendingPartridgeHandoffStore.shared.takeApprovedSignaturePublicKey(forDID: did)
    #expect(reStaged == handoff)
    #expect(reStagedKey == enrolledKey)

    let retryAttempt = await PartridgeHandoffProofApplier.apply(
      handoff,
      keyBinding: .init(approvedPublicKey: reStagedKey, enrolledPublicKey: enrolledKey),
      forDID: did,
      accountDidHash: didHash
    ) { _ in }
    #expect(retryAttempt)
  }

  @Test("PartridgeHandoffProofApplier requires approved signing key to match enrolled key and rejects mismatches")
  @MainActor
  func partridgeHandoffProofRequiresMatchingEnrolledSigningKey() async throws {
    PendingPartridgeHandoffStore.shared.clearAll()
    defer { PendingPartridgeHandoffStore.shared.clearAll() }

    let did = "did:plc:alice"
    let didHash = String(repeating: "a", count: 64)
    let staged = QRDeviceRendezvousPreStagedIdentity.generate(deviceId: "12345678-1234-4123-8123-123456789abc")
    let handoff = makeSampleHandoff(deviceId: staged.deviceIdentity.deviceId)
    PendingPartridgeHandoffStore.shared.store(
      handoff,
      deviceId: staged.deviceIdentity.deviceId,
      approvedSignaturePublicKey: staged.deviceIdentity.signaturePublicKey,
      forDID: did
    )
    let approvedKey = try #require(PendingPartridgeHandoffStore.shared.approvedSignaturePublicKey(forDID: did))
    #expect(approvedKey == staged.deviceIdentity.signaturePublicKey)

    let differentKey = QRDeviceRendezvousPreStagedIdentity.generate().deviceIdentity.signaturePublicKey
    #expect(differentKey != approvedKey)

    var storedProofs: [String] = []
    let mismatched = await PartridgeHandoffProofApplier.apply(
      handoff,
      keyBinding: .init(approvedPublicKey: approvedKey, enrolledPublicKey: differentKey),
      forDID: did,
      accountDidHash: didHash
    ) { storedProofs.append($0) }
    #expect(!mismatched)
    #expect(storedProofs.isEmpty)
    #expect(PendingPartridgeHandoffStore.shared.stagedDeviceID(forDID: did) == nil)

    let missingEnrolled = await PartridgeHandoffProofApplier.apply(
      handoff,
      keyBinding: .init(approvedPublicKey: approvedKey, enrolledPublicKey: nil),
      forDID: did,
      accountDidHash: didHash
    ) { storedProofs.append($0) }
    #expect(!missingEnrolled)
    #expect(storedProofs.isEmpty)

    let matched = await PartridgeHandoffProofApplier.apply(
      handoff,
      keyBinding: .init(approvedPublicKey: approvedKey, enrolledPublicKey: staged.deviceIdentity.signaturePublicKey),
      forDID: did,
      accountDidHash: didHash
    ) { storedProofs.append($0) }
    #expect(matched)
    #expect(storedProofs == [handoff.siblingLeafCertJson])
  }

  @Test("QRDeviceRendezvousInitiatorController maps post-Stage-2 notFound to cancelledOrRejected")
  @MainActor
  func qrRendezvousInitiatorMapsPostStage2DeletionToCancelledOrRejected() async throws {
    let relay = InMemoryHandoffRelay()
    let initiatorController = QRDeviceRendezvousInitiatorController(
      relay: relay,
      relayBaseURL: URL(string: "https://chat.catbird.blue")!,
      pollInterval: .milliseconds(25)
    )
    await initiatorController.start()

    guard case .showingQR(let qrJSON, _) = initiatorController.phase else {
      Issue.record("Expected .showingQR, got \(initiatorController.phase)")
      return
    }
    let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)
    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: PassingBiometricGate()
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

    for _ in 0..<40 {
      if case .showingCheckCode = initiatorController.phase {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    await approver.cancelAndDeleteChannel()

    for _ in 0..<40 {
      if initiatorController.phase == .cancelledOrRejected {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(initiatorController.phase == .cancelledOrRejected)
  }

  @Test("QRDeviceRendezvousInitiatorController maps post-Stage-2 wrong check code to .cancelledOrRejected")
  @MainActor
  func qrRendezvousInitiatorMapsPostStage2NotFoundToCancelledOrRejected() async throws {
    let relay = InMemoryRendezvousRelay()
    let initiatorController = QRDeviceRendezvousInitiatorController(
      relay: relay,
      relayBaseURL: URL(string: "https://chat.catbird.blue")!,
      pollInterval: .milliseconds(25)
    )
    await initiatorController.start()
    guard case .showingQR(let qrJSON, _) = initiatorController.phase else {
      Issue.record("Expected .showingQR, got \(initiatorController.phase)")
      return
    }
    let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)
    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil)
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

    let checkCode = try #require(await waitForCheckCode(on: initiatorController))
    let wrongCode = checkCode == "99" ? "98" : "99"
    await approver.confirmAndSeal(
      enteredCheckCode: wrongCode,
      accountDID: "did:plc:alice",
      appHandoff: makeSampleHandoff()
    )

    try await waitForPhase(on: initiatorController) { $0 == .cancelledOrRejected }
    #expect(initiatorController.phase == .cancelledOrRejected)
  }

  @Test("QRDeviceRendezvousInitiatorController keeps pre-Stage-2 .notFound mapped to .expired")
  @MainActor
  func qrRendezvousInitiatorMapsPreStage2NotFoundToExpired() async throws {
    let relay = InMemoryRendezvousRelay()
    let initiatorController = QRDeviceRendezvousInitiatorController(
      relay: relay,
      relayBaseURL: URL(string: "https://chat.catbird.blue")!,
      pollInterval: .milliseconds(25)
    )
    await initiatorController.start()
    guard case .showingQR(let qrJSON, _) = initiatorController.phase else {
      Issue.record("Expected .showingQR, got \(initiatorController.phase)")
      return
    }
    let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)
    let channelURL = try #require(URL(string: payload.r))
    await relay.deleteChannel(url: channelURL)

    try await waitForPhase(on: initiatorController) { $0 == .expired }
    #expect(initiatorController.phase == .expired)
  }
}

private actor InMemoryHandoffRelay: QrRendezvousRelayTransport {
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

private struct PassingBiometricGate: QRDeviceApprovalBiometricGate {
  func evaluateApproval(reason: String) async throws {}
}
