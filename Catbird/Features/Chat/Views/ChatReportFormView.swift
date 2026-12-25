import SwiftUI
import Petrel

/// Reusable chat reporting form presentation supporting message and conversation reports
struct ChatReportFormView: View {
  let title: String
  let subtitle: String?
  let isSubmitting: Bool
  let errorMessage: String?
  let onSubmit: (ComAtprotoModerationDefs.ReasonType, String) -> Void
  let onCancel: () -> Void
  /// Encrypted chat reports send ids only, so they have no free-text box.
  var showsDetails: Bool = true
  /// Shown under the subtitle, e.g. what an encrypted report shares.
  var footnote: String? = nil

  @Environment(\.catbirdTheme) private var theme

  @State private var selectedReason: ComAtprotoModerationDefs.ReasonType = .comatprotomoderationdefsreasonspam
  @State private var additionalDetails: String = ""

  private struct ReasonOption: Identifiable {
    let type: ComAtprotoModerationDefs.ReasonType
    let title: LocalizedStringResource
    let description: LocalizedStringResource

    var id: String { type.rawValue }
  }

  private let reasons: [ReasonOption] = [
    ReasonOption(
      type: .comatprotomoderationdefsreasonspam,
      title: LocalizedStringResource("Spam", comment: "Chat report reason title"),
      description: LocalizedStringResource("Excessive, unwanted, or repetitive messages", comment: "Chat report reason description for spam")
    ),
    ReasonOption(
      type: .comatprotomoderationdefsreasonviolation,
      title: LocalizedStringResource("Terms of Service Violation", comment: "Chat report reason title"),
      description: LocalizedStringResource("Violates the platform terms or safety rules", comment: "Chat report reason description for terms violation")
    ),
    ReasonOption(
      type: .comatprotomoderationdefsreasonmisleading,
      title: LocalizedStringResource("Scam or Fraud", comment: "Chat report reason title"),
      description: LocalizedStringResource("Phishing, impersonation, or financial deception", comment: "Chat report reason description for scam or fraud")
    ),
    ReasonOption(
      type: .comatprotomoderationdefsreasonsexual,
      title: LocalizedStringResource("Unwanted Sexual Content", comment: "Chat report reason title"),
      description: LocalizedStringResource("Explicit, harassing, or non-consensual sexual content", comment: "Chat report reason description for unwanted sexual content")
    ),
    ReasonOption(
      type: .comatprotomoderationdefsreasonrude,
      title: LocalizedStringResource("Harassment or Hate", comment: "Chat report reason title"),
      description: LocalizedStringResource("Targeted harassment, bullying, or hate speech", comment: "Chat report reason description for harassment or hate")
    ),
    ReasonOption(
      type: .comatprotomoderationdefsreasonother,
      title: LocalizedStringResource("Other", comment: "Chat report reason title"),
      description: LocalizedStringResource("An issue not covered by other categories", comment: "Chat report reason description for other issues")
    ),
  ]

  var body: some View {
    Form {
      if let subtitle {
        Section {
          Text(subtitle)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
        }
      }

      if let footnote {
        Section {
          Label(footnote, systemImage: "lock")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
        }
      }

      Section("Reason for Report") {
        ForEach(reasons) { reason in
          Button {
            selectedReason = reason.type
          } label: {
            HStack {
              VStack(alignment: .leading, spacing: Space.hairline) {
                Text(reason.title)
                  .appFont(AppTextRole.body)
                  .foregroundStyle(.primary)
                Text(reason.description)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if selectedReason.rawValue == reason.type.rawValue {
                Image(systemName: "checkmark")
                  .catbirdSymbol(.compact, weight: .semibold)
                  .foregroundStyle(theme.accentChrome)
                  .accessibilityHidden(true)
              }
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(selectedReason.rawValue == reason.type.rawValue ? .isSelected : [])
        }
      }

      if showsDetails {
        Section("Additional Details (Optional)") {
          TextEditor(text: $additionalDetails)
            .frame(minHeight: 80)
        }
      }

      if let errorMessage {
        Section {
          Text(errorMessage)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.semantic(.danger))
        }
      }
    }
    .navigationTitle(title)
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel") {
          onCancel()
        }
        .disabled(isSubmitting)
      }

      ToolbarItem(placement: .confirmationAction) {
        if isSubmitting {
          ProgressView()
            .scaleEffect(0.8)
        } else {
          Button("Submit") {
            onSubmit(
              selectedReason,
              showsDetails ? additionalDetails.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            )
          }
        }
      }
    }
    .disabled(isSubmitting)
  }
}
