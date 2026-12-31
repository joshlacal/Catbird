import PetrelCatbird
import SwiftUI

/// The row opens a preview. Choosing this community is a separate action on that page.
struct CommunityCardTileView: View {
  let community: BlueCatbirdIntelDefs.CommunitySummary
  let isSelected: Bool
  let onPeek: () -> Void

  @Environment(\.catbirdTheme) private var theme

  /// A directory row has no verified accounts. VoiceOver describes only
  /// the community, with selection conveyed separately by the button trait.
  var accessibilitySummary: String {
    let title = community.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let description = community.description.trimmingCharacters(in: .whitespacesAndNewlines)
    if title.isEmpty { return description }
    if description.isEmpty || description == title { return title }
    return "\(title), \(description)"
  }

  var body: some View {
    Button(action: onPeek) {
      HStack(alignment: .firstTextBaseline, spacing: Space.md) {
        Image(systemName: isSelected ? "checkmark.circle.fill" : community.symbolName)
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(isSelected ? theme.accentText : theme.text(.secondary))
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(verbatim: community.title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
          Text(verbatim: community.description)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.vertical, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: accessibilitySummary))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityHint("Opens the community preview")
    .accessibilityIdentifier("intel.card.peek.\(community.communityId)")
  }
}
