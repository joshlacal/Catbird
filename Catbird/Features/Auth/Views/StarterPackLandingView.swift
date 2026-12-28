import Foundation
import NukeUI
import OSLog
import Petrel
import SwiftUI

/// Logged-out landing screen for starter pack links, allowing newcomers to curate accounts and feeds before joining.
public struct StarterPackLandingView: View {
  let flowID: UUID
  let starterPackURI: ATProtocolURI
  var onDismiss: (() -> Void)?

  @Environment(\.dismiss) private var dismiss
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(\.displayScale) private var displayScale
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
        onDismiss: handleSheetDismiss,
        content: sheetContent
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

  // MARK: - Curation State Helpers

  private var selectedMemberCount: Int {
    max(0, totalMemberCount - excludedMemberDIDs.count)
  }

  private var allSampledMembersSelected: Bool {
    !sampledMembers.isEmpty
      && sampledMembers.allSatisfy { !excludedMemberDIDs.contains($0.subject.did.didString()) }
  }

  private func selectedFeeds(in pack: AppBskyGraphDefs.StarterPackView) -> [AppBskyFeedDefs.GeneratorView] {
    (pack.feeds ?? []).filter { !excludedFeedURIs.contains($0.uri.uriString()) }
  }

  private func allFeedsSelected(in pack: AppBskyGraphDefs.StarterPackView) -> Bool {
    let feeds = pack.feeds ?? []
    return !feeds.isEmpty && feeds.allSatisfy { !excludedFeedURIs.contains($0.uri.uriString()) }
  }

  private func primaryJoinButtonTitle(for pack: AppBskyGraphDefs.StarterPackView) -> String {
    let peopleCount = selectedMemberCount
    let feedsCount = selectedFeeds(in: pack).count

    if peopleCount > 0 && feedsCount > 0 {
      let peoplePart =
        peopleCount == 1
        ? String(localized: "1 Person", comment: "Singular count of selected people in starter pack join CTA.")
        : String(
          localized: "\(peopleCount) People", comment: "Plural count of selected people in starter pack join CTA.")
      let feedsPart =
        feedsCount == 1
        ? String(localized: "1 Feed", comment: "Singular count of selected feeds in starter pack join CTA.")
        : String(localized: "\(feedsCount) Feeds", comment: "Plural count of selected feeds in starter pack join CTA.")
      return String(
        localized: "Join with \(peoplePart) & \(feedsPart)",
        comment: "Primary button label showing selected people and feed counts when joining a starter pack."
      )
    } else if peopleCount > 0 {
      let peoplePart =
        peopleCount == 1
        ? String(localized: "1 Person", comment: "Singular count of selected people in starter pack join CTA.")
        : String(
          localized: "\(peopleCount) People", comment: "Plural count of selected people in starter pack join CTA.")
      return String(
        localized: "Join with \(peoplePart)",
        comment: "Primary button label showing selected people count when joining a starter pack."
      )
    } else if feedsCount > 0 {
      let feedsPart =
        feedsCount == 1
        ? String(localized: "1 Feed", comment: "Singular count of selected feeds in starter pack join CTA.")
        : String(localized: "\(feedsCount) Feeds", comment: "Plural count of selected feeds in starter pack join CTA.")
      return String(
        localized: "Join with \(feedsPart)",
        comment: "Primary button label showing selected feed count when joining a starter pack."
      )
    }
    return String(
      localized: "Join This Starter Pack",
      comment: "Fallback primary button label for joining a starter pack."
    )
  }

  // MARK: - Main Content View

  private func contentView(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xxl) {
        editorialHeader(pack)
        summaryStrip(pack)

        if !sampledMembers.isEmpty {
          membersSection
        }

        if let feeds = pack.feeds, !feeds.isEmpty {
          feedsSection(feeds, in: pack)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.xxl)
    }
    .safeAreaInset(edge: .bottom) {
      bottomActionStack(for: pack)
    }
  }
}

extension StarterPackLandingView {
  fileprivate func editorialHeader(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    let decoded = pack.record.decoded(AppBskyGraphStarterpack.self)
    let packName = decoded?.name
    let packDesc = decoded?.description
    let creatorAvatarURL = pack.creator.avatar?.uriString().flatMap(URL.init(string:))

    return VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        CatbirdAvatar(
          url: creatorAvatarURL,
          displayName: pack.creator.displayName,
          handle: pack.creator.handle.description,
          size: AvatarSize.xs,
          shape: .circle,
          did: pack.creator.did.didString()
        )

        if let displayName = pack.creator.displayName, !displayName.isEmpty {
          Text(
            "Curated by \(displayName)",
            comment: "Attribution showing who created the starter pack. Placeholder is the creator's display name."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
        } else {
          Text(
            "Curated by @\(pack.creator.handle.description)",
            comment:
              "Attribution showing who created the starter pack when only their handle is available. Placeholder is the creator's handle."
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
        }
      }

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
  }

  private func summaryStrip(_ pack: AppBskyGraphDefs.StarterPackView) -> some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      HStack(spacing: 0) {
        summaryStatColumn(
          value: totalMemberCount.formatted(.number),
          label: Text("People", comment: "Stat label below the member count in a starter pack.")
        )

        if let feeds = pack.feeds, !feeds.isEmpty {
          CatbirdHairline(axis: .vertical)
            .frame(height: Space.x3l)
          summaryStatColumn(
            value: feeds.count.formatted(.number),
            label: Text("Feeds", comment: "Stat label below the custom feed count in a starter pack.")
          )
        }

        if let joinedCount = pack.joinedAllTimeCount {
          CatbirdHairline(axis: .vertical)
            .frame(height: Space.x3l)
          summaryStatColumn(
            value: joinedCount.formatted(.number.notation(.compactName)),
            label: Text("Joined", comment: "Stat label below the count of users who joined via this starter pack.")
          )
        }
      }
      .padding(.vertical, Space.md)

      CatbirdHairline(extent: .fullWidth)
    }
  }

  private func summaryStatColumn(value: String, label: Text) -> some View {
    VStack(spacing: Space.xs) {
      Text(value)
        .appFont(AppTextRole.title2, weight: .bold, monospacedDigits: true)
        .foregroundStyle(theme.text(.primary))
      label
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, Space.sm)
  }

  private var membersSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Included Accounts",
        actionTitle: allSampledMembersSelected ? "Clear" : "Select All"
      ) {
        toggleAllSampledMembers()
      }

      LazyVStack(spacing: 0) {
        ForEach(Array(sampledMembers.enumerated()), id: \.element.uri) { index, item in
          memberRow(item.subject)
          if index < sampledMembers.count - 1 {
            CatbirdHairline(extent: .fullWidth)
          }
        }
      }
      .catbirdCard(.embed, radius: .lg)
      .catbirdElevation(.raised)
    }
  }

  private func feedsSection(
    _ feeds: [AppBskyFeedDefs.GeneratorView],
    in pack: AppBskyGraphDefs.StarterPackView
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        "Included Feeds",
        actionTitle: allFeedsSelected(in: pack) ? "Clear" : "Select All"
      ) {
        toggleAllFeeds(in: pack)
      }

      VStack(spacing: 0) {
        ForEach(Array(feeds.enumerated()), id: \.element.uri) { index, feed in
          feedRow(feed)
          if index < feeds.count - 1 {
            CatbirdHairline(extent: .fullWidth)
          }
        }
      }
      .catbirdCard(.embed, radius: .lg)
      .catbirdElevation(.raised)
    }
  }

  private func bottomActionStack(for pack: AppBskyGraphDefs.StarterPackView) -> some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      VStack(spacing: Space.sm) {
        Button(action: joinStarterPackAction) {
          Text(primaryJoinButtonTitle(for: pack))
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

  fileprivate func handleSheetDismiss() {
    if let next = pendingAuthAfterAgreement {
      pendingAuthAfterAgreement = nil
      activeSheet = .login(next)
    }
  }

  @ViewBuilder
  fileprivate func sheetContent(for sheet: ActiveSheet) -> some View {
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

  // MARK: - Curation Rows

  fileprivate func memberRow(_ member: AppBskyActorDefs.ProfileView) -> some View {
    let did = member.did.didString()
    let isSelected = !excludedMemberDIDs.contains(did)
    let isExpanded = expandedMemberDIDs.contains(did)
    let displayName = member.displayName?.isEmpty == false ? member.displayName! : member.handle.description
    let bio = member.description?.trimmingCharacters(in: .whitespacesAndNewlines)

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .center, spacing: Space.md) {
        memberRowHeader(member: member, did: did, displayName: displayName)
        selectionToggleButton(
          isSelected: isSelected,
          accessibilityLabel: Text(
            "Include \(displayName)", comment: "Accessibility label for toggling an account in a starter pack.")
        ) {
          toggleMemberSelection(did: did)
        }
      }

      if isExpanded, let bio, !bio.isEmpty {
        Text(bio)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .padding(.leading, AvatarSize.md + Space.md)
          .padding(.bottom, Space.xs)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  fileprivate func memberRowHeader(
    member: AppBskyActorDefs.ProfileView,
    did: String,
    displayName: String
  ) -> some View {
    let avatarURL = member.avatar?.uriString().flatMap(URL.init(string:))
    return Button {
      toggleMemberExpansion(did: did)
    } label: {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: avatarURL,
          displayName: member.displayName,
          handle: member.handle.description,
          size: AvatarSize.md,
          shape: .circle,
          did: did
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(displayName)
            .appFont(AppTextRole.subheadline, weight: .bold)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          Text(verbatim: "@\(member.handle.description)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  fileprivate func feedRow(_ feed: AppBskyFeedDefs.GeneratorView) -> some View {
    let uri = feed.uri.uriString()
    let isSelected = !excludedFeedURIs.contains(uri)
    let isExpanded = expandedFeedURIs.contains(uri)
    let feedDescription = feed.description?.trimmingCharacters(in: .whitespacesAndNewlines)

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .center, spacing: Space.md) {
        feedRowHeader(feed: feed, uri: uri)
        selectionToggleButton(
          isSelected: isSelected,
          accessibilityLabel: Text(
            "Include \(feed.displayName)", comment: "Accessibility label for toggling a feed in a starter pack.")
        ) {
          toggleFeedSelection(uri: uri)
        }
      }

      if isExpanded, let feedDescription, !feedDescription.isEmpty {
        Text(feedDescription)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .padding(.leading, AvatarSize.md + Space.md)
          .padding(.bottom, Space.xs)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  fileprivate func feedRowHeader(feed: AppBskyFeedDefs.GeneratorView, uri: String) -> some View {
    let avatarURL = feed.avatar?.uriString().flatMap(URL.init(string:))
    let creatorLabel =
      feed.creator.displayName?.isEmpty == false
      ? String(
        localized: "by \(feed.creator.displayName!)",
        comment: "Feed creator attribution in starter pack preview. Placeholder is the creator's display name.")
      : String(
        localized: "by @\(feed.creator.handle.description)",
        comment: "Feed creator attribution in starter pack preview when only handle is available.")

    return Button {
      toggleFeedExpansion(uri: uri)
    } label: {
      HStack(spacing: Space.md) {
        feedArtwork(url: avatarURL)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(feed.displayName)
            .appFont(AppTextRole.subheadline, weight: .bold)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          Text(creatorLabel)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func feedArtwork(url: URL?) -> some View {
    if let url {
      LazyImage(
        request: ImageRequestFactory.image(
          url,
          pointSize: CGSize(width: AvatarSize.md, height: AvatarSize.md),
          scale: displayScale
        )
      ) { state in
        if let image = state.image {
          image.resizable().scaledToFill()
        } else {
          CatbirdSymbolTile(glyph: .symbol("number"), radius: .sm)
        }
      }
      .frame(width: AvatarSize.md, height: AvatarSize.md)
      .catbirdClip(.sm)
    } else {
      CatbirdSymbolTile(glyph: .symbol("number"), radius: .sm)
        .frame(width: AvatarSize.md, height: AvatarSize.md)
    }
  }

  private func selectionToggleButton(
    isSelected: Bool,
    accessibilityLabel: Text,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
        .appFont(AppTextRole.title3)
        .foregroundStyle(isSelected ? theme.accentChrome : theme.border(.prominent))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(isSelected ? Text("Selected") : Text("Not selected"))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  // MARK: - Curation Toggles

  private func toggleMemberSelection(did: String) {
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
      if allSampledMembersSelected {
        for item in sampledMembers {
          excludedMemberDIDs.insert(item.subject.did.didString())
        }
      } else {
        excludedMemberDIDs.removeAll()
      }
    }
  }

  private func toggleMemberExpansion(did: String) {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      if expandedMemberDIDs.contains(did) {
        expandedMemberDIDs.remove(did)
      } else {
        expandedMemberDIDs.insert(did)
      }
    }
  }

  private func toggleFeedSelection(uri: String) {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if excludedFeedURIs.contains(uri) {
        excludedFeedURIs.remove(uri)
      } else {
        excludedFeedURIs.insert(uri)
      }
    }
  }

  private func toggleAllFeeds(in pack: AppBskyGraphDefs.StarterPackView) {
    let feeds = pack.feeds ?? []
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if allFeedsSelected(in: pack) {
        for feed in feeds {
          excludedFeedURIs.insert(feed.uri.uriString())
        }
      } else {
        excludedFeedURIs.removeAll()
      }
    }
  }

  private func toggleFeedExpansion(uri: String) {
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
        .appFont(size: 48, weight: .regular, relativeTo: .body)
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
      entryIntent: entryIntent,
      excludedMemberDIDs: excludedMemberDIDs.isEmpty ? nil : excludedMemberDIDs,
      selectedMemberCount: selectedMemberCount
    )
  }

  private func joinStarterPackAction() {
    guard let pack = starterPack else { return }
    let pending = makePendingContext(for: pack, entryIntent: .signup)
    StarterPackOnboardingManager.shared.setPendingContext(pending)
    logger.info(
      "Saved pending starter pack context for join: \(pack.uri.uriString()) (flow: \(self.flowID.uuidString))")
    presentAuthFlow(.signup)
  }

  private func signinWithPackAction() {
    guard let pack = starterPack else { return }
    let pending = makePendingContext(for: pack, entryIntent: .existingAccountLogin)
    StarterPackOnboardingManager.shared.setPendingContext(pending)
    logger.info(
      "Saved pending starter pack context for sign-in: \(pack.uri.uriString()) (flow: \(self.flowID.uuidString))")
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

      await MainActor.run {
        self.starterPack = packData.starterPack
        self.sampledMembers = members
        self.totalMemberCount = count
        self.excludedMemberDIDs = []
        self.excludedFeedURIs = []
        self.expandedMemberDIDs = []
        self.expandedFeedURIs = []
        self.isLoading = false
      }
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
