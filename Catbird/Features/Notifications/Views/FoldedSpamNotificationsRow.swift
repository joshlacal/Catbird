import SwiftUI

/// Collapsible banner keeping suspected spam and reply-cloaked notifications folded
/// out of the main inbox while preserving opt-in inspection.
struct FoldedSpamNotificationsRow: View {
  let count: Int
  @Binding var isExpanded: Bool
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        isExpanded.toggle()
      }
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: "shield.lefthalf.filled")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(theme.semantic(.warning))
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(
            count == 1 ? "1 filtered notification" : "\(count) filtered notifications",
            comment: "Header for notifications folded by Catbird's anti-spam and reply-cloak shield."
          )
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))

          Text(
            "Hidden suspected spam or cloaked mentions",
            comment: "Subtitle explaining why notifications were folded into the filtered drawer."
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
        }

        Spacer(minLength: Space.sm)

        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .catbirdCard(.panel)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("notifications.foldedSpamToggle")
    .accessibilityHint(
      isExpanded
        ? String(localized: "Hides filtered notifications", comment: "Accessibility hint for collapsing filtered spam notifications")
        : String(localized: "Shows filtered notifications", comment: "Accessibility hint for expanding filtered spam notifications")
    )
  }
}
