//
//  AppLockOverlay.swift
//  Catbird
//
//  Lock screen every window shows in place of its content while App Lock is engaged.
//

import LocalAuthentication
import SwiftUI

struct AppLockOverlay: View {
  let appLock: AppLockCoordinator
  let biometryType: LABiometryType
  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    ZStack {
      catbirdTheme.surface(.canvas)
        .platformIgnoresSafeArea()

      VStack(spacing: Space.x3l) {
        BirdSpinner(size: AvatarSize.xxl, role: .companion)
          .accessibilityHidden(true)

        VStack(spacing: Space.sm) {
          Text("Catbird Locked", comment: "Title of the App Lock screen.")
            .appFont(AppTextRole.largeTitle.weight(.bold))
            .foregroundStyle(catbirdTheme.text(.primary))
          Text("Unlock to continue", comment: "Subtitle of the App Lock screen.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .multilineTextAlignment(.center)

        if !appLock.isAuthenticating, let failureMessage = Self.failureMessage(for: appLock.lastFailure) {
          HStack(spacing: Space.xs) {
            Image(systemName: appLock.lastFailure == .cancelled ? "info.circle" : "exclamationmark.triangle.fill")
              .accessibilityHidden(true)
            Text(failureMessage)
          }
          .appFont(AppTextRole.footnote)
          .foregroundStyle(
            appLock.lastFailure == .cancelled
              ? catbirdTheme.text(.secondary)
              : catbirdTheme.semantic(.danger)
          )
          .multilineTextAlignment(.center)
          .accessibilityIdentifier("appLock.failureMessage")
        }

        if appLock.isAuthenticating {
          ProgressView()
            .frame(minHeight: ControlHeight.minHitTarget)
        } else {
          Button {
            Task { await appLock.unlock() }
          } label: {
            Label {
              Text(
                "Unlock with \(unlockMethodName)",
                comment: "Unlock button on lock screen (variable is Face ID, Touch ID, or Passcode)."
              )
            } icon: {
              Image(systemName: unlockIcon)
            }
          }
          .buttonStyle(.catbird(.primary, size: .lg))
        }
      }
      .padding(Space.screenMargin)
    }
    .accessibilityElement(children: .contain)
    .task {
      // Prompt as soon as the lock screen appears unless manually locked or already
      // displaying an error from a prior attempt. Every open window calls this; the
      // coordinator shares one system prompt between them and defers prompting until
      // activation when macOS locks in the background or on sleep.
      guard appLock.shouldAutoPromptUnlock, appLock.lastFailure == nil else { return }
      await appLock.autoPromptUnlockIfActive()
    }
  }

  static func failureMessage(for outcome: AppLockAuthOutcome?) -> String? {
    switch outcome {
    case .cancelled:
      String(
        localized: "Unlock cancelled. Tap below to try again.",
        comment: "Inline message on App Lock screen when the user cancels authentication."
      )
    case .failed:
      String(
        localized: "Authentication failed. Tap below to try again.",
        comment: "Inline message on App Lock screen when authentication fails."
      )
    case .notConfigured:
      String(
        localized: "Set a device passcode in Settings to use App Lock.",
        comment: "Inline message on App Lock screen when device passcode is not configured."
      )
    case .success, nil:
      nil
    }
  }

  private var unlockMethodName: String {
    biometryType == .none ? String(localized: "Passcode") : biometryType.displayName
  }

  private var unlockIcon: String {
    switch biometryType {
    case .faceID: "faceid"
    case .touchID: "touchid"
    case .opticID: "opticid"
    default: "lock.shield"
    }
  }
}

/// Non-interactive privacy cover rendered immediately when the app resigns active on iOS
/// so the App Switcher never captures chats, feeds, or account metadata. Unlike
/// `AppLockOverlay`, this view never calls `appLock.unlock()` or triggers `LAContext`.
struct AppLockPrivacyShield: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    ZStack {
      catbirdTheme.surface(.canvas)
        .platformIgnoresSafeArea()

      BirdSpinner(size: AvatarSize.xxl, role: .companion)
        .accessibilityHidden(true)
    }
    .allowsHitTesting(true)
    .accessibilityHidden(true)
  }
}

/// Keeps a window's content mounted (so unsaved work survives a relock) while App Lock
/// covers it: invisible, not hit-testable, disabled for focus and typing, and hidden from
/// accessibility.
private struct AppLockConcealment: ViewModifier {
  let isConcealed: Bool

  func body(content: Content) -> some View {
    content
      .opacity(isConcealed ? 0 : 1)
      .allowsHitTesting(!isConcealed)
      .disabled(isConcealed)
      .accessibilityHidden(isConcealed)
  }
}

extension View {
  /// Conceals content under the App Lock screen without unmounting it.
  func appLockConcealed(_ isConcealed: Bool) -> some View {
    modifier(AppLockConcealment(isConcealed: isConcealed))
  }
}
