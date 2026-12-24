import Petrel
import PetrelCatbird
import SwiftUI

/// Step 2 of Welcome Onboarding ("Choose Topics"):
/// Unified free-text topic search + first-party Topic Lenses + public Bluesky activity groups.
struct SceneExplorerBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  var onContinueToSetup: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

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
        topicFeedsStrip
        macroCategoryStrip
        sceneSubfilterStrip

        if !viewModel.warmStartCommunities.isEmpty
          && viewModel.trimmedSearchQuery.isEmpty
          && viewModel.selectedMacroCategory == .all
        {
          relatedGroupsSection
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

  // MARK: - Header

  private var heroHeader: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if viewModel.boostedCount > 0 {
        CatbirdBadge(
          Text("\(viewModel.boostedCount) prioritized 2×", comment: "Badge count of 2x-weighted groups."),
          systemImage: "heart.fill",
          tone: .accent
        )
      }

      Text("Choose Topics")
        .appFont(AppTextRole.title2.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text("Grouped automatically from public Bluesky activity. Preview posts before following.")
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
          localized: "Search or add any topic…",
          comment: "Search and free-text topic prompt in Choose Topics step."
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
      } else if !viewModel.quickSearchSuggestions.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: Space.sm) {
            Text("Suggested:")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.secondary))

            ForEach(viewModel.quickSearchSuggestions, id: \.self) { term in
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
    let matchedFeeds = viewModel.matchedSearchTopicFeeds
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
          matchedFeeds.isEmpty
            ? String(localized: "Save “\(query)” as an interest", comment: "Prompt to save a free-text topic as an interest.")
            : String(localized: "Topic feed matching “\(query)”", comment: "Heading when a typed query matches a Topic Lens feed.")
        )
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(theme.text(.primary))

        Spacer(minLength: Space.xs)

        if viewModel.isSearching {
          ProgressView()
            .controlSize(.small)
            .accessibilityLabel("Searching topics")
        }
      }

      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          ForEach(matchedFeeds) { feed in
            let isFeedSelected = viewModel.selectedTopicFeedURIs.contains(feed.uri)
            CatbirdChip(
              title: Text(verbatim: feed.title),
              systemImage: isFeedSelected ? "checkmark.circle.fill" : "pin.fill",
              isSelected: isFeedSelected,
              size: .md,
              action: {
                viewModel.toggleTopicFeed(feed)
              }
            )
            .accessibilityIdentifier("intel.search.topicFeed.\(feed.slug)")
          }

          CatbirdChip(
            title: isTopicAdded
              ? Text("Saved “\(query)”", comment: "Chip state showing typed topic was saved.")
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

  // MARK: - Topic Lenses Strip

  @ViewBuilder
  private var topicFeedsStrip: some View {
    let feeds = viewModel.suggestedTopicFeeds
    if !feeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(
          "Topic Feeds",
          subtitle: "Pin topic feeds to your home bar — no follows required"
        )

        ScrollView(.horizontal) {
          HStack(spacing: Space.sm) {
            ForEach(feeds) { feed in
              CatbirdChip(
                title: Text(verbatim: feed.title),
                systemImage: feed.symbolName,
                isSelected: viewModel.selectedTopicFeedURIs.contains(feed.uri),
                size: .md,
                action: { viewModel.toggleTopicFeed(feed) }
              )
              .accessibilityIdentifier("intel.topicFeed.\(feed.slug)")
            }
          }
        }
        .scrollIndicators(.hidden)
      }
    }
  }

  // MARK: - Category & Sub-Group Filter Strips

  private var macroCategoryStrip: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader("Public Activity Groups")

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

  // MARK: - Related Groups Strip

  private var relatedGroupsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Related to Accounts You Follow",
        subtitle: "Groups overlapping with accounts you already follow"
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

  // MARK: - Groups Grid

  @ViewBuilder
  private var communitiesGridSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        Text(gridSectionTitle)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
        Spacer()
        if !viewModel.displayedCommunities.isEmpty {
          Text("\(viewModel.displayedCommunities.count) groups", comment: "Count of community cards currently displayed in grid.")
            .appFont(AppTextRole.caption.monospaced())
            .foregroundStyle(theme.text(.secondary))
        }
      }

      if viewModel.isLoadingCatalog {
        VStack(spacing: Space.md) {
          BirdSpinner(mood: .thinking)
          Text("Loading public activity groups…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.x4l)
      } else if viewModel.displayedCommunities.isEmpty {
        CatbirdNotice(
          tone: .info,
          title: Text("No Matching Activity Groups"),
          message: Text("Tap Add above to save this topic and pin matching topic feeds, or try another search term."),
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
      return String(localized: "Matching Groups", comment: "Section header when showing search results.")
    }
    if viewModel.selectedMacroCategory != .all {
      return viewModel.selectedMacroCategory.title
    }
    return String(localized: "Featured Groups", comment: "Default section header for groups in topic picker.")
  }

  // MARK: - Bottom Liquid Glass Dock

  private var selectionBottomDock: some View {
    let hasPickedChips = !viewModel.selectedTopicFeedURIs.isEmpty
      || !viewModel.customTopics.isEmpty
      || !viewModel.selectedBlueskyInterests.isEmpty
      || !viewModel.selectedCommunities.isEmpty

    return VStack(spacing: Space.sm) {
      if hasPickedChips {
        ScrollView(.horizontal) {
          HStack(spacing: Space.sm) {
            ForEach(viewModel.selectedTopicFeeds) { feed in
              CatbirdChip(
                title: Text(verbatim: feed.title),
                systemImage: "pin.fill",
                isSelected: true,
                size: .sm,
                action: { viewModel.toggleTopicFeed(feed) }
              )
            }

            ForEach(viewModel.selectedBlueskyInterests.sorted(), id: \.self) { interest in
              CatbirdChip(
                title: Text(verbatim: BlueskyInterests.displayName(for: interest)),
                systemImage: "xmark",
                isSelected: true,
                size: .sm,
                action: { viewModel.toggleBlueskyInterest(interest) }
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

      TopicSelectionActions(
        headline: dockHeadline, hint: dockSubheadline, canContinue: viewModel.canAdvanceFromExplorer
      ) {
        if let onContinueToSetup {
          onContinueToSetup()
        } else {
          Task { await viewModel.advanceFromExplorerToSetup() }
        }
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .background(theme.surface(.elevated), in: Radius.xl.shape)
    .catbirdGlass(.regular, in: Radius.xl.shape, interactive: true)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }

  private var dockHeadline: String {
    let scenes = viewModel.selectedCount
    let feeds = viewModel.activeTopicFeedURIs.count
    let custom = viewModel.customTopics.count
    if scenes == 0 && feeds == 0 && custom == 0 && viewModel.selectedBlueskyInterests.isEmpty {
      let accounts = viewModel.individuallySelectedAccountCount
      if accounts > 0 {
        return SceneOnboardingViewModel.accountCount(accounts)
      }
      if viewModel.hasInterestChanges {
        return String(localized: "Interests changed", comment: "Bottom dock status after removing saved interests.")
      }
      return String(localized: "Select a topic or group", comment: "Bottom dock prompt before any topics or groups are selected.")
    }
    let feedText = feeds == 1
      ? String(localized: "1 topic feed", comment: "Singular count of 1 topic feed in bottom dock.")
      : String(localized: "\(feeds) topic feeds", comment: "Plural count of topic feeds in bottom dock.")
    let groupText = scenes == 1
      ? String(localized: "1 group", comment: "Singular count of 1 group in bottom dock.")
      : String(localized: "\(scenes) groups", comment: "Plural count of groups in bottom dock.")

    if scenes > 0 && feeds > 0 {
      return "\(feedText) · \(groupText)"
    }
    if feeds > 0 {
      return feedText
    }
    if scenes > 0 {
      return groupText
    }
    let savedCount = max(1, custom + viewModel.selectedBlueskyInterests.count)
    return savedCount == 1
      ? String(localized: "1 topic saved", comment: "Singular count of 1 saved topic.")
      : String(localized: "\(savedCount) topics saved", comment: "Plural count of saved topics.")
  }

  private var dockSubheadline: String {
    if !viewModel.canAdvanceFromExplorer {
      return String(localized: "Tap Peek to read sample posts", comment: "Bottom dock helper hint when nothing is selected.")
    }
    return String(localized: "Next: feeds & optional accounts", comment: "Bottom dock helper hint when ready to advance.")
  }
}

/// Use the available width for the instructions when they don't fit beside Continue.
struct TopicSelectionActions: View {
  let headline: String
  let hint: String
  let canContinue: Bool
  let advance: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.md) {
        instructions.fixedSize()
        Spacer(minLength: .zero)
        continueButton(fullWidth: false).fixedSize()
      }

      VStack(alignment: .leading, spacing: Space.sm) {
        instructions
        continueButton(fullWidth: true)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var instructions: some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text(headline)
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(theme.text(.primary))
      Text(hint)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .multilineTextAlignment(.leading)
  }

  private func continueButton(fullWidth: Bool) -> some View {
    Button(action: advance) {
      HStack(spacing: Space.xs) {
        Text("Continue", comment: "Primary button to continue to Feeds & Accounts step.")
        Image(systemName: "arrow.right")
      }
    }
    .buttonStyle(.catbird(.primary, size: .md, fullWidth: fullWidth))
    .disabled(!canContinue)
    .accessibilityIdentifier("intel.orbit.continue")
  }
}
