import SwiftUI

/// Row displaying a single matched message in the unified chat inbox search `Messages` section.
struct ChatInboxMessageSearchRow: View {
  @Environment(\.catbirdTheme) private var theme

  let result: ChatInboxMessageSearchResult
  let onSelect: () -> Void

  var body: some View {
    Button(action: onSelect) {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Text(verbatim: result.conversationTitle)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          if result.isMLS {
            Image(systemName: "lock.fill")
              .catbirdSymbol(.caption)
              .foregroundStyle(theme.semantic(.encryptionShield))
              .accessibilityLabel(Text("Encrypted", comment: "Accessibility label for encrypted chat indicator"))
          }

          Spacer(minLength: Space.xs)

          Text(result.sentAt, style: .date)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)
        }

        snippetView
      }
      .padding(.vertical, Space.xs)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("chatInbox.messageSearchRow.\(result.messageID)")
  }

  private var snippetView: some View {
    Group {
      if result.senderName != result.conversationTitle {
        Text(verbatim: "\(result.senderName): ")
          .appFont(AppTextRole.footnote.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
          + Text(result.highlightedSnippet(accentColor: theme.accentText))
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
      } else {
        Text(result.highlightedSnippet(accentColor: theme.accentText))
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .lineLimit(2)
    .truncationMode(.tail)
  }
}
