import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// Report sheet for Circle posts.
/// Reports go through the reporter's PDS to Catbird's moderation service
/// (`CatbirdModeration`), never to Bluesky. Like Signal, they carry ids only:
/// the post's URI and CID, the Circle, and a reason category. No post text,
/// media, keys or free text.
struct CircleReportView: View {
  private let subjectURI: ATProtocolURI
  private let subjectCID: CIDString?
  private let isStory: Bool
  let circle: CircleSummary

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var selectedReason: CircleReportReason = .abuse
  @State private var isSubmitting: Bool = false
  @State private var errorMessage: String?
  @State private var isSubmitted: Bool = false

  init(post: AppBskyFeedDefs.PostView, circle: CircleSummary) {
    subjectURI = post.uri
    subjectCID = post.cid
    isStory = false
    self.circle = circle
  }

  init(story: CircleStory) {
    subjectURI = story.uri
    subjectCID = story.cid
    isStory = true
    circle = story.circle
  }

  private var subjectKindTitle: Text {
    isStory
      ? Text("Circle Story", comment: "Metadata-only content type label when reporting a Circle story.")
      : Text("Circle Post", comment: "Metadata-only content type label when reporting a Circle post.")
  }

  private var subjectKindSymbol: String {
    isStory ? "circle.dashed" : "text.bubble"
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          subjectContextCard
        } header: {
          Text("Reported Item", comment: "Section header for metadata-only reported Circle item summary.")
        }

        Section("Reason") {
          ForEach(Self.reportReasonOptions, id: \.reason) { option in
            reasonRow(for: option)
          }
        }

        if let errorMessage {
          Section {
            CatbirdNotice(
              tone: .error,
              message: Text(errorMessage)
            )
            .catbirdNoticeRow()
          }
        }
      }
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle(isStory ? Text("Report Story") : Text("Report Circle Post"))
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            dismiss()
          }
          .disabled(isSubmitting)
          .accessibilityLabel("Cancel report")
        }

        ToolbarItem(placement: .confirmationAction) {
          if isSubmitting {
            ProgressView()
          } else {
            Button("Submit Report") {
              submitReport()
            }
            .appFont(AppTextRole.body.weight(.semibold))
            .disabled(isSubmitting)
            .accessibilityLabel("Submit report")
            .accessibilityHint("Sends the report to Catbird")
          }
        }
      }
      .alert("Report Submitted", isPresented: $isSubmitted) {
        Button("OK") {
          dismiss()
        }
      } message: {
        Text(CatbirdModeration.sent)
      }
    }
  }

  private var subjectContextCard: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: subjectKindSymbol)
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.hairline) {
          subjectKindTitle
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))
          Text(circle.name)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: Space.xs)

        if circle.isEncrypted {
          CatbirdBadge("End-to-end encrypted", systemImage: "lock.fill", tone: .success)
        }
      }

      Label(CatbirdModeration.whatIsShared, systemImage: "lock.shield")
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, Space.xs)
    .accessibilityElement(children: .combine)
  }

  private func reasonRow(for option: CircleReportReasonOption) -> some View {
    let isSelected = selectedReason == option.reason
    return Button {
      selectedReason = option.reason
    } label: {
      HStack(spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(option.title)
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(catbirdTheme.text(.primary))
          Text(option.subtitle)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: Space.sm)
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .appFont(AppTextRole.title3)
          .foregroundStyle(isSelected ? catbirdTheme.accentChrome : catbirdTheme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityLabel(option.title)
    .accessibilityHint(option.subtitle)
  }

  private struct CircleReportReasonOption {
    let reason: CircleReportReason
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
  }

  private static let reportReasonOptions: [CircleReportReasonOption] = [
    CircleReportReasonOption(
      reason: .abuse,
      title: "Harassment / Abuse",
      subtitle: "Targeted harassment, threats, or abusive behavior in this Circle."
    ),
    CircleReportReasonOption(
      reason: .spam,
      title: "Spam",
      subtitle: "Unwanted repetitive posts, scams, or deceptive links."
    ),
    CircleReportReasonOption(
      reason: .other,
      title: "Other Violation",
      subtitle: "Another safety or community policy concern."
    )
  ]

  private var notSent: String {
    String(
      localized: "Couldn’t send the report. Please try again.",
      comment: "Error message when submitting a Circle report fails")
  }

  private func submitReport() {
    guard let serviceDID = CatbirdModeration.serviceDID else {
      errorMessage = CatbirdModeration.notConfigured
      return
    }
    guard let client = appState.atProtoClient else {
      errorMessage = String(
        localized: "Sign in to report this post.",
        comment: "Error message when attempting to report a Circle post while signed out"
      )
      return
    }
    guard let subjectCID else {
      errorMessage = notSent
      return
    }
    isSubmitting = true
    errorMessage = nil

    let subject = CatbirdModeration.circlePostSubject(uri: subjectURI, cid: subjectCID)
    let reasonType = CatbirdModeration.reasonType(for: selectedReason)
    let reason = CatbirdModeration.circleReason(space: circle.uri.uriString())

    Task {
      do {
        let sent = try await ReportingService(client: client).submitReport(
          subject: subject,
          reasonType: reasonType,
          reason: reason,
          labelerDid: serviceDID
        )
        await MainActor.run {
          self.isSubmitting = false
          if sent {
            self.isSubmitted = true
          } else {
            self.errorMessage = notSent
          }
        }
      } catch {
        Logger(subsystem: "blue.catbird", category: "CircleReport")
          .error("Failed to submit Circle report: \(error.localizedDescription, privacy: .public)")
        await MainActor.run {
          self.isSubmitting = false
          self.errorMessage = UserFacingError.message(
            for: error,
            action: String(localized: "send this report", comment: "Action phrase when submitting a Circle moderation report fails")
          )
        }
      }
    }
  }
}
