import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Petrel
import Security
import Testing
@testable import Catbird

private final class LifecycleTestKeychainBackend: KeychainBackend, @unchecked Sendable {
  private struct Key: Hashable {
    let service: String
    let account: String
    let dataProtection: Bool
  }

  private let lock = NSLock()
  private var entries: [Key: Data] = [:]
  private var forcedCopyMatchingStatus: OSStatus?
  private var forcedDeleteStatus: OSStatus?
  private(set) var addCount = 0
  private(set) var updateCount = 0
  private(set) var lastAccessibility: String?
  private(set) var lastSynchronizable: Bool?

  func setForcedCopyMatchingStatus(_ status: OSStatus?) {
    lock.withLock { forcedCopyMatchingStatus = status }
  }

  func setForcedDeleteStatus(_ status: OSStatus?) {
    lock.withLock { forcedDeleteStatus = status }
  }

  private func makeKey(_ dict: [String: Any]) -> Key? {
    guard let service = dict[kSecAttrService as String] as? String,
          let account = dict[kSecAttrAccount as String] as? String
    else { return nil }
    let dataProtection = (dict[kSecUseDataProtectionKeychain as String] as? Bool) ?? false
    return Key(service: service, account: account, dataProtection: dataProtection)
  }

  func add(_ attributes: [String: Any]) -> OSStatus {
    guard let key = makeKey(attributes),
          let data = attributes[kSecValueData as String] as? Data
    else { return errSecParam }
    return lock.withLock {
      addCount += 1
      guard entries[key] == nil else { return errSecDuplicateItem }
      entries[key] = data
      lastAccessibility = attributes[kSecAttrAccessible as String] as? String
      lastSynchronizable = attributes[kSecAttrSynchronizable as String] as? Bool
      return errSecSuccess
    }
  }

  func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
    lock.withLock {
      if let forced = forcedCopyMatchingStatus {
        return (forced, nil)
      }
      guard let key = makeKey(query) else { return (errSecParam, nil) }
      guard let data = entries[key] else { return (errSecItemNotFound, nil) }
      return (errSecSuccess, data as NSData)
    }
  }

  func update(_ query: [String: Any], _ attributesToUpdate: [String: Any]) -> OSStatus {
    guard let key = makeKey(query),
          let data = attributesToUpdate[kSecValueData as String] as? Data
    else { return errSecParam }
    return lock.withLock {
      updateCount += 1
      guard entries[key] != nil else { return errSecItemNotFound }
      entries[key] = data
      return errSecSuccess
    }
  }

  func delete(_ query: [String: Any]) -> OSStatus {
    lock.withLock {
      if let forced = forcedDeleteStatus {
        return forced
      }
      guard let key = makeKey(query) else { return errSecParam }
      return entries.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess
    }
  }
}

@Suite("MLS Device Identity Lifecycle & Passkey Rekey Receipt Tests")
struct MLSDeviceIdentityLifecycleTests {
  private func makeTempRoot() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CatbirdDeviceIdentityTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeDefaults() throws -> (UserDefaults, String) {
    let suite = "blue.catbird.tests.deviceIdentity.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (defaults, suite)
  }

  private func makeStatus(recoveryGeneration: UInt64) -> LabyrinthBackupStatus {
    LabyrinthBackupStatus(
      backupEnabled: true,
      archiveEstablished: true,
      mailboxSpaceUri: "at:space/test-mailbox",
      hasRecoveryCode: false,
      hasPasskeyPrf: true,
      recoveryNeedsAttention: true,
      recoveryGeneration: recoveryGeneration,
      epochSeq: 3,
      activeDeviceIds: [],
      recoveryMethodStale: false,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )
  }

  @Test("Safe one-time migration adopts UserDefaults device_id into Keychain when local DB exists")
  func migratesExistingUserDefaultsDeviceIdWhenDatabaseExists() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let did = "did:plc:migrateexistingdb01"
    let didHash = try MLSAppGroupStorage.accountDidHash(for: did)
    let dbURL = try MLSAppGroupStorage.databaseURL(storageRoot: root, accountDid: did)
    try FileManager.default.createDirectory(
      at: dbURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("sqlite-header".utf8).write(to: dbURL)

    let existingUUID = "11111111-2222-4333-8444-555555555555"
    defaults.set(existingUUID, forKey: AppState.mlsDeviceIDDefaultsKey(for: did))

    let backend = LifecycleTestKeychainBackend()
    let keystore = KeychainPlatformKeyStore(accessGroup: nil, backend: backend)

    let resolved = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: defaults,
      keystore: keystore,
      storageRoot: root
    )

    #expect(resolved == existingUUID)
    #expect(try keystore.loadDeviceId(accountDidHash: didHash) == existingUUID)
    #expect(backend.lastAccessibility == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    #expect(backend.lastSynchronizable == false)

    // Keychain remains source of truth even if UserDefaults cache is cleared later.
    let (emptyDefaults, emptySuite) = try makeDefaults()
    defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
    #expect(AppState.existingMLSDeviceID(for: did, in: emptyDefaults, keystore: keystore) == existingUUID)
  }

  @Test("Mints fresh UUIDv4 and ignores stale UserDefaults when local DB is absent (iCloud restore / fresh wipe)")
  func mintsFreshDeviceIdWhenDatabaseAbsentDespiteStaleUserDefaults() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let did = "did:plc:icloudrestorestale01"
    let didHash = try MLSAppGroupStorage.accountDidHash(for: did)
    let staleUUID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    defaults.set(staleUUID, forKey: AppState.mlsDeviceIDDefaultsKey(for: did))

    let backend = LifecycleTestKeychainBackend()
    let keystore = KeychainPlatformKeyStore(accessGroup: nil, backend: backend)

    let minted = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: defaults,
      keystore: keystore,
      storageRoot: root
    )

    #expect(minted != staleUUID)
    #expect(UUID(uuidString: minted) != nil)
    #expect(try keystore.loadDeviceId(accountDidHash: didHash) == minted)
    #expect(defaults.string(forKey: AppState.mlsDeviceIDDefaultsKey(for: did)) == minted)

    // Subsequent call returns the persisted Keychain ID even if defaults change.
    defaults.set(staleUUID, forKey: AppState.mlsDeviceIDDefaultsKey(for: did))
    let repeatResolved = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: defaults,
      keystore: keystore,
      storageRoot: root
    )
    #expect(repeatResolved == minted)
    #expect(defaults.string(forKey: AppState.mlsDeviceIDDefaultsKey(for: did)) == minted)
  }

  @Test("Review Focus #1: Locked Keychain (errSecInteractionNotAllowed) never mints or overwrites device_id")
  func lockedKeychainErrorDoesNotMintOrOverwriteDeviceId() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let did = "did:plc:lockedkeychaindevice01"
    let existingUUID = "22222222-3333-4444-8555-666666666666"
    defaults.set(existingUUID, forKey: AppState.mlsDeviceIDDefaultsKey(for: did))

    let backend = LifecycleTestKeychainBackend()
    backend.setForcedCopyMatchingStatus(errSecInteractionNotAllowed)
    let keystore = KeychainPlatformKeyStore(accessGroup: nil, backend: backend)

    let resolved = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: defaults,
      keystore: keystore,
      storageRoot: root
    )

    #expect(resolved == AppState.unpersistedLockedDeviceID)
    #expect(defaults.string(forKey: AppState.mlsDeviceIDDefaultsKey(for: did)) == existingUUID)
    #expect(backend.addCount == 0)
    #expect(backend.updateCount == 0)

    // When defaults are also absent under a locked Keychain, return unpersistedLockedDeviceID without mutating storage.
    let (emptyDefaults, emptySuite) = try makeDefaults()
    defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
    let lockedFallback = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: emptyDefaults,
      keystore: keystore,
      storageRoot: root
    )
    #expect(lockedFallback == AppState.unpersistedLockedDeviceID)
    #expect(emptyDefaults.string(forKey: AppState.mlsDeviceIDDefaultsKey(for: did)) == nil)
    #expect(backend.addCount == 0)
    #expect(backend.updateCount == 0)
  }

  @Test("wipeLocalMLSArtifacts clears device_id from Keychain and defaults, DB, and receipts so next resolve mints a new UUID")
  func wipeLocalMLSArtifactsClearsDeviceIdFromKeychainAndDefaults() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let did = "did:plc:wipelifecycletest01"
    let didHash = try MLSAppGroupStorage.accountDidHash(for: did)
    let dbURL = try MLSAppGroupStorage.databaseURL(storageRoot: root, accountDid: did)
    try FileManager.default.createDirectory(
      at: dbURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("sqlite-db".utf8).write(to: dbURL)

    let backend = LifecycleTestKeychainBackend()
    let keystore = KeychainPlatformKeyStore(accessGroup: nil, backend: backend)

    let originalID = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: defaults,
      keystore: keystore,
      storageRoot: root
    )
    defaults.set(originalID, forKey: "mlsDeviceId_\(didHash)")
    try AppState.storePendingMLSRecoveryCodeReceipt(
      .init(recoveryCode: "ABCD", accountDidHash: didHash, recoveryGeneration: 2),
      backend: backend,
      purgeDefaults: defaults
    )
    try AppState.storePendingMLSPasskeyRekeyReceipt(
      .init(recoveryGeneration: 3, rekeyedPasskeyCount: 1, accountDidHash: didHash),
      backend: backend,
      purgeDefaults: defaults
    )

    AppState.wipeLocalMLSArtifacts(
      for: did,
      storageRoot: root,
      keystore: keystore,
      sharedDefaults: defaults,
      legacyKeychainBackend: backend,
      receiptPurgeDefaults: defaults
    )

    #expect(try keystore.loadDeviceId(accountDidHash: didHash) == nil)
    #expect(defaults.string(forKey: AppState.mlsDeviceIDDefaultsKey(for: did)) == nil)
    #expect(defaults.string(forKey: "mlsDeviceId_\(didHash)") == nil)
    #expect(!FileManager.default.fileExists(atPath: dbURL.path))
    #expect(try AppState.loadPendingMLSRecoveryCodeReceipt(forDID: did, backend: backend, purgeDefaults: defaults) == nil)
    #expect(try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: did, backend: backend, purgeDefaults: defaults) == nil)

    let nextID = AppState.resolveOrCreateMLSDeviceID(
      for: did,
      in: defaults,
      keystore: keystore,
      storageRoot: root
    )
    #expect(nextID != originalID)
    #expect(UUID(uuidString: nextID) != nil)
  }

  @Test("Identity mismatch, signed-read auth 401, and unenrolled-signer detectors classify all 3 signals without flagging 503/offline")
  func deviceIdentityMismatchErrorDetectionCoversAllThreeSignals() {
    let mismatch = CatbirdMLS.MlsError.InvalidState(message: "EnrollmentDeviceIdentityMismatch")
    #expect(AppState.isDeviceIdentityMismatchError(mismatch))
    #expect(!AppState.isSignedDeviceReadAuthError(mismatch))
    #expect(!AppState.isUnenrolledSignerError(mismatch))

    let authErrors: [Error] = [
      CatbirdMLS.MlsError.InsufficientPermissions(message: "401"),
      CatbirdMLS.MlsError.InvalidState(message: "NotAuthorized"),
      CatbirdMLS.MlsError.InvalidState(message: "InsufficientPermissions"),
      CatbirdMLS.MlsError.InvalidState(message: "AuthRequired"),
      CatbirdMLS.MlsError.InvalidState(message: "InvalidSignature"),
      CatbirdMLS.MlsError.InvalidState(message: "DeviceKeyMismatch"),
      CatbirdMLS.MlsError.InvalidState(message: "DeviceNotRegistered"),
      CatbirdMLS.MlsError.InvalidState(message: "DeviceRevoked"),
      CatbirdMLS.MlsError.Internal(message: "blue.catbird.chat.getOwnDevices failed: HTTP 401"),
    ]
    for err in authErrors {
      #expect(AppState.isSignedDeviceReadAuthError(err))
      #expect(!AppState.isDeviceIdentityMismatchError(err))
    }

    let unregisteredErrors: [Error] = [
      CatbirdMLS.MlsError.InvalidState(message: "DeviceNotRegistered"),
      CatbirdMLS.MlsError.InvalidState(message: "Invalid state: DeviceNotRegistered"),
      CatbirdMLS.MlsError.SyncIncomplete(
        message: "sync incomplete (0 applied): <conversation-inventory>: Invalid state: DeviceNotRegistered"
      ),
    ]
    for err in unregisteredErrors {
      #expect(AppState.isDeviceNotRegisteredError(err))
      #expect(!AppState.isDeviceIdentityMismatchError(err))
    }

    let nonUnregisteredErrors: [Error] = [
      CatbirdMLS.MlsError.InvalidState(message: "DeviceRevoked"),
      CatbirdMLS.MlsError.InvalidState(message: "NotAuthorized"),
      CatbirdMLS.MlsError.InvalidState(message: "EnrollmentDeviceIdentityMismatch"),
      CatbirdMLS.MlsError.Internal(message: "HTTP 503 ServiceUnavailable"),
      URLError(.notConnectedToInternet),
    ]
    for err in nonUnregisteredErrors {
      #expect(!AppState.isDeviceNotRegisteredError(err))
    }

    var claimedLaunch: Set<String> = []
    #expect(AppState.claimUnregisteredAutoReenrollment(accountDid: "did:plc:alice", claimedThisLaunch: &claimedLaunch))
    #expect(!AppState.claimUnregisteredAutoReenrollment(accountDid: "did:plc:alice", claimedThisLaunch: &claimedLaunch))
    #expect(AppState.claimUnregisteredAutoReenrollment(accountDid: "did:plc:bob", claimedThisLaunch: &claimedLaunch))

    let unenrolled = CatbirdMLS.MlsError.InvalidState(message: "MLS device signer is not enrolled")
    #expect(AppState.isUnenrolledSignerError(unenrolled))
    #expect(!AppState.isDeviceIdentityMismatchError(unenrolled))
    #expect(!AppState.isSignedDeviceReadAuthError(unenrolled))

    let transientErrors: [Error] = [
      CatbirdMLS.MlsError.Internal(message: "HTTP 503 ServiceUnavailable"),
      URLError(.notConnectedToInternet),
      URLError(.timedOut),
    ]
    for err in transientErrors {
      #expect(!AppState.isDeviceIdentityMismatchError(err))
      #expect(!AppState.isSignedDeviceReadAuthError(err))
      #expect(!AppState.isUnenrolledSignerError(err))
    }
  }

  @Test("Review Focus #5: PendingMLSPasskeyRekeyReceipt persists across reload, checks generation, clears, and purges on wipe")
  func passkeyRekeyReceiptPersistsAndPurgesOnWipe() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let aliceDID = "did:plc:passkeyrekeyalice01"
    let bobDID = "did:plc:passkeyrekeybob02"
    let aliceHash = try MLSAppGroupStorage.accountDidHash(for: aliceDID)
    let bobHash = try MLSAppGroupStorage.accountDidHash(for: bobDID)

    let backend = LifecycleTestKeychainBackend()
    let keystore = KeychainPlatformKeyStore(accessGroup: nil, backend: backend)

    let aliceReceipt = AppState.PendingMLSPasskeyRekeyReceipt(
      recoveryGeneration: 4,
      rekeyedPasskeyCount: 1,
      accountDidHash: aliceHash
    )
    let bobReceipt = AppState.PendingMLSPasskeyRekeyReceipt(
      recoveryGeneration: 2,
      rekeyedPasskeyCount: 2,
      accountDidHash: bobHash
    )

    try AppState.storePendingMLSPasskeyRekeyReceipt(aliceReceipt, backend: backend, purgeDefaults: defaults)
    try AppState.storePendingMLSPasskeyRekeyReceipt(bobReceipt, backend: backend, purgeDefaults: defaults)

    let loaded = try #require(
      try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: aliceDID, backend: backend, purgeDefaults: defaults)
    )
    #expect(loaded == aliceReceipt)
    #expect(loaded.isCurrent(for: makeStatus(recoveryGeneration: 4)))
    #expect(!loaded.isCurrent(for: makeStatus(recoveryGeneration: 5)))
    #expect(!loaded.isCurrent(for: makeStatus(recoveryGeneration: 0)))

    try AppState.clearPendingMLSPasskeyRekeyReceipt(forDID: aliceDID, backend: backend)
    #expect(try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: aliceDID, backend: backend, purgeDefaults: defaults) == nil)

    // Re-store and verify wipeLocalMLSArtifacts purges via completePendingMLSReceiptPurge (including deferred purge while locked).
    try AppState.storePendingMLSPasskeyRekeyReceipt(aliceReceipt, backend: backend, purgeDefaults: defaults)
    backend.setForcedDeleteStatus(errSecInteractionNotAllowed)

    AppState.wipeLocalMLSArtifacts(
      for: aliceDID,
      storageRoot: root,
      keystore: keystore,
      sharedDefaults: defaults,
      legacyKeychainBackend: backend,
      receiptPurgeDefaults: defaults
    )

    // While Keychain delete remains locked, reading Alice's receipt fails closed; Bob stays intact.
    #expect(throws: Error.self) {
      _ = try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: aliceDID, backend: backend, purgeDefaults: defaults)
    }
    #expect(try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: bobDID, backend: backend, purgeDefaults: defaults) == bobReceipt)

    // Once Keychain unlocks, pending purge completes and Alice's receipt is gone.
    backend.setForcedDeleteStatus(nil)
    #expect(try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: aliceDID, backend: backend, purgeDefaults: defaults) == nil)
    #expect(try AppState.loadPendingMLSPasskeyRekeyReceipt(forDID: bobDID, backend: backend, purgeDefaults: defaults) == bobReceipt)
  }

  // MARK: - Identity reset safety

  private struct ReadFailure: Error {}

  @Test("Automatic recovery treats a failed read as 'there may be data here', never as empty")
  func localChatStateIsProvablyEmptyFailsClosed() {
    func provablyEmpty(
      conversations: Result<Int, Error> = .success(0),
      archive: Result<Bool, Error> = .success(false),
      outbox: Result<Int, Error> = .success(0),
      unsaved: AppState.UnsavedMLSRecoveryMaterial = .none,
      receipts: Bool = false
    ) -> Bool {
      AppState.localChatStateIsProvablyEmpty(
        conversationCount: conversations,
        archiveEstablished: archive,
        pendingOutboxCount: outbox,
        unsavedRecoveryMaterial: unsaved,
        hasPendingReceipts: receipts
      )
    }

    #expect(provablyEmpty())

    #expect(!provablyEmpty(conversations: .failure(ReadFailure())))
    #expect(!provablyEmpty(archive: .failure(ReadFailure())))
    #expect(!provablyEmpty(outbox: .failure(ReadFailure())))

    #expect(!provablyEmpty(conversations: .success(1)))
    #expect(!provablyEmpty(archive: .success(true)))
    #expect(!provablyEmpty(outbox: .success(1)))
    #expect(!provablyEmpty(unsaved: .recoveryCode("ABCD")))
    #expect(!provablyEmpty(unsaved: .unreadable))
    #expect(!provablyEmpty(receipts: true))
  }

  @Test("Automatic recovery is claimed once per launch and once per day across launches")
  func identityMismatchAutoRecoveryIsClaimedOnce() throws {
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let alice = "did:plc:autorecoveryalice01"
    let bob = "did:plc:autorecoverybob0001"
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    var firstLaunch: Set<String> = []
    #expect(AppState.claimIdentityMismatchAutoRecovery(
      accountDid: alice, claimedThisLaunch: &firstLaunch, defaults: defaults, now: start))
    // A second, overlapping initializeMLS in the same launch must lose.
    #expect(!AppState.claimIdentityMismatchAutoRecovery(
      accountDid: alice, claimedThisLaunch: &firstLaunch, defaults: defaults, now: start))
    // Another account is unaffected.
    #expect(AppState.claimIdentityMismatchAutoRecovery(
      accountDid: bob, claimedThisLaunch: &firstLaunch, defaults: defaults, now: start))

    // A relaunch an hour later must not mint yet another device.
    var secondLaunch: Set<String> = []
    #expect(!AppState.claimIdentityMismatchAutoRecovery(
      accountDid: alice, claimedThisLaunch: &secondLaunch, defaults: defaults,
      now: start.addingTimeInterval(3600)))

    var nextDay: Set<String> = []
    #expect(AppState.claimIdentityMismatchAutoRecovery(
      accountDid: alice, claimedThisLaunch: &nextDay, defaults: defaults,
      now: start.addingTimeInterval(AppState.identityMismatchAutoRecoveryInterval + 1)))
  }

  @Test("An unreadable Keychain is reported as unreadable, never as 'no unsaved recovery code'")
  func unsavedRecoveryMaterialFailsClosedOnKeychainError() throws {
    let didHash = try MLSAppGroupStorage.accountDidHash(for: "did:plc:unsavedmaterial0001")
    let codeReceipt = AppState.PendingMLSRecoveryCodeReceipt(
      recoveryCode: "KEYCHAIN-CODE", accountDidHash: didHash, recoveryGeneration: 2)

    #expect(AppState.unsavedMLSRecoveryMaterial(
      inMemoryRecoveryCode: "MEMORY-CODE",
      loadRecoveryCodeReceipt: { throw ReadFailure() },
      loadRevocationReceipt: { nil }
    ) == .recoveryCode("MEMORY-CODE"))

    #expect(AppState.unsavedMLSRecoveryMaterial(
      inMemoryRecoveryCode: nil,
      loadRecoveryCodeReceipt: { codeReceipt },
      loadRevocationReceipt: { nil }
    ) == .recoveryCode("KEYCHAIN-CODE"))

    #expect(AppState.unsavedMLSRecoveryMaterial(
      inMemoryRecoveryCode: nil,
      loadRecoveryCodeReceipt: { nil },
      loadRevocationReceipt: { nil }
    ) == .none)

    #expect(AppState.unsavedMLSRecoveryMaterial(
      inMemoryRecoveryCode: nil,
      loadRecoveryCodeReceipt: { throw ReadFailure() },
      loadRevocationReceipt: { nil }
    ) == .unreadable)

    #expect(AppState.unsavedMLSRecoveryMaterial(
      inMemoryRecoveryCode: nil,
      loadRecoveryCodeReceipt: { nil },
      loadRevocationReceipt: { throw ReadFailure() }
    ) == .unreadable)
  }

  @Test("The reset confirmation erases an unsaved recovery code only through the button that says so")
  func resetConfirmationNamesWhatItErases() {
    let plain = ResetLocalChatIdentityPrompt(unsavedRecoveryMaterial: .none)
    #expect(!plain.discardsUnsavedRecoveryMaterial)
    #expect(plain.destructiveTitle == "Reset Local Chat Identity")
    #expect(plain.message.contains("message history"))
    #expect(plain.message.contains("can't be undone"))

    let unsaved = ResetLocalChatIdentityPrompt(unsavedRecoveryMaterial: .recoveryCode("ABCD"))
    #expect(unsaved.discardsUnsavedRecoveryMaterial)
    #expect(unsaved.destructiveTitle == "Erase Code and Reset")
    #expect(unsaved.title == "Save your recovery code first")
    #expect(!unsaved.message.contains("ABCD"), "the code itself never goes into alert text")

    let unreadable = ResetLocalChatIdentityPrompt(unsavedRecoveryMaterial: .unreadable)
    #expect(unreadable.discardsUnsavedRecoveryMaterial)
    #expect(unreadable.destructiveTitle == "Reset Anyway")
  }

  @Test("Replacing an unreadable database keeps the unsaved recovery code; an account wipe still purges it")
  func wipePreservingRecoveryReceiptsKeepsTheRecoveryCode() throws {
    let root = try makeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let (defaults, suite) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let did = "did:plc:preservereceipts0001"
    let didHash = try MLSAppGroupStorage.accountDidHash(for: did)
    let dbURL = try MLSAppGroupStorage.databaseURL(storageRoot: root, accountDid: did)
    try FileManager.default.createDirectory(
      at: dbURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data("sqlite-db".utf8).write(to: dbURL)

    let backend = LifecycleTestKeychainBackend()
    let keystore = KeychainPlatformKeyStore(accessGroup: nil, backend: backend)
    let receipt = AppState.PendingMLSRecoveryCodeReceipt(
      recoveryCode: "ABCD", accountDidHash: didHash, recoveryGeneration: 2)
    try AppState.storePendingMLSRecoveryCodeReceipt(receipt, backend: backend, purgeDefaults: defaults)

    AppState.wipeLocalMLSArtifacts(
      for: did,
      storageRoot: root,
      keystore: keystore,
      sharedDefaults: defaults,
      legacyKeychainBackend: backend,
      receiptPurgeDefaults: defaults,
      preservingRecoveryReceipts: true
    )
    #expect(!FileManager.default.fileExists(atPath: dbURL.path))
    #expect(
      try AppState.loadPendingMLSRecoveryCodeReceipt(forDID: did, backend: backend, purgeDefaults: defaults)
        == receipt
    )

    AppState.wipeLocalMLSArtifacts(
      for: did,
      storageRoot: root,
      keystore: keystore,
      sharedDefaults: defaults,
      legacyKeychainBackend: backend,
      receiptPurgeDefaults: defaults
    )
    #expect(
      try AppState.loadPendingMLSRecoveryCodeReceipt(forDID: did, backend: backend, purgeDefaults: defaults)
        == nil
    )
  }

  @Test("A refused signed read is shown as an auth failure, not classified as an identity mismatch")
  func refusedSignedReadIsNotAnIdentityMismatch() {
    for code in ["NotAuthorized", "AuthRequired", "InsufficientPermissions", "ReplayDetected"] {
      let error = CatbirdMLS.MlsError.InvalidState(message: code)
      #expect(!AppState.isDeviceIdentityMismatchError(error), "\(code)")
    }
    #expect(
      AppState.isDeviceIdentityMismatchError(
        CatbirdMLS.MlsError.InvalidState(message: "EnrollmentDeviceIdentityMismatch")
      )
    )
  }

  @Test("SettingsCatalog indexes Encrypted Chat Backups (with hidden Labyrinth alias) and Authorized Devices")
  func settingsCatalogIndexesBackupAndDeviceEntries() {
    let backupResults = SettingsCatalog.search("Encrypted Chat Backups")
    #expect(backupResults.contains { $0.target == SettingsTarget(screen: .accountSecurity, control: .init(rawValue: "account.labyrinthBackup")) })

    let legacyAliasResults = SettingsCatalog.search("Labyrinth")
    #expect(legacyAliasResults.contains { $0.target == SettingsTarget(screen: .accountSecurity, control: .init(rawValue: "account.labyrinthBackup")) })

    let deviceResults = SettingsCatalog.search("Authorized Devices")
    #expect(deviceResults.contains { $0.target == SettingsTarget(screen: .accountSecurity, control: .init(rawValue: "account.mlsDevices")) })
  }

  @Test("Reset open-gate: getOrOpenMLSCoordinator returns nil while local MLS storage erase is active")
  @MainActor
  func coordinatorOpenDeferredWhileLocalStorageEraseInFlight() async {
    let client = await ATProtoClient(baseURL: URL(string: "https://reset-open-gate.invalid")!)
    let appState = AppState(userDID: "did:plc:resetopengatetest01", client: client)

    appState.isErasingLocalMLSStorage = true
    defer { appState.isErasingLocalMLSStorage = false }

    let coordinator = await appState.getOrOpenMLSCoordinator()
    #expect(coordinator == nil, "no coordinator may open while a local chat reset is erasing files")
  }
}
