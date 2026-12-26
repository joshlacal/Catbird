//
//  ThreadComposePrompt.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2026-08-24.
//

import Petrel
import SwiftUI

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

  private var isReplyDisabled: Bool {
    guard let post else { return true }
    return post.viewer?.replyDisabled ?? false
  }

  private var circleSummary: CircleSummary? {
    if case .circle(let circle) = visibilityContext {
      return circle
    }
    return nil
  }

  private var composerDestination: CircleDestination {
    switch visibilityContext {
    case .public:
      return .public
    case .circle(let circle):
      return .circle(circle)
    }
  }

  private var trimmedDraft: String {
    draftText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var canSend: Bool {
    !isReplyDisabled && !isSending && !trimmedDraft.isEmpty && post != nil
  }

  private var placeholderString: String {
    if isReplyDisabled {
      return String(
        localized: "Replies to this post are limited",
        comment: "Thread quick reply placeholder when replies are disabled"
      )
    }
    if let circle = circleSummary {
      return String(
        localized: "Reply in \(circle.name)",
        comment: "Thread quick reply placeholder inside a private Circle — variable is the Circle name"
      )
    }
    return String(
      localized: "Write your reply",
      comment: "Thread quick reply placeholder for public threads"
    )
  }

  private var promptTextColor: Color {
    if isReplyDisabled {
      return catbirdTheme.text(.disabled)
    }
    if circleSummary != nil {
      return catbirdTheme.accentText
    }
    return catbirdTheme.text(.secondary)
  }

  private var promptAccessibilityLabel: Text {
    if isReplyDisabled {
      return Text("Replies to this post are limited", comment: "Accessibility label when replies are disabled")
    }
    if let circle = circleSummary {
      return Text("Reply in Circle \(circle.name)", comment: "Accessibility label for the thread quick reply button inside a private Circle — variable is the Circle name")
    }
    return Text("Compose reply", comment: "Accessibility label for the thread quick reply button")
  }

  private var promptAccessibilityHint: Text {
    if isReplyDisabled {
      return Text(verbatim: "")
    }
    if circleSummary != nil {
      return Text("Expands inline reply bar for this private Circle", comment: "Accessibility hint for the thread quick reply button inside a private Circle")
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
    .onChange(of: isTextFieldFocused) { _, focused in
      if !focused && trimmedDraft.isEmpty && !isSending && isExpanded {
        Motion.withAnimation(.quick, reduceMotion: reduceMotion) {
          isExpanded = false
          sendErrorMessage = nil
        }
      }
    }
    .onChange(of: isReplyDisabled) { _, disabled in
      if disabled && isExpanded {
        isTextFieldFocused = false
        Motion.withAnimation(.quick, reduceMotion: reduceMotion) {
          isExpanded = false
          sendErrorMessage = nil
        }
      }
    }
  }

  private var collapsedBar: some View {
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

        Text(placeholderString)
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

  private var expandedBar: some View {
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
        .accessibilityLabel(Text("Expand composer", comment: "Accessibility label for promoting an inline reply draft to the full composer"))
        .accessibilityHint(Text("Opens the full composer with your draft", comment: "Accessibility hint for expanding the inline reply bar"))
        .accessibilityIdentifier("thread.inlineReply.expand")

        if let circle = circleSummary {
          HStack(spacing: Space.xs) {
            Image(systemName: "lock.fill")
              .appFont(AppTextRole.caption2)
            Text(circle.name)
              .appFont(AppTextRole.caption)
              .lineLimit(1)
          }
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityElement(children: .combine)
        }

        Spacer(minLength: Space.sm)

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
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .accessibilityIdentifier("thread.composeReply")
  }

  private var currentUserAvatar: some View {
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

  private func handleCollapsedTap() {
    guard !isReplyDisabled else { return }
    if let onOpenComposer {
      onOpenComposer()
      return
    }
    PlatformHaptics.selection()
    Motion.withAnimation(.quick, reduceMotion: reduceMotion) {
      isExpanded = true
      sendErrorMessage = nil
    }
    isTextFieldFocused = true
  }

  private func promoteToFullComposer() {
    guard !isReplyDisabled else { return }
    let initialText = trimmedDraft.isEmpty ? nil : draftText
    isTextFieldFocused = false
    Motion.withAnimation(.quick, reduceMotion: reduceMotion) {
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
  private func sendReply() async {
    guard let post, canSend else { return }
    let replyText = trimmedDraft
    isSending = true
    sendErrorMessage = nil
    defer { isSending = false }

    do {
      try appState.ageAccess.require(.generalContent)

      let languageCode = Locale.current.language.languageCode?.identifier ?? "en"
      let languages = [LanguageCodeContainer(languageCode: languageCode)]

      switch visibilityContext {
      case .public:
        _ = try await appState.postManager.createPost(
          replyText,
          languages: languages,
          parentPost: post,
          selfLabels: ComAtprotoLabelDefs.SelfLabels(values: []),
          expectedAccountDID: appState.userDID
        )

      case .circle(let circle):
        if circle.isEncrypted {
          try await appState.circleService.requireEncryptedPostingKey(circle: circle)
        }
        let draft = CirclePostDraft(
          text: replyText,
          facets: nil,
          reply: PostManager.createReplyRef(for: post),
          langs: languages,
          labels: nil,
          embed: nil,
          createdAt: ATProtocolDate(date: Date()),
          encryptedMedia: []
        )
        _ = try await appState.circleService.publish(destination: circle, draft: draft)
        NotificationCenter.default.post(
          name: .circlePostPublished,
          object: nil,
          userInfo: [
            "accountDID": appState.userDID,
            "spaceURI": circle.uri.uriString()
          ]
        )
        CatbirdFeedback.play(.postPublished)
      }

      draftText = ""
      isTextFieldFocused = false
      Motion.withAnimation(.quick, reduceMotion: reduceMotion) {
        isExpanded = false
      }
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
