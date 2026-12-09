import Petrel
import PetrelCatbird
import SwiftUI

/// Optional Feed Pace & Repost Filter view (presented via `"Feed Pace & Filters"` sheet or from
/// `Settings -> Catbird Intelligence`, never forced as a mandatory onboarding gate).
struct TasteCalibrationBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  var isPresentedAsOptionalSheet: Bool = false
  var onDoneSheet: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xl) {
        heroHeader
        AutoSeededScenesBanner(viewModel: viewModel)
        rhythmControlsCard
        duelArenaSection
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.x6l * 2)
    }
    .safeAreaInset(edge: .bottom) {
      bottomActionBar
    }
    .accessibilityIdentifier("intel.beat.calibration")
  }

  private var heroHeader: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        CatbirdBadge(
          Text("Optional Settings"),
          systemImage: "slider.horizontal.3",
          tone: .neutral
        )

        Spacer()

        if !isPresentedAsOptionalSheet {
          Button {
            Task { await viewModel.advanceToStartingLineup() }
          } label: {
            HStack(spacing: Space.xs) {
              Text("Skip to Feeds & Accounts", comment: "Button to skip optional settings and open Feeds & Accounts.")
              Image(systemName: "arrow.forward")
            }
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityIdentifier("intel.calibration.skip")
        }
      }

      Text("Feed Pace & Repost Filter")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("These settings shape the suggested accounts in Feeds & Accounts and take effect once you save—nothing changes in your existing Home feed until you commit.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var rhythmControlsCard: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Current Tuning Status")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.secondary))

        FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
          CatbirdBadge(
            Text("Pace: \(viewModel.activePaceTitle)", comment: "Badge showing currently selected daily feed pace."),
            systemImage: "metronome.fill",
            tone: .accent
          )
          CatbirdBadge(
            viewModel.originalsOnlyForHeavyReposters
              ? Text("Repost Filter: On", comment: "Badge showing repost filter is currently enabled.")
              : Text("Repost Filter: Off", comment: "Badge showing repost filter is currently disabled."),
            systemImage: "arrow.2.squarepath",
            tone: viewModel.originalsOnlyForHeavyReposters ? .success : .neutral
          )
        }
      }

      CatbirdHairline(extent: .fullWidth)

      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader("Daily Feed Pace")

        HStack(spacing: Space.sm) {
          PaceOptionChip(
            title: LocalizedStringResource("Calm", comment: "Pace option label for a lower daily post volume."),
            subtitle: viewModel.paceSubtitle(for: .value_calm),
            symbol: "leaf.fill",
            isSelected: viewModel.pace == .value_calm,
            action: { Task { await viewModel.updatePace(.value_calm) } }
          )
          .accessibilityIdentifier("intel.pace.calm")

          PaceOptionChip(
            title: LocalizedStringResource("Balanced", comment: "Pace option label for a medium daily post volume."),
            subtitle: viewModel.paceSubtitle(for: .value_balanced),
            symbol: "sparkles",
            isSelected: viewModel.pace == .value_balanced,
            action: { Task { await viewModel.updatePace(.value_balanced) } }
          )
          .accessibilityIdentifier("intel.pace.balanced")

          PaceOptionChip(
            title: LocalizedStringResource("Lively", comment: "Pace option label for a higher daily post volume."),
            subtitle: viewModel.paceSubtitle(for: .value_lively),
            symbol: "bolt.fill",
            isSelected: viewModel.pace == .value_lively,
            action: { Task { await viewModel.updatePace(.value_lively) } }
          )
          .accessibilityIdentifier("intel.pace.lively")
        }

        Text(viewModel.activePaceExplanation)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("intel.pace.explanation")

        if let paceFootnote = viewModel.paceFootnote {
          Text(paceFootnote)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("intel.pace.footnote")
        }
      }

      CatbirdHairline(extent: .fullWidth)

      Toggle(
        isOn: Binding(
          get: { viewModel.originalsOnlyForHeavyReposters },
          set: { enabled in
            Task { await viewModel.setSmartRepostTamer(enabled) }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            Image(systemName: "arrow.2.squarepath")
              .appFont(AppTextRole.caption.weight(.bold))
              .foregroundStyle(theme.accentText)
            Text("Mute Reposts from Frequent Sharers")
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
            CatbirdBadge(
              viewModel.originalsOnlyForHeavyReposters
                ? Text("On", comment: "Badge showing repost filter toggle is active.")
                : Text("Off", comment: "Badge showing repost filter toggle is off."),
              tone: viewModel.originalsOnlyForHeavyReposters ? .success : .neutral
            )
          }
          Text(viewModel.repostFilterStatusExplanation)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .accessibilityIdentifier("intel.calibration.repostTamer")
    }
    .padding(Space.lg)
    .catbirdCard(.panel, radius: .lg)
  }

  @ViewBuilder
  private var duelArenaSection: some View {
    if viewModel.isLoadingSwipes {
      VStack(spacing: Space.md) {
        BirdSpinner(mood: .thinking)
        Text("Loading group comparisons…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.x4l)
    } else if let duel = viewModel.activeDuelCard {
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(spacing: Space.sm) {
          CatbirdBadge(
            Text(
              "Optional Comparison \(viewModel.activeDuelIndex + 1) of \(viewModel.calibrationCards.count)",
              comment: "Progress label for optional group comparison."
            ),
            tone: .neutral
          )

          Spacer()
        }

        Text(duel.prompt)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))

        Text(Self.duelKindSubtitle(for: duel.kind))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))

        if horizontalSizeClass == .regular {
          HStack(alignment: .top, spacing: Space.md) {
            DuelOptionCardView(
              badge: "A",
              side: duel.optionA,
              posts: hydratedDuelPosts(for: duel.optionA),
              choiceAccessibilityIdentifier: "intel.duel.choiceA",
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_a) }
              }
            )
            DuelOptionCardView(
              badge: "B",
              side: duel.optionB,
              posts: hydratedDuelPosts(for: duel.optionB),
              choiceAccessibilityIdentifier: "intel.duel.choiceB",
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_b) }
              }
            )
          }
        } else {
          VStack(spacing: Space.md) {
            DuelOptionCardView(
              badge: "A",
              side: duel.optionA,
              posts: hydratedDuelPosts(for: duel.optionA),
              choiceAccessibilityIdentifier: "intel.duel.choiceA",
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_a) }
              }
            )
            DuelOptionCardView(
              badge: "B",
              side: duel.optionB,
              posts: hydratedDuelPosts(for: duel.optionB),
              choiceAccessibilityIdentifier: "intel.duel.choiceB",
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_b) }
              }
            )
          }
        }
      }
    } else {
      CatbirdNotice(
        tone: .info,
        title: Text("No Extra Comparisons Needed"),
        message: Text("Your pace and repost filter preferences are ready to apply.")
      )
    }
  }

  @ViewBuilder
  private var bottomActionBar: some View {
    VStack(spacing: Space.sm) {
      if viewModel.activeDuelCard != nil {
        HStack(spacing: Space.sm) {
          DuelChoiceButton(
            title: LocalizedStringResource("Both", comment: "Comparison choice button selecting both Option A and Option B."),
            symbol: "plus.magnifyingglass",
            prominent: false,
            action: { Task { await viewModel.answerCurrentDuel(.value_both) } }
          )
          .accessibilityIdentifier("intel.duel.choiceBoth")

          DuelChoiceButton(
            title: LocalizedStringResource("Neither", comment: "Comparison choice button rejecting both options."),
            symbol: "xmark.circle",
            prominent: false,
            action: { Task { await viewModel.answerCurrentDuel(.value_neither) } }
          )
          .accessibilityIdentifier("intel.duel.choiceNeither")
        }
      } else {
        Button {
          if let onDoneSheet {
            onDoneSheet()
          } else {
            Task { await viewModel.advanceToStartingLineup() }
          }
        } label: {
          Text(
            isPresentedAsOptionalSheet
              ? String(localized: "Apply Settings", comment: "Button to apply optional pace settings and close sheet.")
              : String(localized: "Continue to Feeds & Accounts", comment: "Button to advance from pace settings to Feeds & Accounts.")
          )
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .accessibilityIdentifier("intel.calibration.previewButton")
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }

  private func hydratedDuelPosts(
    for side: BlueCatbirdOnboardingDefs.CalibrationOption
  ) -> [HydratedSamplePost] {
    side.samplePostUris.prefix(2).compactMap { viewModel.duelPostsByURI[$0.uriString()] }
  }

  static func duelKindSubtitle(for kind: String) -> String {
    switch kind {
    case "collision_trap", "ambiguity_split", "trap":
      String(
        localized: "Disambiguates lookalike search terms between unrelated groups.",
        comment: "Explanation shown under a lookalike-term comparison prompt."
      )
    default:
      String(
        localized: "Adjusts relative weight between neighboring sub-communities.",
        comment: "Explanation shown under an adjacent-community comparison prompt."
      )
    }
  }
}

private struct PaceOptionChip: View {
  @Environment(\.catbirdTheme) private var theme
  let title: LocalizedStringResource
  let subtitle: String
  let symbol: String
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Image(systemName: symbol)
            .appFont(AppTextRole.caption.weight(.semibold))
          Text(title)
            .appFont(AppTextRole.subheadline.weight(.semibold))
        }
        Text(subtitle)
          .appFont(AppTextRole.caption2)
      }
      .foregroundStyle(isSelected ? theme.onAccent : theme.text(.primary))
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
      .padding(.vertical, Space.sm)
      .padding(.horizontal, Space.sm)
      .background(
        Radius.md.shape
          .fill(isSelected ? theme.accentChrome : theme.surface(.card))
      )
      .overlay {
        if !isSelected {
          Radius.md.shape.strokeBorder(theme.border(.subtle), lineWidth: 1)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

private struct DuelOptionCardView: View {
  @Environment(\.catbirdTheme) private var theme
  let badge: String
  let side: BlueCatbirdOnboardingDefs.CalibrationOption
  let posts: [HydratedSamplePost]
  let choiceAccessibilityIdentifier: String
  let onPickThis: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.sm) {
        Text(verbatim: badge)
          .appFont(AppTextRole.subheadline.weight(.heavy))
          .foregroundStyle(theme.onAccent)
          .frame(width: AvatarSize.xs, height: AvatarSize.xs)
          .background(theme.accentChrome, in: Circle())

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(side.title)
            .appFont(AppTextRole.subheadline.weight(.bold))
            .foregroundStyle(theme.text(.primary))
          Text(side.subtitle)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(3)
        }

        Spacer(minLength: Space.xs)
      }

      if !side.sceneTitle.isEmpty {
        CatbirdBadge(Text(verbatim: side.sceneTitle), tone: .accent)
      }

      if !posts.isEmpty {
        VStack(alignment: .leading, spacing: Space.sm) {
          ForEach(posts) { post in
            CompactPostCard(
              avatarURL: post.authorAvatarURL,
              displayName: post.authorDisplayName,
              handle: post.authorHandle,
              text: post.text,
              did: post.authorDID,
              lineLimit: 3
            )
          }
        }
      }

      Button(action: onPickThis) {
        Text("Choose Option \(badge)", comment: "Button to select option A or B in a comparison.")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
      .accessibilityIdentifier(choiceAccessibilityIdentifier)
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel, radius: .lg)
  }
}

/// Banner shown when a quick-rerun entry point automatically pre-seeded default scenes so the
/// user can see what was seeded, remove any scene inline, or jump back to Choose Topics.
struct AutoSeededScenesBanner: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if viewModel.didAutoSeedDefaultScenes && !viewModel.selectedCommunities.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          Label {
            Text(
              "Starting from suggested groups",
              comment: "Banner heading shown when quick-rerun pre-seeded default community groups."
            )
            .appFont(AppTextRole.subheadline.weight(.semibold))
          } icon: {
            Image(systemName: "sparkles")
              .catbirdSymbol(.inline)
          }
          .foregroundStyle(theme.text(.primary))

          Spacer(minLength: Space.sm)

          CatbirdChip(
            title: Text("Change Topics", comment: "Chip button to jump back to Choose Topics and edit pre-seeded groups."),
            systemImage: "slider.horizontal.3",
            size: .sm,
            action: { viewModel.openTopicExplorerToAdjustSeededScenes() }
          )
          .accessibilityIdentifier("intel.seeded.changeTopics")
        }

        Text(
          "Tap any group to remove it, or open Choose Topics to pick your own.",
          comment: "Subtitle explaining pre-seeded default groups in quick-rerun calibration or lineup."
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))

        ScrollView(.horizontal) {
          HStack(spacing: Space.xs) {
            ForEach(viewModel.selectedCommunities, id: \.communityId) { community in
              CatbirdChip(
                title: Text(verbatim: community.title),
                systemImage: "xmark.circle.fill",
                isSelected: true,
                size: .sm,
                action: {
                  Task { await viewModel.removeAutoSeededSceneAndRefresh(communityId: community.communityId) }
                }
              )
              .accessibilityLabel(
                Text(
                  "Remove \(community.title)",
                  comment: "Accessibility label for removing a pre-seeded community group chip."
                )
              )
            }
          }
        }
        .scrollIndicators(.hidden)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .catbirdCard(.notice(.info), radius: .lg)
      .accessibilityIdentifier("intel.seeded.banner")
    }
  }
}

private struct DuelChoiceButton: View {
  let title: LocalizedStringResource
  let symbol: String
  let prominent: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.xs) {
        Image(systemName: symbol)
        Text(title)
      }
    }
    .buttonStyle(.catbird(prominent ? .primary : .tonal, size: .md, fullWidth: true))
  }
}
