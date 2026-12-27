import CatbirdMLSCore
import CryptoKit
import Foundation
import LocalAuthentication
import OSLog

#if os(iOS)
  import UIKit
#endif

// MARK: - Biometric / Passcode Approval Gate (`LAContext`)

/// Requires local user presence (Face ID / Touch ID / Optic ID with OS passcode fallback)
/// before an Existing Device can seal a hybrid-PQ QR rendezvous Partridge handoff.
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
  case encryptedChatUnavailable
  case missingTargetDeviceIdentity
  case invalidOfferIntegrity
  case handoffBuildFailed(String)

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
        localized:
          "That 2-digit check code didn’t match your new device. The pairing channel was cancelled for your safety.",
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
    case .encryptedChatUnavailable:
      return String(
        localized:
          "Encrypted chat isn’t active on this device. Open Messages to finish setting up encrypted chat before approving another device.",
        comment: "Error when an existing device lacks an active MLS coordinator during QR device approval"
      )
    case .missingTargetDeviceIdentity:
      return String(
        localized:
          "Your new device didn’t send its encrypted chat identity. Update Catbird on your new device and generate a fresh QR code.",
        comment: "Error when a scanned QR rendezvous offer omits the new device identity"
      )
    case .invalidOfferIntegrity:
      return String(
        localized:
          "The pairing offer couldn’t be verified. Generate a fresh QR code on your new device and try again.",
        comment: "Error when the Stage 1 offer device identity fails transcript integrity verification"
      )
    case .handoffBuildFailed(let detail):
      return String(
        localized: "Couldn’t prepare the encrypted chat handoff (\(detail)). Try again.",
        comment: "Error when building PartridgeAppHandoff fails during QR device approval"
      )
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
  /// confirmation prompt (`<= 64` printable characters).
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

  /// Generates a fresh 32-byte CSPRNG binding nonce encoded as unpadded base64url
  /// (43 ASCII characters) for `QrRendezvousInitiatorHandle.start(jktNew:...)`.
  static func generateBindingNonceBase64URL() -> String {
    let bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    return bytes.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// Constant-time UTF-8 equality check for 2-digit rendezvous check codes.
  static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
    let lhsBytes = Array(lhs.utf8)
    let rhsBytes = Array(rhs.utf8)
    guard lhsBytes.count == rhsBytes.count else { return false }
    var diff: UInt8 = 0
    for index in lhsBytes.indices {
      diff |= lhsBytes[index] ^ rhsBytes[index]
    }
    return diff == 0
  }
}

// MARK: - In-Memory Pre-Staged New Device Identity

/// Ephemeral in-memory device identity (`deviceId` + Ed25519 signing keypair) staged on the New
/// Device before starting QR rendezvous. Never written to `UserDefaults` or unencrypted disk.
struct QRDeviceRendezvousPreStagedIdentity: Sendable {
  let deviceIdentity: MLSQrRendezvousDeviceIdentity
  let signingKey: Curve25519.Signing.PrivateKey  // gitleaks:allow

  static func generate(
    deviceId: String = UUID().uuidString.lowercased(),
    authGeneration: Int64 = 1
  ) -> QRDeviceRendezvousPreStagedIdentity {
    let key = Curve25519.Signing.PrivateKey()
    let identity = MLSQrRendezvousDeviceIdentity(
      deviceId: deviceId,
      signaturePublicKey: key.publicKey.rawRepresentation,
      authGeneration: authGeneration
    )
    return QRDeviceRendezvousPreStagedIdentity(deviceIdentity: identity, signingKey: key)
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
  private var stagedDeviceIDByCanonicalDID: [String: String] = [:]

  func store(
    _ handoff: PartridgeAppHandoff,
    deviceId: String? = nil,
    forDID did: String
  ) {
    let key = canonicalKey(for: did)
    guard !key.isEmpty else { return }
    pendingByCanonicalDID[key] = handoff
    if let deviceId {
      let trimmedDeviceID = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmedDeviceID.isEmpty {
        stagedDeviceIDByCanonicalDID[key] = trimmedDeviceID
      }
    }
  }

  func stagedDeviceID(forDID did: String) -> String? {
    let key = canonicalKey(for: did)
    return stagedDeviceIDByCanonicalDID[key]
  }

  func take(forDID did: String) -> PartridgeAppHandoff? {
    let key = canonicalKey(for: did)
    return pendingByCanonicalDID.removeValue(forKey: key)
  }

  func clearStagedDeviceID(forDID did: String) {
    let key = canonicalKey(for: did)
    stagedDeviceIDByCanonicalDID.removeValue(forKey: key)
  }

  func clearAll() {
    pendingByCanonicalDID.removeAll()
    stagedDeviceIDByCanonicalDID.removeAll()
  }

  private func canonicalKey(for did: String) -> String {
    did.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

/// In-memory retryable notice store for post-OAuth `PartridgeAppHandoff` admission proof failures.
@MainActor
@Observable
final class PartridgeHandoffRecoveryNoticeStore {
  static let shared = PartridgeHandoffRecoveryNoticeStore()

  private var noticesByCanonicalDID: [String: String] = [:]

  func notice(forDID did: String) -> String? {
    noticesByCanonicalDID[canonicalKey(for: did)]
  }

  func recordFailure(message: String, forDID did: String) {
    let key = canonicalKey(for: did)
    guard !key.isEmpty else { return }
    noticesByCanonicalDID[key] = message
  }

  func clear(forDID did: String) {
    noticesByCanonicalDID.removeValue(forKey: canonicalKey(for: did))
  }

  func clearAll() {
    noticesByCanonicalDID.removeAll()
  }

  private func canonicalKey(for did: String) -> String {
    did.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

// MARK: - Injectable Relay Protocol (for Deterministic Unit Testing)

protocol QrRendezvousRelayTransport: Sendable {
  func createChannel(relayBaseURL: URL, offerBytes: Data) async throws -> MLSQrRendezvousClient.CreatedChannel
  func fetchChannel(url channelURL: URL, ifNoneMatch: String?) async throws -> MLSQrRendezvousClient.FetchOutcome
  func putChannel(url channelURL: URL, payload: Data, ifMatch: String?) async throws -> MLSQrRendezvousClient.PutOutcome
  func deleteChannel(url channelURL: URL) async
}

extension MLSQrRendezvousClient: QrRendezvousRelayTransport {}
