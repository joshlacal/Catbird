import CatbirdMLSCore
import Foundation
import OSLog

// MARK: - New Device Initiator (`QrRendezvousInitiatorHandle`)

/// Drives the New Device side of hybrid-PQ QR Partridge handoff:
/// 1. Generates a fresh 32-byte random base64url binding nonce (`jkt_new`).
/// 2. Posts Stage 1 hybrid-PQ offer (`ML-KEM-768 + X25519`) to the stateless relay and emits
///    the compact QR payload JSON (`{"v":1,"r":"...","k":"..."}`).
/// 3. Polls with `If-None-Match` until Stage 2 (`kem_accept`), derives and displays the
///    **2-digit check code**, then polls until Stage 3 (`handoff_bundle`), decrypts the
///    `RendezvousHandoffBundle`, stages any `PartridgeAppHandoff`, and cleans up the channel with `DELETE`.
@MainActor
@Observable
final class QRDeviceRendezvousInitiatorController {
  enum Phase: Equatable {
    case idle
    case creatingChannel
    case showingQR(qrJSON: String, expiresAt: Date)
    case showingCheckCode(checkCode: String, expiresAt: Date)
    case completingHandoff
    case readyForStandardSignIn(did: String)
    case cancelledOrRejected
    case expired
    case failed(String)
  }

  private struct PollSession {
    let generation: UInt64
    let channelURL: URL
    let expiresAt: Date
    let initiator: QrRendezvousInitiatorHandle
    var lastETag: String
    var acceptedKemReply: Bool = false
  }

  private(set) var phase: Phase = .idle

  private let relay: any QrRendezvousRelayTransport
  private let relayBaseURL: URL
  private let pollInterval: Duration
  private let preStagedDeviceIdentity: MLSQrRendezvousDeviceIdentity?
  private let logger = Logger(subsystem: "blue.catbird", category: "QRDeviceRendezvousInitiator")

  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var activeChannelURL: URL?
  @ObservationIgnored private var activeInitiator: QrRendezvousInitiatorHandle?
  @ObservationIgnored private var sessionGeneration: UInt64 = 0

  init(
    relay: (any QrRendezvousRelayTransport)? = nil,
    relayBaseURL: URL = QRDeviceRendezvousConfig.relayBaseURL(),
    pollInterval: Duration = .milliseconds(1500),
    preStagedDeviceIdentity: MLSQrRendezvousDeviceIdentity? = nil
  ) {
    self.relay = relay ?? MLSQrRendezvousClient(allowedRelayOrigins: [relayBaseURL])
    self.relayBaseURL = relayBaseURL
    self.pollInterval = pollInterval
    self.preStagedDeviceIdentity = preStagedDeviceIdentity
  }

  func start() async {
    await cancel()
    sessionGeneration &+= 1
    let generation = sessionGeneration
    phase = .creatingChannel

    do {
      let (initiator, offerBytes) = try prepareInitiatorOffer()
      let created = try await relay.createChannel(
        relayBaseURL: relayBaseURL,
        offerBytes: offerBytes
      )
      try MLSQrRendezvousClient.validateChannelURL(
        created.url,
        allowedRelayOrigins: [relayBaseURL],
        expectedChannelID: created.id
      )
      guard !Task.isCancelled, sessionGeneration == generation else {
        await relay.deleteChannel(url: created.url)
        return
      }
      let qrJSON = try initiator.qrPayloadJson(channelUrl: created.url.absoluteString)
      let expiresAt = Date().addingTimeInterval(TimeInterval(max(30, created.expiresIn)))

      activeInitiator = initiator
      activeChannelURL = created.url
      phase = .showingQR(qrJSON: qrJSON, expiresAt: expiresAt)

      let session = PollSession(
        generation: generation,
        channelURL: created.url,
        expiresAt: expiresAt,
        initiator: initiator,
        lastETag: created.etag
      )
      startPolling(session)
    } catch {
      guard sessionGeneration == generation else { return }
      logger.error("Failed to create QR rendezvous channel: \(error.localizedDescription, privacy: .public)")
      phase = .failed(
        UserFacingError.message(for: error, action: String(localized: "start QR sign-in"))
          ?? String(localized: "Couldn’t start QR sign-in. Check your connection and try again.")
      )
    }
  }

  private func prepareInitiatorOffer() throws -> (initiator: QrRendezvousInitiatorHandle, offerBytes: Data) {
    let bindingNonce = QRDeviceRendezvousConfig.generateBindingNonceBase64URL()
    let jktNew: String
    if let preStagedDeviceIdentity {
      jktNew = MLSQrRendezvousOfferPayload.boundJkt(
        bindingNonce: bindingNonce,
        deviceIdentity: preStagedDeviceIdentity
      )
    } else {
      jktNew = bindingNonce
    }
    let label = QRDeviceRendezvousConfig.currentDeviceLabel()
    let initiator = try QrRendezvousInitiatorHandle.start(
      jktNew: jktNew,
      clientId: CatbirdOAuthScopes.clientID,
      deviceLabel: label
    )
    let rawOfferBytes = try initiator.offerBytes()
    let offerBytes = try MLSQrRendezvousOfferPayload.encode(
      offerBytes: rawOfferBytes,
      deviceIdentity: preStagedDeviceIdentity,
      bindingNonce: preStagedDeviceIdentity != nil ? bindingNonce : nil
    )
    return (initiator, offerBytes)
  }

  func cancel() async {
    sessionGeneration &+= 1
    pollTask?.cancel()
    pollTask = nil
    if let channelURL = activeChannelURL {
      activeChannelURL = nil
      await relay.deleteChannel(url: channelURL)
    }
    activeInitiator = nil
    phase = .idle
  }

  private func startPolling(_ initialSession: PollSession) {
    pollTask?.cancel()
    pollTask = Task { @MainActor [weak self] in
      guard let self else { return }
      var session = initialSession
      while !Task.isCancelled && self.sessionGeneration == session.generation {
        let shouldContinue = await self.performPollIteration(&session)
        guard shouldContinue else { return }
        try? await Task.sleep(for: self.pollInterval)
      }
    }
  }

  private func performPollIteration(_ session: inout PollSession) async -> Bool {
    if Date() >= session.expiresAt {
      await relay.deleteChannel(url: session.channelURL)
      if sessionGeneration == session.generation {
        phase = .expired
      }
      return false
    }

    do {
      let result = try await relay.fetchChannel(
        url: session.channelURL,
        ifNoneMatch: session.lastETag
      )
      guard !Task.isCancelled, sessionGeneration == session.generation else { return false }
      return try await handlePollOutcome(result, session: &session)
    } catch {
      return handlePollError(
        error,
        generation: session.generation,
        acceptedKemReply: session.acceptedKemReply
      )
    }
  }

  private func handlePollOutcome(
    _ outcome: MLSQrRendezvousClient.FetchOutcome,
    session: inout PollSession
  ) async throws -> Bool {
    switch outcome {
    case .notModified:
      return true
    case .notFound:
      activeChannelURL = nil
      if session.acceptedKemReply && Date() < session.expiresAt {
        phase = .cancelledOrRejected
      } else {
        phase = .expired
      }
      return false
    case .payload(let frameBody, let frameETag, _):
      if let frameETag, frameETag == session.lastETag {
        return true
      }
      if let frameETag {
        session.lastETag = frameETag
      }
      if !session.acceptedKemReply {
        let checkCode = try session.initiator.acceptKemReply(kemAcceptBytes: frameBody)
        session.acceptedKemReply = true
        phase = .showingCheckCode(checkCode: checkCode, expiresAt: session.expiresAt)
        return true
      }
      return try await finishRendezvousHandoff(frameBody: frameBody, session: session)
    }
  }

  private func finishRendezvousHandoff(
    frameBody: Data,
    session: PollSession
  ) async throws -> Bool {
    phase = .completingHandoff
    let bundle = try session.initiator.finishHandoff(handoffFrameBytes: frameBody)
    await relay.deleteChannel(url: session.channelURL)
    activeChannelURL = nil

    if let appHandoff = bundle.appHandoff {
      PendingPartridgeHandoffStore.shared.store(appHandoff, forDID: bundle.did)
    }
    guard sessionGeneration == session.generation else { return false }
    phase = .readyForStandardSignIn(did: bundle.did)
    return false
  }

  private func handlePollError(
    _ error: Error,
    generation: UInt64,
    acceptedKemReply: Bool
  ) -> Bool {
    guard sessionGeneration == generation else { return false }
    if acceptedKemReply && phase == .completingHandoff {
      logger.error(
        "Failed completing QR rendezvous handoff: \(error.localizedDescription, privacy: .public)"
      )
      phase = .failed(
        UserFacingError.message(for: error, action: String(localized: "complete sign-in"))
          ?? String(localized: "Couldn’t finish pairing. Try again or use standard sign-in.")
      )
      return false
    }
    logger.debug("Transient QR rendezvous poll error: \(error.localizedDescription, privacy: .public)")
    return true
  }
}
