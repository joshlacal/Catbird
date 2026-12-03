import SwiftUI

/// The visible choice between an encrypted chat and a Bluesky DM on the new one-to-one chat
/// screen. The selected side is always shown; the encrypted side shows a progress mark while
/// the person's records are read and is dimmed, with its reason, when it is unavailable.
struct DirectChatKindSwitch: View {
  let selected: ChatConversationKind
  let encryptedOption: DirectChatEncryptedOption
  let isLocked: Bool
  let onSelect: (ChatConversationKind) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.xs) {
      segment(.encrypted)
      segment(.bluesky)
    }
    .padding(Space.xs)
    .catbirdGlass(.regular, in: Capsule())
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("Conversation type", comment: "Accessibility label for the encrypted chat or Bluesky DM switch"))
    .accessibilityIdentifier("directChatDraft.kindSwitch")
  }

  private func segment(_ kind: ChatConversationKind) -> some View {
    let isSelected = kind == selected
    let isDimmed = kind == .encrypted && isEncryptedDimmed
    return Button {
      onSelect(kind)
    } label: {
      HStack(spacing: Space.xs) {
        Image(systemName: kind.optionSystemImage)
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(iconColor(kind, isSelected: isSelected))
          .accessibilityHidden(true)
        Text(title(kind))
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(textColor(isSelected: isSelected, isDimmed: isDimmed))
          .lineLimit(1)
          .minimumScaleFactor(0.8)
        if kind == .encrypted, encryptedOption == .checking {
          ProgressView()
            .controlSize(.mini)
            .accessibilityHidden(true)
        }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.catbird(isSelected ? .primary : .quiet, size: .md, fullWidth: true, haptic: !isSelected))
    .disabled(isLocked)
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    .accessibilityValue(accessibilityValue(kind))
    .accessibilityIdentifier("directChatDraft.kind.\(kind.rawValue)")
  }

  private var isEncryptedDimmed: Bool {
    switch encryptedOption {
    case .available, .checking: return false
    case .unavailable, .needsSetup: return true
    }
  }

  private func title(_ kind: ChatConversationKind) -> String {
    switch kind {
    case .encrypted:
      return String(localized: "Encrypted", comment: "Kind switch option for an end-to-end encrypted chat")
    case .bluesky:
      return kind.optionTitle
    }
  }

  private func textColor(isSelected: Bool, isDimmed: Bool) -> Color {
    if isSelected { return theme.onAccent }
    return theme.text(isDimmed ? .tertiary : .primary)
  }

  private func iconColor(_ kind: ChatConversationKind, isSelected: Bool) -> Color {
    if isSelected { return theme.onAccent }
    if kind == .encrypted, !isEncryptedDimmed { return theme.semantic(.encryptionShield) }
    return theme.text(.secondary)
  }

  private func accessibilityValue(_ kind: ChatConversationKind) -> Text {
    guard kind == .encrypted else { return Text(verbatim: "") }
    switch encryptedOption {
    case .available:
      return Text(verbatim: "")
    case .checking:
      return Text("Checking", comment: "Accessibility value while checking whether a person can receive encrypted chats")
    case .unavailable(let reason):
      return Text(verbatim: reason)
    case .needsSetup:
      return Text("Not set up", comment: "Accessibility value when encrypted chat is not set up for this account")
    }
  }
}
