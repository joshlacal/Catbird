import CatbirdMLS
import CatbirdMLSCore
import CryptoKit
import Foundation
import Testing

@testable import Catbird

// MARK: - 5. Hybrid-PQ QR Relay Origin Pinning & v2 Downgrade Guard

extension PartridgeAlertsAndQRLoginTests {
  @Test("QRDeviceRendezvousInitiatorController rejects cross-origin or invalid-path channel URLs without polling")
  @MainActor
  func qrRendezvousInitiatorRejectsUntrustedRelayChannelURL() async throws {
    let untrustedURLs = [
      try #require(URL(string: "https://evil.example/rendezvous/0123456789abcdef0123456789abcdef")),
      try #require(URL(string: "https://chat.catbird.blue/other/0123456789abcdef0123456789abcdef"))
    ]

    for badURL in untrustedURLs {
      let relay = SecurityRendezvousRelay(overrideCreatedChannelURL: badURL)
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
    let relay = SecurityRendezvousRelay()
    let approver = QRDeviceRendezvousApprover(
      relay: relay,
      biometricGate: SecurityStubBiometricGate(errorToThrow: nil),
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

  @Test("QRDeviceRendezvousApprover verifies intact v2 device identity when requireV2Offer is enabled")
  @MainActor
  func qrRendezvousApproverVerifiesV2DeviceIdentity() async throws {
    let identity = makeSampleV2DeviceIdentity()
    let trustedRelayURL = URL(string: "https://chat.catbird.blue")!
    let validRelay = SecurityRendezvousRelay()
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
      biometricGate: SecurityStubBiometricGate(errorToThrow: nil),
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
  }

  @Test("QRDeviceRendezvousApprover fails closed and deletes channel when CBRV2 envelope is stripped")
  @MainActor
  func qrRendezvousApproverRejectsStrippedV2Downgrade() async throws {
    let identity = makeSampleV2DeviceIdentity()
    let trustedRelayURL = URL(string: "https://chat.catbird.blue")!
    let strippingRelay = SecurityRendezvousRelay(stripV2EnvelopeOnFetch: true)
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
      biometricGate: SecurityStubBiometricGate(errorToThrow: nil),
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

private func makeSampleV2DeviceIdentity() -> MLSQrRendezvousDeviceIdentity {
  let pubKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
  return MLSQrRendezvousDeviceIdentity(
    deviceId: "12345678-1234-4123-8123-123456789abc",
    signaturePublicKey: pubKey,
    authGeneration: 1
  )
}

private actor SecurityRendezvousRelay: QrRendezvousRelayTransport {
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

private struct SecurityStubBiometricGate: QRDeviceApprovalBiometricGate {
  let errorToThrow: Error?

  func evaluateApproval(reason: String) async throws {
    if let errorToThrow { throw errorToThrow }
  }
}
