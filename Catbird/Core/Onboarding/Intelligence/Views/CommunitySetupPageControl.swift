import Accessibility
import SwiftUI

/// Only a deliberate tap advances the directory, including after an empty page.
struct CommunitySetupPageControl: View {
  let viewModel: SceneOnboardingViewModel
  let ifCurrent: @MainActor () -> Bool
  let focus: (Int) -> Void

  @Environment(\.catbirdTheme) private var theme

  @ViewBuilder
  var body: some View {
    switch viewModel.setupPages.phase {
    case .idle:
      EmptyView()
    case .ready:
      if viewModel.setupPages.lastPageWasEmpty {
        note("No new communities on this page.")
      }
      Button("Load More", action: load)
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .accessibilityIdentifier("intel.explorer.more")
    case .loading:
      CommunityLoadingRow(label: "Loading more communities")
    case .failed:
      CatbirdNotice(tone: .warning, message: "Couldn’t load the next page.")
      Button("Retry page", action: load)
        .buttonStyle(.catbird(.tonal, fullWidth: true))
        .accessibilityIdentifier("intel.explorer.retryPage")
    case .repeatedCursor:
      note("The list stopped updating. Refresh to start again.")
      Button("Refresh results") {
        Task { await viewModel.refreshCommunityResults(ifCurrent: ifCurrent) }
      }
      .buttonStyle(.catbird(.tonal, fullWidth: true))
      .accessibilityHint("Restarts this list and keeps your choices")
      .accessibilityIdentifier("intel.explorer.refresh")
    case .exhausted:
      if !viewModel.displayedCommunities.isEmpty { note("End of results") }
    }
  }

  private func note(_ text: LocalizedStringKey) -> some View {
    Text(text)
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity)
  }

  private func load() {
    let count = viewModel.displayedCommunities.count
    let generation = viewModel.setupPages.generation
    Task {
      guard generation == viewModel.setupPages.generation, viewModel.setupPages.phase != .loading else { return }
      await viewModel.loadMoreCommunities(ifCurrent: ifCurrent)
      guard !Task.isCancelled, ifCurrent(), generation == viewModel.setupPages.generation else { return }
      if viewModel.displayedCommunities.indices.contains(count) {
        focus(viewModel.displayedCommunities[count].communityId)
      } else if viewModel.setupPages.phase == .failed {
        AccessibilityNotification.Announcement(String(localized: "Couldn’t load the next page. Retry page.")).post()
      } else if viewModel.setupPages.lastPageWasEmpty {
        AccessibilityNotification.Announcement(String(localized: "No new communities on this page.")).post()
      }
    }
  }
}
