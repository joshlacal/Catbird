import SwiftUI

/// Floating pill-style input bar with Liquid Glass support for iOS 26+
struct UnifiedInputBar: View {
  @Binding var text: String
  let onSend: (String) -> Void
  var attachedEmbed: UnifiedEmbed?
  var onRemoveEmbed: (() -> Void)?
  var onAttachTapped: (() -> Void)?
  var onMicTapped: (() -> Void)?
  var onFocus: (() -> Void)? = nil
  var isRecording: Bool = false
  var placeholder: String = String(localized: "Message", comment: "Placeholder text in the chat message input bar")
  var isDisabled: Bool = false
  var showsInputBackground: Bool = true
  var clearsDraftOnSend: Bool = true

  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @FocusState private var isFocused: Bool

  private var canSend: Bool {
    !isDisabled && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachedEmbed != nil)
  }

  var body: some View {
    VStack(spacing: 8) {
      // Attached embed preview
      if let embed = attachedEmbed {
        attachedEmbedPreview(embed)
      }

      // Input row
      inputRow
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .inputBarBackground()
  }

  // MARK: - Input Row

  private var inputRow: some View {
    HStack(spacing: Space.sm) {
      // Attach button (optional)
      if let onAttach = onAttachTapped {
        CatbirdIconButton(
          systemImage: "plus",
          label: "Attach media",
          size: .sm,
          style: .muted,
          action: onAttach
        )
        .accessibilityHint("Adds photos or media to your message")
      }

      // Text field
      TextField(placeholder, text: $text, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(1...5)
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in
          if focused {
            onFocus?()
          }
        }
        .disabled(isDisabled)
        #if os(macOS)
        .onKeyPress(.return, phases: .down) { event in
          if event.modifiers.contains(.shift) {
            text.append("\n")
            return .handled
          }
          if canSend {
            sendMessage()
            return .handled
          }
          return .ignored
        }
        #endif
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.sm)
        .background(
          Radius.capsule
            .fill(showsInputBackground ? Color.secondary.opacity(0.1) : Color.clear)
        )

      // Send or Mic button
      if canSend {
        CatbirdIconButton(
          systemImage: "arrow.up",
          label: "Send message",
          size: .sm,
          style: .primary
        ) {
          self.sendMessage()
        }
        .catbirdAnimation(MotionIntent.instant, value: canSend)
        .accessibilityHint("Sends the current message")
      } else if let onMic = onMicTapped {
        CatbirdIconButton(
          systemImage: isRecording ? "stop.fill" : "mic.fill",
          label: isRecording ? "Stop voice recording" : "Record voice message",
          size: .sm,
          style: isRecording ? .destructive : .muted,
          action: onMic
        )
        .catbirdAnimation(MotionIntent.instant, value: isRecording)
        .accessibilityHint(isRecording ? "Stops recording and attaches audio" : "Begins recording a voice message")
      } else {
        CatbirdIconButton(
          systemImage: "arrow.up",
          label: "Send message",
          size: .sm,
          style: .muted
        ) {
          self.sendMessage()
        }
        .disabled(true)
        .accessibilityHint("Type a message or attach an item to send")
      }
    }
  }

  // MARK: - Attached Embed Preview

  @ViewBuilder
  private func attachedEmbedPreview(_ embed: UnifiedEmbed) -> some View {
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

  private func embedTitle(for embed: UnifiedEmbed) -> String {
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

  private func embedSubtitle(for embed: UnifiedEmbed) -> String {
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
    case .image(let imageData):
      return "\(imageData.width)x\(imageData.height)"
    case .audio(let data):
      return Duration.milliseconds(data.durationMs).formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
    case .groupInvitation:
      return String(localized: "Separate group invitation", comment: "Subtitle for an encrypted group invitation attachment")
    case .encryptedGroupInviteLink:
      return String(localized: "Encrypted group invite link", comment: "Subtitle for an encrypted group invite link attachment")
    case .groupInvite(let invite):
      switch invite {
      case .preview(let name, _, _, _):
        return name
      case .unavailable:
        return String(localized: "Invite unavailable", comment: "Subtitle when a group invite link is no longer valid")
      }
    }
  }

  // MARK: - Actions

  private func sendMessage() {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canSend else { return }
    onSend(trimmed)
    if clearsDraftOnSend { text = "" }
  }
}

// MARK: - Liquid Glass Background

private extension View {
  func inputBarBackground() -> some View {
    self.catbirdGlass(.regular, in: Radius.xl.shape, interactive: false, tinted: false)
  }
}

// MARK: - Preview

#Preview {
  VStack {
    Spacer()

    UnifiedInputBar(
      text: .constant(""),
      onSend: { _ in }
    )

    UnifiedInputBar(
      text: .constant("Hello, this is a message!"),
      onSend: { _ in }
    )

    UnifiedInputBar(
      text: .constant(""),
      onSend: { _ in },
      attachedEmbed: .link(LinkEmbedData(
        url: URL(string: "https://example.com")!,
        title: "Example Link",
        description: nil,
        thumbnailURL: nil
      )),
      onRemoveEmbed: {}
    )
  }
  .padding()
  .background(Color.gray.opacity(0.2))
}
