import SwiftUI

/// Floating compact `@handle` suggestion list rendered directly above a chat composer.
/// Shared across iOS, iPadOS, and macOS composers and styled strictly with Catbird design tokens.
struct ChatMentionSuggestionListView: View {
  let suggestions: [ChatMentionCandidate]
  let selectedIndex: Int
  let showsInChatBadge: Bool
  let onSelect: (ChatMentionCandidate) -> Void

  @Environment(\.catbirdTheme) private var theme

  /// Fits ~4–5 compact rows before scrolling.
  private var maximumListHeight: CGFloat {
    ControlHeight.lg * 5
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: Space.hairline) {
          ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, candidate in
            ChatMentionSuggestionRow(
              candidate: candidate,
              isSelected: index == selectedIndex,
              showsInChatBadge: showsInChatBadge && candidate.isLocalMember,
              onSelect: { onSelect(candidate) }
            )
            .id(candidate.id)
          }
        }
        .padding(Space.xs)
      }
      .frame(maxHeight: maximumListHeight)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: selectedIndex) { _, newIndex in
        guard suggestions.indices.contains(newIndex) else { return }
        proxy.scrollTo(suggestions[newIndex].id, anchor: .center)
      }
    }
    .catbirdGlass(.regular, in: Radius.lg.shape, interactive: false, tinted: false)
    .catbirdElevation(.floating)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("chat.composer.mentionSuggestions")
  }
}

// MARK: - Row

private struct ChatMentionSuggestionRow: View {
  let candidate: ChatMentionCandidate
  let isSelected: Bool
  let showsInChatBadge: Bool
  let onSelect: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: onSelect) {
      HStack(spacing: Space.sm) {
        CatbirdAvatar(
          url: candidate.avatarURL,
          displayName: candidate.displayName,
          handle: candidate.handle,
          size: AvatarSize.sm,
          did: candidate.did
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          if let displayName = candidate.displayName, !displayName.isEmpty {
            Text(verbatim: displayName)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)

            Text(verbatim: "@\(candidate.handle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          } else {
            Text(verbatim: "@\(candidate.handle)")
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .lineLimit(1)
          }
        }

        Spacer(minLength: Space.xs)

        if showsInChatBadge {
          CatbirdBadge(
            Text("In chat", comment: "Badge showing a mention suggestion is a member of this chat"),
            tone: .accent
          )
        }
      }
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .background(
        Radius.md.shape
          .fill(isSelected ? theme.surface(.elevated) : Color.clear)
      )
      .overlay {
        if isSelected {
          Radius.md.shape
            .strokeBorder(theme.border(.subtle), lineWidth: 1)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
    .accessibilityLabel(accessibilityLabelText)
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    .accessibilityIdentifier("chat.composer.mentionSuggestion.\(candidate.handle)")
  }

  private var accessibilityLabelText: String {
    var parts: [String] = []
    if let displayName = candidate.displayName, !displayName.isEmpty {
      parts.append(displayName)
    }
    parts.append("@\(candidate.handle)")
    if showsInChatBadge {
      parts.append(
        String(
          localized: "In chat", comment: "Accessibility suffix indicating a mention suggestion is a member of this chat"
        ))
    }
    return parts.joined(separator: ", ")
  }
}
