import Foundation
import Testing

@testable import Catbird

@Suite("Account switcher support sheet and retry classification")
@MainActor
struct AccountSwitcherSupportRetryTests {
  private let targetDID = "did:plc:alice000000000000000000"

  // MARK: - AccountSwitchOutcome Classification

  @Test("Retryable switch outcomes capture a switchAccount retry target")
  func retryableSwitchOutcomesCaptureTarget() throws {
    let failed = try #require(
      AccountSwitcherError.fromSwitchOutcome(
        .failed("Network connection timed out."),
        targetDID: targetDID
      )
    )
    #expect(failed.message == "Network connection timed out.")
    #expect(failed.retryTarget == .switchAccount(did: targetDID))

    let busy = try #require(
      AccountSwitcherError.fromSwitchOutcome(.busy, targetDID: targetDID)
    )
    #expect(!busy.message.isEmpty)
    #expect(busy.retryTarget == .switchAccount(did: targetDID))
  }

  @Test("Non-retryable switch outcomes omit a retry target")
  func nonRetryableSwitchOutcomesOmitTarget() throws {
    let blocked = try #require(
      AccountSwitcherError.fromSwitchOutcome(
        .blockedBySettings("Finish saving settings before switching accounts."),
        targetDID: targetDID
      )
    )
    #expect(blocked.message == "Finish saving settings before switching accounts.")
    #expect(blocked.retryTarget == nil)

    let draftTransferExpired = try #require(
      AccountSwitcherError.fromSwitchOutcome(
        .needsReauthentication(accountDID: targetDID),
        targetDID: targetDID,
        hasComposerTransfer: true
      )
    )
    #expect(!draftTransferExpired.message.isEmpty)
    #expect(draftTransferExpired.retryTarget == nil)
  }

  @Test("Non-error switch outcomes produce no inline error")
  func nonErrorSwitchOutcomesProduceNoError() {
    #expect(
      AccountSwitcherError.fromSwitchOutcome(
        .switched(accountDID: targetDID, reopenID: nil),
        targetDID: targetDID
      ) == nil
    )
    #expect(
      AccountSwitcherError.fromSwitchOutcome(.unchanged, targetDID: targetDID) == nil
    )
    #expect(
      AccountSwitcherError.fromSwitchOutcome(.cancelled, targetDID: targetDID) == nil
    )
    #expect(
      AccountSwitcherError.fromSwitchOutcome(
        .needsReauthentication(accountDID: targetDID),
        targetDID: targetDID,
        hasComposerTransfer: false
      ) == nil
    )
  }

  // MARK: - AccountReauthentication.Result Classification

  @Test("Failed and wrong-account re-authentication capture a reauthenticate retry target")
  func retryableReauthenticationResultsCaptureTarget() throws {
    let failed = try #require(
      AccountSwitcherError.fromReauthenticationResult(
        .failed("Signing in took too long. Try again."),
        targetDID: targetDID,
        hasLoginHandle: true
      )
    )
    #expect(failed.message == "Signing in took too long. Try again.")
    #expect(failed.retryTarget == .reauthenticate(did: targetDID))

    let wrongAccount = try #require(
      AccountSwitcherError.fromReauthenticationResult(
        .signedInToDifferentAccount,
        targetDID: targetDID,
        hasLoginHandle: true
      )
    )
    #expect(!wrongAccount.message.isEmpty)
    #expect(wrongAccount.retryTarget == .reauthenticate(did: targetDID))
  }

  @Test("A missing login handle does not offer another browser request")
  func missingHandleDisablesReauthenticationRetry() throws {
    let failed = try #require(
      AccountSwitcherError.fromReauthenticationResult(
        .failed("Remove the account and add it again."),
        targetDID: targetDID,
        hasLoginHandle: false
      )
    )
    #expect(!failed.message.isEmpty)
    #expect(failed.retryTarget == nil)
    let wrongAccount = try #require(
      AccountSwitcherError.fromReauthenticationResult(
        .signedInToDifferentAccount,
        targetDID: targetDID,
        hasLoginHandle: false
      )
    )
    #expect(wrongAccount.retryTarget == nil)
  }

  @Test("Successful and cancelled re-authentication produce no inline error")
  func nonErrorReauthenticationResultsProduceNoError() {
    #expect(
      AccountSwitcherError.fromReauthenticationResult(
        .signedIn(did: targetDID),
        targetDID: targetDID,
        hasLoginHandle: true
      ) == nil
    )
    #expect(
      AccountSwitcherError.fromReauthenticationResult(
        .cancelled,
        targetDID: targetDID,
        hasLoginHandle: true
      ) == nil
    )
  }

  // MARK: - Support Sheet Prefill Redaction

  @Test("Shared support sheet request trims whitespace and redacts DIDs, handles, emails, and tokens")
  func supportSheetRedactsPrefilledErrorContext() {
    let fakeToken = ["oauth", "access", "secret", "987654321"].joined(separator: "_")
    let rawContext = """
        Couldn't sign in to @maya.bsky.social (\(targetDID)) for maya@example.com with Authorization: Bearer \(fakeToken)
      """
    let request = AuthSupportSheetRequest(initialContext: rawContext)

    #expect(!request.initialNotes.contains(targetDID))
    #expect(!request.initialNotes.contains("@maya.bsky.social"))
    #expect(!request.initialNotes.contains("maya@example.com"))
    #expect(!request.initialNotes.contains(fakeToken))
    #expect(request.initialNotes.contains("did:redacted"))
    #expect(request.initialNotes.contains("[REDACTED_HANDLE]"))
    #expect(request.initialNotes.contains("[REDACTED_EMAIL]"))
    #expect(request.initialNotes.contains("[REDACTED]"))
  }

  @Test("Shared support sheet request produces empty notes for nil or blank context")
  func supportSheetHandlesEmptyContext() {
    #expect(AuthSupportSheetRequest(initialContext: nil).initialNotes.isEmpty)
    #expect(AuthSupportSheetRequest(initialContext: "   \n\t  ").initialNotes.isEmpty)
  }
}
