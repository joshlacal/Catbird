import Petrel
import SwiftUI

/// Preserves in-progress inline thread reply drafts across navigation so leaving
/// and returning to a thread restores what the reader typed.
@MainActor
enum ThreadInlineReplyDraftStore {
  private static var drafts: [String: String] = [:]

  private static func key(accountDID: String?, postURI: String) -> String { "\(accountDID ?? "")::\(postURI)" }

  static func draft(for postURI: String, accountDID: String?) -> String {
    drafts[key(accountDID: accountDID, postURI: postURI)] ?? ""
  }

  static func setDraft(_ text: String, for postURI: String, accountDID: String?) {
    let storageKey = key(accountDID: accountDID, postURI: postURI)
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      drafts.removeValue(forKey: storageKey)
    } else {
      drafts[storageKey] = text
    }
  }

  static func clearDraft(for postURI: String, accountDID: String?) {
    drafts.removeValue(forKey: key(accountDID: accountDID, postURI: postURI))
  }
}

/// Sticky bottom quick reply bar for threads that expands inline for quick replies
/// and can promote drafts to the full composer sheet.
struct ThreadComposePrompt: View {
  let post: AppBskyFeedDefs.PostView?
  let appState: AppState
  var visibilityContext: PostVisibilityContext = .public
  var onOpenComposer: (() -> Void)?
  var onReplySent: (() -> Void)?

  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var isExpanded = false
  @State private var draftText = ""
  @State private var isSending = false
  @State private var sendErrorMessage: String?
  @FocusState private var isTextFieldFocused: Bool

  static let maxCharacterCount = 300
  private static let counterRevealThreshold = 50

  private var postURIString: String? { post?.uri.uriString() }
  private var isReplyDisabled: Bool { post?.viewer?.replyDisabled ?? (post == nil) }
  private var trimmedDraft: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var remainingCharacters: Int { Self.maxCharacterCount - draftText.count }
  private var isOverCharacterLimit: Bool { draftText.count > Self.maxCharacterCount }
  private var canSend: Bool {
    !isReplyDisabled && !isSending && !trimmedDraft.isEmpty && !isOverCharacterLimit && post != nil
  }

  private var circleSummary: CircleSummary? {
    if case .circle(let circle) = visibilityContext { return circle }
    return nil
  }
  private var composerDestination: CircleDestination {
    if case .circle(let circle) = visibilityContext { return .circle(circle) }
    return .public
  }

  private var placeholderString: String {
    if isReplyDisabled {
      return String(
        localized: "Replies to this post are limited",
        comment: "Thread quick reply placeholder when replies are disabled")
    }
    if let circle = circleSummary {
      return String(
        localized: "Reply in \(circle.name)",
        comment: "Thread quick reply placeholder inside a private Circle — variable is the Circle name")
    }
    return String(localized: "Write your reply", comment: "Thread quick reply placeholder for public threads")
  }

  private var promptTextColor: Color {
    if isReplyDisabled { return catbirdTheme.text(.disabled) }
    if !trimmedDraft.isEmpty { return catbirdTheme.text(.primary) }
    return circleSummary != nil ? catbirdTheme.accentText : catbirdTheme.text(.secondary)
  }

  private var promptAccessibilityLabel: Text {
    if isReplyDisabled {
      return Text("Replies to this post are limited", comment: "Accessibility label when replies are disabled")
    }
    if let circle = circleSummary {
      return Text(
        "Reply in Circle \(circle.name)",
        comment:
          "Accessibility label for the thread quick reply button inside a private Circle — variable is the Circle name")
    }
    return Text("Compose reply", comment: "Accessibility label for the thread quick reply button")
  }

  private var promptAccessibilityHint: Text {
    if isReplyDisabled { return Text(verbatim: "") }
    if circleSummary != nil {
      return Text(
        "Expands inline reply bar for this private Circle",
        comment: "Accessibility hint for the thread quick reply button inside a private Circle")
    }
    return Text("Expands inline reply bar", comment: "Accessibility hint for the thread quick reply button")
  }

  var body: some View {
    Group {
      if isExpanded && !isReplyDisabled {
        expandedBar
      } else {
        collapsedBar
      }
    }
    .frame(maxWidth: FloatingBarMetrics.maximumWidth, alignment: .leading)
    .modifier(ReplyPromptGlass(isExpanded: isExpanded && !isReplyDisabled))
    // Keep the glass inside the tab bar's outside margins, including at wider sizes.
    .padding(.horizontal, FloatingBarMetrics.sideMargin)
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.sm)
    .onAppear { restoreDraft() }
    .onChange(of: postURIString) { _, _ in restoreDraft() }
    .onChange(of: appState.userDID) { _, _ in restoreDraft() }
    .onChange(of: draftText) { _, newValue in persistDraft(newValue) }
    .onChange(of: isTextFieldFocused) { _, focused in
      if !focused && trimmedDraft.isEmpty && !isSending && isExpanded {
        Motion.withAnimation(.exit, reduceMotion: reduceMotion) {
          isExpanded = false
          sendErrorMessage = nil
        }
      }
    }
    .onChange(of: isReplyDisabled) { _, disabled in
      if disabled && isExpanded {
        isTextFieldFocused = false
        Motion.withAnimation(.exit, reduceMotion: reduceMotion) {
          isExpanded = false
          sendErrorMessage = nil
        }
      }
    }
  }
}

extension ThreadComposePrompt {
  fileprivate var collapsedBar: some View {
    Button(action: handleCollapsedTap) {
      HStack(spacing: Space.md) {
        currentUserAvatar
        if isReplyDisabled {
          Image(systemName: "lock.fill")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.disabled))
            .accessibilityHidden(true)
        } else if circleSummary != nil {
          Image(systemName: "person.2.circle.fill")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)
        }

        Text(trimmedDraft.isEmpty || isReplyDisabled ? placeholderString : draftText)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(promptTextColor)
          .lineLimit(1)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)

        if circleSummary != nil && !isReplyDisabled {
          Image(systemName: "lock.fill")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)
        }
      }
      .padding(.leading, Space.sm)
      .padding(.trailing, Space.md)
      .padding(.vertical, Space.sm)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Capsule(style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(isReplyDisabled)
    .accessibilityLabel(promptAccessibilityLabel)
    .accessibilityHint(promptAccessibilityHint)
    .accessibilityIdentifier("thread.composeReply")
  }

  fileprivate var expandedBar: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.md) {
        currentUserAvatar
        TextField(placeholderString, text: $draftText, axis: .vertical)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1...5)
          .focused($isTextFieldFocused)
          .disabled(isSending)
          .frame(maxWidth: .infinity, minHeight: AvatarSize.sm, alignment: .leading)
          .accessibilityIdentifier("thread.inlineReply.field")
      }

      if let sendErrorMessage {
        Text(sendErrorMessage)
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.semantic(.danger))
          .lineLimit(2)
          .accessibilityIdentifier("thread.inlineReply.error")
      }

      expandedToolbar
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .accessibilityIdentifier("thread.composeReply")
  }

  fileprivate var expandedToolbar: some View {
    HStack(spacing: Space.sm) {
      Button(action: promoteToFullComposer) {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(catbirdTheme.text(.secondary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(isSending)
      .accessibilityLabel(
        Text(
          "Expand composer",
          comment: "Accessibility label for promoting an inline reply draft to the full composer"
        )
      )
      .accessibilityHint(
        Text(
          "Opens the full composer with your draft",
          comment: "Accessibility hint for expanding the inline reply bar"
        )
      )
      .accessibilityIdentifier("thread.inlineReply.expand")
      if let circle = circleSummary {
        HStack(spacing: Space.xs) {
          Image(systemName: "lock.fill").appFont(AppTextRole.caption2)
          Text(circle.name).appFont(AppTextRole.caption).lineLimit(1)
        }
        .foregroundStyle(catbirdTheme.accentText)
        .accessibilityElement(children: .combine)
      }
      Spacer(minLength: Space.sm)
      if remainingCharacters <= Self.counterRevealThreshold {
        Text(verbatim: "\(remainingCharacters)")
          .appFont(AppTextRole.caption2.weight(.medium))
          .monospacedDigit()
          .foregroundStyle(isOverCharacterLimit ? catbirdTheme.semantic(.danger) : catbirdTheme.text(.tertiary))
          .accessibilityLabel(
            Text(
              "\(remainingCharacters) characters remaining",
              comment: "VoiceOver label for remaining character count in inline thread reply"
            )
          )
          .accessibilityIdentifier("thread.inlineReply.counter")
      }
      Button {
        Task { await sendReply() }
      } label: {
        Text("Send", comment: "Button to publish an inline reply in a thread")
      }
      .buttonStyle(.catbird(.primary, size: .sm, isLoading: isSending))
      .disabled(!canSend)
      .accessibilityIdentifier("thread.inlineReply.send")
    }
  }

  fileprivate var currentUserAvatar: some View {
    AvatarView(
      did: appState.userDID,
      client: appState.atProtoClient,
      displayName: appState.currentUserProfile?.displayName,
      handle: appState.currentUserProfile?.handle.description,
      size: AvatarSize.sm,
      avatarURL: appState.currentUserProfile?.finalAvatarURL()
    )
    // The UIKit-backed avatar has no intrinsic size, so `.fixedSize()` would
    // collapse it to zero width.
    .frame(width: AvatarSize.sm, height: AvatarSize.sm)
    .clipShape(Circle())
    .accessibilityHidden(true)
  }

  fileprivate func restoreDraft() {
    guard let postURIString else { return }
    let saved = ThreadInlineReplyDraftStore.draft(for: postURIString, accountDID: appState.userDID)
    if saved != draftText { draftText = saved }
  }

  fileprivate func persistDraft(_ text: String) {
    guard let postURIString else { return }
    ThreadInlineReplyDraftStore.setDraft(text, for: postURIString, accountDID: appState.userDID)
  }
  fileprivate func clearSavedDraft() {
    guard let postURIString else { return }
    ThreadInlineReplyDraftStore.clearDraft(for: postURIString, accountDID: appState.userDID)
  }

  fileprivate func handleCollapsedTap() {
    guard !isReplyDisabled else { return }
    if let onOpenComposer {
      onOpenComposer()
      return
    }
    PlatformHaptics.selection()
    Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
      isExpanded = true
      sendErrorMessage = nil
    }
    isTextFieldFocused = true
  }

  fileprivate func promoteToFullComposer() {
    guard !isReplyDisabled else { return }
    let initialText = trimmedDraft.isEmpty ? nil : draftText
    clearSavedDraft()
    draftText = ""
    isTextFieldFocused = false
    Motion.withAnimation(.exit, reduceMotion: reduceMotion) {
      isExpanded = false
      sendErrorMessage = nil
    }
    sceneContext.presentPostComposer(
      initialText: initialText,
      parentPost: post,
      quotedPost: nil,
      destination: composerDestination
    )
  }

  @MainActor
  fileprivate func sendReply() async {
    guard let post, canSend, !appState.isAccountSwitchSuspended else { return }
    let replyText = trimmedDraft
    isSending = true
    sendErrorMessage = nil
    defer { isSending = false }

    do {
      let composer = PostComposerViewModel(
        parentPost: post,
        destination: composerDestination,
        appState: appState
      )
      composer.postText = replyText
      guard composer.postText.count <= composer.maxCharacterCount else {
        sendErrorMessage = String(
          localized: "Reply exceeds the \(composer.maxCharacterCount)-character limit.",
          comment: "Error shown when an inline thread reply exceeds the maximum character count")
        return
      }
      await composer.loadUserLanguagePreference()
      guard !Task.isCancelled, !appState.isAccountSwitchSuspended else { return }
      if replyText.count >= PostComposerViewModel.minimumLanguageDetectionLength,
        UserDefaults.standard.string(forKey: "defaultComposerLanguage") == nil,
        let detected = composer.detectLanguage()
      {
        composer.selectedLanguages = [detected]
      }
      _ = try await composer.createPost()
      guard !appState.isAccountSwitchSuspended, replyText == trimmedDraft else { return }
      clearSavedDraft()
      draftText = ""
      isTextFieldFocused = false
      Motion.withAnimation(.exit, reduceMotion: reduceMotion) { isExpanded = false }
      onReplySent?()
    } catch {
      sendErrorMessage = UserFacingError.message(for: error, action: "send your reply")
    }
  }
}

private struct ReplyPromptGlass: ViewModifier {
  let isExpanded: Bool
  func body(content: Content) -> some View {
    if isExpanded {
      content.catbirdGlass(.regular, in: Radius.lg.shape, interactive: true)
    } else {
      content.catbirdGlass(.regular, in: Capsule(style: .continuous), interactive: true)
    }
  }
}
