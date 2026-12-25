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
        .foregroundStyle(theme.text(.primary))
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

  var body: some View {
    let label = isSelected ? theme.onAccent : theme.text(.primary)
    Button(action: action) {
      HStack(spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          title
            .appFont(AppTextRole.headline)
            .foregroundStyle(label)
          detail
            .appFont(AppTextRole.footnote)
            .foregroundStyle(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .appFont(AppTextRole.title3)
          .foregroundStyle(isSelected ? theme.onAccent : theme.text(.secondary))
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
