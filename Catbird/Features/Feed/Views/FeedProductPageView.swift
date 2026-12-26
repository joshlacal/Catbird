import Petrel
import SwiftUI

/// App Store-style Product Page for an ATProto feed generator: its picture, name and creator,
/// what it is for, the Add, Open and Like actions, an interactive four-cell metadata strip
/// (likes, posting pace, creator, category), and live interactive posts in grid or list mode.
struct FeedProductPageView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.catbirdTheme) private var theme

  let feed: AppBskyFeedDefs.GeneratorView
  let preview: FeedDiscoveryPreviewModel
  @Binding var path: NavigationPath
  let onOpen: (AppBskyFeedDefs.GeneratorView) -> Void
  var onSelectCategory: ((FeedDiscoveryCategory) -> Void)?

  @State private var retryGeneration = 0
  @State private var previewStyle: PreviewDisplayStyle = .grid
  @State private var isVelocityExpanded = false
  @State private var isLiking = false
  @State private var liked = false
  @State private var likeURI: ATProtocolURI?
  @State private var didSeedViewerLike = false
  @State private var countIncludesViewerLike = false
  @State private var isShowingReportSheet = false

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: reduceMotion)
  }

  private enum PreviewDisplayStyle: String, CaseIterable, Identifiable {
    case grid, list
    var id: String { rawValue }
  }

  private var displayedLikeCount: Int {
    let base = max(0, (feed.likeCount ?? 0) - (countIncludesViewerLike ? 1 : 0))
    return base + (liked ? 1 : 0)
  }

  private var category: FeedDiscoveryCategory? { FeedDiscoveryCategoryClassifier.primaryCategory(for: feed) }

  private var shareURL: URL? {
    guard let rkey = feed.uri.recordKey else { return nil }
    return URL(string: "https://bsky.app/profile/\(feed.creator.handle.description)/feed/\(rkey)")
  }

  private var isPreviewForThisFeed: Bool { preview.selectedFeedURI == feed.id }

  private var velocityEstimate: FeedVelocityEstimate? {
    guard isPreviewForThisFeed else { return nil }
    switch preview.state {
    case .loaded:
      return FeedVelocityEstimator.estimate(from: preview.posts)
    case .empty, .filtered:
      return .empty
    case .idle, .loading, .failed:
      return nil
    }
  }

  private var postingPaceSummary: FeedPostingPaceSummary {
    guard isPreviewForThisFeed, preview.state == .loaded else { return .empty }
    return FeedVelocityEstimator.postingPace(from: preview.posts)
  }

  /// Still waiting for the posts the pace is worked out from.
  private var isMeasuringPace: Bool {
    guard isPreviewForThisFeed else { return true }
    switch preview.state {
    case .idle, .loading: return true
    case .loaded, .empty, .filtered, .failed: return false
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.xl) {
        headerSection
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.md)

        VStack(alignment: .leading, spacing: Space.md) {
          FeedProductFacts(
            likeCount: displayedLikeCount, liked: liked, isLiking: isLiking,
            pace: velocityEstimate, isMeasuringPace: isMeasuringPace, isVelocityExpanded: isVelocityExpanded,
            creatorHandle: feed.creator.handle.description, category: category,
            onToggleLike: toggleLike,
            onToggleVelocity: {
              Motion.withAnimation(.enter, reduceMotion: effectiveReduceMotion) { isVelocityExpanded.toggle() }
            },
            onSelectCreator: { path.append(NavigationDestination.profile(feed.creator.did.didString())) },
            onSelectCategory: onSelectCategory
          )
          if isVelocityExpanded {
            FeedPostingPaceChart(summary: postingPaceSummary, isLoading: isMeasuringPace)
              .padding(Space.md)
              .catbirdCard(.embed)
              .catbirdTransition(.opacity)
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .catbirdAnimation(.enter, value: isVelocityExpanded)

        livePreviewSection
      }
      .padding(.bottom, Space.x3l)
      .catbirdMeasure(.wide)
    }
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle(feed.displayName)
    .modifier(FeedProductInlineNavigationBar())
    .toolbar { ToolbarItem(placement: .primaryAction) { moreMenu } }
    .accessibilityIdentifier("feed.product.page.\(feed.id)")
    .task(id: PreviewLoadKey(feedID: feed.id, retry: retryGeneration)) {
      seedViewerLike()
      await preview.load(feed: feed, forceRefresh: retryGeneration > 0)
    }
    .sheet(isPresented: $isShowingReportSheet) {
      if let client = appState.atProtoClient {
        let reportingService = ReportingService(client: client)
        let subject = reportingService.createFeedSubject(uri: feed.uri, cid: feed.cid)
        ReportFormView(
          reportingService: reportingService,
          subject: subject,
          contentDescription: String(
            localized: "Feed: \(feed.displayName)",
            comment: "Report sheet target description for a custom feed — variable is the feed display name"
          )
        )
      }
    }
  }

  private var headerSection: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      HStack(alignment: .center, spacing: Space.lg) {
        FeedArtwork(feed: feed, size: AvatarSize.xl)
        VStack(alignment: .leading, spacing: 0) {
          Text(feed.displayName)
            .appFont(AppTextRole.prominentHeading)
            .foregroundStyle(theme.text(.primary))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
          creatorLink
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      descriptionText
      let actionLayout = dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
        : AnyLayout(HStackLayout(alignment: .center, spacing: Space.sm))
      actionLayout {
        FeedLibraryButton(
          feed: feed, size: .regular, onOpen: { self.onOpen(self.feed) }, showsStatus: true, showsEducation: true)
          .id(feed.id)
        Button { self.onOpen(self.feed) } label: {
          Label("Open Feed", systemImage: "arrow.up.forward")
        }
        .buttonStyle(.catbird(.primary, size: .md))
        .accessibilityIdentifier("feed.discovery.open")
        if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
        CatbirdIconButton(
          systemImage: liked ? "heart.fill" : "heart",
          label: liked ? Text("Unlike feed") : Text("Like feed"),
          kind: liked ? .tonal : .muted,
          size: .md,
          isLoading: isLiking
        ) {
          self.toggleLike()
        }
        .accessibilityIdentifier("feed.product.like")
      }
    }
  }

  private var creatorLink: some View {
    NavigationLink(value: NavigationDestination.profile(feed.creator.did.didString())) {
      Label {
        Text(verbatim: "@\(feed.creator.handle.description)")
          .lineLimit(1)
      } icon: {
        Image(systemName: "chevron.forward")
      }
      .labelStyle(DisclosureLinkLabelStyle())
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(theme.accentText)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("View creator @\(feed.creator.handle.description)")
    .accessibilityIdentifier("feed.product.creatorLink")
  }

  @ViewBuilder
  private var descriptionText: some View {
    if let description = feed.description?.trimmingCharacters(in: .whitespacesAndNewlines),
      !description.isEmpty
    {
      Text(description)
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .catbirdMeasure(.prose, alignment: .leading)
    } else {
      Text("This feed has no description.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
  }

  private var livePreviewSection: some View {
    let headerLayout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Space.sm))
    return VStack(alignment: .leading, spacing: Space.md) {
      headerLayout {
        Text("Live Preview")
          .appFont(AppTextRole.sectionHeading)
          .accessibilityAddTraits(.isHeader)

        if !dynamicTypeSize.isAccessibilitySize {
          Spacer(minLength: Space.sm)
        }

        HStack(spacing: Space.sm) {
          Picker("Preview Layout", selection: $previewStyle) {
            Image(systemName: "square.grid.2x2").tag(PreviewDisplayStyle.grid)
              .accessibilityLabel("Grid")
            Image(systemName: "list.bullet").tag(PreviewDisplayStyle.list)
              .accessibilityLabel("List")
          }
          .pickerStyle(.segmented)
          .fixedSize()
          .accessibilityIdentifier("feed.product.previewLayoutPicker")

          CatbirdIconButton(
            systemImage: "arrow.clockwise",
            label: "Refresh preview",
            kind: .quiet,
            size: .sm
          ) {
            self.retryGeneration += 1
          }
        }
      }
      .padding(.horizontal, Space.lg)

      previewBody
    }
    .accessibilityIdentifier("feed.product.livePreview")
  }

  private struct PreviewLoadKey: Hashable {
    let feedID: String
    let retry: Int
  }
}

extension FeedProductPageView {
  @ViewBuilder
  private var previewBody: some View {
    if !isPreviewForThisFeed {
      loadingPreviewPlaceholder
    } else {
      switch preview.state {
      case .idle, .loading:
        loadingPreviewPlaceholder
      case .empty:
        ContentUnavailableView(
          "No recent posts",
          systemImage: "text.bubble",
          description: Text("Try another feed or check back later.")
        )
        .padding(.horizontal, Space.screenMargin)
      case .filtered:
        ContentUnavailableView(
          "No posts to preview",
          systemImage: "eye.slash",
          description: Text("Your moderation and content settings hide the available posts.")
        )
        .padding(.horizontal, Space.screenMargin)
      case .failed(let message):
        ErrorStateView(message: message, style: .compact, retryAction: { retryGeneration += 1 })
          .padding(.horizontal, Space.screenMargin)
      case .loaded:
        switch previewStyle {
        case .grid:
          screenshotWaterfall(posts: Array(preview.posts.prefix(10)))
        case .list:
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(preview.posts, id: \.id) { post in
              VStack(spacing: 0) {
                EnhancedFeedPost(
                  feedViewPost: post,
                  path: CatbirdNavigationPath.bridging(to: $path),
                  isReadOnly: false
                )
                .padding(.horizontal, Space.sm)
                CatbirdHairline()
              }
            }
          }
        }
      }
    }
  }

  private var loadingPreviewPlaceholder: some View {
    ProgressView("Loading live posts…").padding(.vertical, Space.x4l).frame(maxWidth: .infinity)
  }

  /// Two-column masonry (same packing as the GIF picker) so every tile is fully visible and
  /// tiles of different heights interlock instead of being clipped by a horizontal pager.
  private func screenshotWaterfall(posts: [AppBskyFeedDefs.FeedViewPost]) -> some View {
    MasonryLayout(columns: dynamicTypeSize.isAccessibilitySize ? 1 : 2, spacing: Space.md) {
      ForEach(posts, id: \.id) { post in
        FeedPreviewScreenshotCard(post: post) {
          path.append(NavigationDestination.post(post.post.uri))
        }
      }
    }
    .padding(.horizontal, Space.lg)
  }

  private var moreMenu: some View {
    Menu {
      Button {
        toggleLike()
      } label: {
        Label(liked ? "Unlike Feed" : "Like Feed", systemImage: liked ? "heart.fill" : "heart")
      }
      .disabled(isLiking)
      if let shareURL {
        ShareLink(item: shareURL) { Label("Share Feed", systemImage: "square.and.arrow.up") }
      }
      Button(role: .destructive) {
        PlatformHaptics.light()
        isShowingReportSheet = true
      } label: {
        Label("Report Feed", systemImage: "exclamationmark.circle")
      }
    } label: {
      Image(systemName: "ellipsis.circle").accessibilityLabel("More options")
    }
  }

  private func seedViewerLike() {
    guard !didSeedViewerLike else { return }
    if let uri = feed.viewer?.like {
      liked = true
      likeURI = uri
      countIncludesViewerLike = true
    }
    didSeedViewerLike = true
  }

  private func toggleLike() {
    guard !isLiking else { return }
    Task { @MainActor in
      isLiking = true
      defer { isLiking = false }
      if liked {
        guard let existingURI = likeURI else { return }
        if await FeedLikeService.unlike(likeURI: existingURI, appState: appState) {
          liked = false
          likeURI = nil
        }
      } else {
        let result = await FeedLikeService.like(feed: feed, appState: appState)
        if result.succeeded {
          liked = true
          likeURI = result.uri
        }
      }
    }
  }
}

private struct FeedProductInlineNavigationBar: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
