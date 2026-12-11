//
//  NewPostsIndicator.swift
//  Catbird
//
//  Shows a floating capsule pill when new posts are available above the viewport.
//

import OSLog
import SwiftUI

private let indicatorLogger = Logger(subsystem: "blue.catbird", category: "NewPostsIndicator")

struct NewPostsIndicator: View {
  // Public API
  let newPostsCount: Int
  let authorAvatars: [String]
  let onActivate: () -> Void
  var onDismiss: (() -> Void)? = nil
  var autoDismissAfter: TimeInterval = 10
  var reappearCooldown: TimeInterval = 3
  var maxAvatarCount: Int = 3
  var allowSilentDismiss: Bool = true
  var accessibilityLabelPrefix: String = String(
    localized: "New posts available",
    comment: "Accessibility prefix for the floating new posts indicator"
  )

  // Internal state
  @State private var isVisible = false
  @State private var lastCount: Int = 0
  @State private var lastDismissDate: Date = .distantPast
  @State private var suppressNextActivation = false
  @State private var autoDismissTask: Task<Void, Never>?
  @State private var resetSuppressionTask: Task<Void, Never>?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var theme

  private var displayedAvatars: [String] {
    Array(authorAvatars.prefix(maxAvatarCount))
  }

  private var glassStyle: CatbirdGlassStyle {
    #if compiler(>=6.2)
    if #available(iOS 26.0, macOS 26.0, *) { return .clear }
    #endif
    return .prominent
  }

  private var indicatorTransition: AnyTransition {
    if reduceMotion {
      return .opacity
    }
    return .asymmetric(
      insertion: .scale(scale: 0.9).combined(with: .opacity),
      removal: .opacity
    )
  }

  var body: some View {
    Group {
      if shouldRender {
        content
          .transition(indicatorTransition)
          .onAppear {
            indicatorLogger.debug("NewPostsIndicator appeared - count=\(newPostsCount), isVisible=\(isVisible)")
            handleAppear()
          }
          .onDisappear {
            cancelTimers()
          }
      }
    }
    .catbirdAnimation(shouldRender ? MotionIntent.enter : MotionIntent.exit, value: shouldRender)
    .onChange(of: newPostsCount) { _, newValue in
      guard newValue != lastCount else { return }
      if newValue > lastCount {
        showNewBatch()
      } else if newValue == 0 {
        dismiss(animated: true)
      }
      lastCount = newValue
    }
  }

  private var shouldRender: Bool {
    guard newPostsCount > 0 else { return false }

    if lastCount == 0 || newPostsCount != lastCount {
      return true
    }

    if Date().timeIntervalSince(lastDismissDate) < reappearCooldown && !isVisible {
      return false
    }

    return isVisible
  }

  private var content: some View {
    Button {
      activate()
    } label: {
      HStack(spacing: Space.sm) {
        if !displayedAvatars.isEmpty {
          NewPostsAvatarStack(avatarURLs: displayedAvatars)
        }
        Text(labelText)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.onAccent)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityHidden(true)
        Image(systemName: "arrow.up")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.onAccent)
          .accessibilityHidden(true)
      }
    }
    .buttonStyle(
      .catbird(
        .onAccent,
        size: .md,
        haptic: false,
        leadingAccessoryInset: !displayedAvatars.isEmpty
      )
    )
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .catbirdGlass(glassStyle, in: Capsule(style: .continuous), interactive: true, tinted: true)
    .catbirdElevation(.floating)
    .contentShape(Capsule(style: .continuous))
    .scaleEffect(isVisible || reduceMotion ? 1.0 : 0.9)
    .opacity(isVisible ? 1.0 : 0.0)
    .simultaneousGesture(
      LongPressGesture(minimumDuration: 0.35)
        .onEnded { _ in
          guard allowSilentDismiss else { return }
          dismissSilently()
        }
    )
    .accessibilityElement(children: .ignore)
    .accessibilityIdentifier("feed.new-posts-indicator")
    .accessibilityLabel(
      Text(
        "\(accessibilityLabelPrefix), \(accessibilityCountLabel)",
        comment: "Accessibility label for new posts indicator — first variable is prefix, second is new post count phrase"
      )
    )
    .accessibilityAddTraits([.isButton])
    .accessibilityHint(
      allowSilentDismiss
        ? Text("Tap to jump to newest posts, long press to dismiss", comment: "Accessibility hint for dismissible new posts indicator")
        : Text("Tap to jump to newest posts", comment: "Accessibility hint for new posts indicator")
    )
    .accessibilityAction(
      named: Text("Dismiss", comment: "VoiceOver action to dismiss the new posts indicator")
    ) {
      guard allowSilentDismiss else { return }
      dismissSilently()
    }
  }

  private var labelText: String {
    String(
      localized: "\(newPostsCount) New Posts",
      comment: "Floating pill button label showing count of new posts — variable is the number of new posts"
    )
  }

  private var accessibilityCountLabel: String {
    String(
      localized: "\(newPostsCount) new posts",
      comment: "Floating banner title showing how many new posts arrived — variable is the number of new posts"
    )
  }

  // MARK: - Actions / Lifecycle

  private func handleAppear() {
    guard newPostsCount > 0 else { return }
    lastCount = newPostsCount
    Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
      isVisible = true
    }
    scheduleAutoDismiss()
  }

  private func showNewBatch() {
    Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
      isVisible = true
    }
    scheduleAutoDismiss()
  }

  private func activate() {
    guard !suppressNextActivation else { return }
    CatbirdFeedback.play(.feedRefreshed)
    onActivate()
    dismiss(animated: true)
  }

  private func dismissSilently() {
    suppressNextActivation = true
    PlatformHaptics.soft()
    dismiss(animated: true)
    onDismiss?()
    resetSuppressionTask?.cancel()
    resetSuppressionTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }
      suppressNextActivation = false
    }
  }

  private func dismiss(animated: Bool) {
    cancelAutoDismiss()
    if animated {
      Motion.withAnimation(MotionIntent.exit, reduceMotion: reduceMotion) {
        isVisible = false
      }
    } else {
      isVisible = false
    }
    lastDismissDate = Date()
  }

  // MARK: - Structured Concurrency Timers

  private func scheduleAutoDismiss() {
    cancelAutoDismiss()
    guard autoDismissAfter > 0 else { return }
    let timeout = autoDismissAfter
    autoDismissTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(timeout))
      guard !Task.isCancelled else { return }
      dismiss(animated: true)
    }
  }

  private func cancelAutoDismiss() {
    autoDismissTask?.cancel()
    autoDismissTask = nil
  }

  private func cancelTimers() {
    cancelAutoDismiss()
    resetSuppressionTask?.cancel()
    resetSuppressionTask = nil
  }
}

struct NewPostsAvatarStack: View {
  let avatarURLs: [String]
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: -Space.sm) {
      ForEach(Array(avatarURLs.enumerated()), id: \.offset) { index, avatarURL in
        CatbirdAvatar(
          url: URL(string: avatarURL),
          size: AvatarSize.xs
        )
        .overlay(
          Circle()
            .stroke(theme.onAccent, lineWidth: Space.hairline)
        )
        .zIndex(Double(avatarURLs.count - index))
        .accessibilityHidden(true)
      }
    }
    .accessibilityHidden(true)
  }
}

// MARK: - Preview

#Preview("Responsive New Posts Indicator") {
  VStack(spacing: Space.xxl) {
    NewPostsIndicator(
      newPostsCount: 1,
      authorAvatars: ["https://example.com/avatar1.jpg"],
      onActivate: {}
    )
    NewPostsIndicator(
      newPostsCount: 5,
      authorAvatars: [
        "https://example.com/avatar1.jpg",
        "https://example.com/avatar2.jpg",
        "https://example.com/avatar3.jpg",
      ],
      onActivate: {}
    )
    NewPostsIndicator(
      newPostsCount: 12,
      authorAvatars: [
        "https://example.com/avatar1.jpg",
        "https://example.com/avatar2.jpg",
      ],
      onActivate: {}
    )
  }
  .padding(Space.lg)
}
