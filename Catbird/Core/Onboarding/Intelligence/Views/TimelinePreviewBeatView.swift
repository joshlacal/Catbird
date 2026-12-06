import Petrel
import PetrelCatbird
import SwiftUI

/// Optional Sample Posts preview view, built 100% with Catbird Design System (`Core/UI/Kit/`)
/// tokens and primitives.
struct TimelinePreviewBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        headerSection
        inlineRhythmStrip
        postsStreamSection
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.x6l * 2)
    }
    .safeAreaInset(edge: .bottom) {
      bottomActionDock
    }
    .accessibilityIdentifier("intel.beat.preview")
  }

  private var headerSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        CatbirdBadge("Sample Posts", systemImage: "rectangle.stack.person.crop.fill", tone: .accent)

        Spacer()

        if viewModel.previewEstimatedDailyPosts > 0 {
          CatbirdBadge(
            Text("~\(viewModel.previewEstimatedDailyPosts) posts/day", comment: "Estimated daily post volume badge."),
            systemImage: "waveform.path.ecg",
            tone: .neutral
          )
        }
      }

      Text("Sample Public Posts")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("Recent posts from your selected groups. Tap Select Account on any author you want to follow.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
  }

  private var inlineRhythmStrip: some View {
    HStack(spacing: Space.sm) {
      CatbirdChip(
        title: Text("Calm"),
        isSelected: viewModel.pace == .value_calm,
        size: .sm,
        action: { Task { await viewModel.updatePace(.value_calm) } }
      )
      CatbirdChip(
        title: Text("Balanced"),
        isSelected: viewModel.pace == .value_balanced,
        size: .sm,
        action: { Task { await viewModel.updatePace(.value_balanced) } }
      )
      CatbirdChip(
        title: Text("Lively"),
        isSelected: viewModel.pace == .value_lively,
        size: .sm,
        action: { Task { await viewModel.updatePace(.value_lively) } }
      )

      Spacer()

      if !viewModel.pinnedDIDs.isEmpty {
        CatbirdBadge(
          Text("\(viewModel.pinnedDIDs.count) selected", comment: "Badge showing how many authors the user selected during sample post preview."),
          systemImage: "checkmark.circle.fill",
          tone: .accent
        )
      }
    }
  }

  @ViewBuilder
  private var postsStreamSection: some View {
    if viewModel.isLoadingPreview {
      VStack(spacing: Space.md) {
        BirdSpinner(mood: .thinking)
        Text("Loading sample posts…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.x4l)
    } else if viewModel.previewPosts.isEmpty {
      CatbirdNotice(
        tone: .info,
        title: Text("Continue to Feeds & Accounts"),
        message: Text("Review feeds to pin and optional accounts from your selected groups.")
      )
    } else if horizontalSizeClass == .regular {
      LazyVGrid(
        columns: [
          GridItem(.flexible(), spacing: Space.md, alignment: .top),
          GridItem(.flexible(), spacing: Space.md, alignment: .top),
        ],
        spacing: Space.md
      ) {
        ForEach(viewModel.previewPosts) { post in
          HydratedPostCardView(
            post: post,
            isPinned: viewModel.isAccountSelected(post.authorDID),
            onTogglePin: { viewModel.togglePinAuthor(did: post.authorDID) }
          )
        }
      }
    } else {
      LazyVStack(spacing: Space.md) {
        ForEach(viewModel.previewPosts) { post in
          HydratedPostCardView(
            post: post,
            isPinned: viewModel.isAccountSelected(post.authorDID),
            onTogglePin: { viewModel.togglePinAuthor(did: post.authorDID) }
          )
        }
      }
    }
  }

  private var bottomActionDock: some View {
    Button {
      Task { await viewModel.advanceToStartingLineup() }
    } label: {
      HStack(spacing: Space.sm) {
        Text("Continue to Feeds & Accounts")
        Image(systemName: "arrow.forward")
      }
    }
    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    .accessibilityIdentifier("intel.preview.toLineup")
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }
}
