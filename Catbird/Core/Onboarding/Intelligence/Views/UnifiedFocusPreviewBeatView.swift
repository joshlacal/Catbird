import SwiftUI

/// The chooser owns an initially empty draft. It rechecks the account and each item
/// before applying the changes the person approves on the separate review screen.
struct UnifiedFocusPreviewBeatView: View {
  let viewModel: SceneOnboardingViewModel
  let viewerDID: String
  let onApplied: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Group {
      if viewerDID != appState.userDID || appState.isAccountSwitchSuspended || appState.isTransitioningAccounts {
        unavailable("Your account changed. Reopen Communities to try again.")
      } else if viewModel.catalogNeedsRefresh {
        VStack(spacing: Space.md) {
          CommunityCatalogRetryNotice(viewModel: viewModel, viewerDID: viewerDID)
          back
        }
        .padding(Space.screenMargin)
      } else if viewModel.isSolvingBundle {
        VStack(spacing: Space.md) {
          BirdSpinner(mood: .thinking)
          Text("Finding feeds and people…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
          back
        }
      } else if let message = viewModel.errorBannerMessage {
        VStack(spacing: Space.md) {
          CatbirdNotice(
            tone: .warning, message: Text(message), actionTitle: Text("Try Again"),
            action: { Task { await viewModel.solveStartingLineup() } }
          )
          back
        }
        .padding(Space.screenMargin)
      } else if let options = viewModel.setupOptions(for: viewerDID) {
        CommunityReviewView(
          viewerDID: viewerDID,
          catalogVersion: viewModel.catalogVersion,
          people: options.people,
          feeds: options.feeds,
          service: viewModel.service,
          followSources: options.followSources,
          feedSources: options.feedSources,
          recoverySources: Set(viewModel.orderedSelectedCommunityIds),
          onApplied: onApplied
        )
      } else {
        unavailable("There are no suggestions to show right now. Try another community.")
      }
    }
    .background(theme.surface(.canvas))
    .accessibilityIdentifier("intel.beat.setup")
  }

  private func unavailable(_ message: LocalizedStringKey) -> some View {
    VStack(spacing: Space.md) {
      CatbirdNotice(tone: .info, message: message)
      back
    }
    .padding(Space.screenMargin)
  }

  private var back: some View {
    Button("Back") { dismiss() }
      .buttonStyle(.catbird(.outline))
      .accessibilityIdentifier("intel.nav.back")
  }
}
