import Petrel
import PetrelCatbird
import SwiftUI

/// Optional Taste Calibration & Rhythm Controls view (presented as an optional sheet via
/// `"Fine-Tune Taste"` or from `Settings -> Catbird Intelligence`, never forced as a mandatory gate).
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
          Text("Optional Signal Tune"),
          systemImage: "slider.horizontal.3",
          tone: .accent
        )

        Spacer()

        if !isPresentedAsOptionalSheet {
          Button {
            Task { await viewModel.advanceToStartingLineup() }
          } label: {
            HStack(spacing: Space.xs) {
              Text("Skip to Setup", comment: "Button to skip optional taste duels and jump to setup.")
              Image(systemName: "arrow.forward")
            }
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityIdentifier("intel.calibration.skip")
        }
      }

      Text("Fine-Tune Your Rhythm")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("Adjust daily pace, mute heavy reposters automatically, or answer optional taste comparisons.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
  }

  private var rhythmControlsCard: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader("Daily Feed Pace")

        HStack(spacing: Space.sm) {
          PaceOptionChip(
            title: LocalizedStringResource("Calm", comment: "Pace option label for a relaxed daily feed rhythm."),
            subtitle: viewModel.paceSubtitle(for: .value_calm),
            symbol: "leaf.fill",
            isSelected: viewModel.pace == .value_calm,
            action: { Task { await viewModel.updatePace(.value_calm) } }
          )
          .accessibilityIdentifier("intel.pace.calm")

          PaceOptionChip(
            title: LocalizedStringResource("Balanced", comment: "Pace option label for a balanced daily feed rhythm."),
            subtitle: viewModel.paceSubtitle(for: .value_balanced),
            symbol: "sparkles",
            isSelected: viewModel.pace == .value_balanced,
            action: { Task { await viewModel.updatePace(.value_balanced) } }
          )
          .accessibilityIdentifier("intel.pace.balanced")

          PaceOptionChip(
            title: LocalizedStringResource("Lively", comment: "Pace option label for an active daily feed rhythm."),
            subtitle: viewModel.paceSubtitle(for: .value_lively),
            symbol: "bolt.fill",
            isSelected: viewModel.pace == .value_lively,
            action: { Task { await viewModel.updatePace(.value_lively) } }
          )
          .accessibilityIdentifier("intel.pace.lively")
        }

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
            Text("Smart Repost Tamer")
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
          }
          Text("Follow prolific curators in Originals-Only mode so repost bursts never crowd out original voices.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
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
        BirdSpinner()
        Text("Preparing quick taste comparisons…")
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
              comment: "Progress label for optional taste comparison."
            ),
            systemImage: "sparkles",
            tone: .accent
          )

          Spacer()

          Text("Tap the vibe you prefer")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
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
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_a) }
              }
            )
            DuelOptionCardView(
              badge: "B",
              side: duel.optionB,
              posts: hydratedDuelPosts(for: duel.optionB),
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
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_a) }
              }
            )
            DuelOptionCardView(
              badge: "B",
              side: duel.optionB,
              posts: hydratedDuelPosts(for: duel.optionB),
              onPickThis: {
                Task { await viewModel.answerCurrentDuel(.value_b) }
              }
            )
          }
        }
      }
    } else {
      CatbirdNotice(
        tone: .success,
        title: Text("Your Scene Mix Is Crisp"),
        message: Text("Your pace and repost settings are ready to apply to your setup.")
      )
    }
  }

  @ViewBuilder
  private var bottomActionBar: some View {
    VStack(spacing: Space.sm) {
      if viewModel.activeDuelCard != nil {
        HStack(spacing: Space.sm) {
          DuelChoiceButton(
            title: LocalizedStringResource("More A", comment: "Taste duel choice button preferring Option A."),
            symbol: "a.circle.fill",
            prominent: true,
            action: { Task { await viewModel.answerCurrentDuel(.value_a) } }
          )
          .accessibilityIdentifier("intel.duel.choiceA")

          DuelChoiceButton(
            title: LocalizedStringResource("More B", comment: "Taste duel choice button preferring Option B."),
            symbol: "b.circle.fill",
            prominent: true,
            action: { Task { await viewModel.answerCurrentDuel(.value_b) } }
          )
          .accessibilityIdentifier("intel.duel.choiceB")
        }

        HStack(spacing: Space.sm) {
          DuelChoiceButton(
            title: LocalizedStringResource("Both Vibes", comment: "Taste duel choice button selecting both Option A and Option B."),
            symbol: "plus.magnifyingglass",
            prominent: false,
            action: { Task { await viewModel.answerCurrentDuel(.value_both) } }
          )
          .accessibilityIdentifier("intel.duel.choiceBoth")

          DuelChoiceButton(
            title: LocalizedStringResource("Neither", comment: "Taste duel choice button rejecting both options."),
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
          HStack(spacing: Space.sm) {
            Text(
              isPresentedAsOptionalSheet
                ? String(localized: "Apply to My Setup", comment: "Button to apply optional taste settings and close sheet.")
                : String(localized: "Review Tailored Setup", comment: "Button to advance from taste calibration to tailored setup.")
            )
            Image(systemName: "checkmark.circle.fill")
          }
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
        localized: "Quick Clarification · Disambiguates lookalike search terms so only the real scene enters your feed.",
        comment: "Explanation shown under a lookalike-term taste duel prompt."
      )
    default:
      String(
        localized: "Tunes the relative weight between neighboring sub-communities.",
        comment: "Explanation shown under an adjacent-community taste duel prompt."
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
        HStack(spacing: Space.xs) {
          Text("Choose Option \(badge)", comment: "Button to select option A or B in a taste duel — variable is letter badge A or B.")
          Image(systemName: "hand.thumbsup.fill")
        }
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.panel, radius: .lg)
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
