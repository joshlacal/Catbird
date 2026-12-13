import SwiftUI

/// Subtle, neutral inline bio context callout displayed above the profile description
/// and links when an account carries an active `automated-funnel` label.
struct ProfileAutomatedFunnelCallout: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .top, spacing: Space.sm) {
      Image(systemName: "info.circle")
        .catbirdSymbol(.compact, weight: .semibold)
        .foregroundStyle(theme.semantic(.neutral))
        .accessibilityHidden(true)

      Text(
        "Heads up: this account mass-replies across unrelated threads to drive clicks to an external link.",
        comment: "Inline profile bio context banner when an account carries an active automated-funnel label."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.notice(.neutral), radius: .md)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("profile.automatedFunnelCallout")
  }
}
