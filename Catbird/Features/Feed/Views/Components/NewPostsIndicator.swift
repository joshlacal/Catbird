//
//  NewPostsIndicator.swift
//  Catbird
//
//  Shows a floating indicator when new posts are available above the current viewport.
//

import OSLog
import SwiftUI

struct NewPostsIndicator: View {
  // MARK: - Public API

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

  // MARK: - Internal State

  private static let logger = Logger(subsystem: "blue.catbird", category: "NewPostsIndicator")

  @State private var isVisible = false
  @State private var lastCount: Int = 0
  @State private var lastDismissDate: Date = .distantPast
  @State private var autoDismissTask: Task<Void, Never>?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  // MARK: - Body

  var body: some View {
    Group {
      if shouldRender {
        content
          .transition(pillTransition)
          .onAppear {
            Self.logger.debug("NewPostsIndicator appeared: count=\(self.newPostsCount)")
            handleAppear()
          }
          .onDisappear {
            cancelAutoDismiss()
          }
      }
    }
    .allowsHitTesting(shouldRender)
    .accessibilityHidden(!shouldRender)
    .catbirdAnimation(shouldRender ? MotionIntent.enter : MotionIntent.exit, value: shouldRender)
    .onChange(of: newPostsCount) { _, newValue in
      guard newValue != lastCount else { return }
      if newValue > lastCount {
        showNewBatch()
      } else if newValue == 0 {
        dismiss(animated: true, notifyCaller: false)
      }
      lastCount = newValue
    }
  }

  // MARK: - Appearance Helpers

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

  private var pillTransition: AnyTransition {
    if reduceMotion {
      return .opacity
    }
    return .asymmetric(
      insertion: .scale(scale: 0.9).combined(with: .opacity),
      removal: .opacity
    )
  }

  private var glassStyle: CatbirdGlassStyle {
    #if compiler(>=6.2)
    if #available(iOS 26.0, macOS 26.0, *) {
      return .clear
    }
    #endif
    return .prominent
  }

  private var visibleAvatars: [String] {
    Array(authorAvatars.prefix(maxAvatarCount))
  }

  private var content: some View {
    Button {
      activate()
    } label: {
      HStack(spacing: Space.sm) {
        if !visibleAvatars.isEmpty {
          NewPostsAvatarStack(avatarURLs: visibleAvatars)
        }
        Text(labelText)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.onAccent)
          .lineLimit(2)
          .minimumScaleFactor(0.85)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityHidden(true)
        Image(systemName: "arrow.up")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.onAccent)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.xs)
    }
    .buttonStyle(
      .catbird(
        .onAccent,
        size: .md,
        haptic: false,
        leadingAccessoryInset: !visibleAvatars.isEmpty
      )
    )
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .catbirdGlass(glassStyle, in: Radius.capsule, interactive: true, tinted: true)
    .catbirdElevation(.floating)
    .contentShape(Radius.capsule)
    .simultaneousGesture(
      LongPressGesture(minimumDuration: 0.35).onEnded { _ in
        guard allowSilentDismiss else { return }
        dismiss(animated: true, notifyCaller: true)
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
      dismiss(animated: true, notifyCaller: true)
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
    CatbirdFeedback.play(.feedRefreshed)
    onActivate()
    dismiss(animated: true, notifyCaller: false)
  }

  private func dismiss(animated: Bool, notifyCaller: Bool) {
    cancelAutoDismiss()
    if animated {
      Motion.withAnimation(MotionIntent.exit, reduceMotion: reduceMotion) {
        isVisible = false
      }
    } else {
      isVisible = false
    }
    lastDismissDate = Date()
    if notifyCaller {
      onDismiss?()
    }
  }

  // MARK: - Auto-Dismiss Task

  private func scheduleAutoDismiss() {
    cancelAutoDismiss()
    guard autoDismissAfter > 0 else { return }
    let delay = autoDismissAfter
    autoDismissTask = Task { @MainActor in
      do {
        try await Task.sleep(for: .seconds(delay))
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      dismiss(animated: true, notifyCaller: false)
    }
  }

  private func cancelAutoDismiss() {
    autoDismissTask?.cancel()
    autoDismissTask = nil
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
          size: AvatarSize.xs,
          shape: .circle
        )
        .overlay(
          Circle()
            .strokeBorder(theme.onAccent, lineWidth: Space.hairline)
        )
        .zIndex(Double(avatarURLs.count - index))
        .accessibilityHidden(true)
      }
    }
    .accessibilityHidden(true)
  }
}

// MARK: - Preview

#Preview("New Posts Indicator") {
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
