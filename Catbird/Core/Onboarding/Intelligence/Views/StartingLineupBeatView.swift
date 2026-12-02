import Petrel
import PetrelCatbird
import SwiftUI

/// Step 3 of Welcome Onboarding ("Feeds & Accounts"):
/// - Section 1: Pinned Feeds (Topic & Community Feeds ON by default).
/// - Section 2: Suggested Accounts (Optional — `0` auto-follows by default; users opt in per
///   account or via an optional per-group `"Select top 3"` chip, with inline `CompactPostCard`
///   post previews).
/// - Single `.buttonStyle(.catbird(.brand, size: .lg))` finish button:
///   `"Pin 3 Feeds & Finish"` when 0 accounts selected;
///   `"Pin 3 Feeds, Follow N Accounts & Finish"` when N selected.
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
            Text("Loading feeds and suggested accounts…")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.x4l)
        } else {
          pinnableFeedsSection
          suggestedAccountsSection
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

  // MARK: - Top Summary Card

  private var summaryHeroCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .top, spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text("Feeds & Accounts")
            .appFont(AppTextRole.title2.weight(.bold))
            .foregroundStyle(theme.text(.primary))

          Text("Grouped automatically from public Bluesky activity. Preview posts before following.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }

        Spacer(minLength: Space.sm)

        VStack(alignment: .trailing, spacing: Space.xs) {
          CatbirdBadge(
            Text(viewModel.lineupHeadline),
            systemImage: viewModel.activeFollowCount > 0 ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
            tone: viewModel.activeFollowCount > 0 ? .accent : .neutral
          )

          if viewModel.activeEstimatedDailyPosts > 0 {
            CatbirdBadge(
              Text("~\(viewModel.activeEstimatedDailyPosts) posts/day", comment: "Estimated daily post volume badge."),
              systemImage: "metronome.fill",
              tone: .neutral
            )
          }
        }
      }

      Text(viewModel.lineupSummaryLine)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityIdentifier("intel.lineup.summaryLine")

      if !viewModel.currentSelectionsPayload.isEmpty || viewModel.activeFollowCount > 0 {
        HStack(spacing: Space.sm) {
          if !viewModel.currentSelectionsPayload.isEmpty {
            CatbirdChip(
              title: Text("Feed Pace & Filters", comment: "Optional chip to open feed pace and repost filter settings."),
              systemImage: "slider.horizontal.3",
              isSelected: !viewModel.swipeAnswers.isEmpty || viewModel.pace != .value_balanced,
              size: .sm,
              action: { Task { await viewModel.openOptionalTasteTuneSheet() } }
            )
            .accessibilityIdentifier("intel.lineup.fineTuneTaste")
          }

          if viewModel.activeFollowCount > 0 {
            CatbirdChip(
              title: Text("Clear Selected Accounts", comment: "Chip to clear all selected accounts and pin feeds only."),
              systemImage: "xmark.circle",
              size: .sm,
              action: { viewModel.setFeedsOnlyMode(true) }
            )
            .accessibilityIdentifier("intel.lineup.feedsOnlyChip")
          }
        }
      }
    }
    .padding(Space.lg)
    .catbirdGlass(.regular, in: Radius.xl.shape)
  }

  // MARK: - Section 1: Pinned Feeds (ON by Default)

  @ViewBuilder
  private var pinnableFeedsSection: some View {
    if !viewModel.hydratedFeeds.isEmpty {
      VStack(alignment: .leading, spacing: Space.md) {
        CatbirdSectionHeader(
          "Pinned Feeds",
          subtitle: "On by default — saved to your home feed bar",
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
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                  Text("by @\(feed.creatorHandle) · \(feed.communityTitle)", comment: "Feed attribution line — %1$@ is creator handle, %2$@ is category or group title.")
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
                  size: .regular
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

  // MARK: - Section 2: Suggested Accounts (Optional — 0 Auto-Follows by Default)

  @ViewBuilder
  private var suggestedAccountsSection: some View {
    if !viewModel.lineupSceneSections.isEmpty {
      VStack(alignment: .leading, spacing: Space.lg) {
        CatbirdSectionHeader(
          "Suggested Accounts (Optional)",
          subtitle: "None are followed automatically — check accounts individually or tap Select top 3",
          style: .prominent
        )

        ForEach(viewModel.lineupSceneSections) { section in
          sceneAccountGroup(section)
        }
      }
      .accessibilityIdentifier("intel.lineup.voicesSection")
    }
  }

  private func sceneAccountGroup(_ section: SceneOnboardingViewModel.LineupSceneSection) -> some View {
    let isExpanded = expandedSceneIds.contains(section.communityId)
    let previewLimit = SceneOnboardingViewModel.quickSelectPerScene
    let visibleItems: [BlueCatbirdOnboardingDefs.RecommendedFollow] = {
      if isExpanded || section.items.count <= previewLimit {
        return section.items
      }
      var kept: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
      for (idx, item) in section.items.enumerated() {
        let did = item.did.didString()
        if idx < previewLimit || viewModel.enabledFollowDIDs.contains(did) {
          kept.append(item)
        }
      }
      return kept
    }()
    let hiddenCount = max(0, section.items.count - visibleItems.count)
    let enabledInScene = section.items.filter { viewModel.enabledFollowDIDs.contains($0.did.didString()) }.count
    let topCount = min(previewLimit, section.items.count)
    let allTopSelected = viewModel.hasSelectedTopAccounts(inScene: section.communityId, limit: previewLimit)

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(section.title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)

          Text("\(enabledInScene) of \(section.items.count) selected", comment: "Count of selected accounts in a group section.")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }

        Spacer(minLength: Space.sm)

        if section.communityId != SceneOnboardingViewModel.individuallySelectedCommunityID {
          CatbirdChip(
            title: allTopSelected
              ? Text("Top \(topCount) selected", comment: "Chip state when top accounts in a group are selected.")
              : Text("Select top \(topCount)", comment: "Chip action to opt into the top 3 accounts in a group."),
            systemImage: allTopSelected ? "checkmark.circle.fill" : "plus.circle",
            isSelected: allTopSelected,
            size: .sm,
            action: {
              viewModel.toggleSelectTopAccounts(inScene: section.communityId, limit: previewLimit)
            }
          )
          .accessibilityIdentifier("intel.lineup.selectTop3.\(section.communityId)")
        }
      }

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

      if hiddenCount > 0 || (isExpanded && section.items.count > previewLimit) {
        CatbirdChip(
          title: isExpanded
            ? Text("Show fewer accounts", comment: "Chip to collapse additional accounts in a group.")
            : Text("Show \(hiddenCount) more accounts", comment: "Chip to reveal additional optional accounts in a group."),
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

  // MARK: - Related Groups & Starter Packs

  @ViewBuilder
  private var harmoniousNeighborsSection: some View {
    if let neighbors = viewModel.solvedBundle?.harmoniousNeighbors, !neighbors.isEmpty {
      VStack(alignment: .leading, spacing: Space.sm) {
        CatbirdSectionHeader(
          "Related Groups",
          subtitle: "Add another group to see its feeds and accounts"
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
          "Starter Packs",
          subtitle: "Tap to inspect — never bulk-followed automatically"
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
                  "By @\(pack.creatorHandle) · \(pack.joinedAllTimeCount) joined",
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

  // MARK: - Single Brand Finish Button Dock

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
        Text(commitButtonTitle)
      }
      .buttonStyle(.catbird(.brand, size: .lg, fullWidth: true, isLoading: viewModel.isCommitting))
      .disabled(!hasSelection || viewModel.isCommitting || viewModel.isSolvingBundle)
      .accessibilityIdentifier("intel.lineup.commitButton")

      if let onSkipAll, viewModel.mode == .newAccountOnboarding {
        Button("Skip for Now", action: onSkipAll)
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
      return String(localized: "Saving…", comment: "Progress button title while saving feeds and optional accounts.")
    }
    let feeds = viewModel.activePinnedFeedCount
    let accounts = viewModel.activeFollowCount
    let feedPhrase = feeds == 1
      ? String(localized: "1 Feed", comment: "Singular count of 1 feed in commit button.")
      : String(localized: "\(feeds) Feeds", comment: "Plural count of feeds in commit button.")
    let accountPhrase = accounts == 1
      ? String(localized: "1 Account", comment: "Singular count of 1 account in commit button.")
      : String(localized: "\(accounts) Accounts", comment: "Plural count of accounts in commit button.")

    if viewModel.mode == .tuneExistingFeed {
      if feeds > 0 && accounts > 0 {
        return String(
          localized: "Pin \(feedPhrase) & Follow \(accountPhrase)",
          comment: "Commit button title in Settings mode when both feeds and accounts are selected."
        )
      }
      if accounts == 0 {
        return feeds > 0
          ? String(localized: "Pin \(feedPhrase)", comment: "Commit button title when pinning feeds only in Settings mode.")
          : String(localized: "Done", comment: "Fallback commit button title when nothing is selected.")
      }
      return String(
        localized: "Follow \(accountPhrase)",
        comment: "Commit button title to follow selected accounts in Settings mode."
      )
    }

    if feeds > 0 && accounts > 0 {
      return String(
        localized: "Pin \(feedPhrase), Follow \(accountPhrase) & Finish",
        comment: "Primary finish button title showing pinned feed count and followed account count."
      )
    }
    if accounts == 0 {
      return feeds > 0
        ? String(localized: "Pin \(feedPhrase) & Finish", comment: "Primary finish button title when pinning feeds with 0 accounts selected.")
        : String(localized: "Finish", comment: "Primary finish button fallback title.")
    }
    return String(
      localized: "Follow \(accountPhrase) & Finish",
      comment: "Primary finish button title when following selected accounts only."
    )
  }
}

// MARK: - Opt-In Account Row with Inline Sample Post Preview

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
              localized: "Suggested Account",
              comment: "Fallback display name for an account whose profile is loading."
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
          systemImage: isEnabled ? "checkmark.circle.fill" : "circle",
          label: isEnabled
            ? Text("Selected to follow", comment: "Accessibility label when account is checked.")
            : Text("Not selected", comment: "Accessibility label when account is unchecked."),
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
        if recommendation.communityId != SceneOnboardingViewModel.individuallySelectedCommunityID {
          CatbirdBadge(Text(role.badgeTitle), systemImage: role.symbolName, tone: .neutral)
        }

        if isEnabled && isOriginalsOnly {
          CatbirdBadge(
            Text("Reposts Muted", comment: "Badge showing reposts are muted for this account."),
            systemImage: "arrow.2.squarepath",
            tone: .accent
          )
        }

        Spacer(minLength: Space.xs)

        if isEnabled {
          CatbirdChip(
            title: isOriginalsOnly
              ? Text("Reposts Muted", comment: "Chip state showing reposts are muted for this account.")
              : Text("Mute Reposts", comment: "Chip action to mute reposts from this account."),
            systemImage: "arrow.2.squarepath",
            isSelected: isOriginalsOnly,
            size: .sm,
            action: onToggleOriginalsOnly
          )
        }

        if recommendation.communityId != SceneOnboardingViewModel.individuallySelectedCommunityID {
          CatbirdChip(
            title: Text("Swap"),
            systemImage: "arrow.triangle.2.circlepath",
            size: .sm,
            action: onSwap
          )
          .accessibilityLabel(Text("Show another account", comment: "Accessibility action to swap out suggested account."))
        }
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
