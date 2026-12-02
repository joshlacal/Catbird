import Petrel
import PetrelCatbird
import SwiftUI

/// Step 2 of Welcome Onboarding ("What Are You Into?"):
/// Unified free-text topic search + curated Catbird Topic Lenses + live Scene Explorer in one fast screen.
struct SceneExplorerBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  var onContinueToSetup: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

  private static let quickSearchSuggestions = [
    "interior decorators",
    "chicken news",
    "Netflix",
    "houseplants",
    "Bake Off",
    "SwiftUI",
  ]

  private let gridColumns = [
    GridItem(.adaptive(minimum: 296, maximum: 460), spacing: Space.md, alignment: .top),
  ]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.lg) {
        heroHeader

        if let errorMsg = viewModel.errorBannerMessage {
          CatbirdNotice(
            tone: .warning,
            message: Text(errorMsg),
            actionTitle: Text("Retry"),
            action: { Task { await viewModel.reloadInitialCatalog() } }
          )
          .accessibilityIdentifier("intel.explorer.retry")
        }

        searchAndTopicIntentSection
        curatedTopicLensesStrip
        macroCategoryStrip
        sceneSubfilterStrip

        if !viewModel.warmStartCommunities.isEmpty
          && viewModel.trimmedSearchQuery.isEmpty
          && viewModel.selectedMacroCategory == .all
        {
          warmStartOrbitSection
        }

        communitiesGridSection
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.sm)
      .padding(.bottom, Space.x6l * 2)
      .frame(maxWidth: 1040)
      .frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .safeAreaInset(edge: .bottom) {
      selectionBottomDock
    }
    .accessibilityIdentifier("intel.beat.explorer")
  }

  // MARK: - Hero Header

  private var heroHeader: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if viewModel.boostedCount > 0 {
        CatbirdBadge(
          Text("\(viewModel.boostedCount) Boosted 2×", comment: "Badge count of heart-boosted 2x scenes in explorer."),
          systemImage: "heart.fill",
          tone: .accent
        )
      }

      Text("What Are You Into?")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("Search for topic feeds or explore communities to find people to follow.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - Search / Free-Text Topic Intent Section

  private var searchAndTopicIntentSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdTextField(
        text: Binding(
          get: { viewModel.searchQuery },
          set: { viewModel.updateSearchQuery($0) }
        ),
        prompt: String(
          localized: "Search or add any topic: interior design, chickens, Netflix shows, SwiftUI…",
          comment: "Search and free-text topic intent prompt in unified onboarding picker."
        ),
        leadingSystemImage: "magnifyingglass",
        autocorrectionDisabled: true,
        submitLabel: .search,
        onSubmit: {
          Task { await viewModel.performSearchNow() }
        }
      )
      .accessibilityIdentifier("intel.search.field")

      if !viewModel.trimmedSearchQuery.isEmpty {
        instantTopicMatchCard
      } else {
        ScrollView(.horizontal) {
          HStack(spacing: Space.sm) {
            Text("Try:")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))

            ForEach(Self.quickSearchSuggestions, id: \.self) { term in
              CatbirdChip(
                title: Text(verbatim: term),
                size: .sm,
                action: {
                  viewModel.searchQuery = term
                  Task { await viewModel.performSearchNow() }
                }
              )
              .accessibilityIdentifier("intel.search.suggestion.\(term)")
            }
          }
        }
        .scrollIndicators(.hidden)
      }
    }
  }

  private var instantTopicMatchCard: some View {
    let query = viewModel.trimmedSearchQuery
    let matchedLenses = viewModel.matchedSearchTopicLenses
    let isTopicAdded = viewModel.customTopics.contains {
      $0.caseInsensitiveCompare(query) == .orderedSame
    }

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "pin.circle.fill")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.accentText)
          .accessibilityHidden(true)

        Text(
          matchedLenses.isEmpty
            ? String(localized: "Save “\(query)” to tailor your Discover feed", comment: "Prompt to save a free-text topic as an interest.")
            : String(localized: "Matched Catbird Topic Feed for “\(query)”", comment: "Heading when a typed query matches a canonical Catbird Topic Lens.")
        )
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

        Spacer(minLength: Space.xs)

        if viewModel.isSearching {
          ProgressView()
            .controlSize(.small)
        }
      }

      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          ForEach(matchedLenses) { lens in
            let isLensSelected = viewModel.selectedTopicLenses.contains(lens)
            CatbirdChip(
              title: Text(lens.displayName),
              systemImage: isLensSelected ? "checkmark.circle.fill" : "pin.fill",
              isSelected: isLensSelected,
              size: .md,
              action: {
                viewModel.toggleTopicLens(lens)
                if !isTopicAdded && viewModel.canAddCurrentSearchAsTopic {
                  viewModel.addCurrentSearchAsTopic()
                }
              }
            )
            .accessibilityIdentifier("intel.search.lens.\(lens.slug)")
          }

          CatbirdChip(
            title: isTopicAdded
              ? Text("Added “\(query)”", comment: "Chip state showing typed topic was added.")
              : Text("Add “\(query)”", comment: "Chip action to add typed topic as an interest."),
            systemImage: isTopicAdded ? "checkmark" : "plus",
            isSelected: isTopicAdded,
            size: .md,
            action: {
              if isTopicAdded {
                viewModel.removeCustomTopic(query)
              } else {
                viewModel.addCurrentSearchAsTopic()
              }
            }
          )
          .accessibilityIdentifier("intel.search.addTopic")
        }
      }
      .scrollIndicators(.hidden)
    }
    .padding(Space.md)
    .catbirdCard(.panel)
  }

  // MARK: - Curated Topic Lenses Strip

  private var curatedTopicLensesStrip: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Popular Topic Feeds",
        subtitle: "Pin clean, topic-focused feeds — works great with 0 follows"
      )

      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          ForEach(OnboardingTopicLens.allCases) { lens in
            let isSelected = viewModel.selectedTopicLenses.contains(lens)
            CatbirdChip(
              title: Text(lens.shortChipTitle),
              systemImage: lens.symbolName,
              isSelected: isSelected,
              size: .md,
              action: { viewModel.toggleTopicLens(lens) }
            )
            .accessibilityIdentifier("intel.topicLens.\(lens.slug)")
          }
        }
      }
      .scrollIndicators(.hidden)
    }
  }

  // MARK: - Macro-Category & Sub-Scene Filter Strips

  private var macroCategoryStrip: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader("Browse Live Communities")

      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          ForEach(OnboardingMacroCategory.allCases) { category in
            let isSelected = viewModel.selectedMacroCategory == category
            CatbirdChip(
              title: Text(category.title),
              systemImage: category.symbolName,
              isSelected: isSelected,
              size: .md,
              action: { Task { await viewModel.selectMacroCategory(category) } }
            )
            .accessibilityIdentifier("intel.category.\(category.id)")
          }
        }
      }
      .scrollIndicators(.hidden)
    }
  }

  @ViewBuilder
  private var sceneSubfilterStrip: some View {
    let subScenes = viewModel.filteredScenes
    if viewModel.selectedMacroCategory != .all && !subScenes.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          ForEach(subScenes, id: \.sceneSlug) { scene in
            let isSelected = viewModel.selectedSceneSlug == scene.sceneSlug
            CatbirdChip(
              title: Text(verbatim: "\(scene.sceneTitle) · \(scene.cardCount)"),
              systemImage: scene.symbolName,
              isSelected: isSelected,
              size: .sm,
              action: { Task { await viewModel.selectSceneFilter(slug: scene.sceneSlug) } }
            )
          }
        }
      }
      .scrollIndicators(.hidden)
    }
  }

  // MARK: - Warm-Start Orbit Strip

  private var warmStartOrbitSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "From Your Orbit",
        subtitle: "Communities connected to people you already follow"
      )

      ScrollView(.horizontal) {
        HStack(spacing: Space.md) {
          ForEach(viewModel.warmStartCommunities, id: \.communityId) { community in
            CommunityCardTileView(
              community: community,
              selectionWeight: viewModel.selectionWeight(for: community.communityId),
              faces: viewModel.sampleFaces(for: community),
              alreadyFollowingLine: SceneOnboardingViewModel.alreadyFollowingLine(
                count: community.alreadyFollowingCount
              ),
              onTogglePick: { viewModel.toggleCommunity(community) },
              onToggleBoost: { viewModel.toggleHeartBoost(for: community) },
              onPeek: { Task { await viewModel.openPeek(for: community) } },
              onAppear: { viewModel.requestSampleProfiles(for: community) }
            )
            .frame(width: 304)
          }
        }
      }
      .scrollIndicators(.hidden)
    }
  }

  // MARK: - Communities Grid

  @ViewBuilder
  private var communitiesGridSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        Text(gridSectionTitle)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Spacer()
        if !viewModel.displayedCommunities.isEmpty {
          Text("\(viewModel.displayedCommunities.count) scenes", comment: "Count of community cards currently displayed in explorer grid.")
            .appFont(AppTextRole.caption.monospaced())
            .foregroundStyle(theme.text(.secondary))
        }
      }

      if viewModel.isLoadingCatalog {
        VStack(spacing: Space.md) {
          BirdSpinner()
          Text("Loading live communities…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.x4l)
      } else if viewModel.displayedCommunities.isEmpty {
        CatbirdNotice(
          tone: .info,
          title: Text("No Exact Community Cards Yet"),
          message: Text("Tap Add above to save your topic and pin matching Catbird Topic Feeds right away, or try another keyword."),
          actionTitle: viewModel.canAddCurrentSearchAsTopic ? Text("Add Topic") : nil,
          action: viewModel.canAddCurrentSearchAsTopic
            ? { viewModel.addCurrentSearchAsTopic() }
            : nil
        )
      } else {
        LazyVGrid(columns: gridColumns, spacing: Space.md) {
          ForEach(viewModel.displayedCommunities, id: \.communityId) { community in
            CommunityCardTileView(
              community: community,
              selectionWeight: viewModel.selectionWeight(for: community.communityId),
              faces: viewModel.sampleFaces(for: community),
              alreadyFollowingLine: SceneOnboardingViewModel.alreadyFollowingLine(
                count: community.alreadyFollowingCount
              ),
              onTogglePick: { viewModel.toggleCommunity(community) },
              onToggleBoost: { viewModel.toggleHeartBoost(for: community) },
              onPeek: { Task { await viewModel.openPeek(for: community) } },
              onAppear: { viewModel.requestSampleProfiles(for: community) }
            )
          }
        }
      }
    }
  }

  private var gridSectionTitle: String {
    if !viewModel.trimmedSearchQuery.isEmpty {
      return String(localized: "Matching Communities", comment: "Section header in scene explorer when showing search results.")
    }
    if viewModel.selectedMacroCategory != .all {
      return viewModel.selectedMacroCategory.title
    }
    return String(localized: "Featured Communities", comment: "Default section header for featured scenes in scene explorer.")
  }

  // MARK: - Bottom Liquid Glass Dock

  private var selectionBottomDock: some View {
    let hasPickedChips = !viewModel.selectedTopicLenses.isEmpty
      || !viewModel.customTopics.isEmpty
      || !viewModel.selectedCommunities.isEmpty

    return VStack(spacing: Space.sm) {
      if hasPickedChips {
        ScrollView(.horizontal) {
          HStack(spacing: Space.sm) {
            ForEach(OnboardingTopicLens.allCases.filter { viewModel.selectedTopicLenses.contains($0) }) { lens in
              CatbirdChip(
                title: Text(lens.shortChipTitle),
                systemImage: "pin.fill",
                isSelected: true,
                size: .sm,
                action: { viewModel.toggleTopicLens(lens) }
              )
            }

            ForEach(viewModel.customTopics, id: \.self) { topic in
              CatbirdChip(
                title: Text(verbatim: topic),
                systemImage: "xmark",
                isSelected: true,
                size: .sm,
                action: { viewModel.removeCustomTopic(topic) }
              )
            }

            ForEach(viewModel.selectedCommunities, id: \.communityId) { item in
              let isBoosted = viewModel.selectionWeight(for: item.communityId) >= 2
              CatbirdChip(
                title: Text(verbatim: item.title),
                systemImage: isBoosted ? "heart.fill" : "xmark",
                isSelected: true,
                size: .sm,
                action: { viewModel.removeSelection(communityId: item.communityId) }
              )
            }
          }
        }
        .scrollIndicators(.hidden)
      }

      HStack(spacing: Space.md) {
        Text(dockHeadline)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)

        Spacer(minLength: Space.sm)

        Button {
          if let onContinueToSetup {
            onContinueToSetup()
          } else {
            Task { await viewModel.advanceFromExplorerToSetup() }
          }
        } label: {
          HStack(spacing: Space.xs) {
            Text("Review Setup", comment: "Primary button to advance directly to Feeds-First + Compact Voices setup.")
            Image(systemName: "arrow.forward")
          }
        }
        .buttonStyle(.catbird(.primary, size: .md))
        .disabled(!viewModel.canAdvanceFromExplorer)
        .accessibilityIdentifier("intel.orbit.continue")
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape, interactive: true)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }

  private var dockHeadline: String {
    let scenes = viewModel.selectedCount
    let feeds = viewModel.activeTopicLenses.count
    let custom = viewModel.customTopics.count
    if scenes == 0 && feeds == 0 && custom == 0 && viewModel.selectedBlueskyInterests.isEmpty {
      return String(localized: "Pick a topic or scene to start", comment: "Bottom dock prompt before any topics or scenes are picked.")
    }
    if scenes > 0 && feeds > 0 {
      return String(
        localized: "\(feeds) feeds · \(scenes) scenes",
        comment: "Bottom dock summary showing matched topic feeds and picked scenes."
      )
    }
    if feeds > 0 {
      return String(
        localized: "\(feeds) topic feeds",
        comment: "Bottom dock summary when topic feeds are selected."
      )
    }
    if scenes > 0 {
      return String(
        localized: "\(scenes) scenes picked",
        comment: "Bottom dock summary showing count of picked scenes."
      )
    }
    return String(
      localized: "\(max(1, custom + viewModel.selectedBlueskyInterests.count)) topics added",
      comment: "Bottom dock summary showing count of added free-text topics."
    )
  }
}
