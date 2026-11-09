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
