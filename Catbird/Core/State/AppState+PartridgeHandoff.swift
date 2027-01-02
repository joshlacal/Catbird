import CatbirdMLSCore
import Foundation
import OSLog

/// Applies a staged P2 QR rendezvous `PartridgeAppHandoff` sibling leaf admission proof with
/// explicit key-equality verification, structured logging, and re-staging on transient failure.
@MainActor
enum PartridgeHandoffProofApplier {
  struct KeyBinding: Sendable {
    let approvedPublicKey: Data?
    let enrolledPublicKey: Data?
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "PartridgeHandoff")

  @discardableResult
  static func apply(
    _ handoff: PartridgeAppHandoff,
    keyBinding: KeyBinding,
    forDID accountDID: String,
    accountDidHash: String,
    storeProof: (String) async throws -> Void
  ) async -> Bool {
    let proofJson = handoff.siblingLeafCertJson.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !proofJson.isEmpty else {
      PendingPartridgeHandoffStore.shared.clearStagedDeviceID(forDID: accountDID)
      logger.error(
        "MLS: Staged Partridge handoff had empty siblingLeafCertJson for account hash \(accountDidHash, privacy: .public)"
      )
      return false
    }

    guard let approvedKey = keyBinding.approvedPublicKey,
      approvedKey.count == 32,
      let enrolledKey = keyBinding.enrolledPublicKey,
      enrolledKey.count == 32,
      approvedKey == enrolledKey
    else {
      PendingPartridgeHandoffStore.shared.clearStagedDeviceID(forDID: accountDID)
      logger.warning(
        "MLS: Refused storing Partridge proof because approved and enrolled keys differ (\(accountDidHash, privacy: .public))"
      )
      return false
    }

    do {
      try await storeProof(proofJson)
      PendingPartridgeHandoffStore.shared.clearStagedDeviceID(forDID: accountDID)
      logger.info(
        "MLS: Applied staged Partridge sibling leaf admission proof for account hash \(accountDidHash, privacy: .public)"
      )
      return true
    } catch {
      PendingPartridgeHandoffStore.shared.store(
        handoff,
        deviceId: PendingPartridgeHandoffStore.shared.stagedDeviceID(forDID: accountDID),
        approvedSignaturePublicKey: approvedKey,
        forDID: accountDID
      )
      logger.error(
        "MLS: Failed storing staged Partridge admission proof for account hash \(accountDidHash, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
      return false
    }
  }
}

extension AppState {
  /// Resolves the logical MLS device ID for opening the coordinator, honoring any in-memory
  /// pre-staged QR rendezvous device ID when this account has not yet persisted one.
  @MainActor
  func resolvedMLSDeviceIDForCoordinatorOpen(in defaultsOverride: UserDefaults? = nil) -> String {
    let defaults =
      defaultsOverride
      ?? UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier)
      ?? .standard
    if let stagedDeviceID = PendingPartridgeHandoffStore.shared.stagedDeviceID(forDID: userDID),
      Self.existingMLSDeviceID(for: userDID, in: defaults) == nil,
      defaultsOverride != nil || Self.isProtectedDataAvailable
    {
      let key = Self.mlsDeviceIDDefaultsKey(for: userDID)
      defaults.set(stagedDeviceID, forKey: key)
    }
    return resolvedMLSDeviceID(in: defaultsOverride)
  }

  /// Applies a staged `PartridgeAppHandoff` admission proof against the opened coordinator only
  /// when the enrolled device's Ed25519 signature public key matches the approved key.
  @MainActor
  func applyStagedPartridgeAdmissionProof(
    _ handoff: PartridgeAppHandoff,
    enrolledSignaturePublicKey: Data? = nil,
    using coordinator: MLSClientCoordinator
  ) async -> Bool {
    let approvedKey = PendingPartridgeHandoffStore.shared.takeApprovedSignaturePublicKey(forDID: userDID)
    return await PartridgeHandoffProofApplier.apply(
      handoff,
      keyBinding: .init(
        approvedPublicKey: approvedKey,
        enrolledPublicKey: enrolledSignaturePublicKey
      ),
      forDID: userDID,
      accountDidHash: coordinator.accountDidHash
    ) { proofJson in
      try await coordinator.storeOwnAdmissionProof(proofJson: proofJson)
    }
  }
}
