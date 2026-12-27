import CatbirdMLS
import CatbirdMLSCore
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
    let relay = InMemoryQRLoginRendezvousRelay()
    let setup = try await makeQRLoginStage2Channel(
      relay: relay,
      deviceLabel: "iPad Pro (iPadOS)",
      biometricError: QRDeviceRendezvousError.biometricFailed("denied"),
      includeProvisionalIdentity: true
    )

    var builderCalled = false
    await setup.approver.confirmAndSeal(
      enteredCheckCode: setup.checkCode,
      accountDID: "did:plc:alice",
      handoffBuilder: { _ in
        builderCalled = true
        return nil
      }
    )
    #expect(!builderCalled)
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
    let relay = InMemoryQRLoginRendezvousRelay()
    let setup = try await makeQRLoginStage2Channel(
      relay: relay,
      deviceLabel: "New Mac (macOS)",
      includeProvisionalIdentity: true
    )
    let wrongCode = setup.checkCode == "99" ? "98" : "99"

    var builderCalled = false
    await setup.approver.confirmAndSeal(
      enteredCheckCode: wrongCode,
      accountDID: "did:plc:alice",
      handoffBuilder: { _ in
        builderCalled = true
        return nil
      }
    )
    #expect(!builderCalled)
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
    let relay = InMemoryQRLoginRendezvousRelay()
    let setup = try await makeQRLoginStage2Channel(relay: relay, deviceLabel: "Work Mac (macOS)")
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
    let relay = InMemoryQRLoginRendezvousRelay()
    let setup = try await makeQRLoginStage2Channel(relay: relay, deviceLabel: "Swipe Dismissed iPad")
    await setup.approver.cancelAndDeleteChannel()
    let deletedAfterSwipe = await relay.deletedURLs
    #expect(deletedAfterSwipe.contains(setup.channelURL))
  }

  @Test("QRDeviceRendezvousInitiatorController stages Partridge handoff and provisional identity")
  @MainActor
  func qrRendezvousInitiatorStagesPartridgeHandoffAndDeletesChannel() async throws {
    PendingPartridgeHandoffStore.shared.clearAll()
    defer { PendingPartridgeHandoffStore.shared.clearAll() }

    let relay = InMemoryQRLoginRendezvousRelay()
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
      biometricGate: StubQRLoginBiometricGate(errorToThrow: nil)
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)
    let verifiedTarget = try #require(approver.targetDeviceIdentity)
    #expect(verifiedTarget.isValid)

    let checkCode = try #require(await waitForQRLoginCheckCode(on: initiatorController))
    let certJSON = makeSampleSiblingLeafCertJSON(deviceId: verifiedTarget.deviceId)
    let expectedHandoff = try QRDevicePartridgeHandoffBuilder.assemble(siblingLeafCertJson: certJSON)
    #expect(expectedHandoff.siblingApproveSig.count == 86)

    var receivedTarget: QRDeviceRendezvousDeviceIdentity?
    await approver.confirmAndSeal(enteredCheckCode: checkCode, accountDID: "did:plc:alice") { target in
      receivedTarget = target
      return try QRDevicePartridgeHandoffBuilder.assemble(siblingLeafCertJson: certJSON)
    }
    #expect(receivedTarget == verifiedTarget)
    guard case .completed(let message) = approver.phase else {
      Issue.record("Expected .completed, got \(approver.phase)")
      return
    }
    #expect(message.localizedCaseInsensitiveContains("encrypted chat"))

    try await waitForQRLoginPhase(on: initiatorController) {
      if case .readyForStandardSignIn = $0 { return true }
      return false
    }
    #expect(initiatorController.phase == .readyForStandardSignIn(did: "did:plc:alice"))
    #expect(await relay.deletedURLs.contains(channelURL))
    let staged = try #require(PendingPartridgeHandoffStore.shared.takeEntry(forDID: "did:plc:alice"))
    #expect(staged.appHandoff == expectedHandoff)
    #expect(staged.provisionalIdentity?.deviceId == verifiedTarget.deviceId)
    #expect(staged.provisionalIdentity?.signaturePublicKeyRaw == verifiedTarget.signaturePublicKey)
  }

  private func makeSampleSiblingLeafCertJSON(deviceId: String) -> String {
    let rawSig = Data(repeating: 0x5A, count: 64)
    return
      #"{"$type":"blue.catbird.chat.defs#siblingLeafApproval","deviceId":"\#(deviceId)","signature":{"$bytes":"\#(rawSig.base64EncodedString())"}}"#
  }

  @Test("QRDeviceRendezvousApprover falls back cleanly when no active MLS coordinator exists")
  @MainActor
  func qrRendezvousApproverNilCoordinatorFallbackAdjustsCopy() async throws {
    let relay = InMemoryQRLoginRendezvousRelay()
    let setup = try await makeQRLoginStage2Channel(
      relay: relay,
      deviceLabel: "Travel iPad (iPadOS)",
      includeProvisionalIdentity: true
    )

    await setup.approver.confirmAndSeal(
      enteredCheckCode: setup.checkCode,
      accountDID: "did:plc:alice",
      handoffBuilder: { target in
        try await QRDevicePartridgeHandoffBuilder.build(using: nil, for: target)
      }
    )

    if case .completed(let message) = setup.approver.phase {
      #expect(!message.localizedCaseInsensitiveContains("encrypted chat"))
      #expect(message.localizedCaseInsensitiveContains("signing in"))
    } else {
      Issue.record("Expected .completed for nil-coordinator fallback, got \(setup.approver.phase)")
    }

    guard
      case .payload(let stage3Body, _, _) = try await relay.fetchChannel(
        url: setup.channelURL, ifNoneMatch: setup.stage2ETag)
    else {
      Issue.record("Expected Stage 3 frame for nil-coordinator fallback")
      return
    }
    let opened = try setup.initiator.finishHandoff(handoffFrameBytes: stage3Body)
    #expect(opened.did == "did:plc:alice")
    #expect(opened.appHandoff == nil)
    #expect(opened.delegatedAuthCode == nil)
  }

  @Test("QRDeviceRendezvousInitiatorController maps post-Stage-2 channel deletion to .cancelledOrRejected")
  @MainActor
  func qrRendezvousInitiatorMapsPostStage2NotFoundToCancelledOrRejected() async throws {
    let relay = InMemoryQRLoginRendezvousRelay()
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
      biometricGate: StubQRLoginBiometricGate(errorToThrow: nil)
    )
    await approver.beginResponding(rawQRJSON: qrJSON, payload: payload)

    let checkCode = try #require(await waitForQRLoginCheckCode(on: initiatorController))
    let wrongCode = checkCode == "99" ? "98" : "99"
    await approver.confirmAndSeal(enteredCheckCode: wrongCode, accountDID: "did:plc:alice")

    try await waitForQRLoginPhase(on: initiatorController) { $0 == .cancelledOrRejected }
    #expect(initiatorController.phase == .cancelledOrRejected)
  }

  @Test("QRDeviceRendezvousInitiatorController keeps pre-Stage-2 .notFound mapped to .expired")
  @MainActor
  func qrRendezvousInitiatorMapsPreStage2NotFoundToExpired() async throws {
    let relay = InMemoryQRLoginRendezvousRelay()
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

    try await waitForQRLoginPhase(on: initiatorController) { $0 == .expired }
    #expect(initiatorController.phase == .expired)
  }
}
