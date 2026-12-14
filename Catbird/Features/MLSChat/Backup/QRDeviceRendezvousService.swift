import CatbirdMLSCore
import Foundation
import LocalAuthentication
import OSLog
import Petrel
#if os(iOS)
import UIKit
#endif

// MARK: - Biometric / Passcode Approval Gate (`LAContext`)

/// Requires local user presence (Face ID / Touch ID / Optic ID with OS passcode fallback)
/// before an Existing Device can seal a P2 QR rendezvous handoff or mint a delegated OAuth code.
protocol QRDeviceApprovalBiometricGate: Sendable {
  func evaluateApproval(reason: String) async throws
}

enum QRDeviceRendezvousError: UserFacingLocalizedError, Equatable, Sendable {
  case biometricUnavailable(String)
  case biometricFailed(String)
  case biometricCancelled
  case invalidCheckCodeFormat
  case checkCodeMismatch
  case invalidChannelURL
  case expired
  case cancelled
  case missingSession

  var userMessage: String {
    switch self {
    case .biometricUnavailable(let detail):
      return String(
        localized: "Device authentication isn’t available on this device (\(detail)).",
        comment: "Error when LAContext cannot evaluate biometrics or device passcode"
      )
    case .biometricFailed(let detail):
      return String(
        localized: "Device authentication failed: \(detail)",
        comment: "Error when biometric or passcode verification fails before approving a new device"
      )
    case .biometricCancelled:
      return String(localized: "Approval cancelled.")
    case .invalidCheckCodeFormat:
      return String(localized: "Enter the 2-digit check code shown on your new device.")
    case .checkCodeMismatch:
      return String(
        localized: "That 2-digit check code didn’t match your new device. The pairing channel was cancelled for your safety.",
        comment: "Error when the entered 2-digit rendezvous check code does not match the hybrid PQ transcript"
      )
    case .invalidChannelURL:
      return String(localized: "That QR code doesn’t contain a valid secure rendezvous channel.")
    case .expired:
      return String(localized: "The pairing QR code expired. Generate a fresh QR code to try again.")
    case .cancelled:
      return String(localized: "Device sign-in was cancelled.")
    case .missingSession:
      return String(localized: "Sign in on this device before approving another device.")
    }
  }

  var errorDescription: String? { userMessage }
}

struct LocalAuthenticationBiometricGate: QRDeviceApprovalBiometricGate {
  func evaluateApproval(reason: String) async throws {
    let context = LAContext()
    var canEvalError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &canEvalError) else {
      throw QRDeviceRendezvousError.biometricUnavailable(
        canEvalError?.localizedDescription ?? "passcode not configured"
      )
    }

    do {
      let succeeded = try await context.evaluatePolicy(
        .deviceOwnerAuthentication,
        localizedReason: reason
      )
      guard succeeded else {
        throw QRDeviceRendezvousError.biometricFailed("not authenticated")
      }
    } catch let laError as LAError {
      switch laError.code {
      case .userCancel, .appCancel, .systemCancel:
        throw QRDeviceRendezvousError.biometricCancelled
      default:
        throw QRDeviceRendezvousError.biometricFailed(laError.localizedDescription)
      }
    } catch {
      throw QRDeviceRendezvousError.biometricFailed(error.localizedDescription)
    }
  }
}

// MARK: - Unified Scanned QR Classifier

/// Recognizes both post-login `catbird-pair://v1` OTC URIs and P2 stateless hybrid-PQ
/// rendezvous JSON payloads (`{"v":1,"r":"https://.../rendezvous/<id>","k":"..."}`).
enum ScannedPairingQR: Equatable, Sendable {
  case ownerMailboxOtc(PairingQRPayload)
  case p2Rendezvous(QrRendezvousQrPayload, rawJSON: String)

  static func parse(_ raw: String) -> ScannedPairingQR? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let otc = PairingQRPayload.parse(trimmed) {
      return .ownerMailboxOtc(otc)
    }
    if trimmed.hasPrefix("{"),
       let payload = try? MLSClientCoordinator.parseQrRendezvousPayload(trimmed)
    {
      return .p2Rendezvous(payload, rawJSON: trimmed)
    }
    return nil
  }
}

// MARK: - Relay & Device Label Configuration

enum QRDeviceRendezvousConfig {
  static let relayOverrideDefaultsKey = "catbird.qrRendezvousRelayURL"
  static let relayOverrideEnvironmentKey = "CATBIRD_QR_RENDEZVOUS_RELAY_URL"
  static let witnessOverrideDefaultsKey = "catbird.mlsWitnessEndpoint"
  static let witnessOverrideEnvironmentKey = "CATBIRD_MLS_WITNESS_ENDPOINT"

  static func relayBaseURL(
    defaults: UserDefaults = .standard,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL {
    if let raw = environment[relayOverrideEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
       let url = URL(string: raw),
       url.scheme?.lowercased() == "https",
       url.host != nil
    {
      return url
    }
    if let raw = defaults.string(forKey: relayOverrideDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
       let url = URL(string: raw),
       url.scheme?.lowercased() == "https",
       url.host != nil
    {
      return url
    }
    return URL(string: "https://chat.catbird.blue")!
  }

  static func configuredWitnessEndpoint(
    defaults: UserDefaults = .standard,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> String? {
    if let raw = environment[witnessOverrideEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !raw.isEmpty
    {
      return raw
    }
    if let raw = defaults.string(forKey: witnessOverrideDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !raw.isEmpty
    {
      return raw
    }
    return nil
  }

  /// Concise human-readable label for the New Device displayed on the Existing Device's
  /// confirmation prompt (`<= 64` printable characters for Petrel `OAuthDeviceDelegation`).
  @MainActor
  static func currentDeviceLabel() -> String {
    let raw: String
    #if os(iOS)
    let device = UIDevice.current
    let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let platform = device.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
    raw = name.isEmpty ? "Catbird (\(platform))" : "\(name) (\(platform))"
    #elseif os(macOS)
    let host = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    raw = host.isEmpty ? "Mac (macOS)" : "\(host) (macOS)"
    #else
    raw = "Catbird Device"
    #endif
    let sanitized = raw.unicodeScalars
      .filter { $0.value >= 0x20 && $0.value != 0x7F }
      .reduce(into: "") { $0.unicodeScalars.append($1) }
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if sanitized.isEmpty {
      return "Catbird Device"
    }
    return String(sanitized.prefix(64))
  }

  /// Validates that an entered check code consists strictly of 2 ASCII decimal digits (`00`...`99`).
  static func normalizedTwoDigitCheckCode(_ raw: String) -> String? {
    let digits = RecoveryCodeFormatting.asciiDigitsOnly(raw, maxLength: 2)
    return digits.count == 2 ? digits : nil
  }

  /// Constant-time UTF-8 equality check for 2-digit rendezvous check codes.
  static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8)
    let b = Array(rhs.utf8)
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for index in a.indices {
      diff |= a[index] ^ b[index]
    }
    return diff == 0
  }
}

// MARK: - In-Memory Pending Partridge Handoff Store

/// Holds a P2 QR rendezvous `PartridgeAppHandoff` in memory across the login transition until
/// `AppState.getOrOpenMLSCoordinator()` opens the account's coordinator and applies the
/// sibling leaf admission proof. Never writes secret material to disk or `UserDefaults`.
@MainActor
final class PendingPartridgeHandoffStore {
  static let shared = PendingPartridgeHandoffStore()

  private var pendingByCanonicalDID: [String: PartridgeAppHandoff] = [:]

  func store(_ handoff: PartridgeAppHandoff, forDID did: String) {
    let key = did.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !key.isEmpty else { return }
    pendingByCanonicalDID[key] = handoff
  }

  func take(forDID did: String) -> PartridgeAppHandoff? {
    let key = did.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return pendingByCanonicalDID.removeValue(forKey: key)
  }

  func clearAll() {
    pendingByCanonicalDID.removeAll()
  }
}

// MARK: - Injectable Relay & Delegation Protocols (for Deterministic Unit Testing)

protocol QrRendezvousRelayTransport: Sendable {
  func createChannel(relayBaseURL: URL, offerBytes: Data) async throws -> MLSQrRendezvousClient.CreatedChannel
  func fetchChannel(url channelURL: URL, ifNoneMatch: String?) async throws -> MLSQrRendezvousClient.FetchOutcome
  func putChannel(url channelURL: URL, payload: Data, ifMatch: String?) async throws -> MLSQrRendezvousClient.PutOutcome
  func deleteChannel(url channelURL: URL) async
}

extension MLSQrRendezvousClient: QrRendezvousRelayTransport {}

protocol DeviceDelegationAuthorizationProvider: Sendable {
  func supportsDeviceDelegation(for did: String?) async -> Bool
  func requestDeviceDelegation(
    jkt: String,
    scope: String?,
    clientId: String?,
    deviceLabel: String?,
    for did: String?
  ) async throws -> DeviceDelegationResponse
}

extension ATProtoClient: DeviceDelegationAuthorizationProvider {}

// MARK: - Existing Device Approver (`QrRendezvousResponderHandle`)

/// Drives the Existing Device side of P2 QR-assisted sign-in & linking:
/// 1. Fetches Stage 1 hybrid-PQ offer from the stateless relay (`GET`) and posts Stage 2
///    `kem_accept` (`PUT` with `If-Match`).
/// 2. Probes `.well-known/oauth-authorization-server` via Petrel (`supportsDeviceDelegation`).
/// 3. Shows the New Device's name/platform and requires BOTH **2-digit check code verification**
///    AND **OS biometric/passcode (`LAContext`)** before calling `requestDeviceDelegation` (when
///    supported) and sealing Stage 3 `handoff_bundle`.
/// 4. Immediately calls `DELETE <channelURL>` on mismatch or cancellation.
@MainActor
@Observable
final class QRDeviceRendezvousApprover {
  enum Phase: Equatable {
    case idle
    case loadingOffer
    case awaitingConfirmation(deviceLabel: String, supportsDelegation: Bool)
    case approving
    case completed(usedDelegation: Bool, message: String)
    case failed(String)
  }

  private(set) var phase: Phase = .idle
  var checkCodeInput: String = ""

  private let relay: any QrRendezvousRelayTransport
  private let biometricGate: any QRDeviceApprovalBiometricGate
  private let logger = Logger(subsystem: "blue.catbird", category: "QRDeviceRendezvousApprover")

  @ObservationIgnored private var activeResponder: QrRendezvousResponderHandle?
  @ObservationIgnored private var activeChannelURL: URL?
  @ObservationIgnored private var activeKemETag: String?
  @ObservationIgnored private var activeDeviceLabel: String = "New Catbird Device"
  @ObservationIgnored private var activeSupportsDelegation: Bool = false

  init(
    relay: any QrRendezvousRelayTransport = MLSQrRendezvousClient(),
    biometricGate: any QRDeviceApprovalBiometricGate = LocalAuthenticationBiometricGate()
  ) {
    self.relay = relay
    self.biometricGate = biometricGate
  }

  func beginResponding(
    rawQRJSON: String,
    payload: QrRendezvousQrPayload,
    delegationProvider: (any DeviceDelegationAuthorizationProvider)?,
    accountDID: String?
  ) async {
    resetState()
    guard let channelURL = URL(string: payload.r),
          channelURL.scheme?.lowercased() == "https",
          channelURL.host != nil
    else {
      phase = .failed(QRDeviceRendezvousError.invalidChannelURL.userMessage)
      return
    }

    phase = .loadingOffer
    do {
      let outcome = try await relay.fetchChannel(url: channelURL, ifNoneMatch: nil)
      guard case .payload(let offerBytes, let offerETag, _) = outcome else {
        throw QRDeviceRendezvousError.expired
      }

      let responder = try QrRendezvousResponderHandle.acceptOffer(
        qrJson: rawQRJSON,
        offerBytes: offerBytes
      )
      let kemAcceptBytes = try responder.kemAcceptBytes()
      let putOutcome = try await relay.putChannel(
        url: channelURL,
        payload: kemAcceptBytes,
        ifMatch: offerETag
      )
      let kemETag = putOutcome.etag

      let label = (try? responder.deviceLabel())?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let resolvedLabel = (label?.isEmpty == false) ? label! : String(localized: "New Catbird Device")

      let supportsDelegation: Bool
      if let delegationProvider {
        supportsDelegation = await delegationProvider.supportsDeviceDelegation(for: accountDID)
      } else {
        supportsDelegation = false
      }

      activeResponder = responder
      activeChannelURL = channelURL
      activeKemETag = kemETag
      activeDeviceLabel = resolvedLabel
      activeSupportsDelegation = supportsDelegation
      phase = .awaitingConfirmation(
        deviceLabel: resolvedLabel,
        supportsDelegation: supportsDelegation
      )
    } catch {
      logger.error("Failed to open P2 QR rendezvous channel: \(error.localizedDescription, privacy: .public)")
      phase = .failed(
        UserFacingError.message(for: error, action: String(localized: "connect to your new device"))
          ?? String(localized: "Couldn’t connect to your new device. Try scanning the QR code again.")
      )
    }
  }

  func confirmAndSeal(
    enteredCheckCode: String,
    accountDID: String,
    delegationProvider: (any DeviceDelegationAuthorizationProvider)?,
    appHandoff: PartridgeAppHandoff? = nil
  ) async {
    guard let responder = activeResponder,
          let channelURL = activeChannelURL,
          let kemETag = activeKemETag
    else {
      phase = .failed(QRDeviceRendezvousError.expired.userMessage)
      return
    }
    guard let normalizedCode = QRDeviceRendezvousConfig.normalizedTwoDigitCheckCode(enteredCheckCode) else {
      phase = .failed(QRDeviceRendezvousError.invalidCheckCodeFormat.userMessage)
      return
    }

    phase = .approving
    do {
      // 1. Require OS biometric / passcode confirmation before releasing any credentials or
      // minting a delegated authorization code.
      try await biometricGate.evaluateApproval(
        reason: String(
          localized: "Approve “\(activeDeviceLabel)” to sign in to your Catbird account",
          comment: "Biometric authentication prompt before approving a new device over QR"
        )
      )

      // 2. Verify 2-digit hybrid-PQ transcript check code in constant time BEFORE calling
      // the PDS delegation endpoint so a mismatch aborts cleanly and tears down the relay channel.
      let expectedCode = try responder.checkCode()
      guard QRDeviceRendezvousConfig.constantTimeEquals(normalizedCode, expectedCode) else {
        await relay.deleteChannel(url: channelURL)
        clearActiveHandle()
        phase = .failed(QRDeviceRendezvousError.checkCodeMismatch.userMessage)
        return
      }

      // 3. Probe/mint single-use delegated authorization code when advertised by the PDS
      // (e.g. Swan); fall back cleanly to `delegatedAuthCode = nil` on non-delegating PDSes.
      let requestedScope = CatbirdOAuthScopes.scopeString(includeSpaces: true)
      var delegationResponse: DeviceDelegationResponse?
      if activeSupportsDelegation, let delegationProvider {
        let jktNew = try responder.requestedJkt()
        do {
          delegationResponse = try await delegationProvider.requestDeviceDelegation(
            jkt: jktNew,
            scope: requestedScope,
            clientId: CatbirdOAuthScopes.clientID,
            deviceLabel: activeDeviceLabel,
            for: accountDID
          )
        } catch let delegationError as DeviceDelegationError {
          switch delegationError {
          case .unsupportedByAuthorizationServer:
            logger.info("Authorization server does not support device delegation; continuing with standard OAuth fallback handoff")
            delegationResponse = nil
          default:
            throw delegationError
          }
        } catch let configError as OAuthConfigurationError where configError == .unsupportedByAuthMode {
          logger.info("Active auth mode does not support device delegation; continuing with standard OAuth fallback handoff")
          delegationResponse = nil
        }
      }

      let bundle = RendezvousHandoffBundle(
        v: 1,
        did: accountDID,
        issuer: delegationResponse?.issuer,
        tokenEndpoint: delegationResponse?.tokenEndpoint,
        delegatedAuthCode: delegationResponse?.code,
        scope: delegationResponse?.scope ?? requestedScope,
        appHandoff: appHandoff
      )

      let handoffFrameBytes = try responder.sealConfirmedHandoff(
        enteredCheckCode: normalizedCode,
        bundle: bundle
      )
      _ = try await relay.putChannel(
        url: channelURL,
        payload: handoffFrameBytes,
        ifMatch: kemETag
      )

      clearActiveHandle()
      let usedDelegation = delegationResponse != nil
      let message = usedDelegation
        ? String(
          localized: "Approved “\(activeDeviceLabel)”. It is signing in automatically without a password.",
          comment: "Success message after approving a new device via 1-scan AS device delegation"
        )
        : String(
          localized: "Approved “\(activeDeviceLabel)”. Complete the standard sign-in prompt on your new device to finish.",
          comment: "Success message after approving a new device on a PDS without AS device delegation"
        )
      phase = .completed(usedDelegation: usedDelegation, message: message)
    } catch let rendezvousError as QRDeviceRendezvousError {
      if rendezvousError == .biometricCancelled {
        // Keep confirmation step active so user can retry biometric approval or explicitly cancel.
        phase = .awaitingConfirmation(
          deviceLabel: activeDeviceLabel,
          supportsDelegation: activeSupportsDelegation
        )
      } else {
        phase = .failed(rendezvousError.userMessage)
      }
    } catch {
      logger.error("Failed to seal P2 QR rendezvous handoff: \(error.localizedDescription, privacy: .public)")
      phase = .failed(
        UserFacingError.message(for: error, action: String(localized: "approve this device"))
          ?? String(localized: "Couldn’t approve this device. Check your connection and try again.")
      )
    }
  }

  func cancelAndDeleteChannel() async {
    if let channelURL = activeChannelURL {
      await relay.deleteChannel(url: channelURL)
    }
    resetState()
  }

  private func clearActiveHandle() {
    activeResponder = nil
    activeChannelURL = nil
    activeKemETag = nil
  }

  private func resetState() {
    clearActiveHandle()
    checkCodeInput = ""
    phase = .idle
  }
}

// MARK: - New Device Initiator (`QrRendezvousInitiatorHandle`)

/// Drives the New Device (pre-login or post-login) side of P2 QR-assisted login:
/// 1. Generates an ephemeral P-256 `DeviceDelegationDPoPKey` (`jkt_new`).
/// 2. Posts Stage 1 hybrid-PQ offer (`ML-KEM-768 + X25519`) to the stateless relay and emits
///    the compact QR payload JSON (`{"v":1,"r":"...","k":"..."}`).
/// 3. Polls with `If-None-Match` until Stage 2 (`kem_accept`), derives and displays the
///    **2-digit check code**, then polls until Stage 3 (`handoff_bundle`), decrypts the
///    `RendezvousHandoffBundle`, and cleans up the channel with `DELETE`.
@MainActor
@Observable
final class QRDeviceRendezvousInitiatorController {
  enum Phase: Equatable {
    case idle
    case creatingChannel
    case showingQR(qrJSON: String, expiresAt: Date)
    case showingCheckCode(checkCode: String, expiresAt: Date)
    case completingLogin
    case requiresStandardOAuthFallback(did: String)
    case completed(did: String)
    case expired
    case failed(String)
  }

  private(set) var phase: Phase = .idle

  private let relay: any QrRendezvousRelayTransport
  private let relayBaseURL: URL
  private let logger = Logger(subsystem: "blue.catbird", category: "QRDeviceRendezvousInitiator")

  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var activeChannelURL: URL?
  @ObservationIgnored private var activeInitiator: QrRendezvousInitiatorHandle?
  @ObservationIgnored private var activeDPoPKey: DeviceDelegationDPoPKey?
  @ObservationIgnored private var sessionGeneration: UInt64 = 0

  init(
    relay: any QrRendezvousRelayTransport = MLSQrRendezvousClient(),
    relayBaseURL: URL = QRDeviceRendezvousConfig.relayBaseURL()
  ) {
    self.relay = relay
    self.relayBaseURL = relayBaseURL
  }

  func start(
    onDelegatedBundle: @escaping @MainActor (RendezvousHandoffBundle, DeviceDelegationDPoPKey) async throws -> String
  ) async {
    await cancel()
    sessionGeneration &+= 1
    let generation = sessionGeneration
    phase = .creatingChannel

    do {
      let dpopKey = try ATProtoClient.generateDeviceDelegationDPoPKey()
      let label = QRDeviceRendezvousConfig.currentDeviceLabel()
      let initiator = try QrRendezvousInitiatorHandle.start(
        jktNew: dpopKey.jkt,
        clientId: CatbirdOAuthScopes.clientID,
        deviceLabel: label
      )
      let offerBytes = try initiator.offerBytes()
      let created = try await relay.createChannel(
        relayBaseURL: relayBaseURL,
        offerBytes: offerBytes
      )
      guard !Task.isCancelled, sessionGeneration == generation else {
        await relay.deleteChannel(url: created.url)
        return
      }
      let qrJSON = try initiator.qrPayloadJson(channelUrl: created.url.absoluteString)
      let expiresAt = Date().addingTimeInterval(TimeInterval(max(30, created.expiresIn)))

      activeDPoPKey = dpopKey
      activeInitiator = initiator
      activeChannelURL = created.url
      phase = .showingQR(qrJSON: qrJSON, expiresAt: expiresAt)

      startPolling(
        generation: generation,
        channelURL: created.url,
        initialETag: created.etag,
        expiresAt: expiresAt,
        initiator: initiator,
        dpopKey: dpopKey,
        onDelegatedBundle: onDelegatedBundle
      )
    } catch {
      guard sessionGeneration == generation else { return }
      logger.error("Failed to create P2 QR rendezvous channel: \(error.localizedDescription, privacy: .public)")
      phase = .failed(
        UserFacingError.message(for: error, action: String(localized: "start QR sign-in"))
          ?? String(localized: "Couldn’t start QR sign-in. Check your connection and try again.")
      )
    }
  }

  private func startPolling(
    generation: UInt64,
    channelURL: URL,
    initialETag: String,
    expiresAt: Date,
    initiator: QrRendezvousInitiatorHandle,
    dpopKey: DeviceDelegationDPoPKey,
    onDelegatedBundle: @escaping @MainActor (RendezvousHandoffBundle, DeviceDelegationDPoPKey) async throws -> String
  ) {
    pollTask?.cancel()
    pollTask = Task { @MainActor [weak self] in
      guard let self else { return }
      var lastETag = initialETag
      var acceptedKemReply = false

      while !Task.isCancelled && self.sessionGeneration == generation {
        if Date() >= expiresAt {
          await self.relay.deleteChannel(url: channelURL)
          if self.sessionGeneration == generation {
            self.phase = .expired
          }
          return
        }

        do {
          let result = try await self.relay.fetchChannel(
            url: channelURL,
            ifNoneMatch: lastETag
          )
          guard !Task.isCancelled, self.sessionGeneration == generation else { return }

          switch result {
          case .notModified:
            break
          case .notFound:
            self.phase = .expired
            return
          case .payload(let frameBody, let frameETag, _):
            if let frameETag, frameETag == lastETag {
              break
            }
            if let frameETag {
              lastETag = frameETag
            }
            if !acceptedKemReply {
              let checkCode = try initiator.acceptKemReply(kemAcceptBytes: frameBody)
              acceptedKemReply = true
              self.phase = .showingCheckCode(checkCode: checkCode, expiresAt: expiresAt)
            } else {
              self.phase = .completingLogin
              let bundle = try initiator.finishHandoff(handoffFrameBytes: frameBody)
              await self.relay.deleteChannel(url: channelURL)
              self.activeChannelURL = nil

              if let appHandoff = bundle.appHandoff {
                PendingPartridgeHandoffStore.shared.store(appHandoff, forDID: bundle.did)
              }

              if let code = bundle.delegatedAuthCode, !code.isEmpty,
                 let issuer = bundle.issuer, !issuer.isEmpty
              {
                let signedInDID = try await onDelegatedBundle(bundle, dpopKey)
                guard self.sessionGeneration == generation else { return }
                self.phase = .completed(did: signedInDID)
              } else {
                guard self.sessionGeneration == generation else { return }
                self.phase = .requiresStandardOAuthFallback(did: bundle.did)
              }
              return
            }
          }
        } catch {
          guard self.sessionGeneration == generation else { return }
          if acceptedKemReply && self.phase == .completingLogin {
            self.logger.error("Failed completing P2 QR login: \(error.localizedDescription, privacy: .public)")
            self.phase = .failed(
              UserFacingError.message(for: error, action: String(localized: "complete sign-in"))
                ?? String(localized: "Couldn’t finish signing in. Try again or use standard sign-in.")
            )
            return
          }
          // Transient poll failure while waiting on Stage 2/3 — keep polling until expiry.
          self.logger.debug("Transient QR rendezvous poll error: \(error.localizedDescription, privacy: .public)")
        }

        try? await Task.sleep(for: .milliseconds(1500))
      }
    }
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
    activeDPoPKey = nil
    phase = .idle
  }
}
