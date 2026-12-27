import CatbirdMLS
import CatbirdMLSCore
import CryptoKit
import Foundation
import Testing

@testable import Catbird

// MARK: - 4. Hybrid-PQ QR Rendezvous Parsing, Biometric + Check-Code Gate & Partridge Handoff

extension PartridgeAlertsAndQRLoginTests {
  @Test("QRDeviceRendezvousConfig generates unique 32-byte unpadded base64url binding nonces")
  func qrBindingNonceFormatAndRandomness() throws {
    let nonceA = QRDeviceRendezvousConfig.generateBindingNonceBase64URL()
    let nonceB = QRDeviceRendezvousConfig.generateBindingNonceBase64URL()
    #expect(nonceA.count == 43)
    #expect(!nonceA.contains("="))
    #expect(!nonceA.contains("+"))
    #expect(!nonceA.contains("/"))
    #expect(nonceA != nonceB)

    let padded =
      nonceA
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/") + "="
    let decoded = try #require(Data(base64Encoded: padded))
    #expect(decoded.count == 32)
  }

  @Test(
    "ScannedPairingQR parses canonical catbird-pair://v1, legacy session/code params, and hybrid-PQ rendezvous JSON")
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

    let bindingNonce = QRDeviceRendezvousConfig.generateBindingNonceBase64URL()
    let initiator = try QrRendezvousInitiatorHandle.start(
      jktNew: bindingNonce,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "MacBook Pro (macOS)"
    )
    let qrJSON = try initiator.qrPayloadJson(channelUrl: "https://chat.catbird.blue/rendezvous/\(hex)")
    if case .p2Rendezvous(let payload, _)? = ScannedPairingQR.parse(qrJSON) {
      #expect(payload.v == 1)
      #expect(payload.r == "https://chat.catbird.blue/rendezvous/\(hex)")
    } else {
      Issue.record("Expected hybrid-PQ rendezvous JSON to parse")
    }
  }

  @Test("QRDeviceRendezvousApprover blocks sealing Stage 3 when biometric approval fails")
  @MainActor
  func qrRendezvousApproverBiometricFailureBlocksSealing() async throws {
    let relay = InMemoryRendezvousRelay()
    let setup = try await makeStage2Channel(
      relay: relay,
      deviceLabel: "iPad Pro (iPadOS)",
      biometricError: QRDeviceRendezvousError.biometricFailed("denied")
    )

    await setup.approver.confirmAndSeal(enteredCheckCode: setup.checkCode, accountDID: "did:plc:alice")
    if case .failed(let msg) = setup.approver.phase {
      #expect(msg.contains("denied"))
    } else {
      Issue.record("Expected .failed on biometric rejection, got \(setup.approver.phase)")
    }

    let pollAfterBioFail = try await relay.fetchChannel(url: setup.channelURL, ifNoneMatch: setup.stage2ETag)
    if case .notModified = pollAfterBioFail {
      // expected
    } else {
      Issue.record("Expected Stage 3 to remain unwritten after biometric failure")
    }
  }

  @Test("QRDeviceRendezvousApprover aborts and deletes relay channel on check-code mismatch")
  @MainActor
  func qrRendezvousApproverCheckCodeMismatchDeletesChannel() async throws {
    let relay = InMemoryRendezvousRelay()
    let setup = try await makeStage2Channel(relay: relay, deviceLabel: "New Mac (macOS)")
    let wrongCode = setup.checkCode == "99" ? "98" : "99"

    await setup.approver.confirmAndSeal(enteredCheckCode: wrongCode, accountDID: "did:plc:alice")
    if case .failed(let msg) = setup.approver.phase {
      #expect(msg.contains("check code"))
    } else {
      Issue.record("Expected .failed on check code mismatch")
    }
    let deleted = await relay.deletedURLs
    #expect(deleted.contains(setup.channelURL))
  }

  @Test(
    "QRDeviceRendezvousApprover seals Partridge handoff without AS delegation and preserves Stage 3 on dismiss")
  @MainActor
  func qrRendezvousApproverSealsPartridgeHandoffWithoutDelegation() async throws {
    let relay = InMemoryRendezvousRelay()
    let setup = try await makeStage2Channel(relay: relay, deviceLabel: "Work Mac (macOS)")
    let sampleHandoff = PartridgeAppHandoff(
      partridgeEpochRoot: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
      siblingApproveSig: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
      siblingLeafCertJson: "{\"deviceId\":\"work-mac-1\"}"
    )

    await setup.approver.confirmAndSeal(
      enteredCheckCode: setup.checkCode,
      accountDID: "did:plc:alice",
      appHandoff: sampleHandoff
    )
    if case .completed = setup.approver.phase {
      // expected
    } else {
      Issue.record("Expected .completed, got \(setup.approver.phase)")
    }

    guard
      case .payload(let stage3Body, _, _) = try await relay.fetchChannel(
        url: setup.channelURL, ifNoneMatch: setup.stage2ETag)
    else {
      Issue.record("Expected Stage 3 frame for handoff case")
      return
    }
    let opened = try setup.initiator.finishHandoff(handoffFrameBytes: stage3Body)
    #expect(opened.did == "did:plc:alice")
    #expect(opened.delegatedAuthCode == nil)
    #expect(opened.issuer == nil)
    #expect(opened.tokenEndpoint == nil)
    #expect(opened.appHandoff == sampleHandoff)

    // After .completed, cancelAndDeleteChannel() (e.g. sheet .onDisappear) must NOT delete Stage 3.
    await setup.approver.cancelAndDeleteChannel()
    let deletedAfterCompleted = await relay.deletedURLs
    #expect(!deletedAfterCompleted.contains(setup.channelURL))
  }

  @Test("QRDeviceRendezvousApprover immediately deletes relay channel when dismissed before approval")
  @MainActor
  func qrRendezvousApproverDismissBeforeApprovalDeletesChannel() async throws {
    let relay = InMemoryRendezvousRelay()
    let setup = try await makeStage2Channel(relay: relay, deviceLabel: "Swipe Dismissed iPad")
    await setup.approver.cancelAndDeleteChannel()
    let deletedAfterSwipe = await relay.deletedURLs
    #expect(deletedAfterSwipe.contains(setup.channelURL))
  }

  @Test("QRDeviceRendezvousInitiatorController stages Partridge handoff and routes cleanly to standard OAuth")
  @MainActor
  func qrRendezvousInitiatorStagesPartridgeHandoffAndDeletesChannel() async throws {
    PendingPartridgeHandoffStore.shared.clearAll()
    defer { PendingPartridgeHandoffStore.shared.clearAll() }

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

    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil)
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

    let checkCode = try #require(await waitForCheckCode(on: initiatorController))
    #expect(checkCode.count == 2)

    let expectedHandoff = PartridgeAppHandoff(
      partridgeEpochRoot: "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC",
      siblingApproveSig: "DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD",
      siblingLeafCertJson: "{\"deviceId\":\"initiator-dev-9\"}"
    )
    await approver.confirmAndSeal(
      enteredCheckCode: checkCode,
      accountDID: "did:plc:alice",
      appHandoff: expectedHandoff
    )
    try await waitForReadyForStandardSignIn(on: initiatorController)

    #expect(initiatorController.phase == .readyForStandardSignIn(did: "did:plc:alice"))
    let deleted = await relay.deletedURLs
    #expect(deleted.contains(channelURL))
    #expect(PendingPartridgeHandoffStore.shared.take(forDID: "did:plc:alice") == expectedHandoff)
  }

  @Test("QRDeviceRendezvousInitiatorController rejects cross-origin or invalid-path channel URLs without polling")
  @MainActor
  func qrRendezvousInitiatorRejectsUntrustedRelayChannelURL() async throws {
    let untrustedURLs = [
      try #require(URL(string: "https://evil.example/rendezvous/0123456789abcdef0123456789abcdef")),
      try #require(URL(string: "https://chat.catbird.blue/other/0123456789abcdef0123456789abcdef"))
    ]

    for badURL in untrustedURLs {
      let relay = InMemoryRendezvousRelay(overrideCreatedChannelURL: badURL)
      let controller = QRDeviceRendezvousInitiatorController(
        relay: relay,
        relayBaseURL: URL(string: "https://chat.catbird.blue")!,
        pollInterval: .milliseconds(20)
      )
      await controller.start()

      if case .failed = controller.phase {
        // expected
      } else {
        Issue.record("Expected .failed for untrusted channel URL \(badURL), got \(controller.phase)")
      }
      let fetched = await relay.fetchedURLs
      let deleted = await relay.deletedURLs
      #expect(fetched.isEmpty)
      #expect(deleted.isEmpty)
    }
  }

  @Test("QRDeviceRendezvousApprover rejects untrusted scanned QR origins and bad paths before any HTTP call")
  @MainActor
  func qrRendezvousApproverRejectsUntrustedScannedQROriginsBeforeNetwork() async throws {
    let relay = InMemoryRendezvousRelay()
    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: StubBiometricGate(errorToThrow: nil),
      allowedRelayOrigins: [URL(string: "https://chat.catbird.blue")!]
    )

    let bindingNonce = QRDeviceRendezvousConfig.generateBindingNonceBase64URL()
    let initiator = try QrRendezvousInitiatorHandle.start(
      jktNew: bindingNonce,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: "Untrusted Test Device"
    )
    let badChannelURLs = [
      "https://attacker.example/rendezvous/0123456789abcdef0123456789abcdef",
      "https://chat.catbird.blue:8443/rendezvous/0123456789abcdef0123456789abcdef",
      "https://chat.catbird.blue/api/0123456789abcdef0123456789abcdef",
      "https://chat.catbird.blue/rendezvous/0123456789abcdef/extra",
      "https://chat.catbird.blue/rendezvous/0123456789abcdef?track=1"
    ]

    for badURL in badChannelURLs {
      let qrJSON = try initiator.qrPayloadJson(channelUrl: badURL)
      let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)
      await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

      #expect(approver.phase == .failed(QRDeviceRendezvousError.invalidChannelURL.userMessage))
    }

    let fetched = await relay.fetchedURLs
    let put = await relay.putURLs
    #expect(fetched.isEmpty)
    #expect(put.isEmpty)
  }

  @Test("QRDeviceRendezvousApprover verifies v2 device identity and fails closed when CBRV2 envelope is stripped")
  @MainActor
  func qrRendezvousApproverV2VerificationAndStrippedDowngradeGuard() async throws {
    let pubKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
    let identity = MLSQrRendezvousDeviceIdentity(
      deviceId: "12345678-1234-4123-8123-123456789abc",
      signaturePublicKey: pubKey,
      authGeneration: 1
    )
    let trustedRelayURL = URL(string: "https://chat.catbird.blue")!

    // 1. Intact v2 offer succeeds and exposes verifiedDeviceIdentity.
    let validRelay = InMemoryRendezvousRelay()
    let initiatorController = QRDeviceRendezvousInitiatorController(
      relay: validRelay,
      relayBaseURL: trustedRelayURL,
      pollInterval: .milliseconds(25),
      preStagedDeviceIdentity: identity
    )
    await initiatorController.start()

    guard case .showingQR(let qrJSON, _) = initiatorController.phase else {
      await initiatorController.cancel()
      Issue.record("Expected .showingQR for v2 initiator, got \(initiatorController.phase)")
      return
    }
    let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)

    let strictApprover = QRDeviceRendezvousApprover(
      relay: validRelay,
      biometricGate: StubBiometricGate(errorToThrow: nil),
      allowedRelayOrigins: [trustedRelayURL],
      requireV2Offer: true
    )
    await strictApprover.beginResponding(rawQRJSON: qrJSON, payload: payload)
    await initiatorController.cancel()
    if case .awaitingConfirmation = strictApprover.phase {
      #expect(strictApprover.verifiedDeviceIdentity == identity)
    } else {
      Issue.record("Expected .awaitingConfirmation for valid v2 offer, got \(strictApprover.phase)")
    }

    // 2. Relay strips CBRV2\0 wrapper: strict v2 approver fails closed, never calls putChannel, and deletes channel.
    let strippingRelay = InMemoryRendezvousRelay(stripV2EnvelopeOnFetch: true)
    let strippedInitiator = QRDeviceRendezvousInitiatorController(
      relay: strippingRelay,
      relayBaseURL: trustedRelayURL,
      pollInterval: .milliseconds(25),
      preStagedDeviceIdentity: identity
    )
    await strippedInitiator.start()

    guard case .showingQR(let strippedQRJSON, _) = strippedInitiator.phase else {
      await strippedInitiator.cancel()
      Issue.record("Expected .showingQR for stripping test, got \(strippedInitiator.phase)")
      return
    }
    let strippedPayload = try MLSClientCoordinator.parseQrRendezvousPayload(strippedQRJSON)
    let strippedChannelURL = try #require(URL(string: strippedPayload.r))

    let downgradeApprover = QRDeviceRendezvousApprover(
      relay: strippingRelay,
      biometricGate: StubBiometricGate(errorToThrow: nil),
      allowedRelayOrigins: [trustedRelayURL],
      requireV2Offer: true
    )
    await downgradeApprover.beginResponding(rawQRJSON: strippedQRJSON, payload: strippedPayload)
    await strippedInitiator.cancel()

    #expect(downgradeApprover.phase == .failed(QRDeviceRendezvousError.invalidOfferPayload.userMessage))
    #expect(downgradeApprover.verifiedDeviceIdentity == nil)
    let putCalls = await strippingRelay.putURLs
    let deletedCalls = await strippingRelay.deletedURLs
    #expect(putCalls.isEmpty)
    #expect(deletedCalls.contains(strippedChannelURL))
  }
}

// MARK: - QR Rendezvous Test Helpers & Doubles

private struct Stage2Setup {
  let initiator: QrRendezvousInitiatorHandle
  let approver: QRDeviceRendezvousApprover
  let channelURL: URL
  let stage2ETag: String?
  let checkCode: String
}

@MainActor
private func makeStage2Channel(
  relay: InMemoryRendezvousRelay,
  deviceLabel: String,
  biometricError: Error? = nil
) async throws -> Stage2Setup {
  let relayBase = URL(string: "https://chat.catbird.blue")!
  let initiator = try QrRendezvousInitiatorHandle.start(
    jktNew: QRDeviceRendezvousConfig.generateBindingNonceBase64URL(),
    clientId: CatbirdOAuthScopes.clientID,
    deviceLabel: deviceLabel
  )
  let created = try await relay.createChannel(relayBaseURL: relayBase, offerBytes: try initiator.offerBytes())
  let qrJSON = try initiator.qrPayloadJson(channelUrl: created.url.absoluteString)
  let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)

  let approver = QRDeviceRendezvousApprover(
    relay: relay,
    biometricGate: StubBiometricGate(errorToThrow: biometricError)
  )
  await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)
  #expect(approver.phase == .awaitingConfirmation(deviceLabel: deviceLabel))

  guard
    case .payload(let stage2Body, let stage2ETag, _) = try await relay.fetchChannel(
      url: created.url, ifNoneMatch: created.etag)
  else {
    throw QRDeviceRendezvousError.expired
  }
  let checkCode = try initiator.acceptKemReply(kemAcceptBytes: stage2Body)
  return Stage2Setup(
    initiator: initiator,
    approver: approver,
    channelURL: created.url,
    stage2ETag: stage2ETag,
    checkCode: checkCode
  )
}

@MainActor
private func waitForCheckCode(on controller: QRDeviceRendezvousInitiatorController) async throws -> String? {
  for _ in 0..<40 {
    if case .showingCheckCode(let code, _) = controller.phase {
      return code
    }
    try await Task.sleep(for: .milliseconds(25))
  }
  return nil
}

@MainActor
private func waitForReadyForStandardSignIn(on controller: QRDeviceRendezvousInitiatorController) async throws {
  for _ in 0..<40 {
    if case .readyForStandardSignIn = controller.phase {
      return
    }
    try await Task.sleep(for: .milliseconds(25))
  }
}

private actor InMemoryRendezvousRelay: QrRendezvousRelayTransport {
  private var frames: [URL: (etag: String, body: Data)] = [:]
  private let overrideCreatedChannelURL: URL?
  private let stripV2EnvelopeOnFetch: Bool
  private(set) var fetchedURLs: [URL] = []
  private(set) var putURLs: [URL] = []
  private(set) var deletedURLs: [URL] = []

  init(
    overrideCreatedChannelURL: URL? = nil,
    stripV2EnvelopeOnFetch: Bool = false
  ) {
    self.overrideCreatedChannelURL = overrideCreatedChannelURL
    self.stripV2EnvelopeOnFetch = stripV2EnvelopeOnFetch
  }

  func createChannel(
    relayBaseURL: URL,
    offerBytes: Data
  ) async throws -> MLSQrRendezvousClient.CreatedChannel {
    let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let url = overrideCreatedChannelURL ?? relayBaseURL.appendingPathComponent("rendezvous/\(id)")
    frames[url] = (etag: "\"1\"", body: offerBytes)
    return MLSQrRendezvousClient.CreatedChannel(id: id, url: url, expiresIn: 180, etag: "\"1\"")
  }

  func fetchChannel(
    url channelURL: URL,
    ifNoneMatch: String?
  ) async throws -> MLSQrRendezvousClient.FetchOutcome {
    fetchedURLs.append(channelURL)
    guard let entry = frames[channelURL] else {
      return .notFound
    }
    if let ifNoneMatch, ifNoneMatch == entry.etag {
      return .notModified(etag: entry.etag, expiresIn: 180)
    }
    var body = entry.body
    if stripV2EnvelopeOnFetch, let decoded = try? MLSQrRendezvousOfferPayload.decode(body), decoded.version >= 2 {
      body = decoded.offerBytes
    }
    return .payload(data: body, etag: entry.etag, expiresIn: 180)
  }

  func putChannel(
    url channelURL: URL,
    payload: Data,
    ifMatch: String?
  ) async throws -> MLSQrRendezvousClient.PutOutcome {
    putURLs.append(channelURL)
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
