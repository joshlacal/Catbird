import OSLog
import SwiftUI

// MARK: - Notice

/// Shown in the chat list and on the Circles screen when Catbird's moderators
/// took this account down in Ozone. Encrypted chat (mls-ds) and Circles
/// (circle-appview) refuse the whole account; Bluesky itself is unaffected.
/// The account can appeal to Catbird's moderators from here.
struct CatbirdAccountRestrictedNotice: View {
  @State private var isAppealing = false

  var body: some View {
    CatbirdNotice(
      tone: .error,
      title: Text(CatbirdModeration.restrictedTitle),
      message: Text(CatbirdModeration.restrictedMessage),
      actionTitle: Text(
        "Appeal",
        comment: "Button on the restricted-account notice that opens the appeal to Catbird's moderators."
      ),
      action: { isAppealing = true }
    )
    .accessibilityIdentifier("catbird.accountRestricted.notice")
    .sheet(isPresented: $isAppealing) {
      CatbirdAccountAppealView()
    }
  }
}

// MARK: - Appeal

/// Appeals a Catbird moderation takedown. The appeal is a `createReport` with
/// the appeal reason and the account itself as subject, sent through the
/// account's PDS to Catbird's Ozone labeler (`CatbirdModeration.serviceDID`).
/// It carries the account's own optional words and nothing from any chat or
/// Circle.
struct CatbirdAccountAppealView: View {
  static let maxDetailsLength = 300

  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  @State private var details = ""
  @State private var isSubmitting = false
  @State private var errorMessage: String?
  @State private var isSent = false

  private let logger = Logger(subsystem: "blue.catbird", category: "CatbirdAccountAppeal")

  private var isOverLimit: Bool {
    details.count > Self.maxDetailsLength
  }

  private var canSubmit: Bool {
    !isSubmitting && !isSent && !isOverLimit
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(CatbirdModeration.restrictedMessage)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.primary))
        }

        Section {
          TextField(
            String(
              localized: "Why should the restriction be lifted? (optional)",
              comment: "Placeholder for the optional explanation in an appeal to Catbird's moderators."
            ),
            text: $details,
            axis: .vertical
          )
          .lineLimit(4...8)
          .appFont(AppTextRole.body)
          .disabled(isSubmitting || isSent)
          .accessibilityIdentifier("catbird.accountRestricted.appealDetails")

          Text(
            "\(details.count)/\(Self.maxDetailsLength) characters",
            comment: "Character count for the appeal to Catbird's moderators — first number typed, second the limit."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(isOverLimit ? CatbirdTone.error.color(in: theme) : theme.text(.secondary))
        } header: {
          Text("Your Appeal", comment: "Section header on the appeal sheet for a restricted account.")
        } footer: {
          Text(CatbirdModeration.appealExplanation)
        }

        if let errorMessage {
          Section {
            Text(errorMessage)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(CatbirdTone.error.color(in: theme))
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("catbird.accountRestricted.appealError")
          }
        }
      }
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle(
        Text("Appeal", comment: "Title of the appeal sheet for an account restricted by Catbird's moderators.")
      )
      .modifier(AppealInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            dismiss()
          } label: {
            Text("Cancel", comment: "Closes the appeal sheet without sending.")
          }
          .disabled(isSubmitting)
        }
        ToolbarItem(placement: .confirmationAction) {
          if isSubmitting {
            ProgressView()
          } else {
            Button {
              submit()
            } label: {
              Text("Send Appeal", comment: "Sends the appeal to Catbird's moderators.")
            }
            .disabled(!canSubmit)
            .accessibilityIdentifier("catbird.accountRestricted.appealSend")
          }
        }
      }
      .alert(
        Text("Appeal Sent", comment: "Alert title after an appeal to Catbird's moderators is sent."),
        isPresented: $isSent
      ) {
        Button {
          dismiss()
        } label: {
          Text("OK", comment: "Closes the appeal sent alert.")
        }
      } message: {
        Text(CatbirdModeration.appealSent)
      }
    }
  }

  private var notSent: String {
    String(
      localized: "Couldn’t send your appeal. Please try again.",
      comment: "Error when an appeal to Catbird's moderators could not be sent."
    )
  }

  private func submit() {
    // Two taps can land before the button is redrawn as a spinner.
    guard canSubmit else { return }
    guard let serviceDID = CatbirdModeration.serviceDID else {
      errorMessage = CatbirdModeration.appealUnavailable
      return
    }
    let userDID = appState.userDID
    guard let client = appState.atProtoClient, !userDID.isEmpty else {
      errorMessage = String(
        localized: "Sign in to send an appeal.",
        comment: "Error when sending an appeal to Catbird's moderators while signed out."
      )
      return
    }
    let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
    let reason: String? = trimmed.isEmpty ? nil : trimmed
    isSubmitting = true
    errorMessage = nil

    Task {
      do {
        let sent = try await ReportingService(client: client).submitAccountAppeal(
          userDID: userDID,
          details: reason,
          labelerDid: serviceDID
        )
        isSubmitting = false
        if sent {
          isSent = true
        } else {
          errorMessage = notSent
        }
      } catch LabelAppealError.alreadyAppealed {
        isSubmitting = false
        errorMessage = CatbirdModeration.alreadyAppealed
      } catch {
        logger.error("Failed to send appeal to Catbird: \(error.localizedDescription, privacy: .public)")
        isSubmitting = false
        errorMessage =
          UserFacingError.message(
            for: error,
            action: String(
              localized: "send your appeal",
              comment: "Action phrase when sending an appeal to Catbird's moderators fails."
            )
          ) ?? notSent
      }
    }
  }
}

// MARK: - Platform

private struct AppealInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
