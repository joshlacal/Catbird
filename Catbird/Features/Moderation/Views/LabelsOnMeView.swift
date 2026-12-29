import SwiftUI
import Petrel

/// Shared inspector for labels on owned and other subjects. Appeals require ownership.
struct LabelsOnMeView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?

  let labels: [ComAtprotoLabelDefs.Label]
  let targetDescription: String
  let viewerDID: String
  let reportingService: ReportingService
  /// Inject published definitions for previews/fixtures; nil loads from the current client.
  var labelers: [AppBskyLabelerDefs.LabelerViewDetailed]?

  @State private var loadedLabelers: [String: AppBskyLabelerDefs.LabelerViewDetailed] = [:]
  @State private var metadataError: String?
  @State private var appealingLabel: ComAtprotoLabelDefs.Label?
  @State private var appealDetails = ""
  @State private var submission = LabelAppealSubmission()
  @State private var showingSuccessAlert = false

  private var isCurrentViewer: Bool {
    AppStateManager.shared.lifecycle.appState === appState && appState.userDID == viewerDID
      && !AppStateManager.shared.authentication.isSwitchingAccount
  }

  private var activeLabels: [ComAtprotoLabelDefs.Label] {
    var seen = Set<String>()
    return labels.filter { ReportingService.isLabelActive($0) && seen.insert($0.id).inserted }
  }

  private func presentation(for label: ComAtprotoLabelDefs.Label) -> AccountLabelPresentation {
    let labeler = labelers?.first { $0.creator.did == label.src } ?? loadedLabelers[label.src.didString()]
    return AccountLabelPresentation(label: label, labeler: labeler)
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Labels Applied To").appFont(AppTextRole.caption).foregroundStyle(.secondary)
            Text(targetDescription).appFont(AppTextRole.headline)
          }
        }
        if let metadataError {
          Section {
            CatbirdNotice(
              tone: .warning,
              message: Text(metadataError),
              actionTitle: Text("Retry Label Details")
            ) {
              Task { await loadMetadata() }
            }
            .catbirdNoticeRow()
          }
        }
        if activeLabels.isEmpty {
          Section {
            ContentUnavailableView("No Active Labels", systemImage: "tag", description: Text("There are no active labels to show."))
          }
        } else {
          Section {
            ForEach(activeLabels) { label in labelRow(for: label) }
          } header: {
            Text(
              "Active Labels (\(activeLabels.count))",
              comment: "Section header showing count of active moderation labels."
            )
          }
        }
        if sceneContext != nil, isCurrentViewer {
          Section {
            Button {
              openModerationInbox()
            } label: {
              Label(
                String(localized: "View Moderation Inbox", comment: "Button in Applied Labels inspector to open Moderation Inbox"),
                systemImage: "tray.full"
              )
              .appFont(AppTextRole.body)
              .frame(minHeight: ControlHeight.minHitTarget)
            }
          } footer: {
            Text("Review moderation actions on your account, past reports, and appeals in your Moderation Inbox.")
          }
        }
      }
      .scrollContentBackground(.hidden)
      .themedGroupedBackground(appState.themeManager, appSettings: appState.appSettings)
      .navigationTitle("Applied Labels")
      .platformInlineNavigationTitle()
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
      }
      .task { await loadMetadata() }
      .sheet(item: $appealingLabel, onDismiss: cancelSubmission) { label in appealSheet(for: label) }
      .alert("Appeal Submitted", isPresented: $showingSuccessAlert) { Button("OK", role: .cancel) { } } message: {
        Text("Your appeal was sent to the service that issued this label.")
      }
      .onChange(of: submission.successCount) { _, _ in
        guard isCurrentViewer else { return }
        appealingLabel = nil
        showingSuccessAlert = true
      }
      .onChange(of: isCurrentViewer) { _, isCurrent in
        if !isCurrent { cancelSubmission(); dismiss() }
      }
      .onDisappear { cancelSubmission() }
    }
  }

  private func labelRow(for label: ComAtprotoLabelDefs.Label) -> some View {
    let info = presentation(for: label)
    return VStack(alignment: .leading, spacing: Space.sm) {
      Label(info.name, systemImage: info.severity == .warning ? "exclamationmark.triangle" : "info.circle")
        .appFont(AppTextRole.headline)
        .foregroundStyle(info.severity == .warning ? theme.semantic(.warning) : theme.text(.primary))
      if let description = info.description, !description.isEmpty {
        Text(description).appFont(AppTextRole.subheadline).fixedSize(horizontal: false, vertical: true)
      }
      Text(info.attribution).appFont(AppTextRole.caption).foregroundStyle(.secondary)
        .textSelection(.enabled)
      if info.severity == .information {
        Text("Informational label").appFont(AppTextRole.caption).foregroundStyle(.secondary)
      }
      Text(label.subjectSummary).appFont(AppTextRole.caption).foregroundStyle(.secondary)
      Text("Applied \(label.cts.date, style: .date)").appFont(AppTextRole.caption).foregroundStyle(.secondary)
      if let expiration = label.exp?.date {
        Text("Expires \(expiration, style: .date)").appFont(AppTextRole.caption).foregroundStyle(.secondary)
      }
      if label.src.didString() == ReportingService.subjectOwnerDID(label) {
        Text("Self-applied").appFont(AppTextRole.caption).foregroundStyle(.secondary)
      } else if ReportingService.canAppeal(label, viewerDID: viewerDID), isCurrentViewer {
        Button("Appeal Label") { beginAppeal(label) }.buttonStyle(.catbird(.tonal, size: .md))
      }
    }
    .padding(.vertical, Space.sm)
  }

  private func appealSheet(for label: ComAtprotoLabelDefs.Label) -> some View {
    let presentedLabelBinding = $appealingLabel
    return AppealLabelSheet(
      label: label,
      info: presentation(for: label),
      presentedLabel: presentedLabelBinding,
      appealDetails: $appealDetails,
      submission: submission,
      isCurrentViewer: { self.isCurrentViewer },
      onSubmit: { reason in self.startSubmission(label, reason: reason, presentation: presentedLabelBinding) },
      onCancel: {
        guard presentedLabelBinding.wrappedValue?.id == label.id else { return }
        self.cancelSubmission()
        presentedLabelBinding.wrappedValue = nil
      }
    )
  }

  private func beginAppeal(_ label: ComAtprotoLabelDefs.Label) {
    guard isCurrentViewer, ReportingService.canAppeal(label, viewerDID: viewerDID) else { return }
    appealDetails = ""
    submission.reset()
    appealingLabel = label
  }

  private func openModerationInbox() {
    guard let sceneContext else { return }
    dismiss()
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(350))
      sceneContext.navigationManager.navigate(to: .settings(.moderationInbox))
    }
  }

  private func cancelSubmission() { submission.cancel() }

  private func startSubmission(_ label: ComAtprotoLabelDefs.Label, reason: String, presentation: Binding<ComAtprotoLabelDefs.Label?>) {
    guard isCurrentViewer, presentation.wrappedValue?.id == label.id else { return }
    submission.submit {
      guard isCurrentViewer, presentation.wrappedValue?.id == label.id else { throw LabelAppealError.accountChanged }
      return try await reportingService.submitAppeal(label: label, viewerDID: viewerDID, details: reason)
    }
  }

  private func loadMetadata() async {
    guard labelers == nil, isCurrentViewer, let client = appState.atProtoClient else { return }
    metadataError = nil
    do {
      let issuers = Array(Set(activeLabels.map(\.src)))
      var loaded: [String: AppBskyLabelerDefs.LabelerViewDetailed] = [:]
      for start in stride(from: 0, to: issuers.count, by: 20) {
        let batch = Array(issuers[start..<min(start + 20, issuers.count)])
        let (status, output) = try await client.app.bsky.labeler.getServices(input: .init(dids: batch, detailed: true))
        guard !Task.isCancelled, isCurrentViewer else { return }
        guard status == 200, let output else { throw URLError(.badServerResponse) }
        for view in output.views {
          if case .appBskyLabelerDefsLabelerViewDetailed(let labeler) = view { loaded[labeler.creator.did.didString()] = labeler }
        }
      }
      loadedLabelers = loaded
    } catch is CancellationError {
      return
    } catch {
      guard isCurrentViewer else { return }
      metadataError = String(localized: "Label names could not be loaded. Label identifiers and issuing services are shown below.", comment: "Error when labeler metadata cannot be fetched.")
    }
  }
}

/// The presented form owns its focus scope; the inspector retains reason and attempt state.
private struct AppealLabelSheet: SettingsFormContent {
  let label: ComAtprotoLabelDefs.Label
  let info: AccountLabelPresentation
  @Binding var presentedLabel: ComAtprotoLabelDefs.Label?
  @Binding var appealDetails: String
  let submission: LabelAppealSubmission
  let isCurrentViewer: @MainActor () -> Bool
  let onSubmit: @MainActor (String) -> Void
  let onCancel: @MainActor () -> Void

  @FocusState private var isAppealReasonFocused: Bool
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  var body: some View {
    NavigationStack {
      ScrollViewReader { scroll in
        Form {
          Section("Label Details") {
            Text(info.name).appFont(AppTextRole.headline)
            Text("Issued by \(info.issuer)", comment: "Labeler attribution — variable is the issuing service name or handle.").appFont(AppTextRole.subheadline)
            Text("Applies to: \(label.subjectSummary)", comment: "Target of a moderation label — variable is localized subject type (Profile, Whole account, Post, or Content).").appFont(AppTextRole.caption)
          }
          Section {
            TextField("Explain why this label was applied in error", text: $appealDetails, axis: .vertical)
              .appFont(AppTextRole.body)
              .lineLimit(4...8)
              .focused($isAppealReasonFocused)
              .accessibilityIdentifier("appealReason")
            Text(
              "\(appealDetails.count)/300 characters",
              comment: "Character count for moderation appeal reason — variable is typed count."
            )
            .appFont(AppTextRole.caption)
            .foregroundStyle(
              appealDetails.count > 300 ? theme.semantic(.danger) : theme.text(.secondary)
            )
            .monospacedDigit()
          } header: { Text("Reason for Appeal") } footer: {
            Text("Your appeal will be sent to the service that issued this label.")
          }
          Section {
            if let errorMessage = submission.errorMessage {
              CatbirdNotice(tone: .error, message: Text(errorMessage))
                .catbirdNoticeRow()
                .accessibilityIdentifier("appealSubmissionError")
            }
            Button {
              guard isCurrentPresentation else { return }
              isAppealReasonFocused = false
              onSubmit(appealDetails)
            } label: {
              Text(appealSubmissionTitle)
            }
            .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: submission.isSubmitting))
            .accessibilityIdentifier("appealSubmit")
            .disabled(submission.isSubmitting || appealDetails.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || appealDetails.count > 300 || !isCurrentPresentation)
          }
          .id("appealSubmission")
        }
        .onChange(of: submission.errorMessage) { _, errorMessage in
          guard errorMessage != nil, isCurrentPresentation else { return }
          isAppealReasonFocused = false
          Motion.withAnimation(MotionIntent.enter, reduceMotion: effectiveReduceMotion) {
            scroll.scrollTo("appealSubmission", anchor: .bottom)
          }
        }
      }
      .navigationTitle("Appeal Label")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            isAppealReasonFocused = false
            onCancel()
          }
        }
      }
    }
  }

  private var isCurrentPresentation: Bool {
    isCurrentViewer() && presentedLabel?.id == label.id
  }

  private var appealSubmissionTitle: LocalizedStringKey {
    if submission.isSubmitting { return "Submitting…" }
    return submission.errorMessage == nil ? "Submit Appeal" : "Retry Appeal"
  }
}

private extension ComAtprotoLabelDefs.Label {
  /// What the label is attached to, in plain words.
  var subjectSummary: String {
    let subjectURI = uri.uriString()
    if subjectURI.hasSuffix("/app.bsky.actor.profile/self") { return String(localized: "Profile", comment: "Moderation label target type.") }
    if cid == nil { return String(localized: "Whole account", comment: "Moderation label target type.") }
    if subjectURI.contains("/app.bsky.feed.post/") { return String(localized: "Post", comment: "Moderation label target type.") }
    return String(localized: "Content", comment: "Moderation label target type.")
  }
}

extension ComAtprotoLabelDefs.Label: @retroactive Identifiable {
  public var id: String { "\(src.didString())-\(uri.uriString())-\(val)-\(cid?.description ?? "none")" }
}
