import SwiftUI

/// Pill shown above the home timeline after a cold-start "Skip to Timeline" (The Perch).
/// Tapping it reopens the lens tuner; the close button retires it for the account.
struct ResumableLensPill: View {
  let onOpen: () -> Void
  let onDismiss: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    HStack(spacing: Space.sm) {
      Button {
        OnboardingHaptics.selection()
        onOpen()
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: "camera.aperture")
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)
          Text(verbatim: EditorialCalmFeedGenerator.resumablePillCopy)
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }
        .appFont(AppTextRole.caption.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      CatbirdIconButton(
        systemImage: "xmark",
        label: "Dismiss lens prompt",
        size: .sm,
        style: .quiet,
        action: onDismiss
      )
    }
    .padding(.horizontal, Space.md)
    .catbirdGlass(.clear)
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .accessibilityIdentifier("home.resumableLensPill")
  }
}

/// Non-blocking banner shown on Home when background onboarding follows or pinned feeds failed.
struct OnboardingCommitRetryBanner: View {
  let pendingState: PendingCommitRetryState
  let isRetrying: Bool
  let onRetry: () -> Void
  let onDismiss: () -> Void

  private var messageText: String {
    let followCount = pendingState.failedFollowDIDs.count
    let feedCount = pendingState.failedPinnedFeedURIs.count
    if followCount > 0 && feedCount > 0 {
      return String(
        localized: "Couldn’t finish \(followCount) follows and \(feedCount) pinned feeds from setup.",
        comment: "Home banner message when both onboarding follows and pinned feeds failed."
      )
    }
    if followCount > 0 {
      return String(
        localized: "Couldn’t finish \(followCount) follows from setup.",
        comment: "Home banner message when onboarding follows failed."
      )
    }
    return String(
      localized: "Couldn’t pin \(feedCount) feeds from setup.",
      comment: "Home banner message when onboarding pinned feeds failed."
    )
  }

  var body: some View {
    CatbirdNotice(
      tone: .warning,
      message: Text(verbatim: messageText),
      onDismiss: onDismiss,
      actionTitle: isRetrying ? Text("Retrying…") : Text("Retry"),
      action: isRetrying ? nil : onRetry
    )
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .accessibilityIdentifier("home.onboardingCommitRetryBanner")
  }
}
