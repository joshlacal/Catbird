import Petrel
import PetrelCatbird
import SwiftUI

/// Step 3 of Welcome Onboarding ("Your Tailored Setup"):
/// - Section 1: Pinned Topic & Discovery Feeds (Feeds First! Always offers Catbird `Discover` +
///   matched `topic-*` Topic Lenses & scene feeds toggled ON by default).
/// - Section 2: Curated Voices (Compact, high-signal, capped at `<= 3` per scene / `<= 18` total
///   by default, inline `CompactPostCard` previews, smart `Originals Only` badges, and a 1-tap
///   `"Feeds Only (0 new follows)"` chip).
/// - Optional `"Fine-Tune Taste"` chip opening a `CatbirdSheetChrome` calibration sheet.
/// - Single `.buttonStyle(.catbird(.brand, size: .lg))` launch button.
struct StartingLineupBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  var starterPackBanner: AnyView?
  var onCommitAndLaunch: (() -> Void)?
  let onSkipAll: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @State private var expandedSceneIds: Set<Int> = []
  @State private var inspectedStarterPack: InspectedStarterPackItem?
  @State private var starterPackNavigationPath = NavigationPath()

  private struct InspectedStarterPackItem: Identifiable {
    let id: String
    let uri: ATProtocolURI
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xl) {
        summaryHeroCard

        if let starterPackBanner {
          starterPackBanner
        }

        if let errorMsg = viewModel.errorBannerMessage {
          CatbirdNotice(
            tone: .warning,
            message: Text(errorMsg),
            actionTitle: Text("Retry"),
            action: { Task { await viewModel.solveStartingLineup() } }
          )
        }

        if viewModel.isSolvingBundle {
          VStack(spacing: Space.md) {
            BirdSpinner()
            Text("Preparing your feeds & curated voices…")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.x4l)
        } else {
          pinnableFeedsSection
          curatedVoicesSection
          harmoniousNeighborsSection
          starterPacksReferenceSection
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.sm)
      .padding(.bottom, Space.x6l * 2)
      .frame(maxWidth: 960)
      .frame(maxWidth: .infinity)
    }
    .safeAreaInset(edge: .bottom) {
      commitBottomDock
    }
    .accessibilityIdentifier("intel.beat.lineup")
    .sheet(item: $inspectedStarterPack) { item in
      NavigationStack(path: $starterPackNavigationPath) {
        StarterPackView(uri: item.uri, path: $starterPackNavigationPath)
          .catbirdSheetToolbar(
            cancelTitle: "Done",
            onCancel: { inspectedStarterPack = nil }
          )
      }
      .catbirdSheetChrome(detents: [.medium, .large])
    }
  }

  // MARK: - Top Summary & Mode Chips

  private var summaryHeroCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.sm) {
        Text("Your Tailored Setup")
          .appFont(AppTextRole.title2.weight(.bold))
          .foregroundStyle(theme.text(.primary))

        Spacer(minLength: Space.sm)

        VStack(alignment: .trailing, spacing: Space.xs) {
          if viewModel.activeFollowCount > 0 {
            CatbirdBadge(
              Text("~\(viewModel.activeEstimatedDailyPosts) posts/day", comment: "Estimated daily post volume badge."),
              systemImage: "metronome.fill",
              tone: .accent
            )
          } else {
            CatbirdBadge(
              Text("Feeds Only", comment: "Badge shown when 0 follows are enabled in tailored setup."),
              systemImage: "pin.fill",
              tone: .success
            )
          }

          if viewModel.activeOriginalsOnlyCount > 0 {
            CatbirdBadge(
              Text("\(viewModel.activeOriginalsOnlyCount) Originals Only", comment: "Count badge of Originals-Only accounts."),
              tone: .neutral
            )
          }
        }
      }

      Text(heroSummaryDescription)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityIdentifier("intel.lineup.summaryLine")

      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          if !viewModel.lineupFollows.isEmpty {
            CatbirdChip(
              title: Text("Feeds Only", comment: "1-tap chip to disable auto-follows and launch with pinned feeds only."),
              systemImage: viewModel.isFeedsOnlyMode ? "checkmark.circle.fill" : "pin.circle",
              isSelected: viewModel.isFeedsOnlyMode,
              size: .md,
              action: { viewModel.toggleFeedsOnlyMode() }
            )
            .accessibilityIdentifier("intel.lineup.feedsOnlyChip")
          }

          if !viewModel.currentSelectionsPayload.isEmpty {
            CatbirdChip(
              title: Text("Fine-Tune Taste", comment: "Optional chip to open Taste Duels and feed pace sheet."),
              systemImage: "slider.horizontal.3",
              isSelected: !viewModel.swipeAnswers.isEmpty || viewModel.pace != .value_balanced,
              size: .md,
              action: { Task { await viewModel.openOptionalTasteTuneSheet() } }
            )
            .accessibilityIdentifier("intel.lineup.fineTuneTaste")
          }
        }
      }
      .scrollIndicators(.hidden)
    }
    .padding(Space.lg)
    .catbirdGlass(.regular, in: Radius.xl.shape)
  }

  private var heroSummaryDescription: String {
    let feeds = viewModel.activePinnedFeedCount
    let voices = viewModel.activeFollowCount
    if viewModel.hasPreparedSetup && viewModel.hydratedFeeds.isEmpty && viewModel.lineupFollows.isEmpty {
      return String(
        localized: "No feeds or voices are available for these topics yet.",
        comment: "Tailored setup summary when the selected topics have no published feeds or suggested accounts."
      )
    }
    if feeds > 0 && voices == 0 {
      return String(
        localized: "\(feeds) feeds ready to pin to your home bar with 0 new follows.",
        comment: "Summary when feeds are pinned and 0 voices are enabled."
      )
    }
    if feeds > 0 && voices > 0 {
      return String(
        localized: "\(feeds) feeds to pin · \(viewModel.lineupHeadline). \(viewModel.lineupSummaryLine)",
        comment: "Summary combining pinned feed count and curated voice summary."
      )
    }
    return viewModel.lineupSummaryLine
  }

  // MARK: - Section 1: Pinned Topic & Discovery Feeds (Feeds First!)

  @ViewBuilder
  private var pinnableFeedsSection: some View {
    if !viewModel.hydratedFeeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.md) {
        CatbirdSectionHeader(
          "Topic & Discovery Feeds",
          subtitle: "Choose which feeds to pin to your home bar.",
          style: .prominent
        )

        VStack(spacing: Space.sm) {
          ForEach(viewModel.hydratedFeeds) { feed in
            let isSelected = viewModel.selectedFeedURIs.contains(feed.uri)
            Button {
              viewModel.togglePinnedFeed(feed.uri)
            } label: {
              HStack(alignment: .top, spacing: Space.md) {
                CatbirdAvatar(
                  url: feed.avatarURL,
                  displayName: feed.displayName,
                  handle: feed.creatorHandle,
                  size: AvatarSize.md,
                  shape: .squircle(.md)
                )

                VStack(alignment: .leading, spacing: Space.xs) {
                  Text(feed.displayName)
                    .appFont(AppTextRole.subheadline.weight(.semibold))
                    .foregroundStyle(theme.text(.primary))
                    .fixedSize(horizontal: false, vertical: true)

                  Text("by @\(feed.creatorHandle) · \(feed.communityTitle)", comment: "Feed attribution line — %1$@ is creator handle, %2$@ is community title.")
                    .appFont(AppTextRole.caption2)
                    .foregroundStyle(theme.text(.secondary))
                    .lineLimit(1)

                  if !feed.description.isEmpty {
                    Text(feed.description)
                      .appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.secondary))
                      .multilineTextAlignment(.leading)
                      .lineLimit(2)
                  }
                }

                Spacer(minLength: Space.sm)

                FeedLibraryButtonLabel(
                  membership: isSelected ? .pinned : .absent,
                  size: .compact
                )
              }
              .padding(Space.md)
              .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
              .catbirdCard(isSelected ? .notice(.accent) : .panel, radius: .lg)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("intel.lineup.feed.\(feed.id)")
          }
        }
      }
      .accessibilityIdentifier("intel.lineup.feedsSection")
    }
  }

  // MARK: - Section 2: Curated Voices (Compact, <= 3 per scene default)

  @ViewBuilder
  private var curatedVoicesSection: some View {
    if !viewModel.lineupSceneSections.isEmpty {
      VStack(alignment: .leading, spacing: Space.lg) {
        CatbirdSectionHeader(
          "Curated Voices",
          subtitle: viewModel.isFeedsOnlyMode
            ? "Paused in Feeds-Only mode — tap any voice below if you want to follow them"
            : "Capped to at most 3 top voices per scene so your timeline stays human-scale",
          style: .prominent
        )

        ForEach(viewModel.lineupSceneSections) { section in
          sceneVoiceGroup(section)
        }
      }
      .accessibilityIdentifier("intel.lineup.voicesSection")
    }
  }

  private func sceneVoiceGroup(_ section: SceneOnboardingViewModel.LineupSceneSection) -> some View {
    let isExpanded = expandedSceneIds.contains(section.communityId)
    let visibleItems: [BlueCatbirdOnboardingDefs.RecommendedFollow] = {
      if isExpanded || section.items.count <= SceneOnboardingViewModel.defaultEnabledPerScene {
        return section.items
      }
      var kept: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
      for (idx, item) in section.items.enumerated() {
        let did = item.did.didString()
        if idx < SceneOnboardingViewModel.defaultEnabledPerScene || viewModel.enabledFollowDIDs.contains(did) {
          kept.append(item)
        }
      }
      return kept
    }()
    let hiddenCount = max(0, section.items.count - visibleItems.count)
    let enabledInScene = section.items.filter { viewModel.enabledFollowDIDs.contains($0.did.didString()) }.count

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text(section.title)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(2)

        Spacer()

        CatbirdBadge(
          Text("\(enabledInScene) selected", comment: "Badge count of enabled voices in a scene section."),
          tone: enabledInScene > 0 ? .accent : .neutral
        )
      }
      .accessibilityElement(children: .combine)

      VStack(spacing: Space.sm) {
        ForEach(visibleItems, id: \.did) { rec in
          let didStr = rec.did.didString()
          LineupAccountRowView(
            recommendation: rec,
            profile: viewModel.lineupProfilesByDID[didStr],
            samplePost: viewModel.lineupSamplePostsByDID[didStr],
            isEnabled: viewModel.enabledFollowDIDs.contains(didStr),
            isOriginalsOnly: viewModel.originalsOnlyDIDs.contains(didStr),
            onToggleFollow: { viewModel.toggleFollowAccount(didStr) },
            onToggleOriginalsOnly: { viewModel.toggleOriginalsOnly(for: didStr) },
            onSwap: { Task { await viewModel.excludeAndSwapAccount(didStr) } }
          )
        }
      }

      if hiddenCount > 0 || isExpanded && section.items.count > SceneOnboardingViewModel.defaultEnabledPerScene {
        CatbirdChip(
          title: isExpanded
            ? Text("Show Fewer Voices", comment: "Chip to collapse extra scene voices.")
            : Text("Show \(hiddenCount) More Voices", comment: "Chip to reveal additional optional voices in a scene."),
          systemImage: isExpanded ? "chevron.up" : "plus.circle",
          size: .sm,
          action: {
            if isExpanded {
              expandedSceneIds.remove(section.communityId)
            } else {
              expandedSceneIds.insert(section.communityId)
            }
          }
        )
        .accessibilityIdentifier("intel.lineup.expandScene.\(section.communityId)")
      }
    }
  }

  // MARK: - Harmonious Adjacent Scenes & Inspectable Starter Packs

  @ViewBuilder
  private var harmoniousNeighborsSection: some View {
    if let neighbors = viewModel.solvedBundle?.harmoniousNeighbors, !neighbors.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(
          "Adjacent Communities",
          subtitle: "Add a neighboring scene if you want broader coverage"
        )

        ScrollView(.horizontal) {
          HStack(spacing: Space.sm) {
            ForEach(neighbors, id: \.communityId) { neighbor in
              CatbirdChip(
                title: Text(verbatim: neighbor.title),
                systemImage: "plus.circle.fill",
                size: .md,
                action: { Task { await viewModel.addHarmoniousNeighborAndResolve(neighbor) } }
              )
            }
          }
        }
        .scrollIndicators(.hidden)
      }
    }
  }

  @ViewBuilder
  private var starterPacksReferenceSection: some View {
    if !viewModel.hydratedStarterPacks.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(
          "Inspectable Starter Packs",
          subtitle: "Tap to browse — never bulk-followed automatically"
        )

        ForEach(viewModel.hydratedStarterPacks) { pack in
          Button {
            guard let parsedURI = try? ATProtocolURI(uriString: pack.uri) else { return }
            starterPackNavigationPath = NavigationPath()
            inspectedStarterPack = InspectedStarterPackItem(id: pack.id, uri: parsedURI)
          } label: {
            HStack(spacing: Space.md) {
              Image(systemName: "sparkles.rectangle.stack")
                .appFont(AppTextRole.body.weight(.semibold))
                .foregroundStyle(theme.accentText)

              VStack(alignment: .leading, spacing: Space.hairline) {
                Text(pack.name)
                  .appFont(AppTextRole.subheadline.weight(.semibold))
                  .foregroundStyle(theme.text(.primary))
                Text(
                  "Curated by @\(pack.creatorHandle) · \(pack.joinedAllTimeCount) joined",
                  comment: "Starter pack attribution and join count — %1$@ is creator handle, %2$lld is number of users who joined."
                )
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
              }

              Spacer(minLength: Space.sm)

              CatbirdBadge(Text("Inspect"), systemImage: "chevron.forward", tone: .accent)
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
            .catbirdCard(.panel)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("intel.lineup.starterPack.\(pack.id)")
        }
      }
    }
  }

  // MARK: - Single Brand Launch Button Dock

  private var commitBottomDock: some View {
    let hasSelection = viewModel.activeFollowCount > 0 || viewModel.activePinnedFeedCount > 0

    return VStack(spacing: Space.sm) {
      Button {
        if let onCommitAndLaunch {
          onCommitAndLaunch()
        } else {
          Task { await viewModel.commitStartingLineup() }
        }
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: "sparkles")
          Text(commitButtonTitle)
        }
      }
      .buttonStyle(.catbird(.brand, size: .lg, fullWidth: true, isLoading: viewModel.isCommitting))
      .disabled(!hasSelection && !viewModel.isCommitting)
      .accessibilityIdentifier("intel.lineup.commitButton")

      if let onSkipAll, viewModel.mode == .newAccountOnboarding {
        Button("Skip & Explore Now", action: onSkipAll)
          .buttonStyle(.catbird(.quiet, size: .sm))
          .disabled(viewModel.isCommitting)
          .accessibilityIdentifier("intel.lineup.skipAll")
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdGlass(.regular, in: Radius.xl.shape)
    .padding(.horizontal, Space.md)
    .padding(.bottom, Space.sm)
  }

  private var commitButtonTitle: String {
    if viewModel.isCommitting {
      return String(localized: "Saving Your Setup…", comment: "Progress button title while committing onboarding setup.")
    }
    let feeds = viewModel.activePinnedFeedCount
    let voices = viewModel.activeFollowCount

    if viewModel.mode == .tuneExistingFeed {
      if feeds > 0 && voices > 0 {
        return String(
          localized: "Pin \(feeds) Feeds & Follow \(voices) Voices",
          comment: "Commit button title in feed tuning mode when both feeds and voices are selected."
        )
      }
      if voices == 0 {
        return String(localized: "Save Feeds to Home Bar", comment: "Commit button title when saving feeds only in tuning mode.")
      }
      return String(
        localized: "Follow \(voices) Voices",
        comment: "Commit button title to follow selected voices in tuning mode."
      )
    }

    if feeds > 0 && voices > 0 {
      return String(
        localized: "Pin \(feeds) Feeds, Follow \(voices) Voices & Launch",
        comment: "Primary launch button title showing pinned feed count and followed voice count."
      )
    }
    if voices == 0 {
      return String(localized: "Save Feeds & Launch", comment: "Primary launch button title when launching with feeds only.")
    }
    return String(
      localized: "Follow \(voices) Voices & Launch",
      comment: "Primary launch button title when launching with voices only."
    )
  }
}

// MARK: - Compact Curated Voice Card with Inline Sample Post Preview

private struct LineupAccountRowView: View {
  let recommendation: BlueCatbirdOnboardingDefs.RecommendedFollow
  let profile: HydratedRecommendedProfile?
  let samplePost: HydratedSamplePost?
  let isEnabled: Bool
  let isOriginalsOnly: Bool
  let onToggleFollow: () -> Void
  let onToggleOriginalsOnly: () -> Void
  let onSwap: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var role: CommunityRole {
    CommunityRole(rawRole: recommendation.role)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.md) {
        CatbirdAvatar(
          url: profile?.avatarURL,
          displayName: profile?.displayName,
          handle: profile?.handle,
          size: AvatarSize.lg,
          did: recommendation.did.didString()
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(
            profile?.displayName ?? String(
              localized: "Community Voice",
              comment: "Fallback display name for a lineup creator whose profile is loading."
            )
          )
          .appFont(AppTextRole.subheadline.weight(.bold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

          if let handle = profile?.handle {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

          Text(recommendation.whyPicked)
            .appFont(AppTextRole.caption2.weight(.medium))
            .foregroundStyle(theme.accentText)
            .lineLimit(1)

          if let bio = profile?.bio, !bio.isEmpty, samplePost == nil {
            Text(bio)
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(2)
              .padding(.top, Space.hairline)
          }
        }

        Spacer(minLength: Space.xs)

        CatbirdIconButton(
          systemImage: isEnabled ? "checkmark.circle.fill" : "plus.circle",
          label: isEnabled
            ? Text("Included in lineup", comment: "Accessibility label when account is switched on in starting lineup.")
            : Text("Excluded from lineup", comment: "Accessibility label when account is switched off in starting lineup."),
          size: .md,
          style: isEnabled ? .tonal : .muted,
          action: onToggleFollow
        )
        .accessibilityIdentifier("intel.lineup.toggle.\(recommendation.did.didString())")
      }

      if let samplePost {
        CompactPostCard(
          avatarURL: samplePost.authorAvatarURL,
          displayName: samplePost.authorDisplayName,
          handle: samplePost.authorHandle,
          text: samplePost.text,
          imageURL: samplePost.imageThumbURLs.first,
          did: samplePost.authorDID,
          lineLimit: 3
        )
      }

      HStack(spacing: Space.sm) {
        CatbirdBadge(Text(role.badgeTitle), systemImage: role.symbolName, tone: .neutral)

        if isEnabled && isOriginalsOnly {
          CatbirdBadge(
            Text("Originals Only", comment: "Smart badge showing reposts are muted for this creator."),
            systemImage: "sparkles",
            tone: .accent
          )
        }

        Spacer(minLength: Space.xs)

        if isEnabled {
          CatbirdChip(
            title: isOriginalsOnly
              ? Text("Originals Only", comment: "Delivery mode chip hiding reposts from this creator.")
              : Text("Hide Reposts", comment: "Delivery mode chip action to hide reposts from this creator."),
            systemImage: isOriginalsOnly ? "sparkles" : "arrow.2.squarepath",
            isSelected: isOriginalsOnly,
            size: .sm,
            action: onToggleOriginalsOnly
          )
        }

        CatbirdChip(
          title: Text("Swap"),
          systemImage: "arrow.triangle.2.circlepath",
          size: .sm,
          action: onSwap
        )
        .accessibilityLabel(Text("Swap for another voice", comment: "Accessibility action to swap out recommended creator."))
      }
    }
    .padding(Space.lg)
    .catbirdCard(isEnabled ? .panel : .embed, radius: .lg)
    .overlay {
      if isEnabled {
        Radius.lg.shape.strokeBorder(theme.accentChrome, lineWidth: 1)
      }
    }
  }
}
