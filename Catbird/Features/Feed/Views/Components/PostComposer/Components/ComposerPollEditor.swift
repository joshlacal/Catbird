import SwiftUI

/// Polls are local-only until Bluesky defines how to publish and sync them.
/// The root post supplies the question and the poll stays with it in a thread.
struct ComposerPollEditor: View {
  let editor: PostComposerViewModel

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize
  @FocusState private var focusedChoice: UUID?
  @State private var confirmingRemoval = false
  @State private var choiceToRemove: UUID?

  var body: some View {
    if let poll = editor.poll, editor.isEditingPollPost {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack {
          Label("Poll draft", systemImage: "chart.bar")
            .appFont(AppTextRole.headline)
          Spacer()
          CatbirdIconButton(systemImage: "trash", label: "Remove poll", kind: .quiet) {
            if poll.hasContent {
              choiceToRemove = nil
              confirmingRemoval = true
            } else {
              editor.poll = nil
            }
          }
          .accessibilityIdentifier("composer-poll-remove")
        }

        Text("Polls can’t be published yet. Save this draft on this device or remove the poll to post.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        ForEach(Array(poll.options.enumerated()), id: \.element.id) { index, option in
          optionRow(option, number: index + 1, canRemove: poll.options.count > CatbirdPollDraft.minOptions)
        }

        HStack {
          if poll.options.count < CatbirdPollDraft.maxOptions {
            Button {
              guard editor.poll?.canAddOption == true else { return }
              editor.poll?.addOption()
              focusedChoice = editor.poll?.options.last?.id
            } label: {
              Label("Add choice", systemImage: "plus")
            }
            .buttonStyle(.catbird(.tonal))
            .disabled(!poll.canAddOption)
            .accessibilityIdentifier("composer-poll-add")
          }
          Spacer()
          Text("\(poll.options.count) of \(CatbirdPollDraft.maxOptions) choices")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }

        endTime(poll)
        if !CatbirdPollDraft.hasVisibleText(editor.postText) {
          Text("Use the post above for your question.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .padding(Space.md)
      .catbirdCard(.embed)
      .padding(.horizontal, Space.lg)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("composer-poll")
      .confirmationDialog(
        choiceToRemove == nil ? Text("Remove poll?") : Text("Remove this choice?"),
        isPresented: $confirmingRemoval,
        titleVisibility: .visible
      ) {
        Button("Remove", role: .destructive) {
          if let choiceToRemove {
            editor.poll?.removeOption(id: choiceToRemove)
          } else {
            editor.poll = nil
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        if choiceToRemove == nil { Text("Your post text will stay in the composer.") }
      }
    }
  }

  private func optionRow(_ option: CatbirdPollDraft.Option, number: Int, canRemove: Bool) -> some View {
    let tooLong = option.text.count > CatbirdPollDraft.maxGraphemes
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
      : AnyLayout(HStackLayout(spacing: Space.sm))
    return layout {
      CatbirdTextField(
        text: choiceText(id: option.id),
        prompt: String(localized: "Choice \(number)"),
        validationError: validationError(for: option)
      )
      .focused($focusedChoice, equals: option.id)
      .accessibilityIdentifier("composer-poll-choice-\(number)")
      HStack(spacing: Space.xs) {
        Text("\(option.text.count)/\(CatbirdPollDraft.maxGraphemes)")
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(tooLong ? theme.semantic(.danger) : theme.text(.secondary))
          .accessibilityLabel("\(option.text.count) of \(CatbirdPollDraft.maxGraphemes) characters")
        if canRemove {
          CatbirdIconButton(systemImage: "minus.circle", label: "Remove choice \(number)", kind: .quiet) {
            if CatbirdPollDraft.hasVisibleText(option.text) {
              choiceToRemove = option.id
              confirmingRemoval = true
            } else {
              editor.poll?.removeOption(id: option.id)
            }
          }
        }
      }
    }
  }

  private func validationError(for option: CatbirdPollDraft.Option) -> String? {
    if option.text.count > CatbirdPollDraft.maxGraphemes {
      return String(localized: "Keep choices to \(CatbirdPollDraft.maxGraphemes) characters.")
    }
    if !option.text.isEmpty && !option.isValid { return String(localized: "Enter a choice.") }
    return nil
  }

  /// Text input can commit after a choice was removed. Never write to a reused index.
  private func choiceText(id: UUID) -> Binding<String> {
    Binding(
      get: { editor.poll?.options.first { $0.id == id }?.text ?? "" },
      set: { value in
        guard let index = editor.poll?.options.firstIndex(where: { $0.id == id }) else { return }
        editor.poll?.options[index].text = value
      }
    )
  }

  @ViewBuilder
  private func endTime(_ poll: CatbirdPollDraft) -> some View {
    Toggle(
      "Set an end time",
      isOn: Binding(
        get: { editor.poll?.endsAt != nil },
        set: { editor.poll?.endsAt = $0 ? Date().addingTimeInterval(86_400) : nil }
      )
    )
    .appFont(AppTextRole.body)
    .frame(minHeight: ControlHeight.minHitTarget)
    .accessibilityIdentifier("composer-poll-set-end")

    if let date = poll.endsAt {
      DatePicker(
        "Ends",
        selection: Binding(
          get: { editor.poll?.endsAt ?? date },
          set: { editor.poll?.endsAt = $0 }
        ), displayedComponents: [.date, .hourAndMinute]
      )
      .datePickerStyle(.compact)
      .accessibilityIdentifier("composer-poll-end")
      TimelineView(.periodic(from: .now, by: 30)) { context in
        if date <= context.date {
          Text("This end time has passed. Choose a later one.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.semantic(.danger))
        }
      }
    } else {
      Text("Default duration is one day.")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
  }
}
