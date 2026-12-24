import Petrel
import PetrelCatbird
import SwiftUI

/// Pillar 2 Unified Surface: Merges Taste Duels, Optical Signal Dial, Warm-Start Orbit X-Ray,
/// Live-Morphing Preview (`vDSP` <2ms), and Collapsible Starting Lineup Drawer.
struct UnifiedFocusPreviewBeatView: View {
  @Bindable var viewModel: SceneOnboardingViewModel
  let onCommit: () -> Void
  let onSkipToTimeline: () -> Void

  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdTheme) private var theme

  @State private var focusedClusterIndex: Int = 0
  @State private var areDuelsDismissed: Bool = false
  @State private var isLineupDrawerExpanded: Bool = false

  private var trustGreen: Color { theme.semantic(.success) }

  private var usesSplitLayout: Bool {
    #if os(macOS)
    return true
    #else
    return horizontalSizeClass == .regular
    #endif
  }

  private var deviceNoun: String {
    #if os(macOS)
    return "Mac"
    #elseif os(iOS)
    return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    #else
    return "Device"
    #endif
  }

  var body: some View {
    Group {
      if usesSplitLayout {
        splitCanvasLayout
      } else {
        compactThumbZoneLayout
      }
    }
    .background { keyboardShortcutBindings }
    .accessibilityIdentifier("intel.beat.unifiedFocusPreview")
  }

  // MARK: - iOS Compact Portrait Layout (Top Visual Preview + Bottom 260pt Thumb-Zone Dock)

  private var compactThumbZoneLayout: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          compactHeaderSection

          if viewModel.cohortBranch.isWarmStart && !viewModel.detectedOrbitClusters.isEmpty {
            orbitClustersSection
          } else if !areDuelsDismissed, let duel = viewModel.activeDuelCard {
            compactTasteDuelCard(duel)
          }

          previewStreamSection
          collapsibleLineupDrawer
          if viewModel.mode == .newAccountOnboarding {
            SuggestedStarterPacksSection(interests: viewModel.interestsToPersist)
          }
        }
        .padding(.horizontal, Space.lg)
        .padding(.top, Space.sm)
        .padding(.bottom, Space.lg)
      }

      compactBottomThumbDock
    }
  }

  private var compactHeaderSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text(viewModel.cohortBranch.isWarmStart ? "Your Orbit, Focused" : "Dial In Your Rhythm")
        .appFont(AppTextRole.display)
        .lineLimit(1)
        .minimumScaleFactor(0.75)

      Text(
        viewModel.cohortBranch.isWarmStart
          ? "We mapped the communities you already follow on this \(deviceNoun). See more of what you love, less of what you don’t, and fewer reposts."
          : "Compare a few real posts and set your daily pace—watch your preview timeline refocus live below."
      )
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(theme.text(.secondary))
      .lineLimit(2)

      HStack(spacing: Space.sm) {
        onDeviceTrustPill
        Spacer()
        if viewModel.previewEstimatedDailyPosts > 0 {
          CatbirdBadge(Text("~\(viewModel.previewEstimatedDailyPosts) posts/day").monospacedDigit(), tone: .accent)
        }
      }
    }
  }

  @ViewBuilder
  private var compactBottomThumbDock: some View {
    let dockContent = VStack(spacing: Space.md) {
      opticalSignalDialCard
      primaryCommitButton
    }
    .padding(.horizontal, Space.lg)
    .padding(.top, Space.md)
    .padding(.bottom, Space.lg)

    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer(spacing: Space.md) {
        dockContent
      }
      .catbirdGlass(.regular, in: Rectangle())
    } else {
      dockContent
        .catbirdGlass(.regular, in: Rectangle())
    }
  }

  // MARK: - iPadOS Regular & macOS Split-View Live-Morphing Layout

  private var splitCanvasLayout: some View {
    HStack(spacing: 0) {
      // Left 268pt Inspector
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          VStack(alignment: .leading, spacing: Space.sm) {
            Text(viewModel.cohortBranch.isWarmStart ? "Your Orbit, Focused" : "Dial In Your Rhythm")
              .appFont(AppTextRole.title3.weight(.heavy))
              .fontWidth(.expanded)
            onDeviceTrustPill
          }

          if viewModel.cohortBranch.isWarmStart && !viewModel.detectedOrbitClusters.isEmpty {
            orbitClustersSection
          } else if !areDuelsDismissed, let duel = viewModel.activeDuelCard {
            compactTasteDuelCard(duel)
          }

          opticalSignalDialCard
          zeroExfiltrationGuaranteeBox
          primaryCommitButton
        }
        .padding(Space.lg)
      }
      .frame(width: 276)
      .background(theme.surface(.grouped))

      Divider()

      // Right Flexible Live-Reacting Timeline Canvas
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          HStack {
            Text("Live Timeline Preview")
              .appFont(AppTextRole.headline.weight(.bold))
            Spacer()
            CatbirdBadge(Text(String(format: "Local Re-rank: %.1f ms", viewModel.lastVDSPRerankDurationMs)).monospacedDigit(), tone: .success)
              .accessibilityIdentifier("intel.vdspLatencyBadge")
          }

          previewStreamSection
          collapsibleLineupDrawer
          if viewModel.mode == .newAccountOnboarding {
            SuggestedStarterPacksSection(interests: viewModel.interestsToPersist)
          }

          Text("Shortcuts:  [1/2/3] Keep · Boost · Quiet    [Space] Peek Posts    [⌘↩] Apply Lens    [Esc] Skip")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
            .padding(.top, Space.xs)
        }
        .padding(Space.xl)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  // MARK: - On-Device Trust Pill & 2-Column Privacy Receipt Popover

  private var onDeviceTrustPill: some View {
    Button {
      OnboardingHaptics.selection()
      viewModel.isPresentingPrivacyReceipt = true
    } label: {
      HStack(spacing: Space.sm) {
        Circle()
          .fill(trustGreen)
          .frame(width: 7, height: 7)
        Text("Ranked on this \(deviceNoun) · Inspect ▾")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .catbirdGlass(.clear, in: Capsule())
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("intel.privacyReceiptPill")
    .popover(isPresented: $viewModel.isPresentingPrivacyReceipt, arrowEdge: .top) {
      LensPrivacyReceiptPopover(deviceNoun: deviceNoun) {
        viewModel.isPresentingPrivacyReceipt = false
      }
      .presentationCompactAdaptation(.popover)
    }
  }

  private var zeroExfiltrationGuaranteeBox: some View {
    HStack(alignment: .top, spacing: Space.sm) {
      Circle()
        .fill(trustGreen)
        .frame(width: 7, height: 7)
        .padding(.top, Space.xs)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text("Zero-Exfiltration Guarantee")
          .appFont(AppTextRole.caption.weight(.bold))
        Text("Quiet & Boost rules stay inside local encrypted storage on this \(deviceNoun).")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(
      Radius.md.shape
        .strokeBorder(theme.border(.subtle), lineWidth: 1)
    )
  }

  // MARK: - Warm-Start Orbit Clusters (Keep 1x / Boost 2x / Quiet 0x)

  private var orbitClustersSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("Communities in Your Orbit")
        .appFont(AppTextRole.caption.weight(.bold))
        .foregroundStyle(theme.text(.secondary))

      ForEach(Array(viewModel.detectedOrbitClusters.enumerated()), id: \.element.id) { index, cluster in
        HStack(spacing: Space.md) {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(cluster.title)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(cluster.disposition == .quiet ? theme.text(.secondary) : theme.text(.primary))
              .lineLimit(1)
            Text("\(cluster.followedMemberCount) follows · +\(cluster.discoveryAnchorCount) new voices")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

          Spacer(minLength: Space.xs)

          Menu {
            ForEach([OrbitClusterDisposition.keep, .boost, .quiet], id: \.rawValue) { disp in
              Button {
                focusedClusterIndex = index
                Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
                  viewModel.setOrbitDisposition(disp, for: cluster.id)
                }
              } label: {
                Label(disp.title, systemImage: symbolForDisposition(disp))
              }
            }
          } label: {
            CatbirdBadge(Text(cluster.disposition.title), tone: toneForDisposition(cluster.disposition))
              .frame(minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("intel.orbit.disposition.\(cluster.id)")
        }
        .padding(Space.md)
        .background(
          Radius.md.shape
            .fill(theme.surface(focusedClusterIndex == index ? .elevated : .card))
        )
        .onTapGesture {
          focusedClusterIndex = index
          let next: OrbitClusterDisposition = switch cluster.disposition {
          case .keep: .boost
          case .boost: .quiet
          case .quiet: .keep
          }
          Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
            viewModel.setOrbitDisposition(next, for: cluster.id)
          }
        }
      }
    }
  }

  private func symbolForDisposition(_ disp: OrbitClusterDisposition) -> String {
    switch disp {
    case .keep: "checkmark.circle"
    case .boost: "sparkles"
    case .quiet: "moon.fill"
    }
  }

  private func toneForDisposition(_ disp: OrbitClusterDisposition) -> CatbirdTone {
    switch disp {
    case .keep: .neutral
    case .boost: .accent
    case .quiet: .warning
    }
  }

  // MARK: - Cold-Start 3-Card Contrastive Taste Duels

  private func compactTasteDuelCard(_ duel: BlueCatbirdOnboardingDefs.CalibrationSwipeCard) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack {
        Text("Quick Comparison \(viewModel.activeDuelIndex + 1) of \(min(viewModel.calibrationCards.count, SceneOnboardingViewModel.maxTasteDuels))")
          .appFont(AppTextRole.caption.weight(.bold))
          .foregroundStyle(theme.accentText)
        Spacer()
        Button("Skip Comparisons") {
          OnboardingHaptics.selection()
          Motion.withAnimation(MotionIntent.exit, reduceMotion: reduceMotion) {
            areDuelsDismissed = true
          }
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityIdentifier("intel.duels.skip")
      }

      Text(duel.prompt)
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .lineLimit(2)

      HStack(spacing: Space.sm) {
        duelOptionButton(
          option: duel.optionA,
          choice: .value_a,
          badge: "A"
        )
        duelOptionButton(
          option: duel.optionB,
          choice: .value_b,
          badge: "B"
        )
      }

      HStack(spacing: Space.sm) {
        Button {
          Task { await viewModel.answerCurrentDuel(.value_both) }
        } label: {
          Text("Both")
        }
        .buttonStyle(.catbird(.muted, size: .sm, fullWidth: true))

        Button {
          Task { await viewModel.answerCurrentDuel(.value_neither) }
        } label: {
          Text("Neither")
        }
        .buttonStyle(.catbird(.muted, size: .sm, fullWidth: true))
      }
    }
    .padding(Space.md)
    .catbirdGlass(.regular, in: Radius.lg.shape)
  }

  private func duelOptionButton(
    option: BlueCatbirdOnboardingDefs.CalibrationOption,
    choice: BlueCatbirdOnboardingDefs.CalibrationSwipeAnswerChoice,
    badge: String
  ) -> some View {
    let sampleText = option.samplePostUris.first.flatMap { viewModel.duelPostsByURI[$0.uriString()]?.text }
    return Button {
      Task { await viewModel.answerCurrentDuel(choice) }
    } label: {
      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          CatbirdBadge(Text(badge), tone: .accent)
          Text(option.title)
            .appFont(AppTextRole.caption.weight(.bold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
        }
        Text(sampleText ?? option.subtitle)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(3)
          .multilineTextAlignment(.leading)
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
      .background(theme.surface(.card), in: Radius.md.shape)
    }
    .buttonStyle(.plain)
  }

  // MARK: - Optical Signal Dial (Pace + Temperature + Repost Tamer)

  private var opticalSignalDialCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      // 1. Daily Pace 3-detent control
      HStack {
        Text("Daily Pace")
          .appFont(AppTextRole.caption.weight(.bold))
        Spacer()
        Text(paceSubtitle)
          .appFont(AppTextRole.caption2.weight(.semibold).monospacedDigits())
          .foregroundStyle(theme.accentText)
      }

      HStack(spacing: Space.sm) {
        paceSegmentButton(title: "Calm", value: .value_calm)
        paceSegmentButton(title: "Balanced", value: .value_balanced)
        paceSegmentButton(title: "Lively", value: .value_lively)
      }

      // 2. How many arguments to show
      HStack {
        Text("Arguments")
          .appFont(AppTextRole.caption.weight(.bold))
        Spacer()
        Text(viewModel.selectedTemperature.subtitle)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }

      HStack(spacing: Space.sm) {
        ForEach(DiscourseTemperature.allCases) { temp in
          Button {
            Motion.withAnimation(MotionIntent.instant, reduceMotion: reduceMotion) {
              viewModel.updateTemperature(temp)
            }
          } label: {
            Text(temp.shortLabel)
          }
          .buttonStyle(.catbird(viewModel.selectedTemperature == temp ? .primary : .muted, size: .sm, fullWidth: true))
          .accessibilityIdentifier("intel.temperature.\(temp.rawValue)")
        }
      }

      // 3. Fewer reposts from accounts that repost a lot
      Toggle(
        isOn: Binding(
          get: { viewModel.originalsOnlyForHeavyReposters },
          set: { enabled in
            Task { await viewModel.setSmartRepostTamer(enabled) }
          }
        )
      ) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(repostTamerHeadline)
            .appFont(AppTextRole.caption.weight(.bold))
          Text("Show their own posts, not their reposts")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
        }
      }
      .toggleStyle(.switch)
      .controlSize(.small)
      .accessibilityIdentifier("intel.dial.repostTamer")
    }
    .padding(Space.md)
    .catbirdGlass(.regular, in: Radius.lg.shape)
  }

  private var paceSubtitle: String {
    switch viewModel.pace {
    case .value_calm: "~18 voices"
    case .value_balanced, .unknown: "~25 voices"
    case .value_lively: "~34 voices"
    }
  }

  private var repostTamerHeadline: String {
    let count = viewModel.heavyReposterDIDs.count
    if viewModel.cohortBranch.isWarmStart && count > 0 {
      return String(
        localized: "Fewer Reposts from \(count) Accounts",
        comment: "Onboarding toggle title — variable is the number of accounts that repost a lot."
      )
    }
    return String(localized: "Fewer Reposts", comment: "Onboarding toggle title for hiding reposts from accounts that repost a lot.")
  }

  private func paceSegmentButton(
    title: String,
    value: BlueCatbirdOnboardingDefs.BundleControlsPace
  ) -> some View {
    let selected = viewModel.pace == value
    return Button {
      Task { await viewModel.updatePace(value) }
    } label: {
      Text(title)
    }
    .buttonStyle(.catbird(selected ? .primary : .muted, size: .sm, fullWidth: true))
  }

  // MARK: - Live-Morphing Post Preview Stream

  @ViewBuilder
  private var previewStreamSection: some View {
    if viewModel.isLoadingPreview && viewModel.previewPosts.isEmpty {
      HStack(spacing: Space.md) {
        ProgressView()
          .controlSize(.small)
        Text("Focusing sample posts across your scenes…")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.xxl)
    } else if viewModel.previewPosts.isEmpty {
      VStack(spacing: Space.sm) {
        Image(systemName: "camera.aperture")
          .appFont(AppTextRole.title2)
          .foregroundStyle(theme.accentText)
        Text("Lens Focused & Ready")
          .appFont(AppTextRole.subheadline.weight(.semibold))
        Text("Your pace and repost rules will apply immediately on your home timeline.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(Space.lg)
      .background(theme.surface(.card), in: Radius.lg.shape)
    } else if usesSplitLayout {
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
            isPinned: viewModel.isAuthorPinned(post.authorDID),
            onTogglePin: {
              OnboardingHaptics.lightImpact()
              viewModel.togglePinAuthor(did: post.authorDID)
              viewModel.rerankPreviewPostsLocally()
            }
          )
        }
      }
      .catbirdAnimation(MotionIntent.enter, value: viewModel.previewPosts.map(\.id))
    } else {
      LazyVStack(spacing: Space.md) {
        ForEach(viewModel.previewPosts) { post in
          HydratedPostCardView(
            post: post,
            isPinned: viewModel.isAuthorPinned(post.authorDID),
            onTogglePin: {
              OnboardingHaptics.lightImpact()
              viewModel.togglePinAuthor(did: post.authorDID)
              viewModel.rerankPreviewPostsLocally()
            }
          )
        }
      }
      .catbirdAnimation(MotionIntent.enter, value: viewModel.previewPosts.map(\.id))
    }
  }

  // MARK: - Collapsible Starting Lineup Drawer

  @ViewBuilder
  private var collapsibleLineupDrawer: some View {
    if !viewModel.cohortBranch.isWarmStart {
      VStack(alignment: .leading, spacing: Space.md) {
        Button {
          OnboardingHaptics.selection()
          Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
            isLineupDrawerExpanded.toggle()
          }
          if isLineupDrawerExpanded && viewModel.solvedBundle == nil && !viewModel.isSolvingBundle {
            Task { await viewModel.solveStartingLineup() }
          }
        } label: {
          HStack {
            Label(
              "Inspect All \(max(viewModel.activeFollowCount, viewModel.targetBundleSize)) Voices",
              systemImage: "person.3.sequence.fill"
            )
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            Spacer()
            Image(systemName: isLineupDrawerExpanded ? "chevron.up" : "chevron.down")
              .appFont(AppTextRole.caption.weight(.bold))
              .foregroundStyle(theme.text(.secondary))
          }
          .padding(Space.md)
          .frame(minHeight: ControlHeight.minHitTarget)
          .background(theme.surface(.card), in: Radius.md.shape)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("intel.lineupDrawer.toggle")

        if isLineupDrawerExpanded {
          VStack(alignment: .leading, spacing: Space.md) {
            Text("Originals-Only & Quiet rules filter inside Catbird; standard follows remain visible on other Bluesky apps.")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(theme.text(.secondary))

            ForEach(viewModel.lineupRoleSections) { section in
              VStack(alignment: .leading, spacing: Space.sm) {
                Label(section.role.displayTitle, systemImage: section.role.symbolName)
                  .appFont(AppTextRole.caption.weight(.bold))
                  .foregroundStyle(theme.accentText)

                ForEach(section.items, id: \.did) { rec in
                  let didStr = rec.did.didString()
                  let profile = viewModel.lineupProfilesByDID[didStr]
                  HStack(spacing: Space.md) {
                    AsyncProfileImage(
                      url: profile?.avatarURL,
                      displayName: profile?.displayName,
                      handle: profile?.handle,
                      size: 32,
                      did: didStr
                    )
                    VStack(alignment: .leading, spacing: Space.hairline) {
                      Text(profile?.displayName ?? "@\(profile?.handle ?? "voice")")
                        .appFont(AppTextRole.caption.weight(.semibold))
                        .foregroundStyle(theme.text(.primary))
                        .lineLimit(1)
                      Text(rec.whyPicked)
                        .appFont(AppTextRole.caption2)
                        .foregroundStyle(theme.text(.secondary))
                        .lineLimit(1)
                    }
                    Spacer()
                    CatbirdChip(
                      title: Text(viewModel.originalsOnlyDIDs.contains(didStr) ? "Originals Only" : "All Posts"),
                      isSelected: viewModel.originalsOnlyDIDs.contains(didStr),
                      size: .sm,
                      haptic: false
                    ) {
                      OnboardingHaptics.selection()
                      viewModel.toggleOriginalsOnly(for: didStr)
                    }

                    Toggle(
                      "",
                      isOn: Binding(
                        get: { viewModel.enabledFollowDIDs.contains(didStr) },
                        set: { _ in
                          OnboardingHaptics.selection()
                          viewModel.toggleFollowAccount(didStr)
                        }
                      )
                    )
                    .labelsHidden()
                    .controlSize(.mini)
                  }
                  .padding(.vertical, Space.xs)
                }
              }
            }
          }
          .padding(Space.md)
          .background(theme.surface(.grouped), in: Radius.md.shape)
        }
      }
    }
  }

  // MARK: - Primary CTA & Keyboard Shortcuts

  private var primaryCommitButton: some View {
    let count = max(viewModel.activeFollowCount, viewModel.targetBundleSize)
    let title: String = {
      if viewModel.cohortBranch.isWarmStart {
        return usesSplitLayout ? "Apply Lens (⌘↩)" : "Apply Lens & Open Timeline"
      }
      return usesSplitLayout ? "Open Timeline (\(count) Voices · ⌘↩)" : "Open My Timeline (\(count) Voices)"
    }()

    return Button(action: onCommit) {
      HStack(spacing: Space.sm) {
        Text(title)
        Image(systemName: "arrow.up.right.circle.fill")
      }
    }
    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    .accessibilityIdentifier("intel.unified.commitCTA")
  }

  @ViewBuilder
  private var keyboardShortcutBindings: some View {
    Group {
      Button("Keep") { applyDispositionShortcut(.keep) }
        .keyboardShortcut("1", modifiers: [])
      Button("Boost") { applyDispositionShortcut(.boost) }
        .keyboardShortcut("2", modifiers: [])
      Button("Quiet") { applyDispositionShortcut(.quiet) }
        .keyboardShortcut("3", modifiers: [])
      Button("Peek") { triggerFocusedScenePeek() }
        .keyboardShortcut(.space, modifiers: [])
      Button("Apply Lens") { onCommit() }
        .keyboardShortcut(.return, modifiers: .command)
      Button("Skip") { onSkipToTimeline() }
        .keyboardShortcut(.escape, modifiers: [])
    }
    .frame(width: 0, height: 0)
    .opacity(0)
    .allowsHitTesting(false)
  }

  private func applyDispositionShortcut(_ disposition: OrbitClusterDisposition) {
    guard viewModel.detectedOrbitClusters.indices.contains(focusedClusterIndex) else { return }
    let targetID = viewModel.detectedOrbitClusters[focusedClusterIndex].id
    viewModel.setOrbitDisposition(disposition, for: targetID)
  }

  private func triggerFocusedScenePeek() {
    if viewModel.detectedOrbitClusters.indices.contains(focusedClusterIndex),
       let cid = viewModel.detectedOrbitClusters[focusedClusterIndex].communityId,
       let comm = viewModel.knownCommunitiesById[cid] {
      Task { await viewModel.openPeek(for: comm) }
    } else if let first = viewModel.selectedCommunities.first ?? viewModel.displayedCommunities.first {
      Task { await viewModel.openPeek(for: first) }
    }
  }
}

// MARK: - 2-Column On-Device vs Public Index Receipt Popover

struct LensPrivacyReceiptPopover: View {
  let deviceNoun: String
  let onClose: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var trustGreen: Color { theme.semantic(.success) }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      HStack {
        Label("How Your On-Device Lens Works", systemImage: "checkmark.shield.fill")
          .appFont(AppTextRole.subheadline.weight(.bold))
          .foregroundStyle(trustGreen)
        Spacer()
        Button("Done", action: onClose)
          .buttonStyle(.catbird(.quiet, size: .sm))
      }

      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: Space.lg) {
          localColumn
          Divider()
          publicIndexColumn
        }
        VStack(alignment: .leading, spacing: Space.md) {
          localColumn
          Divider()
          publicIndexColumn
        }
      }
    }
    .padding(Space.lg)
    .frame(idealWidth: 500, maxWidth: 540)
    .accessibilityIdentifier("intel.privacyReceiptPopover")
  }

  private var localColumn: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("Stays Strictly On This \(deviceNoun)")
        .appFont(AppTextRole.caption.weight(.bold))
        .foregroundStyle(theme.text(.primary))
      bullet("Scenes you Quiet (0×) or Boost (2×) after setup (`SmartFilterRuleStore`).")
      bullet("All similarity math, 7d/30d/90d taste drift, and timeline ranking (`Accelerate.vDSP`).")
      bullet("Your mutes, blocks, hidden posts, and reading history inside encrypted local storage.")
      bullet("Thread summaries via Apple on-device language models—private state is blocked from third-party clouds.")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var publicIndexColumn: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("Fetched From Public Index")
        .appFont(AppTextRole.caption.weight(.bold))
        .foregroundStyle(theme.text(.primary))
      bullet("Public community maps across 104 scenes—account identifiers & compact math only, never scraped bios.")
      bullet("Public signals about spam and posts written to provoke.")
      bullet("Decoy-padded lookups (`k ≥ 10` decoys) whenever your \(deviceNoun) fetches account vectors.")
      bullet("Zero silent actions: Catbird never follows, unfollows, or mutes anyone without your tap.")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func bullet(_ text: String) -> some View {
    HStack(alignment: .top, spacing: Space.sm) {
      Text("•")
        .appFont(AppTextRole.caption2.weight(.bold))
        .foregroundStyle(theme.text(.secondary))
      Text(text)
        .appFont(AppTextRole.caption2)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
