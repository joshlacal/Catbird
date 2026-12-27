import SwiftUI

/// Collapsible banner keeping suspected spam and reply-cloaked notifications folded
/// out of the main inbox while preserving opt-in inspection with reason badges.
struct FoldedSpamNotificationsRow: View {
  let count: Int
  var reasons: [String] = []
  @Binding var isExpanded: Bool
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        isExpanded.toggle()
      }
    } label: {
      HStack(alignment: .top, spacing: Space.md) {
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

          Text(Self.subtitle(for: reasons))
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)

          if !reasons.isEmpty {
            HStack(spacing: Space.xs) {
              ForEach(reasons.prefix(3), id: \.self) { reason in
                CatbirdBadge(Text(reason), tone: .warning)
              }
              if reasons.count > 3 {
                CatbirdBadge(Text(verbatim: "+\(reasons.count - 3)"), tone: .neutral)
              }
            }
            .padding(.top, Space.hairline)
          }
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
        ? String(
          localized: "Hides filtered notifications",
          comment: "Accessibility hint for collapsing filtered spam notifications"
        )
        : String(
          localized: "Shows filtered notifications",
          comment: "Accessibility hint for expanding filtered spam notifications"
        )
    )
  }

  static func subtitle(for reasons: [String]) -> String {
    let automatedTitle = NotificationModeration.automatedAccountReasonTitle
    let hasAutomated = reasons.contains(automatedTitle)
    let hasOtherReasons = reasons.contains { $0 != automatedTitle }
    switch (hasAutomated, hasOtherReasons) {
    case (true, true):
      return String(
        localized: "Hidden automated accounts and suspected spam",
        comment: "Subtitle when the filtered drawer contains both automated accounts and spam notifications."
      )
    case (true, false):
      return String(
        localized: "Hidden automated accounts",
        comment: "Subtitle when the filtered drawer contains only automated-account notifications."
      )
    case (false, _):
      return String(
        localized: "Hidden suspected spam or cloaked mentions",
        comment: "Subtitle explaining why notifications were folded into the filtered drawer."
      )
    }
  }
}
