import SwiftUI
import Petrel
import OSLog
import Observation

/// A screen wrapper for viewing a specific feed URI outside the main feeds interface.
/// Shows feed details and shared library actions, retaining metadata during refresh.
struct FeedScreen: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Binding var path: CatbirdNavigationPath

  let uri: ATProtocolURI
  let onShowInHome: (() -> Void)?

  @State private var metadata: FeedScreenMetadata
  @State private var isShowingCopilot = false
  @State private var isShowingReportSheet = false
  @State private var isShowingQuickFilters = false
  @State private var syncedFeedViewPref: FeedViewPreference?
  @State private var pendingDedicatedProposal: CopilotProposal?
  private let logger = Logger(subsystem: "blue.catbird", category: "FeedScreen")

  init(
    path: Binding<CatbirdNavigationPath>,
    uri: ATProtocolURI,
    initialGenerator: AppBskyFeedDefs.GeneratorView? = nil,
    initialTitle: String? = nil,
    initialDescription: String? = nil,
    onShowInHome: (() -> Void)? = nil
  ) {
    self._path = path
    self.uri = uri
    self.onShowInHome = onShowInHome
    self._metadata = State(initialValue: FeedScreenMetadata(
      generator: initialGenerator?.uri == uri ? initialGenerator : nil,
      initialTitle: initialTitle,
      initialDescription: initialDescription
    ))
  }

  private var isClusterTrendFeed: Bool {
    ClusterTrendItem.isClusterTrendFeedURI(uri)
  }

  private var hasOverflowMenuItems: Bool {
    metadata.generator != nil || onShowInHome != nil || CopilotAvailability.isAvailable
  }

  private var hasActiveFilters: Bool {
    QuickFilterSheet.hasAnyActiveFeedFilters(
      appState: appState,
      syncedFeedViewPref: syncedFeedViewPref
    )
  }

  var body: some View {
    FeedCollectionView.create(
      for: .feed(uri),
      appState: appState,
      navigationPath: $path
    )
    .modifier(FeedHeaderInjector(
      header: headerAnyView
    ))
    .navigationTitle(metadata.resolvedTitle)
    .modifier(FeedScreenTitleDisplayMode())
    .toolbar {
      if !isClusterTrendFeed {
        ToolbarItem(placement: .primaryAction) {
          FeedLibraryButton(
            uri: uri,
            displayName: metadata.resolvedTitle,
            presentation: .toolbar,
            showsEducation: true
          )
        }
      }
      ToolbarItem(placement: .primaryAction) {
        Button {
          isShowingQuickFilters = true
        } label: {
          Image(systemName: hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            .foregroundStyle(hasActiveFilters ? catbirdTheme.accentChrome : catbirdTheme.text(.secondary))
        }
        .accessibilityLabel(
          hasActiveFilters
            ? String(localized: "Feed Filters (Active)", comment: "Accessibility label for the feed filter toolbar button when filters are enabled")
            : String(localized: "Feed Filters", comment: "Accessibility label for the feed filter toolbar button")
        )
        .accessibilityIdentifier("feedScreen.quickFilters")
      }
      if hasOverflowMenuItems {
        ToolbarItem(placement: .primaryAction) {
          overflowMenu
        }
      }
    }
    .sheet(isPresented: $isShowingQuickFilters) {
      QuickFilterSheet()
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    }
    .sheet(isPresented: $isShowingReportSheet) {
      if let client = appState.atProtoClient, let generatorView = metadata.generator {
        let reportingService = ReportingService(client: client)
        let subject = reportingService.createFeedSubject(uri: generatorView.uri, cid: generatorView.cid)
        ReportFormView(
          reportingService: reportingService,
          subject: subject,
          contentDescription: String(
            localized: "Feed: \(generatorView.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name"
          )
        )
      }
    }
    .sheet(isPresented: $isShowingCopilot) {
      let feedName = metadata.resolvedTitle
      let feedURI = uri.uriString()
      CatbirdCopilotSheet(
        context: .feed(uri: feedURI, name: feedName),
        onConfirmedAction: { proposal in
          try await CopilotProposalCoordinator.executeConfirmed(
            proposal,
            context: .feed(uri: feedURI, name: feedName),
            expectedAccountDID: appState.userDID,
            appState: appState
          )
          await appState.feedLibraryActions.refresh()
        },
        onDedicatedAction: { proposal in
          pendingDedicatedProposal = proposal
        }
      )
    }
    .onChange(of: isShowingCopilot) { wasShowing, isShowing in
      if wasShowing && !isShowing, let proposal = pendingDedicatedProposal {
        pendingDedicatedProposal = nil
        if case .preparePostDraft(let text) = proposal {
          sceneContext.presentPostComposer(initialText: text)
        }
      }
    }
    .task(id: uri.uriString()) {
      syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: appState)
      await loadGenerator()
      await appState.feedLibraryActions.refresh()
      if let prefs = try? await appState.preferencesManager.getPreferences() {
        syncedFeedViewPref = prefs.feedViewPref
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FeedFiltersChanged"))) { _ in
      syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: appState)
    }
    .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FeedPreferencesChanged"))) { _ in
      syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: appState)
    }
  }

  // MARK: - Toolbar Controls

  private var overflowMenu: some View {
    Menu {
      if let onShowInHome {
        Button {
          onShowInHome()
        } label: {
          Label("Show in Home", systemImage: "house")
        }
        .accessibilityIdentifier("feed.discovery.showInHome")

        if CopilotAvailability.isAvailable || metadata.generator != nil {
          Divider()
        }
      }

      if CopilotAvailability.isAvailable {
        Button {
          isShowingCopilot = true
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }
      }

      if let generator = metadata.generator {
        Button {
          Task {
            await metadata.toggleLike(uri: uri, appState: appState, logger: logger)
          }
        } label: {
          Label(metadata.likeMenuTitle, systemImage: metadata.isLiked ? "heart.fill" : "heart")
        }
        .disabled(metadata.isLiking)

        if metadata.displayedLikeCount > 0 {
          Button {
            path.append(NavigationDestination.postLikes(generator.uri.uriString()))
          } label: {
            Label("Liked By", systemImage: "person.2")
          }
        }

        if let shareURL = metadata.shareURL {
          ShareLink(item: shareURL) {
            Label("Share Feed", systemImage: "square.and.arrow.up")
          }
        }

        Divider()

        Button(role: .destructive) {
          PlatformHaptics.light()
          isShowingReportSheet = true
        } label: {
          Label("Report Feed", systemImage: "exclamationmark.circle")
        }
      }
    } label: {
      Image(systemName: "ellipsis")
        .accessibilityLabel("Feed Options")
    }
  }

  // The UIKit header host retains this child. Read observable metadata in the
  // child body so updates do not depend on replacing the AnyView configuration.
  private var headerAnyView: AnyView? {
    AnyView(FeedScreenMetadataHeader(
      uri: uri,
      metadata: metadata,
      onOpenCreator: { did in
        path.append(NavigationDestination.profile(did))
      },
      onRetry: { Task { await loadGenerator() } }
    ))
  }

  // MARK: - Data

  private func loadGenerator() async {
    guard !metadata.isLoading else { return }
    if let trendId = ClusterTrendItem.parseTrendFeedURI(uri.uriString()) {
      metadata.error = nil
      guard metadata.initialTitle == nil, let client = appState.atProtoClient else { return }
      metadata.isLoading = true
      defer { metadata.isLoading = false }
      let service = LiveCatbirdIntelligenceService(appState: appState, client: client)
      if let output = try? await service.getClusterTrendFeed(trendId: trendId, limit: 1, cursor: nil),
         let trend = output.trend {
        let desc = TrendingTopicPresentation.description(for: trend)
        metadata.applyClusterTrendPlaceholder(title: trend.resolvedDisplayName, description: desc)
        _ = appState.seedClusterTrendFeedPlaceholder(for: trend)
      }
      return
    }
    metadata.isLoading = true
    metadata.error = nil
    let likeGenerationBeforeFetch = metadata.likeMutationGeneration
    defer { metadata.isLoading = false }

    do {
      guard let client = appState.atProtoClient else {
        if metadata.generator == nil {
          metadata.error = String(
            localized: "Couldn’t load this feed’s details. Sign in again and try again.",
            comment: "Error message when feed details fail to load due to missing session"
          )
        }
        return
      }
      let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
      try Task.checkCancellation()
      guard response.responseCode == 200, let data = response.data else {
        if metadata.generator == nil {
          metadata.error = String(
            localized: "Couldn’t load this feed’s details. Try again.",
            comment: "Error message when loading feed details fails"
          )
        }
        return
      }
      metadata.applyGenerator(data.view, expectedLikeGeneration: likeGenerationBeforeFetch)
      appState.feedGeneratorInfoCache.store(data.view, forFeedURI: uri.uriString())
      if metadata.likeMutationGeneration != likeGenerationBeforeFetch {
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: uri.uriString(),
          likeURI: metadata.likeRecordURI,
          likeCount: metadata.displayedLikeCount
        )
      }
    } catch {
      guard !Task.isCancelled, !(error is CancellationError) else { return }
      if metadata.generator == nil {
        metadata.error = UserFacingError.message(for: error, action: "load this feed’s details")
      }
      logger.error("Failed to load generator for uri=\(self.uri.uriString()): \(error.localizedDescription)")
    }
  }
}

/// Shared by the screen and its independently hosted collection header.
@MainActor @Observable
private final class FeedScreenMetadata {
  private static let trendingDID = "did:plc:qrz3lhbyuxbeilrc6nekdqme"
  private static let trendingHandle = "trending.bsky.app"

  var generator: AppBskyFeedDefs.GeneratorView?
  let initialTitle: String?
  let initialDescription: String?
  var clusterTrendTitle: String?
  var clusterTrendDescription: String?
  var isLoading = false
  var error: String?

  var isLiked = false
  var likeRecordURI: ATProtocolURI?
  var isLiking = false
  private(set) var likeMutationGeneration = 0
  private var baseLikeCount = 0

  init(
    generator: AppBskyFeedDefs.GeneratorView?,
    initialTitle: String?,
    initialDescription: String?
  ) {
    self.initialTitle = Self.trimmedNonEmpty(initialTitle)
    self.initialDescription = Self.trimmedNonEmpty(initialDescription)
    if let generator {
      applyGenerator(generator)
    }
  }

  var displayedLikeCount: Int {
    max(0, baseLikeCount + (isLiked ? 1 : 0))
  }

  var resolvedTitle: String {
    if let name = Self.trimmedNonEmpty(generator?.displayName) {
      return name
    }
    if let clusterTrendTitle {
      return clusterTrendTitle
    }
    if let initialTitle {
      return initialTitle
    }
    return String(localized: "Feed", comment: "Fallback navigation title for a custom feed screen")
  }

  var resolvedDescription: String? {
    Self.trimmedNonEmpty(generator?.description) ?? clusterTrendDescription ?? initialDescription
  }

  func applyClusterTrendPlaceholder(title: String, description: String?) {
    clusterTrendTitle = Self.trimmedNonEmpty(title)
    clusterTrendDescription = Self.trimmedNonEmpty(description)
  }

  var isTrendingFeed: Bool {
    guard let generator else { return false }
    return generator.creator.did.didString().lowercased() == Self.trendingDID
      || generator.creator.handle.description.lowercased() == Self.trendingHandle
  }

  var shareURL: URL? {
    guard let generator, let rkey = generator.uri.recordKey else { return nil }
    return URL(string: "https://bsky.app/profile/\(generator.creator.handle.description)/feed/\(rkey)")
  }

  var likeMenuTitle: String {
    if displayedLikeCount > 0 {
      let formatted = FeedCountFormatter.compact(displayedLikeCount)
      if isLiked {
        return String(
          localized: "Unlike Feed (\(formatted))",
          comment: "Menu action to unlike a custom feed showing its compact like count"
        )
      }
      return String(
        localized: "Like Feed (\(formatted))",
        comment: "Menu action to like a custom feed showing its compact like count"
      )
    }
    if isLiked {
      return String(localized: "Unlike Feed", comment: "Menu action to remove a like from a custom feed")
    }
    return String(localized: "Like Feed", comment: "Menu action to like a custom feed")
  }

  func applyGenerator(_ view: AppBskyFeedDefs.GeneratorView, expectedLikeGeneration: Int? = nil) {
    generator = view
    if let expectedLikeGeneration, expectedLikeGeneration != likeMutationGeneration {
      return
    }
    guard !isLiking else { return }
    let viewerLike = view.viewer?.like
    isLiked = viewerLike != nil
    likeRecordURI = viewerLike
    let rawCount = max(0, view.likeCount ?? 0)
    baseLikeCount = max(0, rawCount - (viewerLike != nil ? 1 : 0))
  }

  func toggleLike(uri: ATProtocolURI, appState: AppState, logger: Logger) async {
    guard !isLiking, let generator else { return }
    PlatformHaptics.light()
    isLiking = true
    defer { isLiking = false }

    guard let client = appState.atProtoClient else { return }
    if isLiked {
      await performUnlike(uri: uri, generator: generator, client: client, appState: appState, logger: logger)
    } else {
      await performLike(uri: uri, generator: generator, client: client, appState: appState, logger: logger)
    }
  }

  private func performLike(
    uri: ATProtocolURI,
    generator: AppBskyFeedDefs.GeneratorView,
    client: ATProtoClient,
    appState: AppState,
    logger: Logger
  ) async {
    do {
      let likeRecord = AppBskyFeedLike(
        subject: ComAtprotoRepoStrongRef(uri: generator.uri, cid: generator.cid),
        createdAt: ATProtocolDate(date: Date()),
        via: nil
      )
      let did = try await client.getDid()
      let input = ComAtprotoRepoCreateRecord.Input(
        repo: try ATIdentifier(string: did),
        collection: AppBskyFeedLike.typeNSID,
        record: .record(likeRecord)
      )
      let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
      if code == 200 {
        isLiked = true
        likeRecordURI = data?.uri
        likeMutationGeneration += 1
        let feedURI = uri.uriString()
        if appState.feedGeneratorInfoCache.generator(for: feedURI) == nil {
          appState.feedGeneratorInfoCache.store(generator, forFeedURI: feedURI)
        }
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: feedURI,
          likeURI: likeRecordURI,
          likeCount: displayedLikeCount
        )
      } else {
        appState.toastManager.show(ToastItem(
          message: String(localized: "Couldn’t like this feed. Try again.", comment: "Error toast when liking a feed fails"),
          icon: "exclamationmark.triangle.fill"
        ))
      }
    } catch {
      logger.error("Like feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
      if let message = UserFacingError.message(for: error, action: "like this feed") {
        appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
      }
    }
  }

  private func performUnlike(
    uri: ATProtocolURI,
    generator: AppBskyFeedDefs.GeneratorView,
    client: ATProtoClient,
    appState: AppState,
    logger: Logger
  ) async {
    guard let likeRecordURI, let rkey = likeRecordURI.recordKey else { return }
    do {
      let did = try await client.getDid()
      let input = ComAtprotoRepoDeleteRecord.Input(
        repo: try ATIdentifier(string: did),
        collection: AppBskyFeedLike.typeNSID,
        rkey: try RecordKey(keyString: rkey)
      )
      let responseCode = try await client.com.atproto.repo.deleteRecord(input: input).responseCode
      if responseCode == 200 {
        isLiked = false
        self.likeRecordURI = nil
        likeMutationGeneration += 1
        let feedURI = uri.uriString()
        if appState.feedGeneratorInfoCache.generator(for: feedURI) == nil {
          appState.feedGeneratorInfoCache.store(generator, forFeedURI: feedURI)
        }
        appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: feedURI,
          likeURI: nil,
          likeCount: displayedLikeCount
        )
      } else {
        logger.error("Unlike feed returned status \(responseCode) for uri=\(uri.uriString())")
        appState.toastManager.show(ToastItem(
          message: String(localized: "Couldn’t remove your like. Try again.", comment: "Error toast when unliking a feed fails"),
          icon: "exclamationmark.triangle.fill"
        ))
      }
    } catch {
      logger.error("Unlike feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
      if let message = UserFacingError.message(for: error, action: "remove your like") {
        appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
      }
    }
  }

  private static func trimmedNonEmpty(_ text: String?) -> String? {
    guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }
}

private struct FeedScreenMetadataHeader: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  let uri: ATProtocolURI
  let metadata: FeedScreenMetadata
  let onOpenCreator: (String) -> Void
  let onRetry: () -> Void

  private var showsCreatorMetadata: Bool {
    metadata.generator != nil && !metadata.isTrendingFeed
  }

  private var showsError: Bool {
    metadata.error != nil && metadata.generator == nil
  }

  private var showsLibraryStatus: Bool {
    FeedLibraryStatusFeedback.hasVisibleStatus(for: appState.feedLibraryActions.state(for: uri))
  }

  private var hasContent: Bool {
    metadata.resolvedDescription != nil || showsCreatorMetadata || showsError || showsLibraryStatus
  }

  var body: some View {
    if hasContent {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: Space.xs) {
          if let description = metadata.resolvedDescription {
            Text(description)
              .appFont(AppTextRole.callout)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(nil)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
          }

          if let generator = metadata.generator, !metadata.isTrendingFeed {
            HStack(spacing: Space.xs) {
              Button {
                onOpenCreator(generator.creator.did.didString())
              } label: {
                HStack(spacing: Space.hairline) {
                  Text(
                    "by @\(generator.creator.handle.description)",
                    comment: "Tappable feed creator attribution — variable is the creator's handle"
                  )
                  .appFont(AppTextRole.footnote.weight(.medium))
                  .foregroundStyle(catbirdTheme.accentText)
                  .lineLimit(1)
                  .truncationMode(.tail)
                  Image(systemName: "chevron.forward")
                    .appFont(AppTextRole.caption2.weight(.semibold))
                    .foregroundStyle(catbirdTheme.accentText)
                    .accessibilityHidden(true)
                }
                .padding(.vertical, Space.xs)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel(
                Text(
                  "View creator @\(generator.creator.handle.description)",
                  comment: "Accessibility label for tapping the feed creator link — variable is the creator's handle"
                )
              )
              .accessibilityIdentifier("feedScreen.creatorLink")

              if let likesText = likesMetadataText {
                Text(verbatim: "·")
                  .appFont(AppTextRole.footnote)
                  .foregroundStyle(catbirdTheme.text(.tertiary))
                  .accessibilityHidden(true)
                Text(likesText)
                  .appFont(AppTextRole.footnote)
                  .foregroundStyle(catbirdTheme.text(.tertiary))
                  .lineLimit(1)
              }
            }
          }

          if showsLibraryStatus {
            FeedLibraryStatusFeedback(uri: uri, showsEducation: true)
          }

          if let error = metadata.error, metadata.generator == nil {
            Text(error)
              .appFont(AppTextRole.caption)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
            Button("Try Again", action: onRetry)
              .buttonStyle(.catbird(.quiet, size: .sm))
              .disabled(metadata.isLoading)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.screenMargin)
        .padding(.bottom, Space.sm)

        CatbirdHairline(extent: .fullWidth)
      }
    }
  }

  private var likesMetadataText: String? {
    let likes = metadata.displayedLikeCount
    guard likes > 0 else { return nil }
    if likes < 1_000 {
      return String(
        localized: "\(likes) likes",
        comment: "Feed like count shown beside creator attribution — variable is the number of likes"
      )
    }
    let formattedLikes = FeedCountFormatter.compact(likes)
    return String(
      localized: "\(formattedLikes) likes",
      comment: "Abbreviated feed like count shown beside creator attribution — variable is compact count like 1.2K"
    )
  }
}

/// The feed name is a large title on iOS, matching subscribed feeds on Home.
private struct FeedScreenTitleDisplayMode: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.large)
    #else
    content.toolbarTitleDisplayMode(.inline)
    #endif
  }
}

// MARK: - FeedHeaderInjector

struct FeedHeaderInjector: ViewModifier {
  let header: AnyView?

  func body(content: Content) -> some View {
    content
      .environment(\.feedHeaderView, header)
  }
}

extension EnvironmentValues {
  @Entry var feedHeaderView: AnyView? = nil
}

#if DEBUG
#Preview("FeedScreen") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    FeedScreen(
      path: $path,
      uri: #atURI("at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot")
    )
  }
  .previewWithAuthenticatedState()
}
#endif
