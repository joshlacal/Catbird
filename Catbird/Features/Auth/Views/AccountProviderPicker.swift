import SwiftUI

/// The provider choices on the sign-in and create-account steps: each named provider
/// and "Another Account Host" as its own row on one glass card. The chosen row carries
/// an accent highlight that slides to the next choice.
struct AccountProviderPicker: View {
  enum Mode: Equatable, Sendable {
    case signIn
    case signUp
  }

  @Binding var selection: AccountProviderChoice
  var mode: Mode = .signUp
  var isDisabled = false

  @Namespace private var highlight
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var headerText: Text {
    switch mode {
    case .signIn:
      Text("Choose your account provider", comment: "Heading above the list of account providers on the sign-in step.")
    case .signUp:
      Text("Choose where your account lives", comment: "Heading above the list of account providers on the create-account step.")
    }
  }

  private var customHostDetailText: Text {
    switch mode {
    case .signIn:
      Text("Sign in with the address of any personal data server", comment: "Explains the Another Account Host choice when signing in.")
    case .signUp:
      Text("Enter the address of any personal data server", comment: "Explains the Another Account Host choice when creating an account.")
    }
  }

  var body: some View {
    VStack(spacing: Space.xs) {
      headerText
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.providerCardLabel(.secondary, onOpaqueCard: reduceTransparency || theme.isTrueBlack))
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
        title: Text("Another Account Host", comment: "Create-account choice for typing the address of any AT Protocol account host."),
        detail: customHostDetailText,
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
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var chosenStyle: AnyShapeStyle { AnyShapeStyle(theme.onAccent) }
  private var onOpaqueCard: Bool { reduceTransparency || theme.isTrueBlack }
  private var restingStyle: AnyShapeStyle { theme.providerCardLabel(.primary, onOpaqueCard: onOpaqueCard) }
  private var quietStyle: AnyShapeStyle { theme.providerCardLabel(.secondary, onOpaqueCard: onOpaqueCard) }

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
          .foregroundStyle(isSelected ? chosenStyle : quietStyle)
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

private extension CatbirdThemeColors {
  /// The colour for a label on the provider card. On glass, labels take the
  /// system label styles, which follow the glass in light and dark; theme text
  /// colours do not follow the system appearance on the signed-out screen. With
  /// Reduce Transparency (or True Black) the card is an opaque theme surface
  /// instead, so its labels take the theme text colours that match it.
  func providerCardLabel(_ role: CatbirdTextRoleColor, onOpaqueCard: Bool) -> AnyShapeStyle {
    if onOpaqueCard { return AnyShapeStyle(text(role)) }
    return role == .primary ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
  }
}
