import CatbirdMLSCore
import CryptoKit
import Foundation
import Security
import SwiftCBOR
import Testing
@testable import Catbird

@Suite("Encrypted Chat Backups UI, Pairing & Passkey Tests")
struct EncryptedChatBackupsTests {

  // MARK: - Helpers

  static func makeStatus(
    backupEnabled: Bool = true,
    archiveEstablished: Bool = true,
    hasRecoveryCode: Bool = false,
    hasPasskeyPrf: Bool = false,
    recoveryNeedsAttention: Bool = false,
    recoveryGeneration: UInt64 = 1,
    recoveryMethodStale: Bool = false,
    rotationExclusions: [LabyrinthRotationExclusion] = [],
    pendingDirectoryEpoch: UInt64? = nil
  ) -> LabyrinthBackupStatus {
    LabyrinthBackupStatus(
      backupEnabled: backupEnabled,
      archiveEstablished: archiveEstablished,
      mailboxSpaceUri: "at:space/did:plc:test/mailbox",
      hasRecoveryCode: hasRecoveryCode,
      hasPasskeyPrf: hasPasskeyPrf,
      recoveryNeedsAttention: recoveryNeedsAttention,
      recoveryGeneration: recoveryGeneration,
      epochSeq: 2,
      activeDeviceIds: ["device-1"],
      recoveryMethodStale: recoveryMethodStale,
      rotationExclusions: rotationExclusions,
      pendingDirectoryEpoch: pendingDirectoryEpoch,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )
  }

  private static func makeAuthenticatorData(flags: UInt8, includeAttestedData: Bool) -> Data {
    var data = Data(SHA256.hash(data: Data(LabyrinthPasskeyPolicy.relyingParty.utf8)))
    data.append(flags)
    data.append(contentsOf: [0, 0, 0, 1]) // sign counter
    if includeAttestedData {
      data.append(Data(repeating: 0x01, count: 16)) // AAGUID
      let credId = Data([0xAA, 0xBB, 0xCC, 0xDD])
      data.append(UInt8((credId.count >> 8) & 0xFF))
      data.append(UInt8(credId.count & 0xFF))
      data.append(credId)
      let cborKey = CBOR.map([.unsignedInt(1): .unsignedInt(2)]).encode()
      data.append(Data(cborKey))
    }
    return data
  }

  private static func makeAttestation(flags: UInt8) -> Data {
    let authData = makeAuthenticatorData(flags: flags, includeAttestedData: true)
    let encoded = CBOR.map([.utf8String("authData"): .byteString(Array(authData))]).encode()
    return Data(encoded)
  }

  // MARK: - 1. 10-State BackupHealthState Precedence Matrix

  @Test("BackupHealthState enforces strict 10-state top-to-bottom precedence")
  func backupHealthStatePrecedenceMatrix() {
    // 1. No coordinator -> .unavailable (even if mismatch flag is true)
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: false,
        isDeviceIdentityMismatch: true,
        isPendingDeviceApproval: true,
        status: nil,
        serverHasPasskey: false,
        revocationReceiptPresent: true,
        recoveryCodeReceiptPresent: true,
        passkeyRekeyReceiptPresent: true,
        hasUnversionedReceipt: true,
        hasStaleActiveMethod: true
      ) == .unavailable
    )

    // 2. Device identity mismatch beats pending approval & unestablished archive
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: true,
        isPendingDeviceApproval: true,
        status: Self.makeStatus(archiveEstablished: false),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .deviceIdentityMismatch
    )

    // 3. Pending device approval without archive -> .needsRestore
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: true,
        status: Self.makeStatus(archiveEstablished: false),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .needsRestore
    )

    // 4. Pending approval with restored archive queued for directory publication -> .awaitingApprovalUnlock
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: true,
        status: Self.makeStatus(archiveEstablished: true, pendingDirectoryEpoch: 5),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .awaitingApprovalUnlock
    )

    // 5a. Attention required sub-case (i): revocationReceipt
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(recoveryNeedsAttention: true),
        serverHasPasskey: false,
        revocationReceiptPresent: true,
        recoveryCodeReceiptPresent: true,
        passkeyRekeyReceiptPresent: true,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .attentionRequired(.revocationReceipt)
    )

    // 5b. Attention required sub-case (ii): recoveryCodeReceipt
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(recoveryNeedsAttention: true),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: true,
        passkeyRekeyReceiptPresent: true,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .attentionRequired(.recoveryCodeReceipt)
    )

    // 5c. Attention required sub-case (iii): passkeyRekey (both explicit receipt AND passkey-only fallback)
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(hasRecoveryCode: false, hasPasskeyPrf: false, recoveryNeedsAttention: true),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: true,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .attentionRequired(.passkeyRekey)
    )
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(hasRecoveryCode: false, hasPasskeyPrf: true, recoveryNeedsAttention: true),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .attentionRequired(.passkeyRekey)
    )

    // 5d. Attention required sub-case (iv): missing recovery material fallback
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(hasRecoveryCode: true, hasPasskeyPrf: false, recoveryNeedsAttention: true),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .attentionRequired(.missingRecoveryMaterial)
    )

    // 6. Read-only defensive .off when !backupEnabled
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(backupEnabled: false, archiveEstablished: false),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .off
    )

    // 7. Enabled locally, archive not established -> .settingUp
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(backupEnabled: true, archiveEstablished: false),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .settingUp
    )

    // 8. Established but neither passkey nor recovery code -> .needsProtection
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(archiveEstablished: true, hasRecoveryCode: false, hasPasskeyPrf: false),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .needsProtection
    )

    // 9. Established & protected, stale method or rotation exclusion -> .refreshRecommended
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(
          archiveEstablished: true,
          hasRecoveryCode: true,
          recoveryMethodStale: true
        ),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .refreshRecommended
    )
    let exclusion = LabyrinthRotationExclusion(
      deviceKeyHex: "abcd",
      reason: "stale-method",
      recoveryMethod: "passkey"
    )
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(
          archiveEstablished: true,
          hasPasskeyPrf: true,
          rotationExclusions: [exclusion]
        ),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .refreshRecommended
    )

    // 10. Established & protected -> .healthy
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: Self.makeStatus(archiveEstablished: true, hasRecoveryCode: true, hasPasskeyPrf: true),
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .healthy
    )
  }

  @Test("Setting Up state never fabricates a Completed backup timestamp when lastFlushOutcome is nil")
  @MainActor
  func settingUpNeverFabricatesCompletedTimestamp() {
    let vm = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(backupEnabled: true, archiveEstablished: false),
      lastFlushOutcome: nil
    )
    #expect(vm.healthState == .settingUp)
    #expect(!vm.lastBackupAttemptLabel.localizedCaseInsensitiveContains("Completed"))
    #expect(vm.lastBackupAttemptLabel == "Not backed up yet")
  }

  // MARK: - 2. Recovery Code 10x4 Formatting & .txt Export

  @Test("10x4 recovery code formatting, cleaning, and .txt export round-trip")
  func recoveryCodeFormattingAndTxtExportRoundTrip() {
    let raw40 = "abcd2345efgh6789ijkl2345mnop6789qrst2345"
    let grouped = RecoveryCodeFormatting.format10x4(raw40)
    #expect(grouped == "ABCD 2345 EFGH 6789 IJKL 2345 MNOP 6789 QRST 2345")
    #expect(RecoveryCodeFormatting.format10x4Groups(raw40).count == 10)

    let dirtyInput = "  abcd-2345\nEFGH–6789 ijkl—2345 mnop 6789 qrst 2345  "
    #expect(RecoveryCodeFormatting.cleanInput(dirtyInput) == raw40.uppercased())

    let fixedDate = Date(timeIntervalSince1970: 1_764_590_400) // 2025-12-01T12:00:00Z
    let txt = RecoveryCodeFormatting.recoveryFileText(
      code: raw40,
      handle: "josh.uno",
      accountDid: "did:plc:7nmnou7umkr46rp7u2hbd3nb",
      createdAt: fixedDate
    )
    #expect(txt.contains("Catbird Encrypted Chat Recovery Code"))
    #expect(txt.contains("Account: @josh.uno (did:plc:7nmnou7umkr46rp7u2hbd3nb)"))
    #expect(txt.contains("Created: 2025-12-01T12:00:00Z"))
    #expect(txt.contains(grouped))
  }

  // MARK: - 3. Pairing QR Payload & Screen 4 Default Routing

  @Test("catbird-pair://v1 QR payload round-trip, redaction, 6-digit formatter, and default link routing")
  func pairingQRPayloadRoundTripAndDefaultRouting() throws {
    let validHex = "deadbeefcafe00112233445566778899"
    let payload = try #require(PairingQRPayload(sessionIdHex: validHex, code: "847291"))
    let encoded = payload.encode()
    #expect(encoded == "catbird-pair://v1?s=\(validHex)&c=847291")
    #expect(PairingQRPayload.parse(encoded) == payload)

    // Ensure secret code is redacted from description / debugDescription
    #expect(!String(describing: payload).contains("847291"))
    #expect(!String(reflecting: payload).contains("847291"))

    #expect(RecoveryCodeFormatting.format6Digit("123456") == "123 456")
    #expect(RecoveryCodeFormatting.format6Digit("123") == "123")
    #expect(RecoveryCodeFormatting.format6Digit("١٢٣٤٥٦") == "")

    // Screen 4 smart default route depends strictly on isPendingDeviceApproval (Q5)
    #expect(
      BackupHubViewModel.defaultLinkRoute(
        isPendingDeviceApproval: false,
        archiveEstablished: false
      ) == .authorizedDevice
    )
    #expect(
      BackupHubViewModel.defaultLinkRoute(
        isPendingDeviceApproval: true,
        archiveEstablished: false
      ) == .newDevice
    )
    #expect(
      BackupHubViewModel.defaultLinkRoute(
        isPendingDeviceApproval: true,
        archiveEstablished: true
      ) == .newDevice
    )
  }

  // MARK: - 4. Review Focus #4: Adversarial QR URI Rejection

  @Test("Review Focus #4: PairingQRPayload rejects malformed, adversarial, and non-ASCII URIs")
  func pairingQRPayloadRejectsAdversarialInputs() {
    let validHex = "0123456789abcdef0123456789abcdef"
    let uppercaseHex = "0123456789ABCDEF0123456789abcdef"
    let shortHex = String(validHex.dropLast()) // 31 chars
    let longHex = validHex + "0" // 33 chars

    let invalidInputs = [
      "",
      "catbird-pair://v2?s=\(validHex)&c=123456", // wrong version
      "https://catbird.blue/?s=\(validHex)&c=123456", // wrong scheme
      "CATBIRD-PAIR://v1?s=\(validHex)&c=123456", // uppercase scheme
      "catbird-pair://v1/extra?s=\(validHex)&c=123456", // non-empty path
      "catbird-pair://v1?s=\(shortHex)&c=123456", // 31-char hex
      "catbird-pair://v1?s=\(longHex)&c=123456", // 33-char hex
      "catbird-pair://v1?s=\(uppercaseHex)&c=123456", // uppercase hex
      "catbird-pair://v1?s=\(validHex)&c=12345", // 5-digit code
      "catbird-pair://v1?s=\(validHex)&c=1234567", // 7-digit code
      "catbird-pair://v1?s=\(validHex)&c=12ab56", // alphabetic code
      "catbird-pair://v1?s=\(validHex)&c=١٢٣٤٥٦", // Arabic-Indic Unicode digits
      "catbird-pair://v1?s=\(validHex)", // missing c
      "catbird-pair://v1?c=123456", // missing s
      "catbird-pair://v1?s=\(validHex)&c=123456&extra=1", // extra query param
      "catbird-pair://v1?s=\(validHex)&s=\(validHex)", // duplicate s
      "catbird-pair://v1?s=\(validHex)&c=123456#frag", // fragment
    ]

    for raw in invalidInputs {
      #expect(PairingQRPayload.parse(raw) == nil, "Expected rejection for: \(raw)")
    }
  }

  // MARK: - 5. Review Focus #5: Passkey Preflight & Constrained Assertion Fallback

  @MainActor
  private final class MockPasskeyArchiveClient: BackupPasskeyArchiveClient, @unchecked Sendable {
    var prepareResult: Result<LabyrinthBackupStatus?, Error> = .success(nil)
    var recoveryMethodsResult: Result<[LabyrinthRecoveryMethodInfo], Error> = .success([])
    var registerStatus = EncryptedChatBackupsTests.makeStatus(archiveEstablished: true, hasPasskeyPrf: true)
    var prepareCalls = 0
    var registerPasskeyCalls = 0
    var lastRegisteredCredentialId: Data?
    var lastRegisteredPrf32: Data?

    func prepareLabyrinthArchive() async throws -> LabyrinthBackupStatus? {
      prepareCalls += 1
      return try prepareResult.get()
    }

    func listRecoveryMethods() async throws -> [LabyrinthRecoveryMethodInfo] {
      try recoveryMethodsResult.get()
    }

    func registerPasskeyPrf(credentialId: Data, prfOutput32: Data) async throws -> LabyrinthBackupStatus {
      registerPasskeyCalls += 1
      lastRegisteredCredentialId = credentialId
      lastRegisteredPrf32 = prfOutput32
      return registerStatus
    }

    func restoreWithPasskeyPrf(credentialId: Data, prfOutput32: Data) async throws -> LabyrinthBackupStatus {
      registerStatus
    }
  }

  @MainActor
  private final class MockPasskeyAuthDriver: BackupPasskeyAuthDriver {
    var registerCalls = 0
    var assertCalls = 0
    var lastDisplayName: String?
    var lastRegisterSalt: Data?
    var lastRegisterUserHandle: Data?
    var lastAssertAllowedCredentialIDs: [Data]?
    var registrationOutput: BackupPasskeyRegistrationOutput!
    var assertionOutput: BackupPasskeyAssertionOutput!

    func register(
      accountDid: String,
      displayName: String,
      userHandle: Data,
      salt: Data
    ) async throws -> BackupPasskeyRegistrationOutput {
      registerCalls += 1
      lastDisplayName = displayName
      lastRegisterUserHandle = userHandle
      lastRegisterSalt = salt
      return registrationOutput
    }

    func assert(
      accountDid: String,
      salt: Data,
      allowedCredentialIDs: [Data]?
    ) async throws -> BackupPasskeyAssertionOutput {
      assertCalls += 1
      lastAssertAllowedCredentialIDs = allowedCredentialIDs
      return assertionOutput
    }
  }

  private struct StubNetworkError: LocalizedError {
    var errorDescription: String? { "Spaces unreachable (503)" }
  }

  @Test("Review Focus #5: Passkey preflight blocks Face ID on error/remote archive, constrained fallback validates credential ID/length/eligibility")
  @MainActor
  func passkeyFallbackRejectsCredentialSwapAndIneligibleAssertion() async throws {
    let accountDid = "did:plc:7nmnou7umkr46rp7u2hbd3nb"
    let expectedSalt = Data(
      SHA256.hash(data: Data("catbird.labyrinth.passkey-recovery.v1:\(accountDid)".utf8))
    )
    let credId = Data([0x10, 0x20, 0x30, 0x40])
    let swappedCredId = Data([0x99, 0x88, 0x77, 0x66])
    let validPrf32 = Data(repeating: 0x5A, count: 32)
    let validAttestation = Self.makeAttestation(flags: 0x4d)
    let validAssertAuthData = Self.makeAuthenticatorData(flags: 0x0d, includeAttestedData: false)
    let ineligibleAssertAuthData = Self.makeAuthenticatorData(flags: 0x05, includeAttestedData: false) // missing BE flag

    // Case A: prepareLabyrinthArchive() throws -> 0 Face ID calls & unreachableBackupMessage
    do {
      let archive = MockPasskeyArchiveClient()
      archive.prepareResult = .failure(StubNetworkError())
      let driver = MockPasskeyAuthDriver()
      let service = BackupPasskeyCoordinator(archiveClient: archive, authDriver: driver)
      do {
        _ = try await service.registerPasskey(
          accountDid: accountDid,
          displayName: "josh.uno",
          currentStatus: Self.makeStatus(archiveEstablished: false)
        )
        Issue.record("Expected unreachableBackup error")
      } catch let error as BackupPasskeyError {
        #expect(error.localizedDescription == LabyrinthPasskeyPolicy.unreachableBackupMessage("Spaces unreachable (503)"))
      }
      #expect(driver.registerCalls == 0)
      #expect(archive.registerPasskeyCalls == 0)
    }

    // Case B: prepareLabyrinthArchive() returns nil -> 0 Face ID calls & routes to .needsRestoreFirst
    do {
      let archive = MockPasskeyArchiveClient()
      archive.prepareResult = .success(nil)
      let driver = MockPasskeyAuthDriver()
      let service = BackupPasskeyCoordinator(archiveClient: archive, authDriver: driver)
      let outcome = try await service.registerPasskey(
        accountDid: accountDid,
        displayName: "josh.uno",
        currentStatus: Self.makeStatus(archiveEstablished: false)
      )
      #expect(outcome == .needsRestoreFirst)
      #expect(driver.registerCalls == 0)
      #expect(archive.registerPasskeyCalls == 0)
    }

    // Case C: prf.isSupported && prf.first == nil -> constrained assertion succeeds when valid + verifies @handle & DID salt
    do {
      let archive = MockPasskeyArchiveClient()
      archive.prepareResult = .success(Self.makeStatus(archiveEstablished: true))
      let driver = MockPasskeyAuthDriver()
      driver.registrationOutput = BackupPasskeyRegistrationOutput(
        credentialID: credId,
        rawAttestationObject: validAttestation,
        prfSupported: true,
        prfFirst: nil
      )
      driver.assertionOutput = BackupPasskeyAssertionOutput(
        credentialID: credId,
        rawAuthenticatorData: validAssertAuthData,
        prfFirst: validPrf32
      )
      let service = BackupPasskeyCoordinator(archiveClient: archive, authDriver: driver)
      var confirmationPrompted = false
      let outcome = try await service.registerPasskey(
        accountDid: accountDid,
        displayName: "josh.uno",
        currentStatus: Self.makeStatus(archiveEstablished: false),
        onNeedsConfirmationStep: { confirmationPrompted = true }
      )
      #expect(confirmationPrompted)
      #expect(driver.lastDisplayName == "@josh.uno")
      #expect(driver.lastRegisterSalt == expectedSalt)
      #expect(driver.lastRegisterUserHandle == LabyrinthPasskeyPolicy.userHandle(forAccountDid: accountDid))
      #expect(driver.lastAssertAllowedCredentialIDs == [credId])
      #expect(archive.registerPasskeyCalls == 1)
      #expect(archive.lastRegisteredCredentialId == credId)
      #expect(archive.lastRegisteredPrf32 == validPrf32)
      if case .registered(let status) = outcome {
        #expect(status.hasPasskeyPrf)
      } else {
        Issue.record("Expected .registered outcome")
      }
    }

    // Case D: Fallback assertion returns swapped credentialID -> fails closed, 0 registerPasskeyPrf calls
    do {
      let archive = MockPasskeyArchiveClient()
      let driver = MockPasskeyAuthDriver()
      driver.registrationOutput = BackupPasskeyRegistrationOutput(
        credentialID: credId,
        rawAttestationObject: validAttestation,
        prfSupported: true,
        prfFirst: nil
      )
      driver.assertionOutput = BackupPasskeyAssertionOutput(
        credentialID: swappedCredId,
        rawAuthenticatorData: validAssertAuthData,
        prfFirst: validPrf32
      )
      let service = BackupPasskeyCoordinator(archiveClient: archive, authDriver: driver)
      await #expect(throws: BackupPasskeyError.credentialMismatch) {
        _ = try await service.registerPasskey(
          accountDid: accountDid,
          displayName: "josh.uno",
          currentStatus: Self.makeStatus(archiveEstablished: true)
        )
      }
      #expect(archive.registerPasskeyCalls == 0)
    }

    // Case E: Fallback assertion returns 16-byte PRF output -> fails closed, 0 registerPasskeyPrf calls
    do {
      let archive = MockPasskeyArchiveClient()
      let driver = MockPasskeyAuthDriver()
      driver.registrationOutput = BackupPasskeyRegistrationOutput(
        credentialID: credId,
        rawAttestationObject: validAttestation,
        prfSupported: true,
        prfFirst: nil
      )
      driver.assertionOutput = BackupPasskeyAssertionOutput(
        credentialID: credId,
        rawAuthenticatorData: validAssertAuthData,
        prfFirst: Data(repeating: 0x01, count: 16)
      )
      let service = BackupPasskeyCoordinator(archiveClient: archive, authDriver: driver)
      await #expect(throws: BackupPasskeyError.invalidCredential) {
        _ = try await service.registerPasskey(
          accountDid: accountDid,
          displayName: "josh.uno",
          currentStatus: Self.makeStatus(archiveEstablished: true)
        )
      }
      #expect(archive.registerPasskeyCalls == 0)
    }

    // Case F: Fallback assertion returns backup-ineligible authenticatorData -> fails closed, 0 registerPasskeyPrf calls
    do {
      let archive = MockPasskeyArchiveClient()
      let driver = MockPasskeyAuthDriver()
      driver.registrationOutput = BackupPasskeyRegistrationOutput(
        credentialID: credId,
        rawAttestationObject: validAttestation,
        prfSupported: true,
        prfFirst: nil
      )
      driver.assertionOutput = BackupPasskeyAssertionOutput(
        credentialID: credId,
        rawAuthenticatorData: ineligibleAssertAuthData,
        prfFirst: validPrf32
      )
      let service = BackupPasskeyCoordinator(archiveClient: archive, authDriver: driver)
      await #expect(throws: BackupPasskeyError.backupIneligible) {
        _ = try await service.registerPasskey(
          accountDid: accountDid,
          displayName: "josh.uno",
          currentStatus: Self.makeStatus(archiveEstablished: true)
        )
      }
      #expect(archive.registerPasskeyCalls == 0)
    }
  }

  // MARK: - 6. Review Focus #5: Passkey-Only Rekey Receipt Restart Survival (Option 2A)

  private final class InMemoryKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    private func key(for query: [String: Any]) -> String {
      let service = query[kSecAttrService as String] as? String ?? ""
      let account = query[kSecAttrAccount as String] as? String ?? ""
      return "\(service)|\(account)"
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
      lock.lock()
      defer { lock.unlock() }
      let k = key(for: attributes)
      if storage[k] != nil { return errSecDuplicateItem }
      guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
      storage[k] = data
      return errSecSuccess
    }

    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) {
      lock.lock()
      defer { lock.unlock() }
      guard let data = storage[key(for: query)] else { return (errSecItemNotFound, nil) }
      return (errSecSuccess, data as CFData)
    }

    func update(_ query: [String: Any], _ attributesToUpdate: [String: Any]) -> OSStatus {
      lock.lock()
      defer { lock.unlock() }
      let k = key(for: query)
      guard storage[k] != nil else { return errSecItemNotFound }
      guard let data = attributesToUpdate[kSecValueData as String] as? Data else { return errSecParam }
      storage[k] = data
      return errSecSuccess
    }

    func delete(_ query: [String: Any]) -> OSStatus {
      lock.lock()
      defer { lock.unlock() }
      let removed = storage.removeValue(forKey: key(for: query))
      return removed == nil ? errSecItemNotFound : errSecSuccess
    }
  }

  /// A Keychain that refuses every write, as a locked or full Keychain does.
  private final class WriteRefusingKeychainBackend: KeychainBackend, @unchecked Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus { errSecInteractionNotAllowed }
    func copyMatching(_ query: [String: Any]) -> (OSStatus, AnyObject?) { (errSecItemNotFound, nil) }
    func update(_ query: [String: Any], _ attributesToUpdate: [String: Any]) -> OSStatus {
      errSecInteractionNotAllowed
    }
    func delete(_ query: [String: Any]) -> OSStatus { errSecItemNotFound }
  }

  @Test("A replacement recovery code is still shown when it cannot be stored after the server rotated")
  @MainActor
  func replacementRecoveryCodeSurvivesAFailedKeychainWrite() throws {
    let accountDid = "did:plc:rekeyedcodestore01"
    let suiteName = "EncryptedChatBackupsRekeyedCode-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let rotatedStatus = Self.makeStatus(
      archiveEstablished: true,
      hasRecoveryCode: true,
      recoveryNeedsAttention: true,
      recoveryGeneration: 3
    )
    let replacementCode = String(repeating: "ABCD", count: 10)
    let outcome = LabyrinthRevocationOutcome(
      status: rotatedStatus,
      rekeyedRecoveryCode: replacementCode,
      rekeyedPasskeyIds: []
    )
    let vm = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(archiveEstablished: true, hasRecoveryCode: true, recoveryGeneration: 2),
      keychainBackend: WriteRefusingKeychainBackend(),
      purgeDefaults: defaults
    )

    let result = try vm.handleRecoveryMethodRemovalOutcome(outcome, accountDid: accountDid, appState: nil)

    guard case .rekeyedRecoveryCode(let receipt) = result else {
      Issue.record("Expected .rekeyedRecoveryCode, got \(result)")
      return
    }
    #expect(receipt.recoveryCode == replacementCode)
    #expect(receipt.recoveryGeneration == 3)
    // The rotation is reflected and the only copy of the code is on screen.
    #expect(vm.status?.recoveryGeneration == 3)
    #expect(vm.recoveryCodeReceipt == receipt)
    #expect(vm.generatedRecoveryCode == replacementCode)
    #expect(vm.healthState == .attentionRequired(.recoveryCodeReceipt))
    #expect(vm.errorMessage?.contains("Save it now") == true)
  }

  @Test("A passkey-only rotation is still reported when its receipt cannot be stored")
  @MainActor
  func passkeyRekeyIsReportedWhenItsReceiptCannotBeStored() throws {
    let suiteName = "EncryptedChatBackupsPasskeyRekeyStore-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let rotatedStatus = Self.makeStatus(
      archiveEstablished: true,
      hasPasskeyPrf: true,
      recoveryNeedsAttention: true,
      recoveryGeneration: 3
    )
    let outcome = LabyrinthRevocationOutcome(
      status: rotatedStatus,
      rekeyedRecoveryCode: nil,
      rekeyedPasskeyIds: [Data([1, 2, 3])]
    )
    let vm = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(archiveEstablished: true, hasPasskeyPrf: true, recoveryGeneration: 2),
      keychainBackend: WriteRefusingKeychainBackend(),
      purgeDefaults: defaults
    )

    let result = try vm.handleRecoveryMethodRemovalOutcome(
      outcome,
      accountDid: "did:plc:passkeyrekeystore1",
      appState: nil
    )

    guard case .rekeyedPasskeys(let receipt) = result else {
      Issue.record("Expected .rekeyedPasskeys, got \(result)")
      return
    }
    #expect(receipt.recoveryGeneration == 3)
    #expect(vm.status?.recoveryGeneration == 3)
    #expect(vm.healthState == .attentionRequired(.passkeyRekey))
  }

  @Test("A backup status that could not be read is reported as unavailable, never as Ready to Back Up")
  @MainActor
  func unreadableStatusIsNotReadyToBackUp() {
    #expect(
      BackupHealthState.evaluate(
        hasCoordinator: true,
        isDeviceIdentityMismatch: false,
        isPendingDeviceApproval: false,
        status: nil,
        serverHasPasskey: false,
        revocationReceiptPresent: false,
        recoveryCodeReceiptPresent: false,
        passkeyRekeyReceiptPresent: false,
        hasUnversionedReceipt: false,
        hasStaleActiveMethod: false
      ) == .statusUnavailable
    )
    #expect(BackupHealthState.statusUnavailable.headline != BackupHealthState.settingUp.headline)

    let unknown = BackupHubViewModel(previewHasCoordinator: true, status: nil)
    #expect(unknown.healthState == .statusUnavailable)
    #expect(unknown.isStatusUnavailable)

    let known = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(backupEnabled: true, archiveEstablished: false)
    )
    #expect(known.healthState == .settingUp)
    #expect(!known.isStatusUnavailable)

    // With no chat coordinator there is no status to read.
    let off = BackupHubViewModel(previewHasCoordinator: false, status: nil)
    #expect(off.healthState == .unavailable)
    #expect(!off.isStatusUnavailable)
  }

  @Test("With several devices waiting, the approver chooses; Catbird never selects one for them")
  func approverSelectionIsNeverGuessed() {
    typealias Selection = PendingLinkSessionSelection

    // One waiting device is selected for the approver.
    #expect(Selection.selection(afterLoading: ["a"], previouslyWaiting: [], current: "") == "a")
    // Several waiting devices and nothing selected: nothing is selected.
    #expect(Selection.selection(afterLoading: ["a", "b"], previouslyWaiting: [], current: "") == "")
    #expect(Selection.needsExplicitChoice(waitingSessionIds: ["a", "b"], selectedSessionId: " "))
    // An explicit choice is kept across a reload.
    #expect(Selection.selection(afterLoading: ["a", "b"], previouslyWaiting: ["a", "b"], current: "b") == "b")
    #expect(!Selection.needsExplicitChoice(waitingSessionIds: ["a", "b"], selectedSessionId: "b"))
    // A chosen device that stopped waiting is cleared, not swapped for another (even if only one remains).
    #expect(Selection.selection(afterLoading: ["a", "c"], previouslyWaiting: ["a", "b"], current: "b") == "")
    #expect(Selection.selection(afterLoading: ["a"], previouslyWaiting: ["a", "b"], current: "b") == "")
    // A scanned or typed session ID that was never in the list is kept (even if discovery returns one other device).
    #expect(Selection.selection(afterLoading: ["a", "c"], previouslyWaiting: ["a", "b"], current: "typed") == "typed")
    #expect(Selection.selection(afterLoading: ["a"], previouslyWaiting: [], current: "typed") == "typed")
    #expect(Selection.selection(afterLoading: ["a"], previouslyWaiting: ["b"], current: "typed") == "typed")
    #expect(Selection.selection(afterLoading: [], previouslyWaiting: ["a"], current: "typed") == "typed")
    // Nothing waiting needs no choice.
    #expect(!Selection.needsExplicitChoice(waitingSessionIds: [], selectedSessionId: ""))
  }

  @Test("Review Focus #5: Passkey-only rekey survives restart, shows passkey confirmation (never 40-char code), and unblocks after ack")
  @MainActor
  func passkeyOnlyRekeySurvivesRestartAndUnblocksReplacementPasskey() async throws {
    let accountDid = "did:plc:passkeyrekeytest01"
    let keychain = InMemoryKeychainBackend()
    let suiteName = "EncryptedChatBackupsPasskeyRekey-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let rotatedStatus = Self.makeStatus(
      archiveEstablished: true,
      hasRecoveryCode: false,
      hasPasskeyPrf: false,
      recoveryNeedsAttention: true,
      recoveryGeneration: 3
    )
    let outcome = LabyrinthRevocationOutcome(
      status: rotatedStatus,
      rekeyedRecoveryCode: nil,
      rekeyedPasskeyIds: [Data([1, 2, 3])]
    )

    // 1. Removal persists PendingMLSPasskeyRekeyReceipt without ever creating a 40-char code receipt
    let initialVM = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(archiveEstablished: true, hasPasskeyPrf: true, recoveryGeneration: 2),
      keychainBackend: keychain,
      purgeDefaults: defaults
    )
    let removalResult = try initialVM.handleRecoveryMethodRemovalOutcome(
      outcome,
      accountDid: accountDid,
      appState: nil
    )
    guard case .rekeyedPasskeys(let persistedReceipt) = removalResult else {
      Issue.record("Expected .rekeyedPasskeys result, got \(removalResult)")
      return
    }
    #expect(persistedReceipt.recoveryGeneration == 3)
    #expect(persistedReceipt.rekeyedPasskeyCount == 1)
    #expect(initialVM.recoveryCodeReceipt == nil)
    #expect(initialVM.passkeyRekeyReceipt == persistedReceipt)

    // 2. Simulate app restart with a fresh BackupHubViewModel reading from Keychain storage
    let restartedVM = BackupHubViewModel(
      previewHasCoordinator: true,
      status: nil,
      keychainBackend: keychain,
      purgeDefaults: defaults
    )
    restartedVM.applyRecoveryStatus(rotatedStatus, accountDid: accountDid, appState: nil)
    #expect(restartedVM.passkeyRekeyReceipt == persistedReceipt)
    #expect(restartedVM.recoveryCodeReceipt == nil)
    #expect(restartedVM.healthState == .attentionRequired(.passkeyRekey))
    #expect(restartedVM.healthState.showsNotReadyBadge)
    #expect(restartedVM.healthState.headline.contains("Confirm Passkey Update"))
    #expect(restartedVM.hasUnacknowledgedRecoveryAttention)

    // 3. Acknowledge via Option 2A native ack -> clears Keychain receipt & transitions out of .attentionRequired
    var acknowledgedGeneration: UInt64?
    let clearedStatus = Self.makeStatus(
      archiveEstablished: true,
      hasRecoveryCode: false,
      hasPasskeyPrf: false,
      recoveryNeedsAttention: false,
      recoveryGeneration: 3
    )
    let ackOK = await restartedVM.acknowledgePasskeyRekey(
      accountDid: accountDid,
      appState: nil,
      nativeAcknowledger: { expectedGen in
        acknowledgedGeneration = expectedGen
        return clearedStatus
      }
    )
    #expect(ackOK)
    #expect(acknowledgedGeneration == 3)
    #expect(restartedVM.passkeyRekeyReceipt == nil)
    #expect(!restartedVM.hasUnacknowledgedRecoveryAttention)
    #expect(restartedVM.healthState == .needsProtection)
    #expect(!restartedVM.healthState.showsNotReadyBadge)
    #expect(
      try AppState.loadPendingMLSPasskeyRekeyReceipt(
        forDID: accountDid,
        backend: keychain,
        purgeDefaults: defaults
      ) == nil
    )
  }

  @Test("Start fresh clears old recovery receipts and transitions pending device to fresh unprotected backup")
  @MainActor
  func startFreshClearsReceiptsAndUpdatesHealthState() async throws {
    let accountDid = "did:plc:startfreshtest01"
    let didHash = try MLSAppGroupStorage.accountDidHash(for: accountDid)
    let keychain = InMemoryKeychainBackend()
    let suiteName = "EncryptedChatBackupsStartFresh-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    try AppState.storePendingMLSRecoveryCodeReceipt(
      .init(recoveryCode: "OLD-CODE", accountDidHash: didHash, recoveryGeneration: 2),
      backend: keychain,
      purgeDefaults: defaults
    )
    try AppState.storePendingMLSPasskeyRekeyReceipt(
      .init(recoveryGeneration: 3, rekeyedPasskeyCount: 1, accountDidHash: didHash),
      backend: keychain,
      purgeDefaults: defaults
    )

    let vm = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(
        archiveEstablished: false,
        hasRecoveryCode: false,
        hasPasskeyPrf: false,
        recoveryNeedsAttention: true,
        recoveryGeneration: 3
      ),
      isPendingDeviceApproval: true,
      approvalState: .noApprover(holdEndsAt: Date().addingTimeInterval(-3600)),
      keychainBackend: keychain,
      purgeDefaults: defaults
    )

    let freshStatus = LabyrinthBackupStatus(
      backupEnabled: true,
      archiveEstablished: true,
      mailboxSpaceUri: "at:space/\(accountDid)/mailbox",
      hasRecoveryCode: false,
      hasPasskeyPrf: false,
      recoveryNeedsAttention: false,
      recoveryGeneration: 0,
      epochSeq: 2,
      activeDeviceIds: ["dev-1"],
      recoveryMethodStale: false,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )

    let preResetRevision = vm.statusRefreshRevision
    let stalePreResetStatus = Self.makeStatus(
      archiveEstablished: true,
      hasRecoveryCode: true,
      hasPasskeyPrf: true,
      recoveryNeedsAttention: false,
      recoveryGeneration: 3
    )

    let outcome = await vm.startFreshBackup(
      appState: nil,
      accountDid: accountDid,
      runner: { freshStatus }
    )

    #expect(outcome != nil)
    #expect(vm.statusRefreshRevision > preResetRevision)
    #expect(vm.errorMessage == nil)
    #expect(vm.status == freshStatus)
    #expect(vm.status?.epochSeq == 2)
    #expect(!vm.isPendingDeviceApproval)
    #expect(vm.healthState == .needsProtection)

    // An overlapping refresh that started before Start Fresh must not restore the deleted backup's
    // higher recoveryGeneration (3) over the fresh unprotected backup (0).
    vm.applyRecoveryStatus(
      stalePreResetStatus,
      accountDid: accountDid,
      appState: nil,
      expectedRefreshRevision: preResetRevision
    )
    #expect(vm.status == freshStatus)
    #expect(vm.healthState == .needsProtection)
    #expect(vm.status?.recoveryGeneration == 0)
    #expect(vm.recoveryMethods.isEmpty)
    #expect(vm.recoveryCodeReceipt == nil)
    #expect(vm.passkeyRekeyReceipt == nil)
    #expect(
      try AppState.loadPendingMLSRecoveryCodeReceipt(
        forDID: accountDid,
        backend: keychain,
        purgeDefaults: defaults
      ) == nil
    )
    #expect(
      try AppState.loadPendingMLSPasskeyRekeyReceipt(
        forDID: accountDid,
        backend: keychain,
        purgeDefaults: defaults
      ) == nil
    )
  }

  @Test("Start fresh translates waiting-period and active-sibling server refusals into plain language without mutating state")
  @MainActor
  func startFreshErrorMappingAndFailClosedBehavior() async throws {
    let approver = DeviceApprovalPeer(
      deviceId: "dev-mac",
      displayName: "MacBook Pro",
      name: "MacBook Pro",
      addedAt: Date().addingTimeInterval(-86_400 * 10),
      lastActiveAt: Date().addingTimeInterval(-3600)
    )
    let holdDate = Date().addingTimeInterval(1800)
    let askApproverState = DeviceApprovalState.askApprover(approvers: [approver], selfApprovesAt: holdDate)

    let siblingError = CatbirdMLS.MlsError.Internal(
      message: "purgeMailbox refused (HTTP 401 NotAuthorized): active sibling device seen within 72h"
    )
    let siblingCopy = BackupHubViewModel.startFreshErrorMessage(for: siblingError, approvalState: askApproverState)
    #expect(siblingCopy.contains("active recently"))
    #expect(!siblingCopy.lowercased().contains("labyrinth"))
    #expect(!siblingCopy.lowercased().contains("epoch"))

    let holdError = CatbirdMLS.MlsError.Internal(
      message: "purgeMailbox refused (HTTP 401 NotAuthorized): pending device recovery hold is not complete"
    )
    let holdCopy = BackupHubViewModel.startFreshErrorMessage(for: holdError, approvalState: askApproverState)
    #expect(holdCopy.hasPrefix("Nothing was deleted."))
    #expect(holdCopy.contains("waiting period"))
    #expect(holdCopy.contains("MacBook Pro"))
    #expect(
      holdCopy.contains(
        DeviceApprovalCopy.formatted(holdDate, now: Date(), locale: .current, timeZone: .current)))
    #expect(!holdCopy.lowercased().contains("labyrinth"))

    let rawProtocolError = CatbirdMLS.MlsError.Internal(
      message: "deleteSpace failed before Labyrinth epoch 2 OwnerMailbox initialization"
    )
    let sanitizedCopy = BackupHubViewModel.startFreshErrorMessage(for: rawProtocolError, approvalState: nil)
    #expect(sanitizedCopy.contains("Couldn’t start a fresh backup"))
    #expect(!sanitizedCopy.lowercased().contains("labyrinth"))
    #expect(!sanitizedCopy.lowercased().contains("epoch"))
    #expect(!sanitizedCopy.lowercased().contains("ownermailbox"))
    #expect(!sanitizedCopy.lowercased().contains("deletespace"))

    let vm = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeStatus(archiveEstablished: false, hasRecoveryCode: false, hasPasskeyPrf: false),
      isPendingDeviceApproval: true,
      approvalState: askApproverState
    )
    let result = await vm.startFreshBackup(
      appState: nil,
      accountDid: "did:plc:startfreshrefused01",
      runner: { throw holdError }
    )
    #expect(result == nil)
    #expect(vm.errorMessage == holdCopy)
    #expect(vm.isPendingDeviceApproval)

    let prompt = StartFreshBackupPrompt(isPendingDeviceApproval: true, approvalState: askApproverState)
    #expect(prompt.message.contains("MacBook Pro"))
    #expect(!prompt.message.lowercased().contains("labyrinth"))
    #expect(!prompt.message.lowercased().contains("epoch"))
  }

  @Test("Start fresh offers no delete button until the waiting period ends")
  func startFreshPromptWaitsForTheHold() {
    let now = Date(timeIntervalSince1970: 1_795_000_000)
    let holdEnds = now.addingTimeInterval(23 * 3600)
    let when = DeviceApprovalCopy.formatted(holdEnds, now: now, locale: .current, timeZone: .current)
    let state = DeviceApprovalState.noApprover(holdEndsAt: holdEnds)

    let waiting = StartFreshBackupPrompt(isPendingDeviceApproval: true, approvalState: state, now: now)
    #expect(waiting.title.contains(when))
    #expect(waiting.message.contains("stays as it is"))
    #expect(!waiting.message.contains("permanently deletes"))
    #expect(waiting.destructiveTitle == nil)
    #expect(StartFreshBackupPrompt.waitingNote(for: state, now: now).contains(when))

    let done = StartFreshBackupPrompt(isPendingDeviceApproval: true, approvalState: state, now: holdEnds)
    #expect(done.message.contains("permanently deletes"))
    #expect(done.message.contains("can’t be undone"))
    #expect(done.destructiveTitle != nil)

    // An approved device, or one whose state hasn't loaded, isn't held back by the app.
    for prompt in [
      StartFreshBackupPrompt(isPendingDeviceApproval: false, approvalState: state, now: now),
      StartFreshBackupPrompt(isPendingDeviceApproval: true, approvalState: nil, now: now)
    ] {
      #expect(prompt.waitEndsAt == nil)
      #expect(prompt.message.contains("can’t be undone"))
      #expect(prompt.destructiveTitle != nil)
    }
    let unknown = StartFreshBackupPrompt.waitingNote(for: nil, now: now)
    #expect(unknown.contains("24 hours"))
    #expect(unknown.contains("an hour otherwise"))
  }

  @Test("Start fresh says nothing was deleted only when the server refused the deletion itself")
  func startFreshRefusalClaimsNothingDeletedOnlyForThePurge() {
    let state = DeviceApprovalState.noApprover(holdEndsAt: Date().addingTimeInterval(1800))
    let detail = "(HTTP 401 NotAuthorized): pending device recovery hold is not complete"
    let purge = BackupHubViewModel.startFreshErrorMessage(
      for: CatbirdMLS.MlsError.Internal(message: "purgeMailbox refused \(detail)"),
      approvalState: state
    )
    let publish = BackupHubViewModel.startFreshErrorMessage(
      for: CatbirdMLS.MlsError.Internal(message: "publishEpochHead refused \(detail)"),
      approvalState: state
    )
    #expect(purge.contains("Nothing was deleted"))
    #expect(!publish.contains("Nothing was deleted"))
    #expect(publish.contains("waiting period"))
  }

  @Test("A refused backup step on a pending device says when setup can finish instead of the raw refusal")
  func backupRefusalCopyNamesTheWaitingPeriod() {
    let refused = CatbirdMLS.MlsError.Internal(
      message: "Internal error: API error: labyrinth: store refused access"
    )
    let holdEnds = Date().addingTimeInterval(1800)

    let waiting = BackupHubViewModel.backupRefusalMessage(
      for: refused,
      approvalState: .noApprover(holdEndsAt: holdEnds),
      isPendingDeviceApproval: true
    )
    #expect(waiting?.contains("waiting period") == true)
    #expect(waiting?.contains(holdEnds.formatted(date: .omitted, time: .shortened)) == true)
    #expect(waiting?.lowercased().contains("labyrinth") == false)
    #expect(waiting?.lowercased().contains("refused access") == false)

    let approver = DeviceApprovalPeer(
      deviceId: "dev-mac",
      displayName: "MacBook Pro",
      name: "MacBook Pro",
      addedAt: Date().addingTimeInterval(-86_400 * 10),
      lastActiveAt: Date().addingTimeInterval(-3600)
    )
    let askApprover = BackupHubViewModel.backupRefusalMessage(
      for: refused,
      approvalState: .askApprover(approvers: [approver], selfApprovesAt: holdEnds),
      isPendingDeviceApproval: true
    )
    #expect(askApprover?.contains("MacBook Pro") == true)

    // Pending on the server even before the approval state has loaded.
    let unloaded = BackupHubViewModel.backupRefusalMessage(
      for: refused,
      approvalState: nil,
      isPendingDeviceApproval: true
    )
    #expect(unloaded?.contains("waiting to be approved") == true)

    let activeDevice = BackupHubViewModel.backupRefusalMessage(
      for: refused,
      approvalState: nil,
      isPendingDeviceApproval: false
    )
    #expect(activeDevice?.contains("didn’t accept this backup request") == true)
    #expect(activeDevice?.lowercased().contains("labyrinth") == false)

    let other = CatbirdMLS.MlsError.Internal(message: "The network connection was lost.")
    #expect(
      BackupHubViewModel.backupRefusalMessage(
        for: other,
        approvalState: .noApprover(holdEndsAt: holdEnds),
        isPendingDeviceApproval: true
      ) == nil
    )

    // Start fresh maps the same bare refusal to its waiting-period copy too.
    let startFresh = BackupHubViewModel.startFreshErrorMessage(
      for: refused,
      approvalState: .noApprover(holdEndsAt: holdEnds)
    )
    #expect(startFresh.contains("waiting period"))
    #expect(!startFresh.contains("Nothing was deleted"))
  }

  @Test("A removed device is told it was removed, not to keep waiting")
  func backupRefusalCopyNamesARemovedDevice() {
    let refused = CatbirdMLS.MlsError.Internal(
      message: "Internal error: API error: labyrinth: store refused access"
    )

    // The local flag still says pending: the device was removed while it waited.
    let removedWhileWaiting = BackupHubViewModel.backupRefusalMessage(
      for: refused,
      approvalState: .revoked,
      isPendingDeviceApproval: true
    )
    #expect(removedWhileWaiting == BackupHubViewModel.removedDeviceMessage)
    #expect(removedWhileWaiting?.contains("waiting") == false)
    #expect(removedWhileWaiting?.contains("Chat Checkup") == true)

    // The server's own reason wins even when the approval state has not loaded, and even
    // when the same error also carries a generic authorization word.
    let named = CatbirdMLS.MlsError.InvalidState(
      message: "NotAuthorized: service refused request: DeviceRevoked"
    )
    #expect(
      BackupHubViewModel.backupRefusalMessage(
        for: named,
        approvalState: nil,
        isPendingDeviceApproval: true
      ) == BackupHubViewModel.removedDeviceMessage
    )

    #expect(BackupHubViewModel.isBackupRefusal(refused))
    #expect(BackupHubViewModel.isBackupRefusal(named))
    #expect(
      !BackupHubViewModel.isBackupRefusal(
        CatbirdMLS.MlsError.Internal(message: "The network connection was lost.")
      )
    )
  }

  // MARK: - Recovery Code Two-Group Spot-Check

  private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
      self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  @Test("RecoveryCodeSpotCheck selects two distinct ascending indices across 10x4 groups")
  func recoveryCodeSpotCheckIndexSelection() {
    let code = "ABCD2345EFGH6789IJKL2345MNOP6789QRST2345"
    let expectedGroups = RecoveryCodeFormatting.format10x4Groups(code)
    #expect(expectedGroups.count == 10)

    var seenPairs: Set<String> = []
    for seed in UInt64(1)...UInt64(64) {
      var rng = SeededGenerator(seed: seed)
      let spotCheck = RecoveryCodeSpotCheck.makeRandom(for: code, using: &rng)
      #expect(spotCheck.groups == expectedGroups)
      #expect(spotCheck.firstIndex >= 0 && spotCheck.firstIndex < expectedGroups.count)
      #expect(spotCheck.secondIndex >= 0 && spotCheck.secondIndex < expectedGroups.count)
      #expect(spotCheck.firstIndex < spotCheck.secondIndex)
      #expect(spotCheck.firstGroupNumber == spotCheck.firstIndex + 1)
      #expect(spotCheck.secondGroupNumber == spotCheck.secondIndex + 1)
      #expect(spotCheck.firstExpectedChunk == expectedGroups[spotCheck.firstIndex])
      #expect(spotCheck.secondExpectedChunk == expectedGroups[spotCheck.secondIndex])
      seenPairs.insert("\(spotCheck.firstIndex)-\(spotCheck.secondIndex)")
    }
    #expect(seenPairs.count > 1)
  }

  @Test("RecoveryCodeSpotCheck matches normalized chunks and reports 4-char mismatches")
  func recoveryCodeSpotCheckMatchingAndValidation() throws {
    let code = "ABCD-2345-EFGH-6789-IJKL-2345-MNOP-6789-QRST-2345"
    let spotCheck = try #require(RecoveryCodeSpotCheck(code: code, firstIndex: 7, secondIndex: 2))

    // Indices are normalized to ascending order (Group 3 and Group 8).
    #expect(spotCheck.firstGroupNumber == 3)
    #expect(spotCheck.secondGroupNumber == 8)
    #expect(spotCheck.firstExpectedChunk == "EFGH")
    #expect(spotCheck.secondExpectedChunk == "6789")

    // Empty or partial input does not match and does not show a mismatch error yet.
    #expect(!spotCheck.isComplete(firstInput: "", secondInput: ""))
    #expect(spotCheck.mismatchMessage(firstInput: "EFG", secondInput: "678") == nil)

    // Case-insensitive and whitespace/dash-tolerant matching succeeds.
    #expect(spotCheck.isFirstMatch(" ef-gh "))
    #expect(spotCheck.isSecondMatch(" 67 89 "))
    #expect(spotCheck.isComplete(firstInput: "efgh", secondInput: "6789"))
    #expect(spotCheck.mismatchMessage(firstInput: "efgh", secondInput: "6789") == nil)

    // Only one matching group keeps completion false.
    #expect(!spotCheck.isComplete(firstInput: "EFGH", secondInput: "0000"))
    let secondWrong = try #require(
      spotCheck.mismatchMessage(firstInput: "EFGH", secondInput: "0000")
    )
    #expect(secondWrong.contains("Group 8"))
    #expect(!secondWrong.contains("Group 3"))

    let firstWrong = try #require(
      spotCheck.mismatchMessage(firstInput: "ZZZZ", secondInput: "6789")
    )
    #expect(firstWrong.contains("Group 3"))
    #expect(!firstWrong.contains("Group 8"))

    let bothWrong = try #require(
      spotCheck.mismatchMessage(firstInput: "ZZZZ", secondInput: "0000")
    )
    #expect(bothWrong.contains("Group 3"))
    #expect(bothWrong.contains("Group 8"))
  }

  @Test("RecoveryCodeSpotCheck rejects degenerate codes and invalid explicit indices")
  func recoveryCodeSpotCheckEdgeCases() {
    let validCode = "ABCD2345EFGH6789IJKL2345MNOP6789QRST2345"
    #expect(RecoveryCodeSpotCheck(code: validCode, firstIndex: 3, secondIndex: 3) == nil)
    #expect(RecoveryCodeSpotCheck(code: validCode, firstIndex: -1, secondIndex: 2) == nil)
    #expect(RecoveryCodeSpotCheck(code: validCode, firstIndex: 0, secondIndex: 10) == nil)
    #expect(RecoveryCodeSpotCheck(code: "ABCD", firstIndex: 0, secondIndex: 1) == nil)

    let emptySpotCheck = RecoveryCodeSpotCheck.makeRandom(for: "")
    #expect(!emptySpotCheck.isComplete(firstInput: "", secondInput: ""))
    #expect(emptySpotCheck.mismatchMessage(firstInput: "ABCD", secondInput: "EFGH") == nil)
  }
}
