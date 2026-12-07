import Petrel
import PetrelOzone
import SwiftUI

/// One report the person sent, and what came of it.
struct ModerationReportDetailView: View {
  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var theme
  let reportID: Int
  let model: ModerationInboxModel

  @State private var output: ToolsOzoneInboxGetReport.Output?
  @State private var failure: String?
  @State private var isLoading = true
  @State private var subjectPreview: ModerationSubjectPreview = .idle

  var body: some View {
    List {
      if let output {
        let subjectRef = ModerationSubjectRef(output.report.subject)
        reportSection(output.report, subject: subjectRef)
        ModerationSubjectContextSection(preview: subjectPreview, subject: subjectRef)
        if let resolution = output.resolution {
          resolutionSection(resolution)
        } else {
          Section {
            Text(
              "Your report is waiting for a moderator to look at it.",
              comment: "Moderation inbox: report not yet reviewed"
            )
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
          }
        }
      } else if let failure {
        ModerationInboxListError(message: failure) { Task { await load() } }
      } else if isLoading {
        ModerationInboxLoadingRow()
      }
    }
    .navigationTitle(Text("Your Report", comment: "Moderation inbox report detail title"))
    #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
    #endif
    .background(theme.surface(.grouped))
    .task { await load() }
    .refreshable { await load() }
  }

  private func reportSection(_ report: ToolsOzoneInboxGetReport.ReportView, subject: ModerationSubjectRef) -> some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(ModerationInboxCopy.reportReason(report.reasonType))
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Text(subject.plainTitle(for: .sentReport))
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
        if let reason = report.reason, !reason.isEmpty {
          Text(reason)
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.primary))
        }
        Text(
          String(
            localized: "Sent \(ModerationInboxCopy.formatted(report.createdAt.toDate))",
            comment: "Moderation inbox: when a report was sent")
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.tertiary))
        CatbirdBadge(
          LocalizedStringKey(ModerationInboxCopy.reportStatus(report.status)),
          tone: report.status == "resolved" ? .success : .neutral)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func resolutionSection(_ resolution: ToolsOzoneInboxGetReport.ResolutionView) -> some View {
    Section {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(
          ModerationInboxCopy.resolutionSentence(
            outcome: resolution.outcome, actionTaken: resolution.actionTaken)
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        Text(ModerationInboxCopy.formatted(resolution.resolvedAt.toDate))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } header: {
      Text("Outcome", comment: "Moderation inbox section header")
    }
  }

  private func load() async {
    isLoading = true
    defer { isLoading = false }
    do {
      let fetched = try await model.reportDetail(id: reportID)
      output = fetched
      failure = nil
      let subjectRef = ModerationSubjectRef(fetched.report.subject)
      subjectPreview = .loading
      subjectPreview = await ModerationSubjectPreview.hydrate(
        subject: subjectRef,
        embeddedRecord: fetched.report.record,
        client: appState?.atProtoClient
      )
    } catch {
      failure = ModerationInboxError.classify(error).loadFailureMessage
    }
  }
}

// MARK: - Notification settings

/// Three switches that choose which inbox events send a notification.
struct ModerationInboxNotificationSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @State private var model: ModerationInboxModel?
  @State private var reports = true
  @State private var account = true
  @State private var labels = false
  @State private var isLoaded = false
  @State private var isSaving = false
  @State private var errorMessage: String?

  init() {}

  var body: some View {
    List {
      if let errorMessage {
        Section {
          CatbirdNotice(tone: .warning, message: LocalizedStringKey(errorMessage))
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
      }
      Section {
        toggle(
          String(localized: "Your reports", comment: "Moderation inbox notification switch"),
          isOn: binding(.reports))
        toggle(
          String(localized: "Actions on your account", comment: "Moderation inbox notification switch"),
          isOn: binding(.account))
        toggle(
          String(localized: "Labels on your posts", comment: "Moderation inbox notification switch"),
          isOn: binding(.labels))
      } footer: {
        Text(
          "These choices are saved with Bluesky's moderation service. They decide which inbox events it can notify you about. Catbird does not send its own notifications for them.",
          comment: "Moderation inbox notification settings footer")
      }
      .disabled(!isLoaded || isSaving)
    }
    .navigationTitle(Text("Inbox Notifications", comment: "Moderation inbox notification settings title"))
    #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
    #endif
    .background(theme.surface(.grouped))
    .task { await load() }
  }

  private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      Text(title).appFont(AppTextRole.body)
    }
    .frame(minHeight: ControlHeight.minHitTarget)
  }

  private enum Pref { case reports, account, labels }

  private func binding(_ pref: Pref) -> Binding<Bool> {
    Binding(
      get: {
        switch pref {
        case .reports: return reports
        case .account: return account
        case .labels: return labels
        }
      },
      set: { newValue in Task { await change(pref, to: newValue) } })
  }

  private func load() async {
    if model == nil { model = ModerationInboxModel.live(client: appState.atProtoClient) }
    guard let model else { return }
    do {
      apply(try await model.loadPreferences())
      isLoaded = true
      errorMessage = nil
    } catch {
      errorMessage = ModerationInboxError.classify(error).loadFailureMessage
    }
  }

  private func apply(_ prefs: ToolsOzoneInboxDefs.NotificationPreferences) {
    reports = prefs.reports
    account = prefs.account
    labels = prefs.labels
  }

  /// Saves the change. If the service refuses, the switch goes back to where it was.
  private func change(_ pref: Pref, to value: Bool) async {
    guard let model, !isSaving else { return }
    let previous = (reports, account, labels)
    var next = previous
    switch pref {
    case .reports: next.0 = value
    case .account: next.1 = value
    case .labels: next.2 = value
    }
    (reports, account, labels) = next
    isSaving = true
    defer { isSaving = false }
    do {
      apply(try await model.savePreferences(reports: next.0, account: next.1, labels: next.2))
      errorMessage = nil
    } catch {
      (reports, account, labels) = previous
      errorMessage = String(
        localized: "We could not save that change. Check your connection and try again.",
        comment: "Moderation inbox notification settings error")
    }
  }
}
