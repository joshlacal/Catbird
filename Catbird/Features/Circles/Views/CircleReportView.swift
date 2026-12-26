import OSLog
import SwiftUI
import Petrel
import PetrelCatbird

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
              .foregroundStyle(.red)
          }
        }
      }
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle(isStory ? Text("Report Story") : Text("Report Circle Post"))
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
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
            .fontWeight(.semibold)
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
