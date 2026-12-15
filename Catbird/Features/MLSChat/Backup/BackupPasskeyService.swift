import AuthenticationServices
import CatbirdMLSCore
import CryptoKit
import Foundation
import SwiftCBOR
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Preserved Wave 0 Passkey Policy (exact signatures kept for MLSResurrectionWave0Tests)

enum LabyrinthPasskeyPolicy {
  static let relyingParty = "passkey.catbird.blue"

  static func newUserHandle() -> Data {
    SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
  }

  /// Stable WebAuthn user handle for an account's backup passkey.
  ///
  /// Apple Passwords keeps one passkey per relying party and user handle, so creating the
  /// backup passkey again for the same account replaces the old entry instead of adding
  /// another one. Only used when the backup has no usable passkey, so a replaced entry
  /// can never be the one that still unlocks the backup.
  static func userHandle(forAccountDid accountDid: String) -> Data {
    Data(
      SHA256.hash(
        data: Data("catbird.labyrinth.passkey-user.v1:\(accountDid)".utf8)
      )
    )
  }

  /// User handle for a new backup passkey. The account-bound handle replaces stale entries
  /// when no passkey is linked; an additional passkey gets a fresh handle so it can never
  /// overwrite the passkey that is already linked.
  static func registrationUserHandle(accountDid: String, alreadyLinked: Bool) -> Data {
    alreadyLinked ? newUserHandle() : userHandle(forAccountDid: accountDid)
  }

  /// Whether the backup's recovery methods include a passkey that has not been revoked.
  static func hasUsablePasskey(_ methods: [(mechanism: String, revoked: Bool)]) -> Bool {
    methods.contains { $0.mechanism == "passkey" && !$0.revoked }
  }

  static func unreachableBackupMessage(_ reason: String) -> String {
    String(
      localized: "No passkey was created, because Catbird could not reach your backup to link it. \(reason)",
      comment: "Error when passkey registration is stopped before a passkey is created; the placeholder is the underlying reason"
    )
  }

  /// Immutable DID-bound PRF salt. Handles are mutable; DIDs are permanent.
  static func prfSalt(forAccountDid accountDid: String) -> Data {
    Data(
      SHA256.hash(
        data: Data("catbird.labyrinth.passkey-recovery.v1:\(accountDid)".utf8)
      )
    )
  }

  /// Human-readable passkey label shown in Apple Passwords (`@handle`, falling back to DID).
  static func formattedDisplayName(handle: String?, accountDid: String) -> String {
    let trimmed = handle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty else { return accountDid }
    return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
  }

  static func isBackupEligible(authenticatorData: Data, registration: Bool) -> Bool {
    // WebAuthn authenticatorData starts with rpIdHash, flags, then the four-byte sign counter.
    guard authenticatorData.count >= 37,
          authenticatorData.prefix(32).elementsEqual(SHA256.hash(data: Data(relyingParty.utf8)))
    else { return false }
    let flags = authenticatorData[authenticatorData.startIndex + 32]
    let required: UInt8 = registration ? 0x4d : 0x0d // UP, UV, BE; AT on registration
    guard flags & required == required else { return false }
    if registration {
      // Attested data includes a 16-byte AAGUID, a big-endian credential ID length,
      // the ID itself, and a CBOR public key. Reject truncated fixed headers or IDs.
      let bytes = Array(authenticatorData)
      guard bytes.count >= 55 else { return false }
      let credentialLength = Int(bytes[53]) << 8 | Int(bytes[54])
      let keyStart = 55 + credentialLength
      guard credentialLength > 0, keyStart < bytes.count,
            let key = try? CBOR.decode(Array(bytes[keyStart...])), case .map = key else { return false }
    } else if flags & 0x40 != 0 {
      return false
    }
    return true
  }

  static func isBackupEligible(attestation: Data?) -> Bool {
    guard let attestation, attestation.count <= 64 * 1024,
          let decoded = try? CBOR.decode(Array(attestation)), case .map(let map) = decoded,
          case .byteString(let bytes)? = map[.utf8String("authData")]
    else { return false }
    return isBackupEligible(authenticatorData: Data(bytes), registration: true)
  }
}

// MARK: - Plain-English Passkey Errors

enum BackupPasskeyError: UserFacingLocalizedError, Equatable, Sendable {
  case invalidCredential
  case backupIneligible
  case missingPresentationAnchor
  case providerUnsupported
  case credentialMismatch
  case unsupportedPlatform
  case unreachableBackup(String)
  case cancelled

  var errorDescription: String? {
    switch self {
    case .invalidCredential:
      return String(
        localized: "Your passkey provider returned an incomplete credential. Try again or use a Recovery Code instead.",
        comment: "Error when passkey setup returns malformed credential data"
      )
    case .backupIneligible:
      return String(
        localized: "This passkey isn’t synced across devices. Choose a synced passkey such as iCloud Keychain, or use a Recovery Code instead.",
        comment: "Error when a passkey is not backup-eligible"
      )
    case .missingPresentationAnchor:
      return String(
        localized: "Catbird can’t show the passkey prompt right now. Try again in a moment.",
        comment: "Error when no window is available to present passkey authentication"
      )
    case .providerUnsupported:
      return String(
        localized: "This password manager couldn’t complete encrypted backup setup. Try iCloud Keychain or use a Recovery Code instead.",
        comment: "Error when a passkey provider does not support encrypted backup secret derivation"
      )
    case .credentialMismatch:
      return String(
        localized: "The passkey confirmed didn’t match the one just created. Try again or use a Recovery Code instead.",
        comment: "Error when the confirmation assertion returned a different credential ID"
      )
    case .unsupportedPlatform:
      return String(
        localized: "Passkey backup protection requires iOS 18 or macOS 15.",
        comment: "Error when OS version does not support synced passkey backup keys"
      )
    case .unreachableBackup(let reason):
      return LabyrinthPasskeyPolicy.unreachableBackupMessage(reason)
    case .cancelled:
      return String(localized: "Passkey prompt was cancelled.")
    }
  }
}

// MARK: - Injectable Seams (for Unit Testing & Production)

struct BackupPasskeyRegistrationOutput: Equatable, Sendable {
  let credentialID: Data
  let rawAttestationObject: Data?
  let prfSupported: Bool
  let prfFirst: Data?
}

struct BackupPasskeyAssertionOutput: Equatable, Sendable {
  let credentialID: Data
  let rawAuthenticatorData: Data
  let prfFirst: Data?
}

@MainActor
protocol BackupPasskeyAuthDriver {
  func register(
    accountDid: String,
    displayName: String,
    userHandle: Data,
    salt: Data
  ) async throws -> BackupPasskeyRegistrationOutput

  func assert(
    accountDid: String,
    salt: Data,
    allowedCredentialIDs: [Data]?
  ) async throws -> BackupPasskeyAssertionOutput
}

protocol BackupPasskeyArchiveClient: Sendable {
  func prepareLabyrinthArchive() async throws -> LabyrinthBackupStatus?
  func listRecoveryMethods() async throws -> [LabyrinthRecoveryMethodInfo]
  func registerPasskeyPrf(credentialId: Data, prfOutput32: Data) async throws -> LabyrinthBackupStatus
  func registerPasskeyPrf(
    credentialId: Data,
    prfOutput32: Data,
    rpId: String?
  ) async throws -> LabyrinthBackupStatus
  func listPasskeyBundles(forRpId rpId: String) async throws -> [PasskeyBundleView]
  func restoreWithPasskeyPrf(credentialId: Data, prfOutput32: Data) async throws -> LabyrinthBackupStatus
}

extension BackupPasskeyArchiveClient {
  func registerPasskeyPrf(
    credentialId: Data,
    prfOutput32: Data,
    rpId: String?
  ) async throws -> LabyrinthBackupStatus {
    _ = rpId
    return try await registerPasskeyPrf(credentialId: credentialId, prfOutput32: prfOutput32)
  }

  func listPasskeyBundles(forRpId rpId: String) async throws -> [PasskeyBundleView] {
    _ = rpId
    return []
  }
}

extension MLSClientCoordinator: BackupPasskeyArchiveClient {}

// MARK: - Hardened Passkey Coordinator

/// Orchestrates orphan-free passkey setup and restoration:
/// 1. Preflights `prepareLabyrinthArchive()` and `listRecoveryMethods()` before showing Face ID.
/// 2. Labels new passkeys with `@handle` while preserving the immutable DID-based salt.
/// 3. Handles `prf.isSupported && prf.first == nil` via a constrained assertion against the
///    newly created credential ID, strictly verifying credential ID equality, backup eligibility,
///    and 32-byte secret length before calling `registerPasskeyPrf`.
@MainActor
struct BackupPasskeyCoordinator {
  enum RegistrationOutcome: Equatable, Sendable {
    case registered(LabyrinthBackupStatus)
    case confirmationRequiredExistingPasskey
    case needsRestoreFirst
  }

  let archiveClient: any BackupPasskeyArchiveClient
  let authDriver: any BackupPasskeyAuthDriver

  func registerPasskey(
    accountDid: String,
    displayName: String?,
    currentStatus: LabyrinthBackupStatus?,
    allowingAdditional: Bool = false,
    onNeedsConfirmationStep: (@MainActor () -> Void)? = nil
  ) async throws -> RegistrationOutcome {
    // 1. Preflight BEFORE showing Face ID so Spaces errors or existing remote archives never orphan a passkey.
    if currentStatus?.archiveEstablished != true {
      let prepared: LabyrinthBackupStatus?
      do {
        prepared = try await archiveClient.prepareLabyrinthArchive()
      } catch {
        throw BackupPasskeyError.unreachableBackup(error.localizedDescription)
      }
      guard prepared != nil else {
        return .needsRestoreFirst
      }
    }

    let existingMethods: [LabyrinthRecoveryMethodInfo]
    do {
      existingMethods = try await archiveClient.listRecoveryMethods()
    } catch {
      throw BackupPasskeyError.unreachableBackup(error.localizedDescription)
    }

    let alreadyLinked = LabyrinthPasskeyPolicy.hasUsablePasskey(
      existingMethods.map { ($0.mechanism, $0.revoked) }
    )
    if alreadyLinked && !allowingAdditional {
      return .confirmationRequiredExistingPasskey
    }

    // 2. Register passkey with @handle display name and immutable DID salt.
    let salt = LabyrinthPasskeyPolicy.prfSalt(forAccountDid: accountDid)
    let formattedName = LabyrinthPasskeyPolicy.formattedDisplayName(
      handle: displayName,
      accountDid: accountDid
    )
    let registration = try await authDriver.register(
      accountDid: accountDid,
      displayName: formattedName,
      userHandle: LabyrinthPasskeyPolicy.registrationUserHandle(
        accountDid: accountDid,
        alreadyLinked: alreadyLinked
      ),
      salt: salt
    )

    guard !registration.credentialID.isEmpty else {
      throw BackupPasskeyError.invalidCredential
    }
    guard LabyrinthPasskeyPolicy.isBackupEligible(attestation: registration.rawAttestationObject) else {
      throw BackupPasskeyError.backupIneligible
    }
    guard registration.prfSupported else {
      throw BackupPasskeyError.providerUnsupported
    }

    // 3. Resolve 32-byte derived secret (direct or via constrained assertion fallback).
    let secret32: Data
    if let directOutput = registration.prfFirst {
      guard directOutput.count == 32 else {
        throw BackupPasskeyError.invalidCredential
      }
      secret32 = directOutput
    } else {
      onNeedsConfirmationStep?()
      let assertion = try await authDriver.assert(
        accountDid: accountDid,
        salt: salt,
        allowedCredentialIDs: [registration.credentialID]
      )
      guard assertion.credentialID == registration.credentialID else {
        throw BackupPasskeyError.credentialMismatch
      }
      guard LabyrinthPasskeyPolicy.isBackupEligible(
        authenticatorData: assertion.rawAuthenticatorData,
        registration: false
      ) else {
        throw BackupPasskeyError.backupIneligible
      }
      guard let assertedOutput = assertion.prfFirst else {
        throw BackupPasskeyError.providerUnsupported
      }
      guard assertedOutput.count == 32 else {
        throw BackupPasskeyError.invalidCredential
      }
      secret32 = assertedOutput
    }

    // 4. Register on backup server with this app's WebAuthn RP ID (`passkey.catbird.blue`).
    let updatedStatus = try await archiveClient.registerPasskeyPrf(
      credentialId: registration.credentialID,
      prfOutput32: secret32,
      rpId: LabyrinthPasskeyPolicy.relyingParty
    )
    return .registered(updatedStatus)
  }

  func restoreWithPasskey(
    accountDid: String,
    allowedCredentialIDs: [Data]? = nil
  ) async throws -> LabyrinthBackupStatus {
    let resolvedAllowedIDs: [Data]?
    if let allowedCredentialIDs {
      resolvedAllowedIDs = allowedCredentialIDs.isEmpty ? nil : allowedCredentialIDs
    } else if let bundles = try? await archiveClient.listPasskeyBundles(
      forRpId: LabyrinthPasskeyPolicy.relyingParty
    ) {
      let matching = bundles.map(\.credentialId).filter { !$0.isEmpty }
      resolvedAllowedIDs = matching.isEmpty ? nil : matching
    } else {
      resolvedAllowedIDs = nil
    }
    let salt = LabyrinthPasskeyPolicy.prfSalt(forAccountDid: accountDid)
    let assertion = try await authDriver.assert(
      accountDid: accountDid,
      salt: salt,
      allowedCredentialIDs: resolvedAllowedIDs
    )
    guard !assertion.credentialID.isEmpty else {
      throw BackupPasskeyError.invalidCredential
    }
    guard LabyrinthPasskeyPolicy.isBackupEligible(
      authenticatorData: assertion.rawAuthenticatorData,
      registration: false
    ) else {
      throw BackupPasskeyError.backupIneligible
    }
    guard let output = assertion.prfFirst else {
      throw BackupPasskeyError.providerUnsupported
    }
    guard output.count == 32 else {
      throw BackupPasskeyError.invalidCredential
    }
    return try await archiveClient.restoreWithPasskeyPrf(
      credentialId: assertion.credentialID,
      prfOutput32: output
    )
  }
}

// MARK: - Platform Presentation Anchor & ASAuthorizationController Drivers

@MainActor
func backupPasskeyPresentationAnchor() -> ASPresentationAnchor? {
  #if os(iOS)
  for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
    if let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first {
      return window
    }
  }
  return nil
  #elseif os(macOS)
  return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first
  #endif
}

@MainActor
final class SystemBackupPasskeyAuthDriver: BackupPasskeyAuthDriver {
  private let anchor: ASPresentationAnchor

  init(anchor: ASPresentationAnchor) {
    self.anchor = anchor
  }

  func register(
    accountDid: String,
    displayName: String,
    userHandle: Data,
    salt: Data
  ) async throws -> BackupPasskeyRegistrationOutput {
    let registrar = LabyrinthPasskeyRegistrar(anchor: anchor)
    return try await registrar.register(displayName: displayName, userHandle: userHandle, salt: salt)
  }

  func assert(
    accountDid: String,
    salt: Data,
    allowedCredentialIDs: [Data]?
  ) async throws -> BackupPasskeyAssertionOutput {
    let asserter = LabyrinthPasskeyAsserter(anchor: anchor)
    return try await asserter.authenticate(salt: salt, allowedCredentialIDs: allowedCredentialIDs)
  }
}

@MainActor
final class LabyrinthPasskeyRegistrar: NSObject,
  ASAuthorizationControllerDelegate,
  ASAuthorizationControllerPresentationContextProviding
{
  private let anchor: ASPresentationAnchor
  private var continuation: CheckedContinuation<BackupPasskeyRegistrationOutput, Error>?
  private var controller: ASAuthorizationController?

  init(anchor: ASPresentationAnchor) {
    self.anchor = anchor
    super.init()
  }

  func register(
    displayName: String,
    userHandle: Data,
    salt: Data
  ) async throws -> BackupPasskeyRegistrationOutput {
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
      relyingPartyIdentifier: LabyrinthPasskeyPolicy.relyingParty
    )
    let challengeKey = SymmetricKey(size: .bits256)
    let challenge = challengeKey.withUnsafeBytes { Data($0) }
    let request = provider.createCredentialRegistrationRequest(
      challenge: challenge,
      name: displayName,
      userID: userHandle
    )
    request.userVerificationPreference = .required
    request.prf = .inputValues(.init(saltInput1: salt))

    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      let controller = ASAuthorizationController(authorizationRequests: [request])
      self.controller = controller
      controller.delegate = self
      controller.presentationContextProvider = self
      controller.performRequests()
    }
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    anchor
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    guard
      let credential =
        authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration
    else {
      finish(.failure(BackupPasskeyError.invalidCredential))
      return
    }
    let prfSupported = credential.prf?.isSupported ?? false
    let prfFirst = credential.prf?.first.map { key in
      key.withUnsafeBytes { Data($0) }
    }
    finish(
      .success(
        BackupPasskeyRegistrationOutput(
          credentialID: credential.credentialID,
          rawAttestationObject: credential.rawAttestationObject,
          prfSupported: prfSupported,
          prfFirst: prfFirst
        )
      )
    )
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithError error: Error
  ) {
    if let authError = error as? ASAuthorizationError, authError.code == .canceled {
      finish(.failure(BackupPasskeyError.cancelled))
      return
    }
    finish(.failure(error))
  }

  private func finish(_ result: Swift.Result<BackupPasskeyRegistrationOutput, Error>) {
    guard let continuation else { return }
    self.continuation = nil
    self.controller = nil
    continuation.resume(with: result)
  }
}

@MainActor
final class LabyrinthPasskeyAsserter: NSObject,
  ASAuthorizationControllerDelegate,
  ASAuthorizationControllerPresentationContextProviding
{
  private let anchor: ASPresentationAnchor
  private var continuation: CheckedContinuation<BackupPasskeyAssertionOutput, Error>?
  private var controller: ASAuthorizationController?

  init(anchor: ASPresentationAnchor) {
    self.anchor = anchor
    super.init()
  }

  func authenticate(
    salt: Data,
    allowedCredentialIDs: [Data]? = nil
  ) async throws -> BackupPasskeyAssertionOutput {
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
      relyingPartyIdentifier: LabyrinthPasskeyPolicy.relyingParty
    )
    let challengeKey = SymmetricKey(size: .bits256)
    let challenge = challengeKey.withUnsafeBytes { Data($0) }
    let request = provider.createCredentialAssertionRequest(challenge: challenge)
    request.userVerificationPreference = .required
    request.prf = .inputValues(.init(saltInput1: salt))
    if let allowedCredentialIDs, !allowedCredentialIDs.isEmpty {
      request.allowedCredentials = allowedCredentialIDs.map {
        ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0)
      }
    }

    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      let controller = ASAuthorizationController(authorizationRequests: [request])
      self.controller = controller
      controller.delegate = self
      controller.presentationContextProvider = self
      controller.performRequests()
    }
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    anchor
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    guard
      let credential =
        authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion
    else {
      finish(.failure(BackupPasskeyError.invalidCredential))
      return
    }
    let prfFirst = credential.prf.map { prf in
      prf.first.withUnsafeBytes { Data($0) }
    }
    finish(
      .success(
        BackupPasskeyAssertionOutput(
          credentialID: credential.credentialID,
          rawAuthenticatorData: credential.rawAuthenticatorData,
          prfFirst: prfFirst
        )
      )
    )
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithError error: Error
  ) {
    if let authError = error as? ASAuthorizationError, authError.code == .canceled {
      finish(.failure(BackupPasskeyError.cancelled))
      return
    }
    finish(.failure(error))
  }

  private func finish(_ result: Swift.Result<BackupPasskeyAssertionOutput, Error>) {
    guard let continuation else { return }
    self.continuation = nil
    self.controller = nil
    continuation.resume(with: result)
  }
}
