import CatbirdMLSCore
import Foundation
import OSLog

// MARK: - Existing Device Approver (`QrRendezvousResponderHandle`)

/// Drives the Existing Device side of hybrid-PQ QR Partridge handoff:
/// 1. Fetches Stage 1 hybrid-PQ offer from the stateless relay (`GET`) and posts Stage 2
///    `kem_accept` (`PUT` with `If-Match`).
/// 2. Shows the New Device's name/platform and requires BOTH **2-digit check code verification**
///    AND **OS biometric/passcode (`LAContext`)** before sealing Stage 3 `handoff_bundle`
///    (always with `delegatedAuthCode: nil`).
/// 3. Immediately calls `DELETE <channelURL>` on mismatch or cancellation.
@MainActor
@Observable
final class QRDeviceRendezvousApprover {
  enum Phase: Equatable {
    case idle
    case loadingOffer
    case awaitingConfirmation(deviceLabel: String)
    case approving
    case completed(message: String)
    case failed(String)
  }

  private struct ActiveChannel {
    let responder: QrRendezvousResponderHandle
    let channelURL: URL
    let kemETag: String
  }

  private(set) var phase: Phase = .idle
  var checkCodeInput: String = ""

  private let relay: any QrRendezvousRelayTransport
  private let biometricGate: any QRDeviceApprovalBiometricGate
  private let allowedRelayOrigins: [URL]?
  private let requireV2Offer: Bool
  private let logger = Logger(subsystem: "blue.catbird", category: "QRDeviceRendezvousApprover")

  @ObservationIgnored private var activeResponder: QrRendezvousResponderHandle?
  @ObservationIgnored private var activeChannelURL: URL?
  @ObservationIgnored private var activeKemETag: String?
  @ObservationIgnored private var activeDeviceLabel: String = "New Catbird Device"
  @ObservationIgnored private var activeDeviceIdentity: MLSQrRendezvousDeviceIdentity?

  // periphery:ignore - Inspected by QR rendezvous unit tests
  var targetDeviceIdentity: MLSQrRendezvousDeviceIdentity? {
    activeDeviceIdentity
  }

  init(
    relay: (any QrRendezvousRelayTransport)? = nil,
    biometricGate: any QRDeviceApprovalBiometricGate = LocalAuthenticationBiometricGate(),
    allowedRelayOrigins: [URL]? = nil,
    requireV2Offer: Bool = false
  ) {
    let defaultOrigins = allowedRelayOrigins ?? [QRDeviceRendezvousConfig.relayBaseURL()]
    self.relay = relay ?? MLSQrRendezvousClient(allowedRelayOrigins: defaultOrigins)
    self.biometricGate = biometricGate
    self.allowedRelayOrigins = allowedRelayOrigins
    self.requireV2Offer = requireV2Offer
  }

  func beginResponding(
    rawQRJSON: String,
    payload: QrRendezvousQrPayload
  ) async {
    resetState()
    let trustedOrigins = allowedRelayOrigins ?? [QRDeviceRendezvousConfig.relayBaseURL()]
    guard let channelURL = URL(string: payload.r),
      (try? MLSQrRendezvousClient.validateChannelURL(
        channelURL,
        allowedRelayOrigins: trustedOrigins
      )) != nil
    else {
      phase = .failed(QRDeviceRendezvousError.invalidChannelURL.userMessage)
      return
    }

    phase = .loadingOffer
    do {
      try await openVerifiedChannel(rawQRJSON: rawQRJSON, channelURL: channelURL)
    } catch let rendezvousError as QRDeviceRendezvousError {
      phase = .failed(rendezvousError.userMessage)
    } catch {
      logger.error("Failed to open QR rendezvous channel: \(error.localizedDescription, privacy: .public)")
      phase = .failed(
        UserFacingError.message(for: error, action: String(localized: "connect to your new device"))
          ?? String(localized: "Couldn’t connect to your new device. Try scanning the QR code again.")
      )
    }
  }

  private func openVerifiedChannel(
    rawQRJSON: String,
    channelURL: URL
  ) async throws {
    let outcome = try await relay.fetchChannel(url: channelURL, ifNoneMatch: nil)
    guard case .payload(let rawOfferBytes, let offerETag, _) = outcome else {
      throw QRDeviceRendezvousError.expired
    }

    let decodedOffer = try await decodeStage1Offer(rawOfferBytes, channelURL: channelURL)
    let responder = try QrRendezvousResponderHandle.acceptOffer(
      qrJson: rawQRJSON,
      offerBytes: decodedOffer.offerBytes
    )
    let verifiedIdentity = try await verifyStage1OfferIntegrity(
      decodedOffer: decodedOffer,
      responder: responder,
      channelURL: channelURL
    )

    let kemAcceptBytes = try responder.kemAcceptBytes()
    let putOutcome = try await relay.putChannel(
      url: channelURL,
      payload: kemAcceptBytes,
      ifMatch: offerETag
    )

    let label = (try? responder.deviceLabel())?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedLabel = (label?.isEmpty == false) ? label! : String(localized: "New Catbird Device")

    activeResponder = responder
    activeChannelURL = channelURL
    activeKemETag = putOutcome.etag
    activeDeviceLabel = resolvedLabel
    activeDeviceIdentity = verifiedIdentity
    phase = .awaitingConfirmation(deviceLabel: resolvedLabel)
  }

  private func verifyStage1OfferIntegrity(
    decodedOffer: MLSQrRendezvousOfferPayload.DecodedOffer,
    responder: QrRendezvousResponderHandle,
    channelURL: URL
  ) async throws -> MLSQrRendezvousDeviceIdentity? {
    let minimumVersion = requireV2Offer ? MLSQrRendezvousOfferPayload.currentVersion : 1
    do {
      return try MLSQrRendezvousOfferPayload.verifyIntegrity(
        decoded: decodedOffer,
        requestedJkt: try responder.requestedJkt(),
        minimumVersion: minimumVersion
      )
    } catch {
      await relay.deleteChannel(url: channelURL)
      throw QRDeviceRendezvousError.invalidOfferIntegrity
    }
  }

  // periphery:ignore - Used by QR rendezvous unit tests and future pre-staged key handoff
  /// Verifies OS biometrics and the 2-digit check code, then invokes `handoffBuilder` to sign a
  /// `PartridgeAppHandoff` and seals Stage 3. Fails closed if `handoffBuilder` throws.
  func confirmAndSeal(
    enteredCheckCode: String,
    accountDID: String,
    handoffBuilder: @MainActor (MLSQrRendezvousDeviceIdentity?) async throws -> PartridgeAppHandoff
  ) async {
    guard let channel = validatedActiveChannel(enteredCheckCode: enteredCheckCode) else { return }
    let normalizedCode = channel.normalizedCode
    let targetIdentity = activeDeviceIdentity

    phase = .approving
    do {
      try await evaluateBiometricsAndCheckCode(channel: channel.active, normalizedCode: normalizedCode)
      let appHandoff = try await buildHandoffOrFailClosed(
        channelURL: channel.active.channelURL,
        targetIdentity: targetIdentity,
        handoffBuilder: handoffBuilder
      )
      try await publishSealedHandoff(
        channel: channel.active,
        normalizedCode: normalizedCode,
        accountDID: accountDID,
        appHandoff: appHandoff
      )
    } catch {
      handleApprovalFailure(error)
    }
  }

  // periphery:ignore - Used by QR rendezvous unit tests
  /// Verifies OS biometrics and the 2-digit check code, then seals Stage 3 with a pre-built
  /// non-nil `PartridgeAppHandoff`.
  func confirmAndSeal(
    enteredCheckCode: String,
    accountDID: String,
    appHandoff: PartridgeAppHandoff
  ) async {
    await confirmAndSeal(
      enteredCheckCode: enteredCheckCode,
      accountDID: accountDID
    ) { _ in
      appHandoff
    }
  }

  /// Explicit DID-only sign-in approval without an encrypted chat handoff.
  func confirmAndSealDIDOnly(
    enteredCheckCode: String,
    accountDID: String
  ) async {
    guard let channel = validatedActiveChannel(enteredCheckCode: enteredCheckCode) else { return }
    phase = .approving
    do {
      try await evaluateBiometricsAndCheckCode(channel: channel.active, normalizedCode: channel.normalizedCode)
      try await publishSealedHandoff(
        channel: channel.active,
        normalizedCode: channel.normalizedCode,
        accountDID: accountDID,
        appHandoff: nil
      )
    } catch {
      handleApprovalFailure(error)
    }
  }

  func cancelAndDeleteChannel() async {
    if let channelURL = activeChannelURL {
      await relay.deleteChannel(url: channelURL)
    }
    resetState()
  }
}

extension QRDeviceRendezvousApprover {
  private func decodeStage1Offer(
    _ rawBytes: Data,
    channelURL: URL
  ) async throws -> MLSQrRendezvousOfferPayload.DecodedOffer {
    do {
      return try MLSQrRendezvousOfferPayload.decode(rawBytes)
    } catch {
      await relay.deleteChannel(url: channelURL)
      throw QRDeviceRendezvousError.invalidOfferIntegrity
    }
  }

  private func validatedActiveChannel(
    enteredCheckCode: String
  ) -> (active: ActiveChannel, normalizedCode: String)? {
    guard let responder = activeResponder,
      let channelURL = activeChannelURL,
      let kemETag = activeKemETag
    else {
      phase = .failed(QRDeviceRendezvousError.expired.userMessage)
      return nil
    }
    guard let normalizedCode = QRDeviceRendezvousConfig.normalizedTwoDigitCheckCode(enteredCheckCode) else {
      phase = .failed(QRDeviceRendezvousError.invalidCheckCodeFormat.userMessage)
      return nil
    }
    return (
      active: ActiveChannel(responder: responder, channelURL: channelURL, kemETag: kemETag),
      normalizedCode: normalizedCode
    )
  }

  private func evaluateBiometricsAndCheckCode(
    channel: ActiveChannel,
    normalizedCode: String
  ) async throws {
    try await biometricGate.evaluateApproval(
      reason: String(
        localized: "Approve “\(activeDeviceLabel)” to link to your Catbird account",
        comment: "Biometric authentication prompt before approving a new device over QR"
      )
    )

    let expectedCode = try channel.responder.checkCode()
    guard QRDeviceRendezvousConfig.constantTimeEquals(normalizedCode, expectedCode) else {
      await relay.deleteChannel(url: channel.channelURL)
      clearActiveHandle()
      throw QRDeviceRendezvousError.checkCodeMismatch
    }
  }

  private func buildHandoffOrFailClosed(
    channelURL: URL,
    targetIdentity: MLSQrRendezvousDeviceIdentity?,
    handoffBuilder: @MainActor (MLSQrRendezvousDeviceIdentity?) async throws -> PartridgeAppHandoff
  ) async throws -> PartridgeAppHandoff {
    do {
      return try await handoffBuilder(targetIdentity)
    } catch let rendezvousError as QRDeviceRendezvousError {
      await relay.deleteChannel(url: channelURL)
      clearActiveHandle()
      throw rendezvousError
    } catch {
      await relay.deleteChannel(url: channelURL)
      clearActiveHandle()
      throw QRDeviceRendezvousError.handoffBuildFailed(error.localizedDescription)
    }
  }

  private func publishSealedHandoff(
    channel: ActiveChannel,
    normalizedCode: String,
    accountDID: String,
    appHandoff: PartridgeAppHandoff?
  ) async throws {
    let bundle = RendezvousHandoffBundle(
      v: 1,
      did: accountDID,
      issuer: nil,
      tokenEndpoint: nil,
      delegatedAuthCode: nil,
      scope: nil,
      appHandoff: appHandoff
    )
    let handoffFrameBytes = try channel.responder.sealConfirmedHandoff(
      enteredCheckCode: normalizedCode,
      bundle: bundle
    )
    _ = try await relay.putChannel(
      url: channel.channelURL,
      payload: handoffFrameBytes,
      ifMatch: channel.kemETag
    )
    clearActiveHandle()
    let message: String
    if appHandoff != nil {
      message = String(
        localized:
          "Approved “\(activeDeviceLabel)” for sign-in and encrypted chat. Continue signing in on your new device.",
        comment: "Success message after approving a new device with PartridgeAppHandoff over QR rendezvous"
      )
    } else {
      message = String(
        localized:
          "Approved “\(activeDeviceLabel)” for sign-in only (encrypted chat handoff wasn’t included).",
        comment: "Success message after approving a new device for DID-only sign-in over QR rendezvous"
      )
    }
    phase = .completed(message: message)
  }

  private func handleApprovalFailure(_ error: Error) {
    if let rendezvousError = error as? QRDeviceRendezvousError {
      if rendezvousError == .biometricCancelled {
        phase = .awaitingConfirmation(deviceLabel: activeDeviceLabel)
      } else {
        phase = .failed(rendezvousError.userMessage)
      }
      return
    }
    logger.error("Failed to seal QR rendezvous handoff: \(error.localizedDescription, privacy: .public)")
    phase = .failed(
      UserFacingError.message(for: error, action: String(localized: "approve this device"))
        ?? String(localized: "Couldn’t approve this device. Check your connection and try again.")
    )
  }

  private func clearActiveHandle() {
    activeResponder = nil
    activeChannelURL = nil
    activeKemETag = nil
    activeDeviceIdentity = nil
  }

  private func resetState() {
    clearActiveHandle()
    checkCodeInput = ""
    phase = .idle
  }
}
