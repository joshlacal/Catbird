import SwiftUI

// MARK: - Inline Muted Word Rule Row

struct MuteWordRuleRow: View {
  let word: MutedWord
  let hasUniqueID: Bool
  let editable: Bool
  let fallbackTargetsDescription: String
  let onEditText: () -> Void
  let onToggleScope: () -> Void
  let onToggleExcludeFollowing: () -> Void
  let onSelectDuration: (MuteWordsSettingsView.MuteDuration) -> Void
  let onRemove: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var isContentAndTags: Bool {
    word.targets.contains("content")
  }

  private var isExcludingFollowing: Bool {
    word.actorTarget == "exclude-following"
  }

  private var isExpired: Bool {
    guard let expiresAt = word.expiresAt else { return false }
    return expiresAt <= Date()
  }

  private var scopeChipTitle: String {
    if isContentAndTags {
      return String(localized: "Text & tags", comment: "Compact inline scope chip for post text and hashtags")
    }
    if word.targets.contains("tag") {
      return String(localized: "Tags only", comment: "Compact inline scope chip for hashtags only")
    }
    return String(localized: "Custom scope", comment: "Compact inline scope chip for a custom target rule")
  }

  private var durationChipTitle: String {
    guard let expiresAt = word.expiresAt else {
      return String(localized: "Forever", comment: "Muted word duration chip when rule does not expire")
    }
    return expiresAt.formatted(date: .abbreviated, time: .omitted)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Button(action: onEditText) {
          Text(word.value)
            .appFont(AppTextRole.body)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable)
        .accessibilityHint(
          editable
            ? Text("Edit muted word text", comment: "Accessibility hint on muted word term button")
            : Text("")
        )
        .accessibilityIdentifier("settings.mutedWords.term.\(word.id)")

        Button(action: onRemove) {
          Image(systemName: "trash")
            .foregroundStyle(theme.semantic(.danger))
            .frame(width: IconSize.md, height: IconSize.md)
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable)
        .accessibilityLabel("Remove “\(word.value)”")
        .accessibilityIdentifier("settings.mutedWords.remove.\(word.id)")
      }

      if hasUniqueID {
        inlineControls
      } else {
        readOnlySummary
      }
    }
    .padding(.vertical, Space.xs)
  }

  private var inlineControls: some View {
    LabelChipFlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.xs) {
      CatbirdChip(
        title: Text(scopeChipTitle),
        systemImage: isContentAndTags ? "text.quote" : "number",
        isSelected: false,
        size: .sm,
        action: onToggleScope
      )
      .disabled(!editable)
      .accessibilityLabel("Mute scope: \(scopeChipTitle)")
      .accessibilityHint("Switches between post text and tags or tags only")
      .accessibilityIdentifier("settings.mutedWords.scope.\(word.id)")

      CatbirdChip(
        title: Text("Exclude following"),
        systemImage: isExcludingFollowing ? "person.2.slash.fill" : "person.2",
        isSelected: isExcludingFollowing,
        size: .sm,
        action: onToggleExcludeFollowing
      )
      .disabled(!editable)
      .accessibilityLabel("Exclude people I follow")
      .accessibilityValue(isExcludingFollowing ? "On" : "Off")
      .accessibilityIdentifier("settings.mutedWords.excludeFollowing.\(word.id)")

      if isExpired {
        CatbirdChip(
          title: Text("Extend 7d"),
          systemImage: "clock.arrow.circlepath",
          isSelected: false,
          size: .sm,
          action: { onSelectDuration(.week) }
        )
        .disabled(!editable)
        .accessibilityLabel("Extend muted word by 7 days")
        .accessibilityIdentifier("settings.mutedWords.extend.\(word.id)")

        CatbirdChip(
          title: Text("Remove"),
          systemImage: "trash",
          isSelected: false,
          size: .sm,
          action: onRemove
        )
        .disabled(!editable)
        .accessibilityLabel("Remove expired muted word “\(word.value)”")
        .accessibilityIdentifier("settings.mutedWords.removeExpired.\(word.id)")
      } else {
        Menu {
          ForEach(MuteWordsSettingsView.MuteDuration.allCases) { duration in
            Button(duration.title) {
              onSelectDuration(duration)
            }
          }
        } label: {
          CatbirdChip(
            title: Text(durationChipTitle),
            systemImage: "clock",
            isSelected: word.expiresAt != nil,
            size: .sm
          )
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editable)
        .accessibilityLabel("Duration: \(durationChipTitle)")
        .accessibilityHint("Changes when this muted word expires")
        .accessibilityIdentifier("settings.mutedWords.duration.\(word.id)")
      }
    }
  }

  private var readOnlySummary: some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      Text(fallbackTargetsDescription)
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
      Text("This muted word can only be removed from the Bluesky app.")
        .appFont(AppTextRole.caption)
        .foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}
