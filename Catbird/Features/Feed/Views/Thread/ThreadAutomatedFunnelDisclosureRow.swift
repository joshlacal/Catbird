import SwiftUI

/// Compact, tappable disclosure row keeping replies from accounts carrying an active
/// `automated-funnel` label sunk below normal human replies until expanded inline.
struct ThreadAutomatedFunnelDisclosureRow: View {
  let count: Int
  let isExpanded: Bool
  let onToggle: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        onToggle()
      }
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: "shield.lefthalf.filled")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(theme.semantic(.neutral))
          .accessibilityHidden(true)

        disclosureTitle
          .appFont(AppTextRole.footnote.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)

        Spacer(minLength: Space.sm)

        Image(systemName: "chevron.down")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.tertiary))
          .rotationEffect(.degrees(isExpanded ? 180 : 0))
          .catbirdAnimation(Motion.instant, value: isExpanded)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .catbirdCard(.panel, radius: .md)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("thread.automatedFunnelDisclosure")
    .accessibilityValue(
      isExpanded
        ? Text("Expanded", comment: "Accessibility value when sunk automated promo-funnel replies are visible.")
        : Text("Collapsed", comment: "Accessibility value when sunk automated promo-funnel replies are hidden.")
    )
    .accessibilityHint(
      isExpanded
        ? Text(
          "Hides automated promo-funnel replies",
          comment: "Accessibility hint for collapsing automated promo-funnel replies in a thread."
        )
        : Text(
          "Shows automated promo-funnel replies",
          comment: "Accessibility hint for expanding automated promo-funnel replies in a thread."
        )
    )
  }

  @ViewBuilder
  private var disclosureTitle: some View {
    if count == 1 {
      Text(
        "1 automated promo-funnel reply hidden",
        comment: "Disclosure label for one sunk automated promo-funnel reply in a thread."
      )
    } else {
      Text(
        "\(count) automated promo-funnel replies hidden",
        comment: "Disclosure label for multiple sunk automated promo-funnel replies in a thread."
      )
    }
  }
}
