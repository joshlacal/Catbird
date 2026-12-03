import SwiftUI

/// The provider choices on the create-account step: each named provider and
/// "Another Provider" as its own row on one glass card. The chosen row carries
/// an accent highlight that slides to the next choice.
struct AccountProviderPicker: View {
  @Binding var selection: AccountProviderChoice
  var isDisabled = false

  @Namespace private var highlight

  var body: some View {
    VStack(spacing: Space.xs) {
      Text("Choose where your account lives", comment: "Heading above the list of account providers on the create-account step.")
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.md)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.xs)
        .accessibilityAddTraits(.isHeader)

      ForEach(AccountProvider.featured) { provider in
        AccountProviderRow(
          title: Text(verbatim: provider.name),
          detail: Text(verbatim: provider.displayHost),
          isSelected: selection == .featured(provider),
          highlight: highlight
        ) {
          choose(.featured(provider))
        }
        .accessibilityIdentifier("login.provider.\(provider.id)")
      }

      AccountProviderRow(
        title: Text("Another Provider", comment: "Create-account choice for typing the address of any AT Protocol account provider."),
        detail: Text("Enter any provider’s address", comment: "Explains the Another Provider choice when creating an account."),
        isSelected: selection == .custom,
        highlight: highlight
      ) {
        choose(.custom)
      }
      .accessibilityIdentifier("login.provider.custom")
    }
    .padding(Space.sm)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .disabled(isDisabled)
  }

  private func choose(_ choice: AccountProviderChoice) {
    guard choice != selection else { return }
    PlatformHaptics.selection()
    selection = choice
  }
}

private struct AccountProviderRow: View {
  let title: Text
  let detail: Text
  let isSelected: Bool
  let highlight: Namespace.ID
  let action: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var chosenStyle: AnyShapeStyle { AnyShapeStyle(theme.onAccent) }

  /// Unchosen rows sit straight on the glass, so they take the system label
  /// style, which follows the glass in light and dark. Theme text colours do
  /// not follow the system appearance on the signed-out screen.
  private var restingStyle: AnyShapeStyle { AnyShapeStyle(.primary) }

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          title
            .appFont(AppTextRole.headline)
            .foregroundStyle(isSelected ? chosenStyle : restingStyle)
          detail
            .appFont(AppTextRole.footnote)
            .foregroundStyle(isSelected ? chosenStyle : restingStyle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .appFont(AppTextRole.title3)
          .foregroundStyle(isSelected ? chosenStyle : AnyShapeStyle(.secondary))
          .contentTransition(.symbolEffect(.replace))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.lg)
      .background {
        if isSelected {
          Radius.lg.shape
            .fill(theme.accentChrome)
            .matchedGeometryEffect(id: "selection", in: highlight)
        }
      }
      .contentShape(Radius.lg.shape)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
