import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// Report sheet for Circle posts and stories.
/// Reports go through the reporter's PDS to Catbird's moderation service
/// (`CatbirdModeration`), never to Bluesky. Like Signal, they carry ids only:
/// the post's URI and CID, the Circle, and a reason category. No post text,
/// media, keys or free text.
struct CircleReportView: View {
  private let subjectURI: ATProtocolURI
  private let subjectCID: CIDString?
  let isStory: Bool
  let author: AppBskyActorDefs.ProfileViewBasic
  let circle: CircleSummary

  @Environment(AppState.self) var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var selectedReason: CircleReportReason = .abuse
  @State private var isSubmitting = false
  @State private var errorMessage: String?
  @State private var isSubmitted = false

  @State var isMutingAuthor = false
  @State var didMuteAuthor = false
  @State var isBlockingAuthor = false
  @State var didBlockAuthor = false
  @State var showingBlockConfirmation = false

  @State var isMutingCircle = false
  @State var didMuteCircle = false
  @State var isRemovingMember = false
  @State var didRemoveMember = false
  @State var showingRemoveConfirmation = false
  @State var followUpError: String?

  init(post: AppBskyFeedDefs.PostView, circle: CircleSummary) {
    subjectURI = post.uri
    subjectCID = post.cid
    isStory = false
    author = post.author
    self.circle = circle
  }

  init(story: CircleStory) {
    subjectURI = story.uri
    subjectCID = story.cid
    isStory = true
    author = story.author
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
      Group {
        if isSubmitted {
          PrivateReportSubmittedView(
            confirmationMessage: confirmationMessage,
            actions: safetyActions,
            actionsFooter: PrivateReportSafetyPolicy.circleFooter(for: safetyOptions),
            errorMessage: followUpError,
            onDone: { dismiss() }
          )
        } else {
          reportFormView
        }
      }
      .navigationTitle(isStory ? Text("Report Story") : Text("Report Circle Post"))
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        if !isSubmitted {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
              dismiss()
            }
            .disabled(isSubmitting || isSubmitted)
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
              .disabled(isSubmitting || isSubmitted)
              .accessibilityLabel("Submit report")
              .accessibilityHint("Sends the report to Catbird")
            }
          }
        }
      }
      .alert(
        String(
          localized: "Block \(authorLabel)?",
          comment: "Confirmation alert title before blocking a reported Circle author"
        ),
        isPresented: $showingBlockConfirmation
      ) {
        Button("Cancel", role: .cancel) {}
        Button("Block", role: .destructive) {
          Task { await blockAuthor() }
        }
      } message: {
        Text(
          "Blocking prevents all interaction on Bluesky and declines pending encrypted chat requests from this account."
        )
      }
      .alert(
        String(
          localized: "Remove \(authorLabel) from \"\(circle.name)\"?",
          comment: "Confirmation alert title before removing a reported member from a Circle"
        ),
        isPresented: $showingRemoveConfirmation
      ) {
        Button("Cancel", role: .cancel) {}
        Button("Remove", role: .destructive) {
          Task { await removeAuthorFromCircle() }
        }
      } message: {
        if circle.isEncrypted {
          Text(
            "Removing this member rotates the Circle’s encryption keys so they cannot read future posts."
          )
        } else {
          Text(
            "This member will no longer be able to view or post in this Circle."
          )
        }
      }
    }
  }
}

extension CircleReportView {
  private var reportFormView: some View {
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
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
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
      comment: "Error message when submitting a Circle report fails"
    )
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

    Task { @MainActor in
      defer { isSubmitting = false }
      do {
        let sent = try await ReportingService(client: client).submitReport(
          subject: subject,
          reasonType: reasonType,
          reason: reason,
          labelerDid: serviceDID
        )
        if sent {
          isSubmitted = true
        } else {
          errorMessage = notSent
        }
      } catch {
        Logger(subsystem: "blue.catbird", category: "CircleReport")
          .error("Failed to submit Circle report: \(error.localizedDescription, privacy: .public)")
        errorMessage = UserFacingError.message(
          for: error,
          action: String(
            localized: "send this report",
            comment: "Action phrase when submitting a Circle moderation report fails"
          )
        )
      }
    }
  }
}
