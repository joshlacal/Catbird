import SwiftUI

/// Narrows the Feeds drawer to matching feeds. Its button puts the whole search away.
struct FeedsDrawerSearchField: View {
  @Binding var text: String
  @Binding var isPresented: Bool

  @FocusState private var isFocused: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.md) {
      Image(systemName: "magnifyingglass")
        .catbirdSymbol(.row, weight: .medium)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      TextField(
        "Search your feeds", text: $text,
        prompt: Text("Search your feeds").foregroundStyle(theme.text(.secondary))
      )
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.primary))
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .focused($isFocused)
      .submitLabel(.search)
      .accessibilityIdentifier("feeds.search.field")
      Button {
        isPresented = false
      } label: {
        Image(systemName: "xmark.circle.fill")
          .catbirdSymbol(.compact)
          .foregroundStyle(theme.text(.secondary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Close feed search")
    }
    .padding(.leading, Space.lg)
    .padding(.trailing, Space.xs)
    .frame(minHeight: ControlHeight.lg)
    .modifier(LaunchpadGlassChip(radius: .xl, isEnabled: true))
    .task { isFocused = true }
  }
}
