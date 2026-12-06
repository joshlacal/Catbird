import Petrel
import PetrelOzone
import SwiftUI

/// What happened to one account, post or item, and whether it can be appealed.
struct ModerationActionDetailView: View {
  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.catbirdTheme) private var theme
  let subject: ModerationSubjectRef
  let model: ModerationInboxModel

  @State private var detail: ToolsOzoneInboxDefs.SubjectViewDetail?
  @State private var failure: String?
  @State private var isLoading = true
  @State private var subjectPreview: ModerationSubjectPreview = .idle
  @State private var showsAppeal = false
  @State private var justAppealed = false

  var body: some View {
    List {
      if let detail {
        summarySection(detail)
        ModerationSubjectContextSection(preview: subjectPreview, subject: subject)
        if justAppealed {
          Section {
            CatbirdNotice(
              tone: .success,
              message: "Your appeal was sent. When it has been reviewed, the result will appear here.")
          }
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
        }
        if canAppeal(detail) { appealSection }
        historySection(detail)
      } else if let failure {
        ModerationInboxListError(message: failure) { Task { await load() } }
      } else if isLoading {
        ModerationInboxLoadingRow()
      }
    }
    .navigationTitle(Text(subject.plainTitle(for: .actionOnViewer)))
    #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
    #endif
    .background(theme.surface(.grouped))
    .task { await load() }
    .refreshable { await load() }
    .sheet(isPresented: $showsAppeal) {
      ModerationAppealSheet(
        subject: subject, action: detail.flatMap(appealTarget), model: model
      ) {
        justAppealed = true
        Task { await load() }
      }
    }
  }

  // MARK: Sections

  private func summarySection(_ detail: ToolsOzoneInboxDefs.SubjectViewDetail) -> some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(subject.plainTitle(for: .actionOnViewer))
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        if let sentence = ModerationInboxCopy.enforcementSentence(
          state: detail.enforcement.state, scope: detail.enforcement.scope,
          expiresAt: detail.enforcement.expiresAt?.toDate) {
          Text(sentence)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        if let appeal = detail.appeal,
          let sentence = ModerationInboxCopy.appealSentence(
            state: appeal.state, outcome: appeal.outcome, appealableUntil: appeal.appealableUntil?.toDate) {
          Text(sentence)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var appealSection: some View {
    Section {
      Button {
        showsAppeal = true
      } label: {
        Text("Appeal this decision", comment: "Moderation inbox appeal button")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
    } footer: {
      Text(
        "If you think this was a mistake, you can explain why.",
        comment: "Moderation inbox appeal explanation")
    }
    .listRowBackground(Color.clear)
  }

  @ViewBuilder
  private func historySection(_ detail: ToolsOzoneInboxDefs.SubjectViewDetail) -> some View {
    if !detail.actions.isEmpty {
      Section {
        ForEach(detail.actions, id: \.id) { action in
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(ModerationInboxCopy.actionTitle(type: action.type))
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
            Text(ModerationInboxCopy.formatted(action.createdAt.toDate))
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.tertiary))
            if let reversed = action.reversedAt {
              Text(
                String(
                  localized: "Reversed on \(ModerationInboxCopy.formatted(reversed.toDate))",
                  comment: "Moderation inbox: an action was undone"
                )
              )
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
            }
          }
          .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .accessibilityElement(children: .combine)
        }
      } header: {
        Text("History", comment: "Moderation inbox section header")
      }
    }
  }

  // MARK: Logic

  private func canAppeal(_ detail: ToolsOzoneInboxDefs.SubjectViewDetail) -> Bool {
    (detail.availableActions ?? []).contains("appeal") && !justAppealed
  }

  /// The action an appeal should name: the most recent one that has not been reversed.
  private func appealTarget(_ detail: ToolsOzoneInboxDefs.SubjectViewDetail) -> ToolsOzoneInboxDefs.ActionView? {
    detail.actions.filter { $0.reversedAt == nil }.max { $0.createdAt.toDate < $1.createdAt.toDate }
  }

  private func load() async {
    isLoading = true
    defer { isLoading = false }
    subjectPreview = .loading
    async let previewTask = ModerationSubjectPreview.hydrate(
      subject: subject,
      client: appState?.atProtoClient
    )
    do {
      detail = try await model.detail(for: subject)
      failure = nil
    } catch {
      failure = ModerationInboxError.classify(error).loadFailureMessage
    }
    subjectPreview = await previewTask
  }
}

// MARK: - Appeal sheet

/// A sheet for writing an appeal. The message is limited to 2000 characters.
struct ModerationAppealSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  let subject: ModerationSubjectRef
  let action: ToolsOzoneInboxDefs.ActionView?
  let model: ModerationInboxModel
  let onSubmitted: () -> Void

  @State private var reason = ""
  @State private var errorMessage: String?

  private let limit = ModerationInboxService.reasonCharacterLimit

  private var trimmed: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isTooLong: Bool { reason.count > limit }
  private var canSend: Bool { !trimmed.isEmpty && !isTooLong && !model.isSubmittingAppeal }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: Space.md) {
        Text(
          "Tell the moderators why you think this decision was wrong. Be specific.",
          comment: "Moderation inbox appeal sheet instructions"
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        TextEditor(text: $reason)
          .appFont(AppTextRole.body)
          .scrollContentBackground(.hidden)
          .padding(Space.sm)
          .frame(minHeight: 160)
          .background(theme.surface(.card))
          .catbirdClip(.md)
          .accessibilityLabel(Text("Your appeal", comment: "Moderation inbox appeal field label"))
        HStack {
          if let errorMessage {
            Text(errorMessage)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.primary))
          }
          Spacer(minLength: 0)
          Text("\(reason.count) / \(limit)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(isTooLong ? theme.text(.primary) : theme.text(.tertiary))
            .monospacedDigit()
        }
        Button {
          Task { await send() }
        } label: {
          Text("Send appeal", comment: "Moderation inbox appeal submit button")
        }
        .buttonStyle(
          .catbird(.primary, size: .md, fullWidth: true, isLoading: model.isSubmittingAppeal)
        )
        .disabled(!canSend)
        Spacer(minLength: 0)
      }
      .padding(Space.screenMargin)
      .background(theme.surface(.grouped))
      .navigationTitle(Text("Appeal", comment: "Moderation inbox appeal sheet title"))
      #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            dismiss()
          } label: {
            Text("Cancel", comment: "Cancel button")
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }

  private func send() async {
    errorMessage = nil
    let result = await model.appeal(subject: subject, action: action, reason: trimmed)
    switch result {
    case .submitted:
      onSubmitted()
      dismiss()
    case .failed(let message):
      errorMessage = message
    }
  }
}
