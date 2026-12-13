import OSLog
import SwiftUI

extension AccountDeletionSheet {
  var isVerifiedNotEnrolledInChat: Bool {
    chatPreflightState == .notEnrolled
  }

  var hasInvalidConfirmationToken: Bool {
    let trimmed = deletionConfirmationToken.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && !AccountDeletionConfirmationCode.isValid(deletionConfirmationToken)
  }

  var canProceedWithChatPreflight: Bool {
    guard !isCheckingChatPreflight else { return false }
    switch chatPreflightState {
    case .notEnrolled, .approvedOnThisDevice:
      return true
    case .requiresDeviceApproval, .verificationUnavailable, .none:
      return false
    }
  }

  var deactivateNoticeMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return """
        Deactivating hides your profile and posts without losing your handle or social graph. \
        You can reactivate anytime by signing back in.
        """
    }
    return """
      Deactivating hides your profile and posts without losing your handle, social graph, or \
      encrypted chat backups. You can reactivate anytime by signing back in.
      """
  }

  var deactivateConfirmationMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return """
        Your profile, posts, and feeds will be temporarily hidden. Your handle and social graph \
        stay intact, and you can reactivate anytime by signing back in.
        """
    }
    return """
      Your profile, posts, and feeds will be temporarily hidden. Your handle, social graph, and \
      encrypted chat backups stay intact, and you can reactivate anytime by signing back in.
      """
  }

  var permanentDeletionFooterText: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return """
        Your password is verified directly with your hosting provider in memory and is never saved. \
        Deleting permanently removes your profile, posts, and local Catbird data.
        """
    }
    return """
      Your password is verified directly with your hosting provider in memory and is never saved. \
      Deleting your hosted account permanently removes your profile, posts, social graph, and all \
      Catbird encrypted chat data.
      """
  }

  var permanentDeletionConfirmationMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return """
        This permanently deletes your Bluesky account, removes Circles you own and your Circle posts, \
        and erases local Catbird data once your hosting provider confirms deletion. \
        This cannot be undone.
        """
    }
    return """
      This permanently deletes your Bluesky account, removes Circles you own and your Circle posts, \
      and erases all encrypted chat backups and local Catbird data once your hosting provider \
      confirms deletion. This cannot be undone.
      """
  }

  var eraseCatbirdDataFooterText: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return """
        Erase everything Catbird holds for this account on Catbird’s servers and on this device: \
        your sign-in with Catbird’s servers, notification registrations, drafts, local settings, \
        and the Circle keys stored on this device. Your Bluesky account and posts are not deleted.
        """
    }
    return """
      Erase everything Catbird holds for this account on Catbird’s servers and on this device: \
      encrypted chat data, your sign-in with Catbird’s servers, notification registrations, drafts, \
      local settings, and the Circle keys stored on this device. Your Bluesky account and posts \
      are not deleted.
      """
  }

  var eraseCatbirdDataConfirmationMessage: LocalizedStringKey {
    if isVerifiedNotEnrolledInChat {
      return """
        This ends your sign-in with Catbird’s servers, stops push notifications, removes all drafts, \
        local settings and Circle keys on this device, and signs you out.
        """
    }
    return """
      This erases your encrypted chat data stored with Catbird, ends your sign-in with Catbird’s \
      servers, stops push notifications, removes all drafts, local settings and Circle keys on \
      this device, and signs you out.
      """
  }

  @ViewBuilder
  func chatPreflightBanner(for purpose: AccountDeletionTarget.Purpose) -> some View {
    if isCheckingChatPreflight && chatPreflightState == nil {
      chatPreflightCheckingRow
    } else {
      switch chatPreflightState {
      case .notEnrolled:
        chatPreflightNotEnrolledRow(for: purpose)
      case .requiresDeviceApproval:
        chatPreflightRequiresApprovalNotice(for: purpose)
      case .verificationUnavailable:
        chatPreflightUnavailableNotice(for: purpose)
      case .approvedOnThisDevice, .none:
        EmptyView()
      }
    }
  }

  func retryChatPreflight() {
    guard isCurrentAccount, !isCheckingChatPreflight else { return }
    preflightTask?.cancel()
    preflightTask = Task { @MainActor in
      await resolveChatEnrollmentPreflight()
    }
  }

  func resolveChatEnrollmentPreflight() async {
    let target = flow.target
    guard isCurrentAccount else {
      chatPreflightState = nil
      return
    }
    let originatingAppState = appState
    isCheckingChatPreflight = true
    defer { isCheckingChatPreflight = false }

    let result = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: target.did,
      appStateOverride: originatingAppState,
      clientOverride: originatingAppState.atProtoClient
    )
    guard !Task.isCancelled,
      SettingsAccountBoundary.isCurrent(target.did, revision: target.accountRevision)
    else {
      return
    }
    chatPreflightState = result
  }

  func handlePermanentDeletionFailure(_ error: Error) {
    Logger(subsystem: "blue.catbird", category: "AccountDeletion")
      .error("Failed to perform permanent account deletion: \(error.localizedDescription, privacy: .public)")
    if let err = error as? PDSDirectDeletionError {
      if case .authFactorTokenRequired = err {
        requiresAuthFactorToken = true
      }
      permanentDeletionError = UserFacingError.message(for: err)
    } else {
      permanentDeletionError = Self.describePermanentDeletionError(error)
    }
    isDeletingHostedAccount = false
  }

  private var chatPreflightCheckingRow: some View {
    HStack(spacing: Space.sm) {
      ProgressView()
      Text("Checking Encrypted Chat status…")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .accessibilityIdentifier("AccountDeletion.ChatPreflightChecking")
  }

  private func chatPreflightNotEnrolledRow(for purpose: AccountDeletionTarget.Purpose) -> some View {
    HStack(alignment: .top, spacing: Space.sm) {
      Image(systemName: "checkmark.circle.fill")
        .foregroundStyle(CatbirdTone.success.color(in: catbirdTheme))
        .accessibilityHidden(true)
      Text(
        purpose == .eraseCatbirdData
          ? "Encrypted Chat not active on this account. Ready to erase directly."
          : "Encrypted Chat not active on this account. Ready to delete directly."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .accessibilityIdentifier("AccountDeletion.ChatPreflightNotEnrolled")
  }

  private func chatPreflightRequiresApprovalNotice(
    for purpose: AccountDeletionTarget.Purpose
  ) -> some View {
    let message: LocalizedStringKey =
      if purpose == .eraseCatbirdData {
        """
        This account has Encrypted Chat enabled on another device. Approve this device in \
        Encrypted Chat or erase from an approved device before continuing.
        """
      } else {
        """
        This account has Encrypted Chat enabled on another device. Approve this device in \
        Encrypted Chat or delete your account from an approved device before continuing.
        """
      }
    return CatbirdNotice(
      tone: .warning,
      title: "Encrypted Chat Approval Required",
      message: message,
      actionTitle: "Check Again",
      action: { retryChatPreflight() }
    )
    .disabled(!isCurrentAccount || isCheckingChatPreflight)
    .accessibilityIdentifier("AccountDeletion.ChatPreflightRequiresApproval")
  }

  private func chatPreflightUnavailableNotice(
    for purpose: AccountDeletionTarget.Purpose
  ) -> some View {
    let message: LocalizedStringKey =
      if purpose == .eraseCatbirdData {
        """
        Catbird couldn’t check whether this account has Encrypted Chat devices right now. \
        Check your connection and retry, or erase local device data only.
        """
      } else {
        """
        Catbird couldn’t check whether this account has Encrypted Chat devices right now. \
        Check your connection and retry before deleting your account.
        """
      }
    return CatbirdNotice(
      tone: .warning,
      title: "Couldn’t Verify Encrypted Chat Status",
      message: message,
      actionTitle: "Retry",
      action: { retryChatPreflight() }
    )
    .disabled(!isCurrentAccount || isCheckingChatPreflight)
    .accessibilityIdentifier("AccountDeletion.ChatPreflightUnavailable")
  }
}
