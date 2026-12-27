import SwiftUI

// MARK: - Attached Embed Preview & Copy Helpers

extension UnifiedInputBar {
  @ViewBuilder
  func attachedEmbedPreview(_ embed: UnifiedEmbed) -> some View {
    HStack(spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(embedTitle(for: embed))
          .appFont(AppTextRole.caption)
          .fontWeight(.medium)
          .lineLimit(1)

        Text(embedSubtitle(for: embed))
          .appFont(AppTextRole.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer()

      CatbirdIconButton(
        systemImage: "xmark.circle.fill",
        label: "Remove attached item",
        size: .sm,
        style: .quiet
      ) {
        self.onRemoveEmbed?()
      }
      .accessibilityHint("Removes the current attachment")
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .catbirdCard(.embed)
  }

  func embedTitle(for embed: UnifiedEmbed) -> String {
    switch embed {
    case .blueskyRecord:
      return String(localized: "Shared Post")
    case .link(let link):
      return link.title ?? String(localized: "Link", comment: "Fallback title for a link attachment in chat")
    case .gif:
      return String(localized: "GIF", comment: "Title for a GIF attachment in chat")
    case .post(let post):
      return post.authorHandle ?? String(localized: "Shared Post")
    case .tile(let tile):
      return tile.name
    case .image:
      return String(localized: "Image", comment: "Title for an image attachment in chat")
    case .audio:
      return String(localized: "Voice Message", comment: "Title for a voice message attachment in chat")
    case .groupInvite, .groupInvitation, .encryptedGroupInviteLink:
      return String(localized: "Group Invite", comment: "Title for a group chat invite attachment")
    }
  }

  func embedSubtitle(for embed: UnifiedEmbed) -> String {
    switch embed {
    case .blueskyRecord(let record):
      return record.uri
    case .link(let link):
      return link.url.host ?? link.url.absoluteString
    case .gif(let gif):
      return gif.url.absoluteString
    case .post(let post):
      return post.text ?? post.uri
    case .tile(let tile):
      return tile.tileDescription ?? tile.uri
    default:
      return mediaOrInviteSubtitle(for: embed)
    }
  }

  private func mediaOrInviteSubtitle(for embed: UnifiedEmbed) -> String {
    switch embed {
    case .image(let imageData):
      return "\(imageData.width)x\(imageData.height)"
    case .audio(let data):
      return Duration.milliseconds(data.durationMs).formatted(
        .units(allowed: [.minutes, .seconds], width: .narrow)
      )
    case .groupInvitation:
      return String(
        localized: "Separate group invitation",
        comment: "Subtitle for an encrypted group invitation attachment"
      )
    case .encryptedGroupInviteLink:
      return String(
        localized: "Encrypted group invite link",
        comment: "Subtitle for an encrypted group invite link attachment"
      )
    case .groupInvite(let invite):
      switch invite {
      case .preview(let name, _, _, _):
        return name
      case .unavailable:
        return String(
          localized: "Invite unavailable",
          comment: "Subtitle when a group invite link is no longer valid"
        )
      }
    default:
      return ""
    }
  }
}

// MARK: - macOS Keyboard Navigation

struct UnifiedInputBarKeyPressModifier: ViewModifier {
  let isMentionPopupOpen: Bool
  let canSend: Bool
  let onMentionUp: () -> Void
  let onMentionDown: () -> Void
  let onMentionAccept: () -> Void
  let onMentionDismiss: () -> Void
  let onInsertNewline: () -> Void
  let onSend: () -> Void

  func body(content: Content) -> some View {
    #if os(macOS)
      content
        .onKeyPress(.upArrow, phases: .down) { _ in
          guard isMentionPopupOpen else { return .ignored }
          onMentionUp()
          return .handled
        }
        .onKeyPress(.downArrow, phases: .down) { _ in
          guard isMentionPopupOpen else { return .ignored }
          onMentionDown()
          return .handled
        }
        .onKeyPress(.tab, phases: .down) { event in
          guard isMentionPopupOpen, event.modifiers.isEmpty else { return .ignored }
          onMentionAccept()
          return .handled
        }
        .onKeyPress(.escape, phases: .down) { _ in
          guard isMentionPopupOpen else { return .ignored }
          onMentionDismiss()
          return .handled
        }
        .onKeyPress(.return, phases: .down) { event in
          if isMentionPopupOpen, event.modifiers.isEmpty {
            onMentionAccept()
            return .handled
          }
          if event.modifiers.contains(.shift) {
            onInsertNewline()
            return .handled
          }
          if canSend {
            onSend()
            return .handled
          }
          return .ignored
        }
    #else
      content
    #endif
  }
}

// MARK: - Reply & Edit Mode Banner

struct UnifiedInputModeBanner: View {
  @Environment(\.catbirdTheme) private var theme

  let systemImage: String
  let title: String
  let previewText: String?
  var errorMessage: String?
  let cancelLabel: LocalizedStringKey
  let onCancel: () -> Void

  private var hasError: Bool {
    guard let errorMessage else { return false }
    return !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: systemImage)
        .appFont(AppTextRole.caption)
        .foregroundStyle(hasError ? theme.semantic(.danger) : theme.accentText)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.caption.weight(.medium))
          .foregroundStyle(hasError ? theme.semantic(.danger) : theme.accentText)
          .lineLimit(1)

        if let errorMessage, hasError {
          Text(errorMessage)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.semantic(.danger))
            .lineLimit(2)
        } else if let previewText, !previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Text(previewText)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
      }

      Spacer(minLength: Space.xs)

      CatbirdIconButton(
        systemImage: "xmark.circle.fill",
        label: cancelLabel,
        size: .sm,
        style: .quiet,
        action: onCancel
      )
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .catbirdCard(.embed)
  }
}

// MARK: - Liquid Glass Background

extension View {
  func inputBarBackground() -> some View {
    self.catbirdGlass(.regular, in: Radius.xl.shape, interactive: false, tinted: false)
  }
}
