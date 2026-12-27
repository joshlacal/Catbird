import CatbirdMLSCore
import Foundation
import OSLog

/// Applies a staged P2 QR rendezvous `PartridgeAppHandoff` sibling leaf admission proof with
/// explicit error handling, structured logging, re-staging on failure, and retryable recovery notice.
@MainActor
enum PartridgeHandoffProofApplier {
  private static let logger = Logger(subsystem: "blue.catbird", category: "PartridgeHandoff")

  @discardableResult
  static func apply(
    _ handoff: PartridgeAppHandoff,
    forDID accountDID: String,
    accountDidHash: String,
    storeProof: (String) async throws -> Void
  ) async -> Bool {
    let proofJson = handoff.siblingLeafCertJson.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !proofJson.isEmpty else {
      logger.error(
        "MLS: Staged Partridge handoff had empty siblingLeafCertJson for account hash \(accountDidHash, privacy: .public)"
      )
      PartridgeHandoffRecoveryNoticeStore.shared.recordFailure(
        message: String(
          localized:
            "Encrypted chat approval was incomplete. Open Settings > Account > Chat Backup & Recovery to approve this device.",
          comment: "Retryable recovery notice when a staged Partridge handoff is missing its sibling leaf proof"
        ),
        forDID: accountDID
      )
      return false
    }

    do {
      try await storeProof(proofJson)
      PendingPartridgeHandoffStore.shared.clearStagedDeviceID(forDID: accountDID)
      PartridgeHandoffRecoveryNoticeStore.shared.clear(forDID: accountDID)
      logger.info(
        "MLS: Applied staged Partridge sibling leaf admission proof for account hash \(accountDidHash, privacy: .public)"
      )
      return true
    } catch {
      PendingPartridgeHandoffStore.shared.store(
        handoff,
        deviceId: PendingPartridgeHandoffStore.shared.stagedDeviceID(forDID: accountDID),
        forDID: accountDID
      )
      logger.error(
        "MLS: Failed storing staged Partridge admission proof for account hash \(accountDidHash, privacy: .public): \(error.localizedDescription, privacy: .public)"
      )
      PartridgeHandoffRecoveryNoticeStore.shared.recordFailure(
        message: String(
          localized:
            "Couldn’t finish saving your encrypted chat approval on this device. Retry now or approve this device from Settings > Account > Chat Backup & Recovery.",
          comment: "Retryable recovery notice when storeOwnAdmissionProof fails after OAuth"
        ),
        forDID: accountDID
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

  /// Applies a staged `PartridgeAppHandoff` admission proof against the opened coordinator.
  @MainActor
  func applyStagedPartridgeAdmissionProof(
    _ handoff: PartridgeAppHandoff,
    using coordinator: MLSClientCoordinator
  ) async -> Bool {
    await PartridgeHandoffProofApplier.apply(
      handoff,
      forDID: userDID,
      accountDidHash: coordinator.accountDidHash
    ) { proofJson in
      try await coordinator.storeOwnAdmissionProof(proofJson: proofJson)
    }
  }

  /// Retries applying a previously failed in-memory `PartridgeAppHandoff` admission proof.
  @MainActor
  @discardableResult
  func retryPendingPartridgeHandoff() async -> Bool {
    guard let coordinator = mlsCoordinator, !coordinator.isClosedForSession else {
      return false
    }
    guard let handoff = PendingPartridgeHandoffStore.shared.take(forDID: userDID) else {
      PartridgeHandoffRecoveryNoticeStore.shared.clear(forDID: userDID)
      return true
    }
    return await applyStagedPartridgeAdmissionProof(handoff, using: coordinator)
  }
}
