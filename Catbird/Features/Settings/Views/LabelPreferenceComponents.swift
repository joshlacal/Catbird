import Petrel
import SwiftUI

// MARK: - Label preference components

/// A choice being saved for one label, shown until the confirmed preferences arrive.
struct PendingLabelChoice: Equatable {
  let identifier: String
  let preference: LabelPreference

  func preference(for identifier: String) -> LabelPreference? {
    identifier == self.identifier ? preference : nil
  }
}

/// A segmented Show / Warn / Hide choice for one label, with an optional line under it that says
/// what the current choice does to a post carrying that label.
struct LabelPreferenceSelector: View {
  let title: String
  let description: String
  /// `false` for labels with nothing to warn with; only Show and Hide are offered.
  var canWarn = true
  /// What the current choice does, from the moderation engine. Nil omits the line.
  var outcome: ContentFilterPreview.Outcome?
  /// Shows a compact inline saving spinner beside the row title while a write is in flight.
  var isSavingRow = false
  @Binding var selection: LabelPreference

  @Environment(\.catbirdTheme) private var theme

  private var options: [LabelPreference] { canWarn ? [.ignore, .warn, .hide] : [.ignore, .hide] }

  private func outcomeColor(for outcome: ContentFilterPreview.Outcome) -> Color {
    switch outcome {
    case .shown, .labeled:
      return theme.text(.secondary)
    case .contentBlurred, .mediaBlurred:
      return theme.semantic(.warning)
    case .removedFromFeeds:
      return theme.semantic(.danger)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        if isSavingRow {
          Spacer(minLength: Space.xs)
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel(Text("Saving", comment: "Accessibility label for inline row saving indicator"))
        }
      }

      if !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }

      Picker(title, selection: $selection) {
        ForEach(options, id: \.self) { option in
          Text(option.settingsOptionTitle).tag(option)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding(.top, Space.xs)

      if let outcome {
        Label(outcome.summary, systemImage: outcome.systemImage)
          .appFont(AppTextRole.caption)
          .foregroundStyle(outcomeColor(for: outcome))
      }
    }
    .padding(.vertical, Space.sm)
  }
}

/// A label that can't be changed here, with the value in effect and the reason.
struct LabelPreferenceStatusRow: View {
  let title: String
  let description: String
  let value: LabelPreference?
  let note: LocalizedStringKey
  let systemImage: String

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
          .appFont(AppTextRole.headline)
        Spacer()
        if let value {
          CatbirdBadge(Text(value.settingsOptionTitle), tone: .neutral)
        }
      }
      if !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
      Label(note, systemImage: systemImage)
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, Space.sm)
    .accessibilityElement(children: .combine)
  }
}
