import CatbirdMLSCore
import Foundation
import OSLog

extension AppState {
  /// Binds a provisional canonical lowercase UUIDv4 device ID from a P2 QR rendezvous handoff
  /// before `resolveOrCreateMLSDeviceID` mints a random ID for a newly signed-in account.
  /// Never overwrites an existing Keychain device ID or an account with an existing local DB.
  @discardableResult
  nonisolated static func bindProvisionalMLSDeviceIDIfUnbound(
    _ provisionalDeviceId: String,
    for accountDid: String,
    in defaults: UserDefaults,
    keystore: KeychainPlatformKeyStore = KeychainPlatformKeyStore(),
    storageRoot: URL? = nil
  ) -> Bool {
    guard QRDeviceRendezvousDeviceIdentity.isCanonicalLowercaseUUIDv4(provisionalDeviceId) else {
      return false
    }
    let trimmed = accountDid.trimmingCharacters(in: .whitespacesAndNewlines)
    let canonical = ((try? MLSAppGroupStorage.canonicalizeAccountDid(trimmed)) ?? trimmed)
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard let didHash = try? MLSAppGroupStorage.accountDidHash(for: trimmed) else {
      return false
    }

    mlsDeviceIDLock.lock()
    defer { mlsDeviceIDLock.unlock() }

    guard !hasExistingKeychainDeviceID(didHash: didHash, keystore: keystore),
      !hasExistingMLSDatabase(didHash: didHash, canonicalDid: canonical, storageRoot: storageRoot)
    else {
      return false
    }

    do {
      try keystore.storeDeviceId(provisionalDeviceId, accountDidHash: didHash)
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLS").warning(
        "MLS: Failed binding provisional QR device-id: \(error.localizedDescription, privacy: .public)"
      )
      return false
    }
    defaults.set(provisionalDeviceId, forKey: mlsDeviceIDDefaultsKey(for: canonical))
    return true
  }

  /// Binds any staged P2 QR rendezvous provisional device ID before resolving the account's MLS device ID.
  nonisolated static func bindPendingPartridgeProvisionalDeviceIDIfNeeded(for accountDid: String) {
    guard let pendingHandoff = PendingPartridgeHandoffStore.shared.peek(forDID: accountDid),
      let provisional = pendingHandoff.provisionalIdentity
    else {
      return
    }
    let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
    bindProvisionalMLSDeviceIDIfUnbound(provisional.deviceId, for: accountDid, in: defaults)
  }

  /// Consumes and applies any staged in-memory P2 QR rendezvous sibling leaf admission proof.
  nonisolated static func applyPendingPartridgeAdmissionProof(
    to coordinator: MLSClientCoordinator,
    for accountDid: String,
    logger: Logger
  ) async {
    guard let pendingHandoff = PendingPartridgeHandoffStore.shared.takeEntry(forDID: accountDid) else {
      return
    }
    let proofJson = pendingHandoff.appHandoff.siblingLeafCertJson
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !proofJson.isEmpty else { return }
    do {
      try await coordinator.storeOwnAdmissionProof(proofJson: proofJson)
    } catch {
      logger.error(
        "MLS: Failed storing staged Partridge admission proof: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  private nonisolated static func hasExistingKeychainDeviceID(
    didHash: String,
    keystore: KeychainPlatformKeyStore
  ) -> Bool {
    do {
      return try keystore.loadDeviceId(accountDidHash: didHash) != nil
    } catch {
      return true
    }
  }

  private nonisolated static func hasExistingMLSDatabase(
    didHash: String,
    canonicalDid: String,
    storageRoot: URL?
  ) -> Bool {
    guard let root = storageRoot ?? (try? MLSAppGroupStorage.defaultStorageRoot()) else {
      return false
    }
    let fileManager = FileManager.default
    let directURL = root.appendingPathComponent("\(didHash).db")
    let canonicalURL = try? MLSAppGroupStorage.databaseURL(storageRoot: root, accountDid: canonicalDid)
    return fileManager.fileExists(atPath: directURL.path)
      || (canonicalURL.map { fileManager.fileExists(atPath: $0.path) } ?? false)
  }
}
