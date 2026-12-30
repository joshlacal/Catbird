import Foundation
import OSLog
import Petrel
import SwiftUI

/// Logged-out landing screen for starter pack links, populating details anonymously and bridging to sign-up
public struct StarterPackLandingView: View {
  let flowID: UUID
  let starterPackURI: ATProtocolURI
  var onDismiss: (() -> Void)?

  @Environment(\.dismiss) private var dismiss
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  @State private var starterPack: AppBskyGraphDefs.StarterPackView?
  @State private var sampledMembers: [AppBskyGraphDefs.ListItemView] = []
  @State private var totalMemberCount: Int = 0
  @State private var excludedMemberDIDs: Set<String> = []
  @State private var excludedFeedURIs: Set<String> = []
  @State private var expandedMemberDIDs: Set<String> = []
  @State private var expandedFeedURIs: Set<String> = []
  @State private var isLoading: Bool = true
  @State private var errorMessage: String?
  @State private var activeSheet: LandingSheet?
  @State private var pendingAuthAfterAgreement: PendingAuthSheet?
  @AppStorage(CommunityStandards.acceptedAgreementVersionKey) private var acceptedAgreementVersion = 0
  private let logger = Logger(subsystem: "blue.catbird", category: "StarterPackLandingView")

  private var reduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var selectedMemberCount: Int {
    max(0, totalMemberCount - excludedMemberDIDs.count)
  }

  private var areAllSampledMembersSelected: Bool {
    !sampledMembers.isEmpty
      && sampledMembers.allSatisfy { !excludedMemberDIDs.contains($0.subject.did.didString()) }
  }

  private enum PendingAuthSheet: Hashable {
    case signup
    case login

    var authMode: LoginView.AuthMode {
      switch self {
      case .signup: return .signup
      case .login: return .login
      }
    }
  }

  private enum LandingSheet: Identifiable {
    case communityStandards(next: PendingAuthSheet)
    case login(PendingAuthSheet)

    var id: String {
      switch self {
      case .communityStandards(let next): return "communityStandards-\(next)"
      case .login(let target): return "login-\(target)"
      }
    }
  }

  public init(flowID: UUID = UUID(), starterPackURI: ATProtocolURI, onDismiss: (() -> Void)? = nil) {
    self.flowID = flowID
    self.starterPackURI = starterPackURI
    self.onDismiss = onDismiss
  }

  public init?(flowID: UUID = UUID(), uriString: String, onDismiss: (() -> Void)? = nil) {
    guard let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
    self.flowID = flowID
    self.starterPackURI = uri
    self.onDismiss = onDismiss
  }

  public var body: some View {
    NavigationStack {
      ZStack {
        theme.surface(.canvas)
          .ignoresSafeArea()

        if isLoading {
          ProgressView("Loading starter pack…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        } else if let error = errorMessage {
          unavailableView(message: error)
        } else if let pack = starterPack {
          contentView(pack)
        }
      }
      .navigationTitle("Starter Pack")
      .modifier(StarterPackLandingInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") {
            handleDismiss()
          }
        }
      }
      .sheet(
        item: $activeSheet,
        onDismiss: {
          if let next = pendingAuthAfterAgreement {
            pendingAuthAfterAgreement = nil
            activeSheet = .login(next)
          }
        },
        content: { sheet in
          switch sheet {
          case .communityStandards(let next):
            CommunityStandardsAgreementView(
              onAgree: {
                CommunityStandards.recordAcceptanceBeforeSignIn()
                pendingAuthAfterAgreement = next
                activeSheet = nil
              },
              onCancel: {
                pendingAuthAfterAgreement = nil
                activeSheet = nil
              }
            )
          case .login(let target):
            LoginView(initialAuthMode: target.authMode, isPresentedModally: true)
              .environment(appStateManager)
          }
        }
      )
      .onChange(of: appStateManager.lifecycle) { _, newLifecycle in
        if newLifecycle.isAuthenticated {
          handleDismiss()
        }
      }
      .task {
        StarterPackOnboardingManager.shared.setActiveFlowID(flowID)
        await fetchStarterPack()
      }
    }
    .modifier(StarterPackLandingSheetSizingModifier())
  }

  // MARK: - Main Content View

  private func contentView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        editorialHeader(pack)
        summaryStrip(pack)

        if !sampledMembers.isEmpty {
          accountsSection
        }

        if let feeds = pack.feeds, !feeds.isEmpty {
          feedsSection(feeds)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.xxl)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      bottomActionStack(pack)
    }
  }

  // MARK: - Editorial Header

  private func editorialHeader(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self)
    let packName = starterpack?.name
    let packDesc = starterpack?.description

    return VStack(alignment: .leading, spacing: Space.md) {
      creatorAttributionRow(pack.creator)

      Group {
        if let packName, !packName.isEmpty {
          Text(packName)
        } else {
          Text("Starter Pack", comment: "Fallback title when a starter pack has no custom name.")
        }
      }
      .appFont(AppTextRole.title1, weight: .bold)
      .foregroundStyle(theme.text(.primary))
      .multilineTextAlignment(.leading)

      if let description = packDesc, !description.isEmpty {
        Text(description)
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.leading)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func creatorAttributionRow(_ creator: AppBskyActorDefs.ProfileViewBasic) -> some View {
    HStack(spacing: Space.sm) {
      CatbirdAvatar(
        url: creator.avatar.flatMap { URL(string: $0.uriString()) },
        displayName: creator.displayName,
        handle: creator.handle.description,
        size: AvatarSize.xs,
        shape: .circle,
        did: creator.did.didString()
      )

      if let displayName = creator.displayName, !displayName.isEmpty {
        Text(
          "Curated by \(displayName)",
          comment: "Attribution showing who created the starter pack."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)
      } else {
        Text(
          "Curated by @\(creator.handle.description)",
          comment: "Attribution showing starter pack creator handle."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)
      }
    }
  }

  // MARK: - Hairline Summary Strip

  private func summaryStrip(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    let feedCount = pack.feeds?.count ?? 0
    let joinedCount = pack.joinedAllTimeCount

    return VStack(spacing: 0) {
      CatbirdHairline()

      HStack(spacing: 0) {
        summaryStatCell(
          value: totalMemberCount.formatted(.number),
          label: totalMemberCount == 1
            ? String(localized: "Person", comment: "Singular stat label next to the member count in a starter pack.")
            : String(localized: "People", comment: "Stat label next to the member count in a starter pack.")
        )

        if feedCount > 0 {
          CatbirdHairline(axis: .vertical)
            .frame(height: Space.xl)
          summaryStatCell(
            value: feedCount.formatted(.number),
            label: feedCount == 1
              ? String(
                localized: "Feed",
                comment: "Singular stat label next to the custom feed count in a starter pack."
              )
              : String(localized: "Feeds", comment: "Stat label next to the custom feed count in a starter pack.")
          )
        }

        if let joinedCount {
          CatbirdHairline(axis: .vertical)
            .frame(height: Space.xl)
          summaryStatCell(
            value: joinedCount.formatted(.number.notation(.compactName)),
            label: String(
              localized: "Joined",
              comment: "Stat label next to the count of users who joined via this starter pack."
            )
          )
        }
      }
      .padding(.vertical, Space.md)

      CatbirdHairline()
    }
  }

  private func summaryStatCell(value: String, label: String) -> some View {
    Text(verbatim: "\(value) \(label)")
      .appFont(AppTextRole.subheadline, weight: .semibold, monospacedDigits: true)
      .monospacedDigit()
      .foregroundStyle(theme.text(.primary))
      .lineLimit(1)
      .minimumScaleFactor(0.8)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, Space.xs)
  }

  // MARK: - Included Accounts Section

  private var accountsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Included Accounts",
        actionTitle: areAllSampledMembersSelected ? "Clear" : "Select All",
        action: toggleAllSampledMembers
      )

      LazyVStack(spacing: 0) {
        ForEach(Array(sampledMembers.enumerated()), id: \.element.uri) { index, item in
          memberRow(item.subject)
          if index < sampledMembers.count - 1 {
            CatbirdHairline()
          }
        }
      }
      .catbirdCard(.embed)
      .catbirdElevation(.raised)
    }
  }

  private func memberRow(_ member: AppBskyActorDefs.ProfileView) -> some View {
    let did = member.did.didString()
    let isSelected = !excludedMemberDIDs.contains(did)
    let bio = member.description?.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasBio = bio.map { !$0.isEmpty } ?? false
    let isExpanded = expandedMemberDIDs.contains(did)
    let displayName = (member.displayName?.isEmpty == false) ? member.displayName! : member.handle.description

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        Button {
          if hasBio {
            toggleMemberExpanded(did)
          } else {
            toggleMemberSelection(did)
          }
        } label: {
          memberRowLabel(member, displayName: displayName, did: did)
        }
        .buttonStyle(.plain)
        .accessibilityHint(
          hasBio
            ? String(localized: "Double-tap to preview bio", comment: "Hint for expanding an account bio.")
            : String(localized: "Double-tap to toggle selection", comment: "Hint for toggling an account.")
        )

        selectionToggleButton(isSelected: isSelected, accessibilityLabel: displayName) {
          toggleMemberSelection(did)
        }
      }

      if isExpanded, let bio, !bio.isEmpty {
        Text(bio)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.leading)
          .padding(.leading, AvatarSize.md + Space.md)
          .padding(.trailing, Space.md)
          .padding(.bottom, Space.xs)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  private func memberRowLabel(
    _ member: AppBskyActorDefs.ProfileView,
    displayName: String,
    did: String
  ) -> some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: member.avatar.flatMap { URL(string: $0.uriString()) },
        displayName: member.displayName,
        handle: member.handle.description,
        size: AvatarSize.md,
        shape: .circle,
        did: did
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(displayName)
          .appFont(AppTextRole.subheadline, weight: .semibold)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Text(verbatim: "@\(member.handle.description)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }

      Spacer(minLength: Space.xs)
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
  }

  // MARK: - Included Feeds Section

  private func feedsSection(_ feeds: [AppBskyFeedDefs.GeneratorView]) -> some View {
    let allFeedsSelected = feeds.allSatisfy { !excludedFeedURIs.contains($0.uri.uriString()) }

    return VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Included Feeds",
        actionTitle: allFeedsSelected ? "Clear" : "Select All",
        action: { toggleAllFeeds(feeds) }
      )

      VStack(spacing: 0) {
        ForEach(Array(feeds.enumerated()), id: \.element.uri) { index, feed in
          feedRow(feed)
          if index < feeds.count - 1 {
            CatbirdHairline()
          }
        }
      }
      .catbirdCard(.embed)
      .catbirdElevation(.raised)
    }
  }

  private func feedRow(_ feed: AppBskyFeedDefs.GeneratorView) -> some View {
    let uri = feed.uri.uriString()
    let isSelected = !excludedFeedURIs.contains(uri)
    let feedDescription = feed.description?.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasDescription = feedDescription.map { !$0.isEmpty } ?? false
    let isExpanded = expandedFeedURIs.contains(uri)

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        Button {
          if hasDescription {
            toggleFeedExpanded(uri)
          } else {
            toggleFeedSelection(uri)
          }
        } label: {
          feedRowLabel(feed)
        }
        .buttonStyle(.plain)
        .accessibilityHint(
          hasDescription
            ? String(
              localized: "Double-tap to preview feed description",
              comment: "Hint for expanding a feed description."
            )
            : String(localized: "Double-tap to toggle selection", comment: "Hint for toggling a feed.")
        )

        selectionToggleButton(isSelected: isSelected, accessibilityLabel: feed.displayName) {
          toggleFeedSelection(uri)
        }
      }

      if isExpanded, let feedDescription, !feedDescription.isEmpty {
        Text(feedDescription)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.leading)
          .padding(.leading, AvatarSize.md + Space.md)
          .padding(.trailing, Space.md)
          .padding(.bottom, Space.xs)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  private func feedRowLabel(_ feed: AppBskyFeedDefs.GeneratorView) -> some View {
    HStack(spacing: Space.md) {
      if let avatarURL = feed.avatar.flatMap({ URL(string: $0.uriString()) }) {
        CatbirdAvatar(
          url: avatarURL,
          displayName: feed.displayName,
          size: AvatarSize.md,
          shape: .squircle(.sm)
        )
      } else {
        CatbirdSymbolTile(glyph: .symbol("number"), radius: .sm)
          .frame(width: AvatarSize.md, height: AvatarSize.md)
      }

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(feed.displayName)
          .appFont(AppTextRole.subheadline, weight: .semibold)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        Text(
          "by @\(feed.creator.handle.description)",
          comment: "Feed creator attribution in starter pack preview."
        )
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)
      }

      Spacer(minLength: Space.xs)
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
  }

  // MARK: - Selection Toggle Control

  private func selectionToggleButton(
    isSelected: Bool,
    accessibilityLabel: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        .catbirdSymbol(.toolbar, weight: .medium)
        .foregroundStyle(isSelected ? theme.accentChrome : theme.border(.prominent))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(
      isSelected
        ? String(localized: "Selected", comment: "Accessibility state for a selected starter pack item.")
        : String(localized: "Not selected", comment: "Accessibility state for an unselected starter pack item.")
    )
    .accessibilityAddTraits(.isToggle)
  }

  // MARK: - Bottom Action Stack

  private func bottomActionStack(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    VStack(spacing: 0) {
      CatbirdHairline()

      VStack(spacing: Space.sm) {
        Button(action: joinStarterPackAction) {
          Text(primaryJoinButtonTitle(for: pack))
            .monospacedDigit()
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

        Button(action: signinWithPackAction) {
          Text("Already have an account? Sign in")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

        Button(action: signupWithoutPackAction) {
          Text("Create an account without this starter pack")
        }
        .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true))
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.lg)
    }
    .background(theme.surface(.canvas))
  }

  private func selectedFeeds(in pack: AppBskyGraphDefs.StarterPackView) -> [AppBskyFeedDefs.GeneratorView] {
    (pack.feeds ?? []).filter { !excludedFeedURIs.contains($0.uri.uriString()) }
  }

  private func primaryJoinButtonTitle(for pack: AppBskyGraphDefs.StarterPackView) -> String {
    Self.primaryJoinButtonTitle(
      peopleCount: selectedMemberCount,
      feedCount: selectedFeeds(in: pack).count
    )
  }

  static func primaryJoinButtonTitle(peopleCount: Int, feedCount: Int) -> String {
    if peopleCount > 0 && feedCount > 0 {
      let peopleText = localizedButtonPeopleCount(peopleCount)
      let feedsText = localizedButtonFeedCount(feedCount)
      return String(
        localized: "Join with \(peopleText) & \(feedsText)",
        comment: "Primary button title showing selected people and feed counts in a starter pack."
      )
    } else if peopleCount > 0 {
      let peopleText = localizedButtonPeopleCount(peopleCount)
      return String(
        localized: "Join with \(peopleText)",
        comment: "Primary button title showing selected people count in a starter pack."
      )
    } else if feedCount > 0 {
      let feedsText = localizedButtonFeedCount(feedCount)
      return String(
        localized: "Join with \(feedsText)",
        comment: "Primary button title showing selected feed count in a starter pack."
      )
    }
    return String(
      localized: "Join This Starter Pack",
      comment: "Fallback primary button title for joining a starter pack."
    )
  }

  private static func localizedButtonPeopleCount(_ count: Int) -> String {
    if count == 1 {
      return String(
        localized: "1 Person",
        comment: "Singular people count label in the starter pack join button."
      )
    }
    return String(
      localized: "\(count) People",
      comment: "Plural people count label in the starter pack join button."
    )
  }

  private static func localizedButtonFeedCount(_ count: Int) -> String {
    if count == 1 {
      return String(
        localized: "1 Feed",
        comment: "Singular feed count label in the starter pack join button."
      )
    }
    return String(
      localized: "\(count) Feeds",
      comment: "Plural feed count label in the starter pack join button."
    )
  }

  // MARK: - Curation State Mutations

  private func toggleMemberSelection(_ did: String) {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if excludedMemberDIDs.contains(did) {
        excludedMemberDIDs.remove(did)
      } else {
        excludedMemberDIDs.insert(did)
      }
    }
  }

  private func toggleAllSampledMembers() {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if areAllSampledMembersSelected {
        excludedMemberDIDs.formUnion(sampledMembers.map { $0.subject.did.didString() })
      } else {
        excludedMemberDIDs.removeAll()
      }
    }
  }

  private func toggleMemberExpanded(_ did: String) {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      if expandedMemberDIDs.contains(did) {
        expandedMemberDIDs.remove(did)
      } else {
        expandedMemberDIDs.insert(did)
      }
    }
  }

  private func toggleFeedSelection(_ uri: String) {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if excludedFeedURIs.contains(uri) {
        excludedFeedURIs.remove(uri)
      } else {
        excludedFeedURIs.insert(uri)
      }
    }
  }

  private func toggleAllFeeds(_ feeds: [AppBskyFeedDefs.GeneratorView]) {
    let allSelected = feeds.allSatisfy { !excludedFeedURIs.contains($0.uri.uriString()) }
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if allSelected {
        excludedFeedURIs.formUnion(feeds.map { $0.uri.uriString() })
      } else {
        excludedFeedURIs.removeAll()
      }
    }
  }

  private func toggleFeedExpanded(_ uri: String) {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      if expandedFeedURIs.contains(uri) {
        expandedFeedURIs.remove(uri)
      } else {
        expandedFeedURIs.insert(uri)
      }
    }
  }

  // MARK: - Unavailable View

  private func unavailableView(message: String) -> some View {
    VStack(spacing: Space.xl) {
      Spacer()
      Image(systemName: "exclamationmark.triangle.fill")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.text(.secondary))

      Text("Starter Pack Unavailable")
        .appFont(AppTextRole.title2, weight: .bold)
        .foregroundStyle(theme.text(.primary))

      Text(message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .multilineTextAlignment(.center)
        .padding(.horizontal, Space.x3l)

      VStack(spacing: Space.md) {
        Button {
          Task {
            await fetchStarterPack()
          }
        } label: {
          Text("Try Again", comment: "Button retrying loading a starter pack that failed to load.")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
        .accessibilityIdentifier("starterPack.retry")

        Button(action: signupWithoutPackAction) {
          Text("Create an account without this starter pack")
        }
        .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))

        Button("Back") {
          handleDismiss()
        }
        .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
      }
      .padding(.horizontal, Space.x3l)
      .padding(.top, Space.md)

      Spacer()
    }
  }

  // MARK: - Actions

  private func handleDismiss() {
    if !appStateManager.lifecycle.isAuthenticated {
      StarterPackOnboardingManager.shared.clearPendingContext()
    }
    if let onDismiss {
      onDismiss()
    } else {
      dismiss()
    }
  }

  private func makePendingContext(
    for pack: AppBskyGraphDefs.StarterPackView,
    entryIntent: StarterPackEntryIntent
  ) -> StarterPackPendingContext {
    let packName: String? = {
      if let starterpack = pack.record.decoded(AppBskyGraphStarterpack.self),
        !starterpack.name.isEmpty
      {
        return starterpack.name
      }
      return nil
    }()

    let curatedFeedURIs: [String]? = pack.feeds.map { feeds in
      feeds
        .map { $0.uri.uriString() }
        .filter { !excludedFeedURIs.contains($0) }
    }

    return StarterPackPendingContext(
      flowID: flowID,
      uri: pack.uri.uriString(),
      cid: pack.cid.string,
      name: packName,
      creatorDID: pack.creator.did.didString(),
      listUri: pack.list?.uri.uriString(),
      feedUris: curatedFeedURIs,
      excludedMemberDIDs: excludedMemberDIDs.isEmpty ? nil : excludedMemberDIDs,
      selectedMemberCount: selectedMemberCount,
      entryIntent: entryIntent
    )
  }

  private func joinStarterPackAction() {
    guard let pack = starterPack else { return }
    let pending = makePendingContext(for: pack, entryIntent: .signup)
    StarterPackOnboardingManager.shared.setPendingContext(pending)
    logger.info(
      "Saved pending starter pack context for join: \(pack.uri.uriString()) (flow: \(self.flowID.uuidString))"
    )
    presentAuthFlow(.signup)
  }

  private func signinWithPackAction() {
    guard let pack = starterPack else { return }
    let pending = makePendingContext(for: pack, entryIntent: .existingAccountLogin)
    StarterPackOnboardingManager.shared.setPendingContext(pending)
    logger.info(
      "Saved pending starter pack context for sign-in: \(pack.uri.uriString()) (flow: \(self.flowID.uuidString))"
    )
    presentAuthFlow(.login)
  }

  private func signupWithoutPackAction() {
    StarterPackOnboardingManager.shared.clearPendingContext()
    logger.info("Cleared pending starter pack context; proceeding to standard signup")
    presentAuthFlow(.signup)
  }

  private func presentAuthFlow(_ target: PendingAuthSheet) {
    if acceptedAgreementVersion >= CommunityStandards.agreementVersion {
      CommunityStandards.recordAcceptanceBeforeSignIn()
      activeSheet = .login(target)
    } else {
      activeSheet = .communityStandards(next: target)
    }
  }

  // MARK: - Data Fetching

  private func fetchStarterPack() async {
    isLoading = true
    errorMessage = nil

    do {
      let unauthClient = await ATProtoClient(baseURL: URL(string: "https://public.api.bsky.app")!)
      let params = AppBskyGraphGetStarterPack.Parameters(starterPack: starterPackURI)
      let (code, output) = try await unauthClient.app.bsky.graph.getStarterPack(input: params)

      guard code == 200, let packData = output else {
        await MainActor.run {
          self.isLoading = false
          self.errorMessage = String(
            localized: "This starter pack is unavailable or may have been deleted.",
            comment: "Error shown when a starter pack link cannot be found."
          )
          StarterPackOnboardingManager.shared.clearPendingContext()
        }
        return
      }

      var members: [AppBskyGraphDefs.ListItemView] = []
      var count = 0
      if let listUri = packData.starterPack.list?.uri {
        let listParams = AppBskyGraphGetList.Parameters(list: listUri, limit: 12, cursor: nil)
        let (listCode, listOutput) = try await unauthClient.app.bsky.graph.getList(input: listParams)
        if listCode == 200, let listData = listOutput {
          members = listData.items
          count = packData.starterPack.list?.listItemCount ?? listData.items.count
        }
      }

      await applyLoadedStarterPack(packData.starterPack, members: members, totalCount: count)
    } catch {
      await MainActor.run {
        self.logger.error("Failed to fetch starter pack: \(error)")
        self.errorMessage = String(
          localized: "Couldn’t load this starter pack. Check your connection and try again.",
          comment: "Error shown when loading a starter pack fails due to a network error."
        )
        self.isLoading = false
        StarterPackOnboardingManager.shared.clearPendingContext()
      }
    }
  }

  @MainActor
  private func applyLoadedStarterPack(
    _ pack: AppBskyGraphDefs.StarterPackView,
    members: [AppBskyGraphDefs.ListItemView],
    totalCount: Int
  ) {
    let initialExpandedDID = members.first(where: {
      guard let bio = $0.subject.description?.trimmingCharacters(in: .whitespacesAndNewlines) else {
        return false
      }
      return !bio.isEmpty
    })?.subject.did.didString()

    self.starterPack = pack
    self.sampledMembers = members
    self.totalMemberCount = totalCount
    self.excludedMemberDIDs = []
    self.excludedFeedURIs = []
    self.expandedMemberDIDs = initialExpandedDID.map { [$0] } ?? []
    self.expandedFeedURIs = []
    self.isLoading = false
  }
}

private struct StarterPackLandingInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

private struct StarterPackLandingSheetSizingModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 460, idealWidth: 520, minHeight: 540, idealHeight: 620)
    #else
      content
    #endif
  }
}
