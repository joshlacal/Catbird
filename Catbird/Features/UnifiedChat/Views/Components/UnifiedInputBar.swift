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
  var replyBannerTitle: String?
  var replyBannerText: String?
  var onCancelReply: (() -> Void)?
  var isEditing: Bool = false
  var editingPreviewText: String?
  var onCancelEdit: (() -> Void)?
  var placeholder: String = String(localized: "Message", comment: "Placeholder text in the chat message input bar")
  var isDisabled: Bool = false
  var showsInputBackground: Bool = true
  var clearsDraftOnSend: Bool = true
  var mentionSource: ChatMentionSource? = nil
  var mentionSourceID: String? = nil

  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @FocusState private var isFocused: Bool
  @State private var mentionSuggester: ChatMentionSuggester?
  @State private var textSelection: TextSelection?
  @State private var isApplyingMentionSelection = false
  @State private var blurDismissTask: Task<Void, Never>?

  private var canSend: Bool {
    !isDisabled && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachedEmbed != nil)
  }

  private var isMentionPopupOpen: Bool {
    mentionSuggester?.isPresented == true
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      if let suggester = mentionSuggester, suggester.isPresented {
        ChatMentionSuggestionListView(
          suggestions: suggester.suggestions,
          selectedIndex: suggester.selectedIndex,
          showsInChatBadge: suggester.showsInChatBadge,
          onSelect: { candidate in
            applyMentionCandidate(candidate)
          }
        )
        .transition(.opacity)
      }

      VStack(spacing: Space.sm) {
        if isEditing {
          UnifiedInputModeBanner(
            systemImage: "pencil",
            title: String(localized: "Editing message", comment: "Banner title while editing a sent chat message"),
            previewText: editingPreviewText,
            cancelLabel: "Cancel editing",
            onCancel: { onCancelEdit?() }
          )
        } else if replyBannerTitle != nil || replyBannerText != nil {
          UnifiedInputModeBanner(
            systemImage: "arrowshape.turn.up.left.fill",
            title: replyBannerTitle
              ?? String(localized: "Replying", comment: "Fallback banner title while replying to a chat message"),
            previewText: replyBannerText,
            cancelLabel: "Cancel reply",
            onCancel: { onCancelReply?() }
          )
        }

        // Attached embed preview
        if let embed = attachedEmbed {
          attachedEmbedPreview(embed)
        }

        // Input row
        inputRow
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)
      .inputBarBackground()
    }
    .catbirdAnimation(Motion.instant, value: isMentionPopupOpen)
    .onAppear {
      syncMentionSuggester(resetExisting: false)
    }
    .onChange(of: mentionSourceID) { _, _ in
      syncMentionSuggester(resetExisting: true)
    }
    .onChange(of: text) { _, newValue in
      guard !isApplyingMentionSelection else { return }
      updateMentionQuery(for: newValue)
    }
    .onChange(of: textSelection) { _, _ in
      guard !isApplyingMentionSelection, isFocused else { return }
      updateMentionQuery(for: text)
    }
    .onDisappear {
      blurDismissTask?.cancel()
      blurDismissTask = nil
    }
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
      TextField(placeholder, text: $text, selection: $textSelection, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(1...5)
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in
          if focused {
            blurDismissTask?.cancel()
            blurDismissTask = nil
            onFocus?()
            updateMentionQuery(for: text)
          } else {
            // Defer blur dismissal briefly so clicking a suggestion row on macOS
            // (especially with Full Keyboard Access) never tears down the button
            // between mouse-down and mouse-up.
            blurDismissTask?.cancel()
            blurDismissTask = Task { @MainActor in
              try? await Task.sleep(for: .milliseconds(150))
              guard !Task.isCancelled, !isFocused else { return }
              mentionSuggester?.dismiss(rememberCurrentQuery: false)
            }
          }
        }
        .disabled(isDisabled)
        .modifier(
          UnifiedInputBarKeyPressModifier(
            isMentionPopupOpen: isMentionPopupOpen,
            canSend: canSend,
            onMentionUp: { mentionSuggester?.moveSelectionUp() },
            onMentionDown: { mentionSuggester?.moveSelectionDown() },
            onMentionAccept: { acceptSelectedMention() },
            onMentionDismiss: { mentionSuggester?.dismiss(rememberCurrentQuery: true) },
            onInsertNewline: { insertNewlineAtCursor() },
            onSend: { sendMessage() }
          )
        )
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.sm)
        .background(
          Radius.capsule
            .fill(showsInputBackground ? Color.secondary.opacity(0.1) : Color.clear)
        )

      // Send or Mic button
      if isRecording, let onMic = onMicTapped {
        CatbirdIconButton(
          systemImage: "stop.fill",
          label: "Stop voice recording",
          size: .sm,
          style: .destructive,
          action: onMic
        )
        .catbirdAnimation(MotionIntent.instant, value: isRecording)
        .accessibilityHint("Stops recording and attaches audio")
      } else if canSend {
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
          systemImage: "mic.fill",
          label: "Record voice message",
          size: .sm,
          style: .muted,
          action: onMic
        )
        .catbirdAnimation(MotionIntent.instant, value: isRecording)
        .accessibilityHint("Begins recording a voice message")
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
    mentionSuggester?.dismiss(rememberCurrentQuery: false)
    onSend(trimmed)
    if clearsDraftOnSend {
      text = ""
      textSelection = nil
    }
  }

  // MARK: - Mention Helpers

  private func syncMentionSuggester(resetExisting: Bool) {
    guard let mentionSource else {
      mentionSuggester?.dismiss(rememberCurrentQuery: false)
      mentionSuggester = nil
      return
    }
    if resetExisting || mentionSuggester == nil {
      mentionSuggester?.dismiss(rememberCurrentQuery: false)
      mentionSuggester = ChatMentionSuggester(source: mentionSource)
    } else {
      mentionSuggester?.updateSource(mentionSource)
    }
  }

  private func updateMentionQuery(for value: String) {
    guard !isDisabled, let suggester = mentionSuggester else { return }
    let resolved = resolveCursor(in: value)
    if resolved.hasRangeSelection {
      suggester.dismiss(rememberCurrentQuery: false)
      return
    }
    suggester.update(text: value, cursorIndex: resolved.cursorIndex)
  }

  private func resolveCursor(in value: String) -> (hasRangeSelection: Bool, cursorIndex: String.Index) {
    if let selection = textSelection {
      switch selection.indices {
      case .selection(let range):
        if range.lowerBound != range.upperBound {
          return (true, range.lowerBound)
        }
        if range.lowerBound >= value.startIndex && range.lowerBound <= value.endIndex {
          return (false, range.lowerBound)
        }
      case .multiSelection(let rangeSet):
        if let first = rangeSet.ranges.first {
          if first.lowerBound != first.upperBound {
            return (true, first.lowerBound)
          }
          if first.lowerBound >= value.startIndex && first.lowerBound <= value.endIndex {
            return (false, first.lowerBound)
          }
        }
      @unknown default:
        break
      }
    }
    return (false, value.endIndex)
  }

  private func acceptSelectedMention() {
    blurDismissTask?.cancel()
    blurDismissTask = nil
    guard let suggester = mentionSuggester,
      let result = suggester.acceptSelected(in: text)
    else { return }
    applyMentionSelectionResult(result)
  }

  private func applyMentionCandidate(_ candidate: ChatMentionCandidate) {
    blurDismissTask?.cancel()
    blurDismissTask = nil
    guard let suggester = mentionSuggester,
      let result = suggester.selectCandidate(candidate, in: text)
    else { return }
    applyMentionSelectionResult(result)
  }

  private func applyMentionSelectionResult(_ result: ChatMentionDetector.SelectionResult) {
    isApplyingMentionSelection = true
    text = result.text
    textSelection = TextSelection(insertionPoint: result.cursorIndex)
    isFocused = true
    isApplyingMentionSelection = false
  }

  private func insertNewlineAtCursor() {
    mentionSuggester?.dismiss(rememberCurrentQuery: false)
    let resolved = resolveCursor(in: text)
    if !resolved.hasRangeSelection {
      let insertionIndex = resolved.cursorIndex
      var updated = text
      updated.insert("\n", at: insertionIndex)
      let nextIndex = updated.index(after: insertionIndex)
      text = updated
      textSelection = TextSelection(insertionPoint: nextIndex)
    } else {
      text.append("\n")
    }
  }
}

// MARK: - macOS Keyboard Navigation

private struct UnifiedInputBarKeyPressModifier: ViewModifier {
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

private struct UnifiedInputModeBanner: View {
  @Environment(\.catbirdTheme) private var theme

  let systemImage: String
  let title: String
  let previewText: String?
  let cancelLabel: LocalizedStringKey
  let onCancel: () -> Void

  var body: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: systemImage)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.accentText)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.caption)
          .fontWeight(.medium)
          .foregroundStyle(theme.accentText)
          .lineLimit(1)

        if let previewText, !previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
