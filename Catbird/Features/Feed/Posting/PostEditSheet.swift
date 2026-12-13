import Petrel
import SwiftUI

struct PostEditSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  let post: AppBskyFeedDefs.PostView
  let onSaved: (AppBskyFeedDefs.PostView) -> Void
  private let initial: PostEditDraft
  private let readable: Bool

  @State private var draft: PostEditDraft
  @State private var saving = false
  @State private var unconfirmed = false
  @State private var errorMessage: String?
  @State private var discard = false

  init(post: AppBskyFeedDefs.PostView, onSaved: @escaping (AppBskyFeedDefs.PostView) -> Void) {
    self.post = post
    self.onSaved = onSaved
    let record = try? post.record.toData()
    self.readable = record?["text"]?.stringValue != nil
    let original = PostEditDraft(record: record ?? .null)
    self.initial = original
    self._draft = State(initialValue: original)
  }

  var body: some View {
    NavigationStack {
      Form {
        if let errorMessage {
          CatbirdNotice(tone: .warning, message: Text(errorMessage))
        }
        if readable {
          editor
        } else {
          CatbirdNotice(tone: .warning, message: "This post couldn’t be loaded. Refresh it and try again.")
        }
      }
      .formStyle(.grouped)
      .disabled(saving || unconfirmed)
      .navigationTitle("Edit post")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            if initial == draft || unconfirmed { dismiss() } else { discard = true }
          }
          .disabled(saving)
        }
        ToolbarItem(placement: .confirmationAction) {
          if saving {
            ProgressView().accessibilityLabel("Saving edit")
          } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
              Button("Save") { Task { await save() } }
                .disabled(!readable || unconfirmed || draft == initial || draft.text.count > 300
                  || !PostEditPolicy.canEdit(post, now: context.date))
            }
          }
        }
      }
      .confirmationDialog("Discard changes?", isPresented: $discard) {
        Button("Discard changes", role: .destructive) { dismiss() }
      }
    }
    .interactiveDismissDisabled(saving || (!unconfirmed && draft != initial))
    .catbirdSheetChrome()
  }

  @ViewBuilder private var editor: some View {
    Section {
      TextField("Post text", text: $draft.text, axis: .vertical)
        .lineLimit(4...12)
        .appFont(AppTextRole.body)
      HStack {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let deadline = post.indexedAt.date.addingTimeInterval(PostEditPolicy.window)
          if deadline > context.date {
            Label {
              Text(timerInterval: context.date...deadline, countsDown: true)
                .monospacedDigit()
            } icon: { Image(systemName: "hourglass") }
            .foregroundStyle(deadline.timeIntervalSince(context.date) <= 10 ? theme.semantic(.danger) : theme.text(.secondary))
            .accessibilityLabel("Time left to edit")
          } else {
            Text("Editing closed")
          }
        }
        Spacer()
        Text("\(draft.text.count) / 300")
          .monospacedDigit()
          .foregroundStyle(draft.text.count > 300 ? theme.semantic(.danger) : theme.text(.secondary))
      }
      .appFont(AppTextRole.caption)
    } footer: {
      Text("You can edit once within five minutes. Earlier versions stay public. Existing links, mentions and hashtags must stay unchanged.")
    }
    if !draft.alts.isEmpty {
      Section("Image descriptions") {
        ForEach(draft.alts.indices, id: \.self) { index in
          VStack(alignment: .leading, spacing: Space.sm) {
            Text("Image \(index + 1)").appFont(AppTextRole.caption)
            TextField("Alt text", text: $draft.alts[index], axis: .vertical)
              .lineLimit(2...8)
              .accessibilityLabel("Alt text for image \(index + 1)")
              .appFont(AppTextRole.body)
          }
        }
      }
    }
    Section("Languages") {
      TextField("Language codes", text: $draft.languages, prompt: Text("en, fr, pt-BR"))
        .platformTextInputCapitalization(.never)
        .autocorrectionDisabled()
        .appFont(AppTextRole.body)
    }
    if initial.allowsLabels {
      Section {
        warning("Nudity", value: "nudity")
        warning("Suggestive", value: "sexual")
        warning("Adult content", value: "porn")
        warning("Graphic media", value: "graphic-media")
      } header: {
        Text("Content warnings")
      } footer: {
        Text("Existing warnings can’t be removed.")
      }
    }
  }

  private func warning(_ title: LocalizedStringKey, value: String) -> some View {
    Toggle(title, isOn: Binding(
      get: { draft.labels.contains(value) },
      set: { enabled in
        if enabled { draft.labels.insert(value) } else { draft.labels.remove(value) }
      }
    ))
    .disabled(initial.labels.contains(value))
  }

  private func save() async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    errorMessage = nil
    do {
      let updated = try await PostEditService.save(draft, post: post, state: appState)
      onSaved(updated)
      dismiss()
    } catch {
      if case PostEditError.unconfirmed = error { unconfirmed = true }
      errorMessage = (error as? PostEditError)?.errorDescription
        ?? UserFacingError.message(for: error, action: "save this edit")
    }
  }
}
