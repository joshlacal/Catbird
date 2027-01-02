import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@Suite("MLS Sync & UX Fixes")
struct MLSSyncUXFixesTests {

  private static func makeBackupStatus(
    backupEnabled: Bool = true,
    archiveEstablished: Bool = false,
    hasRecoveryCode: Bool = false,
    hasPasskeyPrf: Bool = false
  ) -> LabyrinthBackupStatus {
    LabyrinthBackupStatus(
      backupEnabled: backupEnabled,
      archiveEstablished: archiveEstablished,
      mailboxSpaceUri: archiveEstablished ? "at:space/did:plc:test/mailbox" : "",
      hasRecoveryCode: hasRecoveryCode,
      hasPasskeyPrf: hasPasskeyPrf,
      recoveryNeedsAttention: false,
      recoveryGeneration: 1,
      epochSeq: archiveEstablished ? 1 : 0,
      activeDeviceIds: archiveEstablished ? ["device-1"] : [],
      recoveryMethodStale: false,
      rotationExclusions: [],
      pendingDirectoryEpoch: nil,
      directoryPublicationStalled: false,
      directoryPublicationRetryCount: 0,
      directoryPublicationError: nil
    )
  }

  // MARK: - Bug #1 & #3: Backup Diagnostics Error Formatting & #atproto_kem Status

  @Test("A legacy mailbox warning requires a matching owner and a missing space or epoch")
  func legacyMailboxWarning() {
    let legacy = "at:space/did:plc:owner/blue.catbird.labyrinth.mailbox/self"
    let current = "at:space/did:plc:owner/blue.catbird.partridge.mailbox/self"
    for resource in ["space", "epoch"] {
      let raw = "Internal error: API error: labyrinth: not found: \(resource)"
      let result = BackupDiagnosticErrorFormatter.format(
        rawMessage: raw, establishedMailbox: legacy, accountDID: "did:plc:owner"
      )
      #expect(result.summary.contains("earlier mailbox"))
      #expect(result.technicalDetail == raw)
      for (uri, did) in [(legacy, "did:plc:other"), (current, "did:plc:owner")] {
        #expect(
          BackupDiagnosticErrorFormatter.format(
            rawMessage: raw, establishedMailbox: uri, accountDID: did
          ) == BackupDiagnosticErrorFormatter.format(rawMessage: raw))
      }
    }
    for raw in ["labyrinth: forbidden", "labyrinth: malformed input: state truncated", "timeout"] {
      #expect(
        BackupDiagnosticErrorFormatter.format(
          rawMessage: raw, establishedMailbox: legacy, accountDID: "did:plc:owner"
        ) == BackupDiagnosticErrorFormatter.format(rawMessage: raw))
    }
  }

  @Test("An unreadable backup session warns against starting over and keeps the diagnostic")
  func unreadableBackupSessionFormatting() {
    for reason in ["state truncated", "ambiguous v4 state"] {
      let error = MlsError.Internal(message: "Internal error: API error: labyrinth: malformed input: \(reason)")
      let formatted = BackupDiagnosticErrorFormatter.format(error: error)
      #expect(formatted.summary.contains("on this device"))
      #expect(formatted.summary.contains("erase your existing backup"))
      #expect(!formatted.summary.contains(reason))
      #expect(formatted.technicalDetail?.contains(reason) == true)
      #expect(BackupHubViewModel.startFreshErrorMessage(for: error, approvalState: nil) == formatted.summary)
      #expect(BackupDiagnosticErrorFormatter.format(rawMessage: String(describing: error)) == formatted)
    }
  }

  @Test("A rejected recovery code names both causes, a typo and a replaced backup")
  func rejectedRecoveryCodeFormatting() {
    let error = MlsError.InvalidInput(message: "Invalid input: labyrinth: recovery code is invalid")
    let formatted = BackupDiagnosticErrorFormatter.format(error: error)
    #expect(formatted.summary.contains("typos"))
    #expect(formatted.summary.contains("fresh backup after saving this code"))
    #expect(!formatted.summary.lowercased().contains("labyrinth"))
    #expect(formatted.technicalDetail?.contains("recovery code is invalid") == true)
  }

  @Test("Missing #atproto_kem maps to friendly unavailable summary for both OperationNotSupported and legacy Internal errors")
  func missingAtprotoKemFormatting() {
    let newRustErr = MlsError.OperationNotSupported(
      message: "Operation not supported: LabyrinthMissingAtprotoKem: account DID document lacks #atproto_kem verification method"
    )
    let formattedNew = BackupDiagnosticErrorFormatter.format(error: newRustErr)
    #expect(BackupDiagnosticErrorFormatter.isMissingAtprotoKem(String(describing: newRustErr)))
    #expect(formattedNew.summary.contains("encryption key"))
    #expect(!formattedNew.summary.contains("OperationNotSupported"))
    #expect(!formattedNew.summary.contains("LabyrinthMissingAtprotoKem"))
    #expect(formattedNew.technicalDetail?.contains("LabyrinthMissingAtprotoKem") == true)

    let legacyRaw = "Internal(message: \"Internal error: native_space_writer_missing_atproto_kem: missing #atproto_kem on PDS\")"
    let formattedLegacy = BackupDiagnosticErrorFormatter.format(rawMessage: legacyRaw)
    #expect(BackupDiagnosticErrorFormatter.isMissingAtprotoKem(legacyRaw))
    #expect(formattedLegacy.summary == formattedNew.summary)
    #expect(!formattedLegacy.summary.contains("Internal(message:"))
    #expect(formattedLegacy.technicalDetail == legacyRaw)
  }

  @Test("Raw Rust FFI debug strings are unwrapped into clean user copy with preserved technicalDetail")
  func rustDebugStringsAreFormattedCleanly() {
    let existingHistoryRaw = "InvalidInput(message: \"Invalid input: account already has history; restore first or start fresh\")"
    let existingFormatted = BackupDiagnosticErrorFormatter.format(rawMessage: existingHistoryRaw)
    #expect(existingFormatted.summary.contains("already has an encrypted backup"))
    #expect(!existingFormatted.summary.contains("InvalidInput("))
    #expect(existingFormatted.technicalDetail == existingHistoryRaw)

    let rateLimitedRaw = "Internal(message: \"<conversation-inventory>: RateLimited\")"
    let rateLimitedFormatted = BackupDiagnosticErrorFormatter.format(rawMessage: rateLimitedRaw)
    #expect(rateLimitedFormatted.summary.contains("temporarily rate-limiting"))
    #expect(!rateLimitedFormatted.summary.contains("RateLimited"))
    #expect(rateLimitedFormatted.technicalDetail == rateLimitedRaw)

    let unknownRustRaw = "Internal(message: \"Internal error: sqlite busy on WAL write\")"
    let unknownFormatted = BackupDiagnosticErrorFormatter.format(rawMessage: unknownRustRaw)
    #expect(unknownFormatted.summary == "Sqlite busy on WAL write." || unknownFormatted.summary == "sqlite busy on WAL write.")
    #expect(!unknownFormatted.summary.contains("Internal(message:"))
    #expect(!unknownFormatted.summary.contains("Internal error:"))
    #expect(unknownFormatted.technicalDetail == unknownRustRaw)

    let leafMismatchRaw = "Cryptography(message: \"Cryptography error: sender archive prerequisite: storage backend error: chat device directory omits or revokes a live shared MLS group leaf (peer=did:plc:7nmnou7umkr46rp7u2hbd3nb, conversation=e0d42f5a, mismatch=omitted_from_ds)\")"
    let leafFormatted = BackupDiagnosticErrorFormatter.format(rawMessage: leafMismatchRaw)
    #expect(leafFormatted.summary.contains("another participant’s device directory"))
    #expect(!leafFormatted.summary.contains("Cryptography("))
    #expect(!leafFormatted.summary.contains("storage backend error"))
    #expect(!leafFormatted.summary.contains("did:plc:"))
    #expect(leafFormatted.technicalDetail == leafMismatchRaw)
  }

  @Test("Unenrolled MLS device signer maps to consistent friendly copy for both Recovery Code and Passkey")
  func unenrolledDeviceSignerFormatting() {
    let rawRust = MlsError.InvalidState(message: "MLS device signer is not enrolled")
    let formattedDirect = BackupDiagnosticErrorFormatter.format(error: rawRust)
    #expect(formattedDirect.summary.contains("isn’t enrolled for encrypted chats yet"))
    #expect(!formattedDirect.summary.contains("MLS device signer"))
    #expect(formattedDirect.technicalDetail?.contains("MLS device signer is not enrolled") == true)

    let wrappedPasskey = BackupPasskeyError.unreachableBackup(rawRust.localizedDescription)
    let formattedPasskey = BackupDiagnosticErrorFormatter.format(error: wrappedPasskey)
    #expect(formattedPasskey.summary == formattedDirect.summary)
    #expect(!formattedPasskey.summary.contains("couldn’t finish right now"))
  }

  @Test("BackupHubViewModel retries once after enrolling when MLS device signer is not enrolled")
  @MainActor
  func retryAfterEnrollingDeviceSignerRetriesOnce() async throws {
    var attempts = 0
    var enrollCalls = 0
    let result = try await BackupHubViewModel.retryAfterEnrollingDeviceSigner(
      operation: {
        attempts += 1
        if attempts == 1 {
          throw MlsError.InvalidState(message: "MLS device signer is not enrolled")
        }
        return "ok"
      },
      enroll: {
        enrollCalls += 1
        return .reenrolled
      }
    )
    #expect(result == "ok")
    #expect(attempts == 2)
    #expect(enrollCalls == 1)

    var failedEnrollCalls = 0
    do {
      _ = try await BackupHubViewModel.retryAfterEnrollingDeviceSigner(
        operation: {
          throw BackupPasskeyError.unreachableBackup(
            MlsError.InvalidState(message: "MLS device signer is not enrolled").localizedDescription
          )
        },
        enroll: {
          failedEnrollCalls += 1
          return .failed
        }
      )
      Issue.record("Expected error when re-enrollment fails")
    } catch {
      #expect(AppState.isUnenrolledSignerError(error))
      #expect(failedEnrollCalls == 1)
    }
  }

  @Test("BackupHealthState reports .backupUnsupportedOnServer instead of .settingUp or .needsProtection when #atproto_kem is missing")
  @MainActor
  func backupHealthStateReflectsUnavailableServerBackup() {
    let reason = "LabyrinthMissingAtprotoKem: DID doc lacks #atproto_kem"
    let evaluated = BackupHealthState.evaluate(
      hasCoordinator: true,
      isDeviceIdentityMismatch: false,
      isPendingDeviceApproval: false,
      status: Self.makeBackupStatus(backupEnabled: true, archiveEstablished: false),
      serverHasPasskey: false,
      revocationReceiptPresent: false,
      recoveryCodeReceiptPresent: false,
      passkeyRekeyReceiptPresent: false,
      hasUnversionedReceipt: false,
      hasStaleActiveMethod: false,
      backupUnavailableReason: reason
    )
    #expect(evaluated == .backupUnsupportedOnServer)
    #expect(evaluated.headline == "Backups Unavailable for This Account")
    #expect(evaluated.headline != "Ready to Back Up")

    // Cold-start BackupHubViewModel with backupUnavailableReason never shows "Ready to Back Up".
    let vmCold = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeBackupStatus(backupEnabled: true, archiveEstablished: false),
      backupUnavailableReason: reason
    )
    #expect(vmCold.isBackupUnsupportedOnServer)
    #expect(vmCold.healthState == .backupUnsupportedOnServer)
    #expect(vmCold.lastBackupAttemptLabel == "Unavailable for this account")
    #expect(vmCold.supportDetailsText(appState: nil).contains("Backup Availability: Unavailable"))

    // Fallback: even if only lastFlushOutcome recorded missing #atproto_kem, hub still flips out of "Ready to Back Up".
    let vmFromFlush = BackupHubViewModel(
      previewHasCoordinator: true,
      status: Self.makeBackupStatus(backupEnabled: true, archiveEstablished: false),
      lastFlushOutcome: MLSBackupFlushOutcome(
        failure: "OperationNotSupported(message: \"LabyrinthMissingAtprotoKem\")",
        date: Date()
      )
    )
    #expect(vmFromFlush.isBackupUnsupportedOnServer)
    #expect(vmFromFlush.healthState == .backupUnsupportedOnServer)
  }

  // MARK: - Bug #3: Group Removal Detection & StaleCoordinates Formatting

  @Test("isLocalAccountRemoved detects removal only from non-empty authoritative rosters")
  func localAccountRemovalDetection() {
    let selfDID = "did:plc:selfuser1234567890abcd"
    let peerA = "did:plc:peera1234567890abcdefg"
    let peerB = "did:plc:peerb1234567890abcdefg"

    // Nil or empty roster never falsely flags removal.
    #expect(!MLSConversationDataSource.isLocalAccountRemoved(members: nil, currentUserDID: selfDID))
    #expect(!MLSConversationDataSource.isLocalAccountRemoved(members: [], currentUserDID: selfDID))

    // Still present (either bare DID or device-qualified credential DID) -> not removed.
    #expect(!MLSConversationDataSource.isLocalAccountRemoved(members: [selfDID], currentUserDID: selfDID))
    #expect(!MLSConversationDataSource.isLocalAccountRemoved(members: [peerA, "\(selfDID)#device-1"], currentUserDID: selfDID))

    // Non-empty roster without local account -> removed.
    #expect(MLSConversationDataSource.isLocalAccountRemoved(members: [peerA, peerB], currentUserDID: selfDID))
    #expect(MLSConversationDataSource.isLocalAccountRemoved(members: [peerA], currentUserDID: selfDID))
  }

  @Test("MLSConversationDataSource blocks sending and updates composer placeholder when removed, and restores on re-add")
  @MainActor
  func dataSourceRemovalAndRejoinTransitions() async {
    let selfDID = "did:plc:selfuser1234567890abcd"
    let peerA = "did:plc:peera1234567890abcdefg"
    let peerB = "did:plc:peerb1234567890abcdefg"
    let performer = MLSMessageActionPerformer(edit: { _, _, _ in }, unsend: { _, _ in })
    let ds = MLSConversationDataSource(
      conversationId: "00000000-0000-4000-8000-000000000099",
      currentUserDID: selfDID,
      appState: nil,
      actionPerformer: performer
    )
    ds.setActionConsentForTesting(resolved: true, pending: false)

    ds.updateMembers([selfDID, peerA, peerB])
    #expect(!ds.isRemovedFromGroup)
    #expect(!ds.isSendBlockedByRecovery)
    #expect(ds.isGroupConversation)

    // Admin removes local account -> composer disabled, failed-send Retry hidden, and placeholder explains why.
    ds.updateMembers([peerA, peerB])
    #expect(ds.isRemovedFromGroup)
    #expect(ds.isSendBlockedByRecovery)
    #expect(!ds.canRetryFailedSends)
    #expect(ds.conversationRecoveryState == .deviceRemoved)
    #expect(ds.composerPlaceholder == "You’re no longer in this group")

    // Retry is a no-op while removed and render signature invalidates so cells hide Retry.
    let pendingID = ds.beginPendingSend(text: "Message after removal", embed: nil)
    ds.failPendingSend(id: pendingID, reason: "You were removed from this group.")
    await ds.retryFailedSend(pendingID: pendingID)
    #expect(ds.pendingSends.count == 1)
    let retrySig = UnifiedChatRenderSignature.rowSignature(
      messageSignature: "m",
      position: .single,
      ownsStatusLine: true,
      isGroupConversation: true,
      isTimeExpanded: false,
      canRetryFailedSends: true
    )
    let noRetrySig = UnifiedChatRenderSignature.rowSignature(
      messageSignature: "m",
      position: .single,
      ownsStatusLine: true,
      isGroupConversation: true,
      isTimeExpanded: false,
      canRetryFailedSends: false
    )
    #expect(retrySig != noRetrySig)

    // Re-added to the group -> composer and Retry re-enabled cleanly.
    ds.updateMembers([selfDID, peerA, peerB])
    #expect(!ds.isRemovedFromGroup)
    #expect(!ds.isSendBlockedByRecovery)
    #expect(ds.canRetryFailedSends)
    #expect(ds.conversationRecoveryState == .healthy)
  }

  @Test("StaleCoordinates and removal service errors map to plain user text without leaking raw codes")
  func staleCoordinatesAndRemovalErrorFormatting() {
    let staleErr = MlsError.InvalidState(message: "Invalid state: StaleCoordinates")
    #expect(MLSConversationDataSource.isStaleCoordinatesOrRemovalError(staleErr))
    let staleText = ChatFailureMessage.text(for: staleErr, context: .sendMessage)
    #expect(!staleText.contains("StaleCoordinates"))
    #expect(!staleText.contains("Invalid state"))
    #expect(staleText.contains("membership or encryption state"))

    let notMemberErr = MlsError.InvalidState(message: "Invalid state: NotAMember")
    #expect(MLSConversationDataSource.isStaleCoordinatesOrRemovalError(notMemberErr))
    let notMemberText = ChatFailureMessage.text(for: notMemberErr, context: .sendMessage)
    #expect(notMemberText.contains("no longer a member"))
    #expect(!notMemberText.contains("NotAMember"))
  }

  // MARK: - Bug #2: AppNavigationManager targetMLSConversationId Parity

  @Test("AppNavigationManager targetMLSConversationId clears chatRootRequestID and is consumed once")
  @MainActor
  func targetMLSConversationIdNavigationParity() {
    let manager = AppNavigationManager()
    let convoID = "00000000-0000-4000-8000-000000000042"

    manager.requestChatRoot()
    #expect(manager.chatRootRequestID != nil)

    manager.navigate(to: .mlsConversation(convoID), in: AppNavigationManager.chatTabIndex)
    #expect(manager.chatRootRequestID == nil)
    #expect(manager.targetMLSConversationId == convoID)
    #expect(manager.consumeTargetMLSConversation() == convoID)
    #expect(manager.targetMLSConversationId == nil)
    #expect(manager.consumeTargetMLSConversation() == nil)

    // requestChatRoot clears any pending MLS conversation target.
    manager.targetMLSConversationId = convoID
    manager.requestChatRoot()
    #expect(manager.targetMLSConversationId == nil)
    #expect(manager.consumeChatRootRequest())
  }

  @Test("MLSRealtimeSubscriptionTicket and reconnect backoff enforce wss:// and RateLimited pacing")
  @MainActor
  func realtimeTicketParsingAndBackoff() throws {
    let ticketJSON = """
      {
        "wsUrl": "wss://chat.catbird.blue/xrpc/blue.catbird.chat.subscribeEvents?ticket=t1&cursor=7",
        "cursor": "7"
      }
      """
    let ticket = try MLSRealtimeSubscriptionTicket.parse(fromJSON: ticketJSON)
    #expect(ticket.wsURL.scheme == "wss")
    #expect(ticket.cursor == "7")
    #expect(MLSRealtimeStreamController.reconnectDelay(consecutiveFailures: 1, isRateLimited: true) == .seconds(30))
    #expect(MLSRealtimeStreamController.reconnectDelay(consecutiveFailures: 1, isRateLimited: false) == .seconds(1))
  }

  // MARK: - Bug #7: KeyPackage Replenishment Policy Parity

  @Test("MLSKeyPackageReplenishmentPolicy aligns with ChatCheckup lowKeyPackageCount and E2E refresh targets")
  func keyPackageReplenishmentPolicyParity() {
    #expect(MLSKeyPackageReplenishmentPolicy.defaultLowWaterThreshold == UInt64(ChatCheckup.lowKeyPackageCount))
    #expect(MLSKeyPackageReplenishmentPolicy.uploadCount(available: 0) == 20)
    #expect(MLSKeyPackageReplenishmentPolicy.uploadCount(available: 4) == 16)
    #expect(MLSKeyPackageReplenishmentPolicy.uploadCount(available: 10) == 0)
    #expect(MLSKeyPackageReplenishmentPolicy.uploadCount(
      available: 4,
      lowWaterThreshold: 25,
      targetCount: 25,
      force: true,
      minimumUploadCountWhenForced: 4
    ) == 21)
    #expect(MLSKeyPackageReplenishmentPolicy.uploadCount(
      available: 25,
      lowWaterThreshold: 25,
      targetCount: 25,
      force: true,
      minimumUploadCountWhenForced: 4
    ) == 4)
  }
}
