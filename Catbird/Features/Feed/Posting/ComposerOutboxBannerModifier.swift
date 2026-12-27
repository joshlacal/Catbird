import SwiftUI

/// Session-scoped, per-account dismissal state for the root `ComposerOutboxBanner`.
/// Dismissing hides the banner without deleting queued posts, and a new pause event
/// or emptying the queue clears the dismissal for that account.
struct ComposerOutboxBannerDismissalState: Equatable, Sendable {
  private(set) var dismissedAccountDIDs: Set<String> = []

  func isDismissed(for accountDID: String) -> Bool {
    guard !accountDID.isEmpty else { return false }
    return dismissedAccountDIDs.contains(accountDID)
  }

  mutating func dismiss(for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    dismissedAccountDIDs.insert(accountDID)
  }

  mutating func handlePauseEvent(_ event: ComposerOutboxPauseEvent) {
    guard !event.accountDID.isEmpty else { return }
    dismissedAccountDIDs.remove(event.accountDID)
  }

  mutating func reconcile(accountDID: String, hasItems: Bool) {
    guard !accountDID.isEmpty, !hasItems else { return }
    dismissedAccountDIDs.remove(accountDID)
  }
}

/// Builds the actionable warning `ToastItem` shown when an outbox item pauses for the active account.
enum ComposerOutboxPauseToast {
  static let duration: TimeInterval = 5.0
  static let icon = "exclamationmark.triangle.fill"

  static func makeToast(
    for event: ComposerOutboxPauseEvent,
    activeAccountDID: String,
    onReview: @escaping @MainActor () -> Void
  ) -> ToastItem? {
    guard !activeAccountDID.isEmpty, event.accountDID == activeAccountDID else {
      return nil
    }
    let message =
      event.isThread
      ? String(
        localized: "Queued thread paused",
        comment: "Warning toast shown when a queued thread pauses after errors."
      )
      : String(
        localized: "Queued post paused",
        comment: "Warning toast shown when a queued post pauses after errors."
      )
    return ToastItem(
      message: message,
      icon: icon,
      duration: duration,
      actionTitle: String(
        localized: "Review",
        comment: "Toast action button to open Drafts and review paused queued posts."
      ),
      action: onReview
    )
  }
}

/// Root-level banner modifier surfacing queued and paused outbox posts across every iOS/iPadOS tab
/// and pushed view. On macOS, `MacOSMainView` hosts `ComposerOutboxBanner` in its top safe-area inset.
struct ComposerOutboxBannerModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var dismissalState = ComposerOutboxBannerDismissalState()

  let outbox: ComposerOutbox
  let onReviewQueue: () -> Void

  init(
    outbox: ComposerOutbox? = nil,
    onReviewQueue: @escaping () -> Void
  ) {
    self.outbox = outbox ?? .shared
    self.onReviewQueue = onReviewQueue
  }

  private var hasActiveAccountItems: Bool {
    outbox.hasPendingItems(for: appState.userDID)
  }

  private var shouldShowBanner: Bool {
    !appState.userDID.isEmpty
      && hasActiveAccountItems
      && !dismissalState.isDismissed(for: appState.userDID)
  }

  func body(content: Content) -> some View {
    #if os(iOS)
      // The UIKit shell extends under the system bars. Reserve real layout space
      // so neither its navigation buttons nor its Review toast sit behind the banner.
      VStack(spacing: 0) {
        if shouldShowBanner {
          ComposerOutboxBanner(
            outbox: outbox,
            onReviewQueue: onReviewQueue,
            onDismiss: {
              Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
                dismissalState.dismiss(for: appState.userDID)
              }
            }
          )
          .padding(Space.xs)
          .background(theme.surface(.elevated), in: Radius.md.shape)
          .catbirdElevation(.floating)
          .catbirdMeasure(.form)
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.sm)
          .catbirdTransition(.move(edge: .top).combined(with: .opacity))
          .accessibilityIdentifier("outbox.root.banner")
        }
        content
      }
      .catbirdAnimation(Motion.enter, value: shouldShowBanner)
      .onChange(of: outbox.lastPauseEvent) { _, event in
        guard let event else { return }
        dismissalState.handlePauseEvent(event)
      }
      .onChange(of: hasActiveAccountItems) { _, hasItems in
        dismissalState.reconcile(accountDID: appState.userDID, hasItems: hasItems)
      }
    #else
      content
    #endif
  }
}

#if os(macOS)
  /// Hosts the macOS `ComposerOutboxBanner` inside `MacOSMainView`'s top safe-area inset while
  /// keeping dismissal and pause-event observation active even while the banner is hidden.
  struct MacOSOutboxBannerSection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dismissalState = ComposerOutboxBannerDismissalState()

    let outbox: ComposerOutbox
    let onReviewQueue: () -> Void

    init(
      outbox: ComposerOutbox? = nil,
      onReviewQueue: @escaping () -> Void
    ) {
      self.outbox = outbox ?? .shared
      self.onReviewQueue = onReviewQueue
    }

    private var hasActiveAccountItems: Bool {
      outbox.hasPendingItems(for: appState.userDID)
    }

    private var shouldShowBanner: Bool {
      !appState.userDID.isEmpty
        && hasActiveAccountItems
        && !dismissalState.isDismissed(for: appState.userDID)
    }

    var body: some View {
      VStack(spacing: 0) {
        if shouldShowBanner {
          ComposerOutboxBanner(
            outbox: outbox,
            onReviewQueue: onReviewQueue,
            onDismiss: {
              Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
                dismissalState.dismiss(for: appState.userDID)
              }
            }
          )
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.sm)
          .accessibilityIdentifier("macos.outbox.banner")
        }
      }
      .onChange(of: outbox.lastPauseEvent) { _, event in
        guard let event else { return }
        dismissalState.handlePauseEvent(event)
      }
      .onChange(of: hasActiveAccountItems) { _, hasItems in
        dismissalState.reconcile(accountDID: appState.userDID, hasItems: hasItems)
      }
    }
  }
#endif
