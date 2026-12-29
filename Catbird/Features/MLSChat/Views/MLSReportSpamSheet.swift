import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import SwiftUI

/// Reports an encrypted chat to Catbird's moderation service (Ozone) through
/// the reporter's PDS. Like Signal, the report names the account, the
/// conversation and, when one was picked, the message by id, plus a reason
/// category. It never carries message text and has no free-text box.
struct MLSReportSpamSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let conversationId: String
  let reportedDid: String
  let reportedDisplayName: String
  /// The reported message, when the report started from a message.
  let messageId: String?
  let apiClient: MLSAPIClient?
  let client: ATProtoClient?
  let onConversationLeft: (() -> Void)?

  @State private var isSubmitting = false
  @State private var isSubmitted = false
  @State private var errorMessage: String?

  @State private var isBlockingSender = false
  @State private var didBlockSender = false
  @State private var showingBlockConfirmation = false

  @State private var isLeavingConversation = false
  @State private var didLeaveConversation = false
  @State private var showingLeaveConfirmation = false
  @State private var didDeliverLeaveCallback = false
  @State private var followUpError: String?

  init(
    conversationId: String,
    reportedDid: String,
    reportedDisplayName: String,
    messageId: String? = nil,
    apiClient: MLSAPIClient? = nil,
    client: ATProtoClient? = nil,
    onConversationLeft: (() -> Void)? = nil
  ) {
    self.conversationId = conversationId
    self.reportedDid = reportedDid
    self.reportedDisplayName = reportedDisplayName
    self.messageId = messageId
    self.apiClient = apiClient
    self.client = client
    self.onConversationLeft = onConversationLeft
  }

  private var navigationTitle: String {
    messageId == nil
      ? String(localized: "Report Account", comment: "Navigation title for reporting an encrypted chat participant")
      : String(localized: "Report Message", comment: "Navigation title for reporting an encrypted chat message")
  }

  private var safetyOptions: PrivateReportSafetyPolicy.MLSOptions {
    PrivateReportSafetyPolicy.mlsOptions(
      currentUserDID: appState.userDID,
      reportedDID: reportedDid,
      conversationID: conversationId
    )
  }

  private var confirmationMessage: String {
    let reassurance = String(
      localized: "Reports include metadata only and never share message content.",
      comment: "Metadata-only reassurance shown after submitting an encrypted chat report"
    )
    return "\(CatbirdModeration.sent) \(reassurance)"
  }

  private var safetyActions: [PrivateReportSafetyAction] {
    let options = safetyOptions
    guard options.hasAnyAction else { return [] }
    var items: [PrivateReportSafetyAction] = []
    if options.canBlockSender {
      items.append(
        PrivateReportSafetyAction(
          id: "block-sender",
          title: String(
            localized: "Block \(reportedDisplayName)",
            comment: "Post-report action to block the reported encrypted chat sender"
          ),
          completedTitle: String(
            localized: "Blocked \(reportedDisplayName)",
            comment: "Post-report confirmation after blocking the reported encrypted chat sender"
          ),
          systemImage: "person.crop.circle.badge.xmark",
          role: .destructive,
          isLoading: isBlockingSender,
          isCompleted: didBlockSender,
          accessibilityHint: String(
            localized: "Blocks this account and declines pending encrypted chat requests",
            comment: "VoiceOver hint for blocking a reported encrypted chat sender"
          )
        ) {
          showingBlockConfirmation = true
        }
      )
    }

    if options.canLeaveConversation {
      items.append(
        PrivateReportSafetyAction(
          id: "leave-chat",
          title: String(
            localized: "Leave Encrypted Chat",
            comment: "Post-report action to leave the reported encrypted conversation"
          ),
          completedTitle: String(
            localized: "Left Encrypted Chat",
            comment: "Post-report confirmation after leaving the reported encrypted conversation"
          ),
          systemImage: "rectangle.portrait.and.arrow.right",
          role: .destructive,
          isLoading: isLeavingConversation,
          isCompleted: didLeaveConversation,
          accessibilityHint: String(
            localized: "Leaves this encrypted chat and removes cached images from this device",
            comment: "VoiceOver hint for leaving a reported encrypted conversation"
          )
        ) {
          showingLeaveConfirmation = true
        }
      )
    }
    return items
  }

  var body: some View {
    NavigationStack {
      if isSubmitted {
        PrivateReportSubmittedView(
          confirmationMessage: confirmationMessage,
          actions: safetyActions,
          actionsFooter: PrivateReportSafetyPolicy.mlsFooter(for: safetyOptions),
          errorMessage: followUpError,
          onDone: { finishReportFlow() }
        )
        .navigationTitle(navigationTitle)
        .toolbarTitleDisplayMode(.inline)
      } else {
        ChatReportFormView(
          title: navigationTitle,
          subtitle: reportedDisplayName,
          isSubmitting: isSubmitting,
          errorMessage: errorMessage,
          onSubmit: { reason, _ in
            Task { await submitReport(reason: reason) }
          },
          onCancel: { dismiss() },
          showsDetails: false,
          footnote: CatbirdModeration.whatIsShared
        )
      }
    }
    .alert(
      String(
        localized: "Block \(reportedDisplayName)?",
        comment: "Confirmation alert title before blocking a reported encrypted chat sender"
      ),
      isPresented: $showingBlockConfirmation
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Block", role: .destructive) {
        Task { await blockSender() }
      }
    } message: {
      Text(
        "Blocking prevents all interaction on Bluesky and declines pending encrypted chat requests from this account."
      )
    }
    .alert(
      String(
        localized: "Leave Encrypted Chat?",
        comment: "Confirmation alert title before leaving a reported encrypted chat"
      ),
      isPresented: $showingLeaveConfirmation
    ) {
      Button("Cancel", role: .cancel) {}
      Button("Leave Chat", role: .destructive) {
        Task { await leaveConversation() }
      }
    } message: {
      Text(
        "You will leave this encrypted conversation and cached images for this account will be cleared."
      )
    }
    .onDisappear {
      deliverLeaveCallbackIfNeeded()
    }
  }
}

extension MLSReportSpamSheet {
  @MainActor
  private func submitReport(reason: ComAtprotoModerationDefs.ReasonType) async {
    guard let serviceDID = CatbirdModeration.serviceDID else {
      errorMessage = CatbirdModeration.notConfigured
      return
    }
    guard let activeClient = apiClient?.client ?? client ?? appState.atProtoClient else {
      errorMessage = String(
        localized: "Reporting is unavailable while offline.",
        comment: "Error when submitting a moderation report without a network client"
      )
      return
    }
    isSubmitting = true
    errorMessage = nil
    defer { isSubmitting = false }
    do {
      let subject = try CatbirdModeration.chatSubject(
        senderDID: reportedDid, conversationID: conversationId, messageID: messageId
      )
      let sent = try await ReportingService(client: activeClient).submitReport(
        subject: subject,
        reasonType: reason,
        reason: CatbirdModeration.chatReason,
        labelerDid: serviceDID
      )
      guard sent else {
        errorMessage = String(
          localized: "Couldn’t send the report. Please try again.",
          comment: "Error message when submitting a chat report fails"
        )
        return
      }
      isSubmitted = true
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLSReportSpam")
        .error("Failed to submit encrypted chat report: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "send this report",
          comment: "Action phrase when submitting an encrypted chat moderation report fails"
        )
      )
    }
  }

  @MainActor
  private func blockSender() async {
    guard !isBlockingSender, !didBlockSender else { return }
    isBlockingSender = true
    followUpError = nil
    defer { isBlockingSender = false }

    do {
      if let blockCoordinator = appState.mlsBlockCoordinator {
        try await blockCoordinator.block(did: reportedDid)
      } else if let coordinator = appState.mlsCoordinator {
        let blockCoordinator = MLSBlockCoordinator(
          coordinator: coordinator,
          graphManager: appState.graphManager
        )
        try await blockCoordinator.block(did: reportedDid)
      } else if !(await appState.graphManager.isBlocking(did: reportedDid)) {
        guard try await appState.graphManager.block(did: reportedDid) else {
          followUpError = String(
            localized: "Couldn’t block \(reportedDisplayName). Try again.",
            comment: "Error when blocking a reported encrypted chat sender fails"
          )
          return
        }
      }
      didBlockSender = true
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLSReportSpam")
        .error("Failed to block reported chat sender: \(error.localizedDescription, privacy: .public)")
      followUpError =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "block this account",
            comment: "Action phrase when blocking a reported encrypted chat sender fails"
          )
        )
        ?? String(
          localized: "Couldn’t block \(reportedDisplayName). Try again.",
          comment: "Fallback error when blocking a reported encrypted chat sender fails"
        )
    }
  }

  @MainActor
  private func leaveConversation() async {
    guard !isLeavingConversation, !didLeaveConversation else { return }
    guard let coordinator = appState.mlsCoordinator else {
      followUpError = String(
        localized: "Encrypted chat is unavailable right now. Try again later.",
        comment: "Error when leaving an encrypted conversation fails because MLS is unavailable"
      )
      return
    }
    isLeavingConversation = true
    followUpError = nil
    defer { isLeavingConversation = false }

    do {
      _ = try await coordinator.leaveConversation(conversationId: conversationId)
      await MLSImageCache.shared.purge(for: coordinator.accountDid)
      await appState.loadMLSConversations()
      didLeaveConversation = true
    } catch {
      Logger(subsystem: "blue.catbird", category: "MLSReportSpam")
        .error("Failed to leave reported encrypted conversation: \(error.localizedDescription, privacy: .public)")
      followUpError =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "leave this encrypted chat",
            comment: "Action phrase when leaving a reported encrypted conversation fails"
          )
        )
        ?? String(
          localized: "Couldn’t leave this encrypted chat. Try again.",
          comment: "Fallback error when leaving a reported encrypted conversation fails"
        )
    }
  }

  private func finishReportFlow() {
    deliverLeaveCallbackIfNeeded()
    dismiss()
  }

  private func deliverLeaveCallbackIfNeeded() {
    guard didLeaveConversation, !didDeliverLeaveCallback else { return }
    didDeliverLeaveCallback = true
    NotificationCenter.default.post(
      name: Notification.Name("MLSConversationLeft"),
      object: conversationId
    )
    onConversationLeft?()
  }
}
