import SwiftUI

/// Optional Home shortcut to the community suggestions skipped during setup.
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
          Image(systemName: "person.badge.plus")
            .foregroundStyle(catbirdTheme.accentText)
            .accessibilityHidden(true)
          Text(verbatim: EditorialCalmFeedGenerator.resumablePillCopy)
            .foregroundStyle(catbirdTheme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
        }
        .appFont(AppTextRole.caption.weight(.semibold))
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint(Text(CommunitySetupCopy.followLookup))
      .accessibilityIdentifier("home.openCommunitySuggestions")

      CatbirdIconButton(
        systemImage: "xmark",
        label: "Dismiss community suggestions",
        size: .sm,
        style: .quiet,
        action: onDismiss
      )
    }
    .padding(.horizontal, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.xs)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("home.resumableLensPill")
  }
}

/// An earlier attempt may have partially succeeded. Open a fresh explorer
/// without handing any targets from the old record to the chooser.
struct PreviousSetupNoticeBanner: View {
  let notice: PreviousSetupNotice
  let onOpen: () -> Void

  @Environment(AppState.self) private var appState
  @State private var showLookupDisclosure = false

  private var isCurrent: Bool {
    notice.accountDID == appState.userDID && appState.onboardingManager.previousSetupNotice == notice
      && !appState.isTransitioningAccounts && !appState.isAccountSwitchSuspended
      && appState.ageAccess.allows(.generalContent)
  }

  var body: some View {
    if isCurrent {
      CatbirdNotice(
        tone: .warning,
        message:
          "Some follows or feed pins from an earlier setup may already be in place. Check Following and Feeds before choosing again.",
        onDismiss: {
          guard isCurrent else { return }
          OnboardingHaptics.selection()
          appState.onboardingManager.dismissPreviousSetupNotice(notice)
        },
        actionTitle: "Choose again",
        action: {
          guard isCurrent else { return }
          OnboardingHaptics.selection()
          showLookupDisclosure = true
        }
      )
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .accessibilityIdentifier("home.previousSetupNotice")
      .alert("Choose communities again?", isPresented: $showLookupDisclosure) {
        Button("Continue") {
          guard isCurrent, AppStateManager.shared.lifecycle.appState === appState else { return }
          OnboardingHaptics.selection()
          onOpen()
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(CommunitySetupCopy.followLookup)
      }
    }
  }
}
