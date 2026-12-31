import SwiftUI
import Petrel

/// Sheet for reporting a conversation and performing post-report safety actions (leave, block)
struct ReportConversationView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  let conversation: ChatBskyConvoDefs.ConvoView
  var onConversationLeft: (() -> Void)? = nil

  @State private var isSubmitting = false
  @State private var isPerformingSafetyAction = false
  @State private var reportSubmitted = false
  @State private var errorMessage: String?

  private var primaryMember: ChatBskyActorDefs.ProfileViewBasic? {
    conversation.primaryMember(currentUserDID: appState.userDID)
  }

  private var reportingService: ReportingService? {
    guard let client = appState.atProtoClient else { return nil }
    return ReportingService(client: client)
  }

  var body: some View {
    NavigationStack {
      if reportSubmitted {
        afterReportView
      } else {
        ChatReportFormView(
          // The line below names the conversation, and a longer title is cut off between the two buttons.
          title: String(localized: "Report", comment: "Navigation title for reporting a conversation"),
          subtitle: primaryMember.map {
            String(
              localized: "Reporting conversation with \($0.chatDisplayName)",
              comment: "Subtitle naming the participant in a reported conversation (%@ = participant name)"
            )
          },
          isSubmitting: isSubmitting,
          errorMessage: errorMessage,
          onSubmit: { reason, details in
            submitReport(reason: reason, details: details)
          },
          onCancel: {
            dismiss()
          }
        )
      }
    }
  }

  // MARK: - After Report View

  private var afterReportView: some View {
    VStack(spacing: Space.xxl) {
      Spacer()

      Image(systemName: "checkmark.circle.fill")
        .appFont(size: 56, weight: .regular, relativeTo: .largeTitle)
        .foregroundStyle(theme.semantic(.success))

      VStack(spacing: Space.sm) {
        Text("Report Submitted")
          .appFont(AppTextRole.title2)
          .fontWeight(.bold)

        Text("Thank you for helping keep the community safe. Your report has been submitted to moderators.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.xxl)
      }

      if let errorMessage {
        Text(errorMessage)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.semantic(.danger))
          .padding(.horizontal, Space.xxl)
      }

      Spacer()

      VStack(spacing: Space.md) {
        if let member = primaryMember {
          Button(role: .destructive) {
            self.blockAndLeave(memberDID: member.did.didString())
          } label: {
            Label("Block \(member.chatDisplayName) and Leave", systemImage: "person.crop.circle.badge.xmark")
          }
          .buttonStyle(.catbird(.destructive, size: .lg, fullWidth: true, isLoading: isPerformingSafetyAction))
          .disabled(isPerformingSafetyAction)
        }

        Button {
          self.leaveConversation()
        } label: {
          Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
        }
        .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true, isLoading: isPerformingSafetyAction))
        .disabled(isPerformingSafetyAction)

        Button("Close") {
          self.dismiss()
        }
        .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
        .padding(.top, Space.xs)
        .disabled(isPerformingSafetyAction)
      }
      .padding(.horizontal, Space.xl)
      .padding(.bottom, Space.lg)
    }
    .navigationTitle("Report Submitted")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
  }

  // MARK: - Actions

  private func submitReport(reason: ComAtprotoModerationDefs.ReasonType, details: String) {
    guard let reportingService else {
      errorMessage = String(
        localized: "Sign in to report this conversation.",
        comment: "Error message when attempting to report a conversation while signed out"
      )
      return
    }

    guard let member = primaryMember else {
      errorMessage = String(
        localized: "Couldn’t find who to report in this conversation.",
        comment: "Error message when no reportable participant is found in a conversation"
      )
      return
    }

    isSubmitting = true
    errorMessage = nil

    Task {
      do {
        let convoRef = ChatBskyConvoDefs.ConvoRef(did: member.did, convoId: conversation.id)
        let subject = ComAtprotoModerationCreateReport.InputSubjectUnion.unexpected(.record(convoRef))

        let success = try await reportingService.submitReport(
          subject: subject,
          reasonType: reason,
          reason: details.isEmpty ? "Inappropriate conversation" : details
        )

        await MainActor.run {
          self.isSubmitting = false
          if success {
            self.reportSubmitted = true
          } else {
            self.errorMessage = String(
              localized: "Couldn’t send the report. Please try again.",
              comment: "Error message when submitting a conversation report fails"
            )
          }
        }
      } catch {
        await MainActor.run {
          self.isSubmitting = false
          self.errorMessage = UserFacingError.message(
            for: error,
            action: String(localized: "send the report", comment: "Action phrase when submitting a moderation report fails")
          )
        }
      }
    }
  }

  private func leaveConversation() {
    isPerformingSafetyAction = true
    errorMessage = nil

    Task {
      let result = await appState.chatManager.leaveConversation(convoId: conversation.id)
      await MainActor.run {
        self.isPerformingSafetyAction = false
        if result == .success {
          self.onConversationLeft?()
          self.dismiss()
        } else {
          self.errorMessage =
            appState.chatManager.errorState.flatMap {
              UserFacingError.message(
                for: $0,
                action: String(
                  localized: "leave this conversation",
                  comment: "Action phrase when leaving a conversation after reporting fails")
              )
            }
            ?? String(
              localized: "Couldn’t leave this conversation. Please try again.",
              comment: "Error when leaving a conversation after reporting fails"
            )
          appState.chatManager.errorState = nil
        }
      }
    }
  }

  private func blockAndLeave(memberDID: String) {
    isPerformingSafetyAction = true
    errorMessage = nil

    Task {
      do {
        // Block the reported account
        try await appState.block(did: memberDID)

        // Then leave the conversation
        let leaveResult = await appState.chatManager.leaveConversation(convoId: conversation.id)
        await MainActor.run {
          self.isPerformingSafetyAction = false
          if leaveResult == .success {
            self.onConversationLeft?()
            self.dismiss()
          } else {
            self.errorMessage = String(
              localized: "Account blocked, but couldn’t leave the conversation. Please try again.",
              comment: "Error when blocking succeeds after a report but leaving the conversation fails"
            )
            appState.chatManager.errorState = nil
          }
        }
      } catch {
        await MainActor.run {
          self.isPerformingSafetyAction = false
          self.errorMessage = UserFacingError.message(
            for: error,
            action: String(localized: "block this account", comment: "Action phrase when blocking a reported account fails")
          )
        }
      }
    }
  }
}
