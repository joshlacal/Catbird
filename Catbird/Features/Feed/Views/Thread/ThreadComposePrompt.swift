//
//  ThreadComposePrompt.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2026-08-24.
//

import Petrel
import SwiftUI

/// Sticky bottom quick reply prompt bar for threads ("Write your reply").
struct ThreadComposePrompt: View {
  let post: AppBskyFeedDefs.PostView?
  let appState: AppState
  var visibilityContext: PostVisibilityContext = .public
  var onOpenComposer: (() -> Void)?

  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme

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

  private var promptText: Text {
    if isReplyDisabled {
      return Text("Replies to this post are limited", comment: "Thread quick reply placeholder when replies are disabled")
    }
    if let circle = circleSummary {
      return Text("Reply in \(circle.name)", comment: "Thread quick reply placeholder inside a private Circle — variable is the Circle name")
    }
    return Text("Write your reply", comment: "Thread quick reply placeholder for public threads")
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
      return Text("Opens private Circle reply composer", comment: "Accessibility hint for the thread quick reply button inside a private Circle")
    }
    return Text("Opens composer", comment: "Accessibility hint for the thread quick reply button")
  }

  var body: some View {
    Button(action: openComposer) {
      HStack(spacing: Space.md) {
        AvatarView(
          did: appState.userDID,
          client: appState.atProtoClient,
          displayName: appState.currentUserProfile?.displayName,
          handle: appState.currentUserProfile?.handle.description,
          size: 28,
          avatarURL: appState.currentUserProfile?.finalAvatarURL()
        )
        // The UIKit-backed avatar has no intrinsic size, so `.fixedSize()` would
        // collapse it to zero width.
        .frame(width: 28, height: 28)
        .clipShape(Circle())
        .accessibilityHidden(true)

        if isReplyDisabled {
          Image(systemName: "lock.fill")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .accessibilityHidden(true)
        } else if circleSummary != nil {
          Image(systemName: "person.2.circle.fill")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)
        }

        promptText
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(circleSummary != nil && !isReplyDisabled ? catbirdTheme.accentText : catbirdTheme.text(.secondary))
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
      .frame(maxWidth: FloatingBarMetrics.maximumWidth, alignment: .leading)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .modifier(ReplyPromptGlass())
    .opacity(isReplyDisabled ? 0.6 : 1.0)
    // Keep the glass inside the tab bar's outside margins, including at wider sizes.
    .padding(.horizontal, FloatingBarMetrics.sideMargin)
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.sm)
    .disabled(isReplyDisabled)
    .accessibilityLabel(promptAccessibilityLabel)
    .accessibilityHint(promptAccessibilityHint)
    .accessibilityIdentifier("thread.composeReply")

  }

  private func openComposer() {
    guard !isReplyDisabled else { return }
    if let onOpenComposer {
      onOpenComposer()
    } else {
      sceneContext.presentPostComposer(
        initialText: nil,
        parentPost: post,
        quotedPost: nil,
        destination: composerDestination
      )
    }
  }
}

private struct ReplyPromptGlass: ViewModifier {
  func body(content: Content) -> some View {
    content.catbirdGlass(.regular, in: Capsule(style: .continuous), interactive: true)
  }
}
