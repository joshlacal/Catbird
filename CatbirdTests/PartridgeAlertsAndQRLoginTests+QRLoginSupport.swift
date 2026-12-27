import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

struct QRLoginStage2Setup {
  let initiator: QrRendezvousInitiatorHandle
  let approver: QRDeviceRendezvousApprover
  let channelURL: URL
  let stage2ETag: String?
  let checkCode: String
  let provisionalIdentity: ProvisionalMLSDeviceIdentity?
}

@MainActor
func makeQRLoginStage2Channel(
  relay: InMemoryQRLoginRendezvousRelay,
  deviceLabel: String,
  biometricError: Error? = nil,
  includeProvisionalIdentity: Bool = false
) async throws -> QRLoginStage2Setup {
  let relayBase = URL(string: "https://chat.catbird.blue")!
  let provisional = includeProvisionalIdentity ? ProvisionalMLSDeviceIdentity.generate() : nil
  let bindingNonce = QRDeviceRendezvousConfig.generateBindingNonceBase64URL()
  let jktNew: String
  if let provisional {
    jktNew = QRDeviceRendezvousOfferCodec.boundJkt(
      bindingNonce: bindingNonce,
      deviceIdentity: provisional.offerDeviceIdentity
    )
  } else {
    jktNew = bindingNonce
  }
  let initiator = try QrRendezvousInitiatorHandle.start(
    jktNew: jktNew,
    clientId: CatbirdOAuthScopes.clientID,
    deviceLabel: deviceLabel
  )
  let offerBytes = try QRDeviceRendezvousOfferCodec.encode(
    offerBytes: try initiator.offerBytes(),
    deviceIdentity: provisional?.offerDeviceIdentity,
    bindingNonce: provisional == nil ? nil : bindingNonce
  )
  let created = try await relay.createChannel(relayBaseURL: relayBase, offerBytes: offerBytes)
  let qrJSON = try initiator.qrPayloadJson(channelUrl: created.url.absoluteString)
  let payload = try MLSClientCoordinator.parseQrRendezvousPayload(qrJSON)

  let approver = QRDeviceRendezvousApprover(
    relay: relay,
    biometricGate: StubQRLoginBiometricGate(errorToThrow: biometricError)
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
  return QRLoginStage2Setup(
    initiator: initiator,
    approver: approver,
    channelURL: created.url,
    stage2ETag: stage2ETag,
    checkCode: checkCode,
    provisionalIdentity: provisional
  )
}

@MainActor
func waitForQRLoginCheckCode(on controller: QRDeviceRendezvousInitiatorController) async throws -> String? {
  for _ in 0..<40 {
    if case .showingCheckCode(let code, _) = controller.phase {
      return code
    }
    try await Task.sleep(for: .milliseconds(25))
  }
  return nil
}

@MainActor
func waitForQRLoginPhase(
  on controller: QRDeviceRendezvousInitiatorController,
  matching predicate: (QRDeviceRendezvousInitiatorController.Phase) -> Bool
) async throws {
  for _ in 0..<40 {
    if predicate(controller.phase) {
      return
    }
    try await Task.sleep(for: .milliseconds(25))
  }
}

actor InMemoryQRLoginRendezvousRelay: QrRendezvousRelayTransport {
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

struct StubQRLoginBiometricGate: QRDeviceApprovalBiometricGate {
  let errorToThrow: Error?

  func evaluateApproval(reason: String) async throws {
    if let errorToThrow { throw errorToThrow }
  }
}
