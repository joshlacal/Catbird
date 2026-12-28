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
  @Environment(\.catbirdTheme) private var theme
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

  private var heading: Text {
    isStory
      ? Text(
        "Report a story in Circle \"\(circle.name)\".",
        comment: "Heading at the top of the Circle story report sheet — %1$@ is the Circle name.")
      : Text(
        "Report a post in Circle \"\(circle.name)\".",
        comment: "Heading at the top of the Circle post report sheet — %1$@ is the Circle name.")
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

  private var reportFormView: some View {
    Form {
      Section {
        heading
          .appFont(AppTextRole.subheadline)
        Label(CatbirdModeration.whatIsShared, systemImage: "lock")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
      }

      Section("Reason") {
        Picker("Reason", selection: $selectedReason) {
          Text("Harassment / Abuse").tag(CircleReportReason.abuse)
          Text("Spam").tag(CircleReportReason.spam)
          Text("Other Violation").tag(CircleReportReason.other)
        }
        .pickerStyle(.inline)
        .accessibilityLabel("Report reason")
      }

      if let errorMessage {
        Section {
          Text(errorMessage)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.semantic(.danger))
        }
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
  }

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
            action: String(
              localized: "send this report",
              comment: "Action phrase when submitting a Circle moderation report fails"
            )
          )
        }
      }
    }
  }
}
