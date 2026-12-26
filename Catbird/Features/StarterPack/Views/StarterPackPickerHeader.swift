import SwiftUI

/// The search field above the people or feeds going into a starter pack, and how many are in it.
struct StarterPackPickerHeader: View {
  @Binding var searchText: String
  let prompt: String
  let tally: Text
  var hint: Text?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.sm) {
      CatbirdTextField(
        text: $searchText,
        prompt: prompt,
        leadingSystemImage: "magnifyingglass",
        autocorrectionDisabled: true,
        submitLabel: .search
      )

      HStack(alignment: .firstTextBaseline, spacing: Space.md) {
        tally
          .frame(maxWidth: .infinity, alignment: .leading)
        hint
      }
      .appFont(AppTextRole.footnote.monospacedDigits())
      .foregroundStyle(theme.text(.secondary))
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.sm)
  }
}
