//
//  VideoFeedView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/24/26.
//

import AVFoundation
import Petrel
import Observation
import SwiftUI

/// Dedicated edge-to-edge vertical video feed presenting full-screen playable video posts from the canonical 'thevids' generator.
public struct VideoFeedView: View {
  /// Canonical public Bluesky video feed generator URI
  public static let thevidsURI = "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/thevids"

  public let feedURI: String
  public let initialPost: AppBskyFeedDefs.PostView?
  @Binding var path: CatbirdNavigationPath

  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  @State private var playerPool = VideoFeedPlayerPool()
  @State private var playbackIntent = VideoFeedPlaybackIntent()
  @State private var items: [VideoFeedItem] = []
  @State private var activeItemID: String?
  @State private var isVisible = false
  @State private var cursor: String?
  @State private var pagination = VideoFeedPaginationCoordinator()
  @State private var isInitialLoading: Bool = true
  @State private var didLoadInitialFeed = false
  @State private var initialLoadAttempt = 0
  @State private var initialLoadRequestID: UUID?
  @State private var hasMore: Bool = true
  @State private var errorMessage: String?
  @State private var resolvedFeedTitle: String?
  /// Explicit Show taps, each for the cause set shown at the time. A player
  /// that appears because nothing covers the item is not a reveal, so a policy
  /// that starts covering a playing video covers it (`ModerationRevealState`).
  @State private var revealedItems: [VideoFeedItem.RevealIdentity: [ModerationCauseKey]] = [:]
  private var feedLoader: (@MainActor (String?) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?))?
  private var contentVisibilityObserver: ((VideoFeedItem) -> Void)?
  @Environment(\.moderationPolicy) private var moderationPolicy

  init(
    feedURI: String = VideoFeedView.thevidsURI,
    initialPost: AppBskyFeedDefs.PostView? = nil,
    path: Binding<CatbirdNavigationPath>? = nil
  ) {
    self.feedURI = feedURI
    self.initialPost = initialPost
    self._path = path ?? .constant(CatbirdNavigationPath())
  }

  /// Exercise the production fetch/publication/remount path with local players.
  init(
    initialPost: AppBskyFeedDefs.PostView,
    playerPool: VideoFeedPlayerPool,
    playbackIntent: VideoFeedPlaybackIntent? = nil,
    feedLoader: @escaping @MainActor (String?) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?),
    contentVisibilityObserver: @escaping (VideoFeedItem) -> Void
  ) {
    self.init(initialPost: initialPost)
    self._playerPool = State(initialValue: playerPool)
    self._playbackIntent = State(initialValue: playbackIntent ?? VideoFeedPlaybackIntent())
    self.feedLoader = feedLoader
    self.contentVisibilityObserver = contentVisibilityObserver
  }
  public var body: some View {
    ZStack {
      CatbirdScrim.backdrop.ignoresSafeArea()

      if items.isEmpty {
        VideoFeedEmptyState(isLoading: isInitialLoading, errorMessage: errorMessage) {
          initialLoadAttempt += 1
        }
        .catbirdForcedDarkTheme()
      } else {
        VideoFeedPager(items: items, selection: $activeItemID) { item, size in
          if let index = items.firstIndex(where: { $0.id == item.id }) {
            VideoFeedItemView(
              item: item,
              index: index,
              pageSize: size,
              isActive: item.id == activeItemID,
              isRevealed: isItemEligibleForPlayback(item),
              attachesPlayer: abs(index - activeIndex) <= 1,
              playerPool: playerPool,
              onContentVisible: { playerDidAppear(for: item) },
              onRevealRequested: { revealItem(item) },
              onConceal: { concealItem(item) },
              onPlaybackToggle: { togglePlayback(for: item) },
              onPlaybackRetry: { retryPlayback(for: item) },
              moderation: item.moderation(policy: moderationPolicy),
              onProfileTap: { did in
                path.append(NavigationDestination.profile(did))
              },
              onPostTap: { uri in
                path.append(NavigationDestination.post(uri))
              },
              onPostHidden: { hiddenURI in
                items.removeAll { $0.post.uri.uriString() == hiddenURI }
                if !items.contains(where: { $0.id == activeItemID }) {
                  activeItemID = items.first?.id
                }
                updatePlaybackForActiveIndex(activeIndex)
              }
            )
          }
        }
      }
    }
    .overlay(alignment: .top) {
      navigationControls
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if !items.isEmpty, let error = errorMessage ?? pagination.errorMessage {
        VideoFeedErrorBanner(message: error) {
          if errorMessage != nil {
            initialLoadAttempt += 1
          } else {
            requestNextPageIfNeeded(retrying: true)
          }
        }
        .catbirdForcedDarkTheme()
      }
    }
    .modifier(VideoFeedNavigationModifier())
    .task(id: feedURI) {
      await loadFeedTitle()
    }
    .task(id: initialLoadAttempt) {
      if !didLoadInitialFeed {
        let requestID = UUID()
        initialLoadRequestID = requestID
        await loadInitialFeed(requestID: requestID)
      } else {
        updatePlaybackForActiveIndex(activeIndex)
      }
    }
    .onAppear {
      isVisible = true
      if !items.isEmpty {
        updatePlaybackForActiveIndex(activeIndex)
        requestNextPageIfNeeded()
      }
    }
    .onChange(of: activeItemID) { _, _ in
      updatePlaybackForActiveIndex(activeIndex)
      requestNextPageIfNeeded()
    }
    .onChange(of: playbackIntent.isPlaybackRequested) { _, _ in
      updatePlaybackForActiveIndex(activeIndex)
    }
    .onChange(of: moderationPolicy) { _, _ in
      // A new policy re-filters the loaded items and re-evaluates playback.
      publishItems(items)
    }
    .onChange(of: isCoveredByAppLock) {
      updatePlaybackForActiveIndex(activeIndex)
    }
    .onChange(of: scenePhase) { previous, phase in
      if phase == .active {
        if isVisible {
          updatePlaybackForActiveIndex(activeIndex)
        }
      } else if previous == .active {
        playerPool.pauseAll()
      }
    }
    .onDisappear {
      isVisible = false
      initialLoadRequestID = nil
      pagination.cancel()
      playerPool.pauseAll()
    }
  }

  /// App Lock keeps the feed mounted under its cover.
  private var isCoveredByAppLock: Bool {
    AppStateManager.shared.appLock.isLocked
  }

  private var activeIndex: Int {
    items.firstIndex(where: { $0.id == activeItemID }) ?? 0
  }

  private var displayFeedTitle: String {
    if let title = resolvedFeedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      return title
    }
    if let cached = appState.feedGeneratorInfoCache.generator(for: feedURI)?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
       !cached.isEmpty {
      return cached
    }
    if feedURI == Self.thevidsURI {
      return String(localized: "The Vids", comment: "Default display title for Bluesky's canonical video feed")
    }
    return String(localized: "Videos", comment: "Fallback display title for a custom video feed")
  }

  private var navigationControls: some View {
    VideoFeedNavigationControls(
      title: displayFeedTitle,
      isMuted: playerPool.isMuted,
      onBack: { dismiss() },
      onMute: { playerPool.toggleMute() }
    )
  }

  private func loadFeedTitle() async {
    if let cached = appState.feedGeneratorInfoCache.generator(for: feedURI)?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
       !cached.isEmpty {
      resolvedFeedTitle = cached
      return
    }
    guard let client = appState.atProtoClient,
          let uri = try? ATProtocolURI(uriString: feedURI) else { return }
    do {
      let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
      guard response.responseCode == 200, let generator = response.data?.view else { return }
      appState.feedGeneratorInfoCache.store(generator, forFeedURI: feedURI)
      let name = generator.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      if !name.isEmpty {
        resolvedFeedTitle = name
      }
    } catch {
      // Fallback title remains shown
    }
  }

  private func loadInitialFeed(requestID: UUID) async {
    isInitialLoading = true
    errorMessage = nil
    defer {
      if initialLoadRequestID == requestID { isInitialLoading = false }
    }
    // The tapped post is already loaded. Show it before fetching a feed whose
    // first page may have changed or no longer contain that video.
    if items.isEmpty {
      items = VideoFeedItem.initialItems(startingAt: initialPost, feedPosts: [])
      activeItemID = items.first?.id
      updatePlaybackForActiveIndex(activeIndex)
    }

    do {
      let (feedPosts, nextCursor) = try await fetchFeedPage(cursor: nil)

      let parsedItems = VideoFeedItem.initialItems(startingAt: initialPost, feedPosts: feedPosts)
      try Task.checkCancellation()
      guard initialLoadRequestID == requestID else { return }
      publishItems(parsedItems)
      self.cursor = nextCursor
      self.hasMore = nextCursor != nil && !feedPosts.isEmpty
      self.isInitialLoading = false
      self.didLoadInitialFeed = true

      requestNextPageIfNeeded()
    } catch is CancellationError {
      // SwiftUI owns the initial request and cancels it when leaving or retrying.
    } catch {
      if initialLoadRequestID == requestID, !Task.isCancelled {
        self.errorMessage = (error as? FeedError)?.errorDescription
          ?? UserFacingError.message(for: error, action: "load videos")
      }
    }
  }

  private func requestNextPageIfNeeded(retrying: Bool = false) {
    guard isVisible, !isInitialLoading, hasMore,
          retrying || activeIndex >= items.count - 3,
          let currentCursor = cursor else { return }
    pagination.request(retrying: retrying, operation: {
      try await self.loadNextPage(cursor: currentCursor)
    }, onSuccess: {
      // A filtered or overlapping page can contain no new videos. Continue only
      // after a successful request with a new cursor, never after a failure.
      self.requestNextPageIfNeeded()
    })
  }

  private func loadNextPage(cursor currentCursor: String) async throws {
    let (feedPosts, nextCursor) = try await fetchFeedPage(cursor: currentCursor)
    // Even a transport that finishes after cancellation cannot publish an old
    // page over the new visible screen's request.
    try Task.checkCancellation()
    publishItems(VideoFeedItem.merging(items, with: feedPosts))
    if activeItemID == nil { activeItemID = items.first?.id }
    self.cursor = nextCursor
    self.hasMore = nextCursor != nil && nextCursor != currentCursor && !feedPosts.isEmpty
  }

  private func fetchFeedPage(cursor: String?) async throws -> ([AppBskyFeedDefs.FeedViewPost], String?) {
    if let feedLoader { return try await feedLoader(cursor) }
    guard let client = appState.atProtoClient else { throw PostViewModel.PostViewModelError.missingClient }
    let uri = try ATProtocolURI(uriString: feedURI)
    return try await FeedManager(client: client).fetchFeed(fetchType: .feed(uri), cursor: cursor)
  }

  private func publishItems(_ refreshed: [VideoFeedItem]) {
    // Items the policy filters from lists are skipped (`contentList` filter).
    let visible = refreshed.filter { !$0.moderation(policy: moderationPolicy).isFilteredFromList }
    let visibleIdentities = Set(visible.map(\.revealIdentity))
    let cleaned = revealedItems.filter { visibleIdentities.contains($0.key) }
    if cleaned != revealedItems {
      revealedItems = cleaned
    }
    items = visible
    if !items.contains(where: { $0.id == activeItemID }) {
      activeItemID = items.first?.id
    }
    // Reevaluate/evict before rebuilding the cover. Temporary holds and
    // stream replacement do not erase the selected video's requested playback.
    updatePlaybackForActiveIndex(activeIndex)
  }

  /// A covered item (`contentView` or `contentMedia` blur) must not autoplay,
  /// prewarm or play audio until the viewer shows it, and a reveal counts only
  /// for the causes it was given: a policy that changes them covers the item.
  /// A cover the viewer may no longer override (adult content turned off after
  /// the reveal) covers the item again even with the same causes.
  private func isItemEligibleForPlayback(_ item: VideoFeedItem) -> Bool {
    let moderation = item.moderation(policy: moderationPolicy)
    guard moderation.concealsPlayback else { return true }
    return !moderation.playback.noOverride
      && revealedItems[item.revealIdentity] == moderation.playback.blurs.map(\.key)
  }

  /// The viewer tapped Show on the cover.
  private func revealItem(_ item: VideoFeedItem) {
    guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
    let blurs = item.moderation(policy: moderationPolicy).playback.blurs.map(\.key)
    guard revealedItems[item.revealIdentity] != blurs else { return }
    revealedItems[item.revealIdentity] = blurs
    if item.id == activeItemID {
      playbackIntent.select(item.id)
      playbackIntent.setPlaybackRequested(true, for: item.id)
      updatePlaybackForActiveIndex(index)
    } else {
      updatePrewarming(for: activeIndex)
    }
  }

  /// A player attached because nothing covers the item or the viewer showed
  /// it. A pending request resumes, while an explicit pause stays paused; the
  /// snapshot check rejects old preference callbacks.
  private func playerDidAppear(for item: VideoFeedItem) {
    guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
    if item.id == activeItemID {
      playbackIntent.select(item.id)
      updatePlaybackForActiveIndex(index)
    }
    contentVisibilityObserver?(item)
  }

  /// The viewer tapped Hide, or the player detached (scrolled out of the
  /// attached range, or covered by a new policy).
  private func concealItem(_ item: VideoFeedItem) {
    guard revealedItems[item.revealIdentity] != nil else { return }
    revealedItems[item.revealIdentity] = nil
    guard let index = items.firstIndex(where: { $0.id == item.id }),
          index == activeIndex, !isItemEligibleForPlayback(items[index]) else { return }
    playerPool.pauseAll()
  }

  private func updatePlaybackForActiveIndex(_ index: Int) {
    playbackIntent.select(activeItemID)
    guard isVisible, scenePhase == .active, !isCoveredByAppLock, items.indices.contains(index),
          items[index].id == activeItemID else {
      playerPool.pauseAll()
      return
    }
    updatePrewarming(for: index)
    if playbackIntent.requestsPlayback(for: items[index].id), isItemEligibleForPlayback(items[index]) {
      playerPool.play(feedIndex: index)
    } else {
      playerPool.pauseAll()
    }
  }

  private func togglePlayback(for item: VideoFeedItem) {
    guard isVisible, scenePhase == .active, item.id == activeItemID,
          items.contains(where: { $0.id == item.id }),
          isItemEligibleForPlayback(item) else { return }
    if !playerPool.wantsPlayback && playerPool.playbackState == .failed {
      retryPlayback(for: item)
      return
    }
    playbackIntent.select(item.id)
    playbackIntent.setPlaybackRequested(!playerPool.wantsPlayback, for: item.id)
    updatePlaybackForActiveIndex(activeIndex)
  }

  private func retryPlayback(for item: VideoFeedItem) {
    guard isVisible, scenePhase == .active, item.id == activeItemID,
          items.contains(where: { $0.id == item.id }),
          isItemEligibleForPlayback(item) else { return }
    playbackIntent.select(item.id)
    playbackIntent.setPlaybackRequested(true, for: item.id)
    playerPool.retry(feedIndex: activeIndex)
  }

  private func updatePrewarming(for index: Int) {
    guard isVisible, scenePhase == .active, !items.isEmpty, items.indices.contains(index) else { return }
    let window = max(0, index - 1)...min(items.count - 1, index + 1)
    let prewarmTargets = window.compactMap { i -> (index: Int, url: URL)? in
      let item = items[i]
      guard isItemEligibleForPlayback(item) else { return nil }
      return (index: i, url: item.playlistURL)
    }
    playerPool.prewarm(activeIndex: index, items: prewarmTargets)
  }
}

private struct VideoFeedEmptyState: View {
  let isLoading: Bool
  let errorMessage: String?
  let onRetry: () -> Void

  var body: some View {
    if isLoading {
      VStack(spacing: Space.lg) {
        ProgressView()
          .tint(CatbirdScrim.inkPrimary)
        Text("Loading Video Feed…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
      }
    } else if let error = errorMessage {
      VStack(spacing: Space.lg) {
        Image(systemName: "exclamationmark.triangle")
          .appFont(AppTextRole.largeTitle)
          .foregroundStyle(CatbirdScrim.inkSecondary)

        Text(error)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)

        Button("Retry", action: onRetry)
          .buttonStyle(.catbird(.glass, size: .md))
          .catbirdForcedDarkTheme()
      }
    } else {
      VStack(spacing: Space.md) {
        Image(systemName: "video.slash")
          .appFont(AppTextRole.largeTitle)
          .foregroundStyle(CatbirdScrim.inkMuted)
        Text("No videos found")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(CatbirdScrim.inkSecondary)
      }
    }
  }
}

// MARK: - Paging geometry

/// The page and the scroll snap use the same safe container. Only the black
/// backdrop extends behind system bars; video controls never borrow their space.
struct VideoFeedPager<Item: Identifiable, Page: View>: View {
  let items: [Item]
  @Binding var selection: Item.ID?
  @ViewBuilder let page: (Item, CGSize) -> Page

  var body: some View {
    ScrollView(.vertical) {
      LazyVStack(spacing: 0) {
        ForEach(items) { item in
          // Match the scroll view's visible page after bars and safe areas resize.
          GeometryReader { bounds in
            page(item, bounds.size)
              .frame(width: bounds.size.width, height: bounds.size.height)
          }
          .containerRelativeFrame([.horizontal, .vertical])
          .clipped()
          .id(item.id)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.paging)
    .scrollPosition(id: $selection, anchor: .top)
    .scrollIndicators(.hidden)
    .modifier(VideoFeedScrollEdges())
    .clipped()
  }
}

private struct VideoFeedScrollEdges: ViewModifier {
  func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      content.scrollEdgeEffectHidden(true, for: .all)
    } else {
      content
    }
  }
}

struct VideoFeedNavigationModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .tabBar)
    #else
      content.toolbar(.hidden, for: .windowToolbar)
    #endif
  }
}

private struct VideoFeedErrorBanner: View {
  let message: String
  let onRetry: () -> Void

  var body: some View {
    HStack(spacing: Space.md) {
      Text(message)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(CatbirdScrim.inkPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Retry", action: onRetry)
        .buttonStyle(.catbird(.glass, size: .sm))
        .accessibilityIdentifier("videoLoadMoreRetry")
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
    .catbirdGlass(.regular, in: Radius.lg.shape)
    .padding(.horizontal, Space.lg)
    .padding(.bottom, Space.sm)
  }
}

// MARK: - Single Video Item View

private struct VideoFeedItemView: View {
  let item: VideoFeedItem
  let index: Int
  let pageSize: CGSize
  let isActive: Bool
  /// The player is shown: nothing covers the item, or the viewer showed it.
  let isRevealed: Bool
  let attachesPlayer: Bool
  let playerPool: VideoFeedPlayerPool
  let onContentVisible: () -> Void
  let onRevealRequested: () -> Void
  let onConceal: () -> Void
  let onPlaybackToggle: () -> Void
  let onPlaybackRetry: () -> Void
  let moderation: VideoFeedItemModeration
  let onProfileTap: (String) -> Void
  let onPostTap: (ATProtocolURI) -> Void
  var onPostHidden: ((String) -> Void)? = nil
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @State private var actions: VideoFeedPostActions?
  @State private var contextMenuViewModel: PostContextMenuViewModel?
  @State private var shareDestination: PostShareDestination?
  @State private var showingReportSheet = false
  @State private var showingMuteUserConfirmation = false
  @State private var isCaptionExpanded = false

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var postText: String {
    if let postRecord = item.post.record.decoded(AppBskyFeedPost.self) {
      return postRecord.text
    }
    return ""
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      CatbirdScrim.backdrop
      Group {
        if !isRevealed {
          // No player is attached while covered, so nothing prewarms or plays.
          VideoFeedModerationCover(ui: moderation.playback, onShow: onRevealRequested)
            .catbirdForcedDarkTheme()
        } else {
          ZStack {
            if attachesPlayer {
              PlayerLayerView(
                player: playerPool.player(for: index),
                gravity: .resizeAspect,
                shouldLoop: false,
                pausesOnDismantle: false,
                clampsForwardBuffer: false
              )
              .onAppear(perform: onContentVisible)
              .onDisappear(perform: onConceal)
            }

            Button(action: onPlaybackToggle) {
              Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isActive)
            .accessibilityLabel(playerPool.wantsPlayback ? "Pause video" : "Play video")

          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .topTrailing) {
            if moderation.concealsPlayback {
              Button(action: onConceal) {
                Label("Hide", systemImage: "eye.slash")
              }
              .buttonStyle(.catbird(.glass, size: .sm))
              .catbirdForcedDarkTheme()
              .padding(.top, ControlHeight.minHitTarget + Space.lg)
              .padding(.trailing, Space.lg)
              .accessibilityHint("Covers the video again")
            }
          }
        }
      }
      .id(item.revealIdentity)
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      CatbirdScrim.bottomGradient
        .allowsHitTesting(false)

      VideoFeedPageOverlays(
        status: {
          if isActive && isRevealed {
            VideoFeedPlaybackStatus(state: playerPool.playbackState, onRetry: onPlaybackRetry)
          }
        },
        footer: { footer }
      )
      .catbirdForcedDarkTheme()
    }
    .clipped()
    .task(id: appState.userDID) {
      let model = VideoFeedPostActions(post: item.post, appState: appState)
      actions = model
      contextMenuViewModel = PostContextMenuViewModel(appState: appState, post: item.post)
      defer { model.invalidate() }
      await model.observe()
    }
    .onChange(of: isActive) { _, active in
      if !active {
        actions?.cancel()
        isCaptionExpanded = false
      }
    }
    .onDisappear {
      actions?.cancel()
      actions = nil
      contextMenuViewModel = nil
    }
    .postShareSheet(destination: $shareDestination, post: EquatableBox(item.post), appState: appState)
    .sheet(isPresented: $showingReportSheet) {
      if let client = appState.atProtoClient, let menuVM = contextMenuViewModel {
        let reportingService = ReportingService(client: client)
        ReportFormView(
          reportingService: reportingService,
          subject: menuVM.createReportSubject(),
          contentDescription: menuVM.getReportDescription()
        )
      }
    }
    .alert("Mute User", isPresented: $showingMuteUserConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Mute", role: .destructive) {
        Task { await contextMenuViewModel?.muteUser() }
      }
    } message: {
      Text("Mute @\(item.post.author.handle)? You won’t see their posts and replies in your feeds.")
    }
    .alert("Action unsuccessful", isPresented: Binding(
      get: { actions?.errorMessage != nil },
      set: { if !$0 { actions?.errorMessage = nil } }
    )) {
      Button("OK", role: .cancel) { actions?.errorMessage = nil }
    } message: {
      Text(actions?.errorMessage ?? "")
    }
  }

  /// The caption is part of the post body: a `contentView` cover hides it with
  /// the player until the viewer shows the item.
  private var showsCaption: Bool {
    !postText.isEmpty && (isRevealed || !moderation.concealsCaption)
  }

  private var footer: some View {
    VideoFeedOverlayControls(
      pageSize: pageSize,
      hasCaption: showsCaption,
      author: { author(compact: $0) },
      caption: { postCaption(lines: $0) },
      actions: { actionControls(horizontal: $0) },
      progress: {
        VideoFeedProgressSlot(
          progress: playerPool.progress,
          pool: playerPool,
          index: index,
          isActive: isActive
        )
      }
    )
  }
  private func author(compact: Bool) -> some View {
    Button { onProfileTap(item.post.author.did.didString()) } label: {
      HStack(spacing: Space.sm) {
        // Drawn through the engine's `avatar` context: a moderated author keeps
        // the neutral placeholder and no image is requested.
        AsyncProfileImage(
          url: item.post.author.finalAvatarURL(),
          displayName: item.post.author.displayName,
          handle: item.post.author.handle.description,
          size: AvatarSize.md,
          did: item.post.author.did.didString(),
          labels: item.post.author.labels
        )
        .frame(width: AvatarSize.md, height: AvatarSize.md)
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(item.post.author.displayName ?? item.post.author.handle.description)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .lineLimit(1)
          if !compact {
            Text(verbatim: "@\(item.post.author.handle)")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(CatbirdScrim.inkSecondary)
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func postCaption(lines: Int) -> some View {
    if isCaptionExpanded {
      expandedCaptionBlock
    } else {
      Button {
        Motion.withAnimation(Motion.enter, reduceMotion: effectiveReduceMotion) {
          isCaptionExpanded = true
        }
      } label: {
        Text(postText)
          .appFont(AppTextRole.subheadline)
          .lineLimit(lines)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Expands caption")
    }
  }

  private var expandedCaptionBlock: some View {
    // This view owns the sheet presenters, so its environment follows the app.
    // Resolve only the caption colors against the video backdrop.
    let captionTheme = CatbirdThemeColors.resolve(
      colorScheme: .dark,
      darkThemeMode: theme.darkThemeMode,
      accent: theme.accentOption,
      isHighContrast: theme.isHighContrast
    )
    let maxCaptionHeight = min(max(pageSize.height * 0.32, ControlHeight.lg * 2), 220)
    return VStack(alignment: .leading, spacing: Space.xs) {
      ViewThatFits(in: .vertical) {
        captionCollapseButton
        ScrollView(.vertical) {
          captionCollapseButton
        }
        .scrollIndicators(.hidden)
      }
      .frame(maxHeight: maxCaptionHeight)

      Button {
        onPostTap(item.post.uri)
      } label: {
        Text("View thread")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(captionTheme.accentText)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("videoViewThread")
      .accessibilityHint("Opens the thread")
    }
    .padding(Space.md)
    .background(CatbirdScrim.captionBackdrop, in: Radius.md.shape)
    .overlay(Radius.md.shape.strokeBorder(captionTheme.border(.subtle), lineWidth: 1))
    .catbirdTransition(.opacity)
  }

  private var captionCollapseButton: some View {
    Button {
      Motion.withAnimation(Motion.enter, reduceMotion: effectiveReduceMotion) {
        isCaptionExpanded = false
      }
    } label: {
      Text(postText)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(CatbirdScrim.inkPrimary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Collapses caption")
  }

  private var isOwnPost: Bool {
    item.post.author.did.didString() == appState.userDID
  }

  private var isValidShareOrigin: Bool {
    guard let sceneContext else { return false }
    return !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
  }

  private func actionControls(horizontal: Bool) -> some View {
    let canAct = isActive && actions?.accountDID == appState.userDID && actions?.canAct == true
    let shareURL = PostSharePolicy.publicLink(for: item.post)
    let isBookmarked = actions?.state.isBookmarked ?? (item.post.viewer?.bookmarked ?? false)
    let isPostHidden = contextMenuViewModel?.isPostHidden ?? false
    return VideoFeedReactionControls(
      horizontal: horizontal,
      isLiked: actions?.state.isLiked ?? (item.post.viewer?.like != nil),
      isReposted: actions?.state.isReposted ?? (item.post.viewer?.repost != nil),
      replyCount: actions?.state.replyCount ?? item.post.replyCount ?? 0,
      likeCount: actions?.state.likeCount ?? item.post.likeCount ?? 0,
      repostCount: actions?.state.repostCount ?? item.post.repostCount ?? 0,
      canAct: canAct,
      onComments: { onPostTap(item.post.uri) },
      onLike: { actions?.toggle(.like) },
      onRepost: { actions?.toggle(.repost) },
      secondaryActions: VideoFeedSecondaryActions(
        isBookmarked: isBookmarked,
        isOwnPost: isOwnPost,
        isPostHidden: isPostHidden,
        canQuote: !(item.post.viewer?.embeddingDisabled ?? false) && isValidShareOrigin,
        canSendViaChat: appState.isAuthenticated && isValidShareOrigin,
        shareURL: shareURL,
        onSendViaChat: {
          guard let sceneContext, isValidShareOrigin else { return }
          shareDestination = PostShareDestination(kind: .chat, sceneContext: sceneContext)
        },
        onCopyLink: {
          guard isValidShareOrigin, let url = shareURL else { return }
          PostShareDestination.copyLink(url, appState: appState)
        },
        onImageShare: {
          guard let sceneContext, isValidShareOrigin else { return }
          shareDestination = PostShareDestination(kind: .image, sceneContext: sceneContext)
        },
        canShareImage: {
          #if os(iOS)
            isValidShareOrigin && PostImagePolicy.canShare(item.post, appState: appState)
          #else
            false
          #endif
        },
        onNativeShare: {
          guard let sceneContext, isValidShareOrigin else { return }
          shareDestination = PostShareDestination(kind: .native, sceneContext: sceneContext)
        },
        onToggleBookmark: {
          actions?.toggle(.bookmark)
        },
        onQuotePost: {
          guard let sceneContext, isValidShareOrigin else { return }
          sceneContext.presentPostComposer(initialText: nil, parentPost: nil, quotedPost: item.post)
        },
        onMuteUser: {
          if DestructiveActionConfirmation.shouldConfirm(isEnabled: appState.appSettings.confirmBeforeActions) {
            showingMuteUserConfirmation = true
          } else {
            Task { await contextMenuViewModel?.muteUser() }
          }
        },
        onToggleHidePost: {
          let uriString = item.post.uri.uriString()
          Task {
            if isPostHidden {
              await contextMenuViewModel?.unhidePost()
            } else {
              await contextMenuViewModel?.hidePost()
              onPostHidden?(uriString)
            }
          }
        },
        onReportPost: {
          showingReportSheet = true
        }
      )
    )
  }
}

/// The full-page cover over a moderated video (`contentView` or `contentMedia`
/// blur). Show is offered unless the cause forbids override.
private struct VideoFeedModerationCover: View {
  let ui: ModerationUI
  let onShow: () -> Void

  var body: some View {
    VStack(spacing: Space.md) {
      Image(systemName: "eye.slash.fill")
        .appFont(AppTextRole.largeTitle)
        .accessibilityHidden(true)
      Text(ModerationPresentation.title(for: ui))
        .appFont(AppTextRole.headline)
      Text(ModerationGateText.explanation(for: ui))
        .appFont(AppTextRole.subheadline)
        .multilineTextAlignment(.center)
        .foregroundStyle(CatbirdScrim.inkSecondary)
      if !ui.noOverride {
        Button("Show", action: onShow)
          .buttonStyle(.catbird(.glass, size: .md))
          .catbirdForcedDarkTheme()
          .accessibilityHint("Shows the video")
      }
    }
    .foregroundStyle(CatbirdScrim.inkPrimary)
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(CatbirdScrim.backdrop)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("moderation.videoCover")
  }
}

// MARK: - Playback status placement

/// The video remains behind the footer, but playback status controls get the
/// measured space above it. No fixed footer-height estimate is involved.
struct VideoFeedPageOverlays<Status: View, Footer: View>: View {
  @ViewBuilder let status: () -> Status
  @ViewBuilder let footer: () -> Footer

  var body: some View {
    ViewThatFits(in: .vertical) {
      VideoFeedOverlayLayout {
        // LayoutSubviews omits EmptyView and false conditional branches. Keep
        // the status slot structurally present after playback starts or when
        // moderation hides it, without adding a hit-test surface.
        ZStack { status() }
        footer()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      // If even the minimum status control and footer cannot fit, keep all
      // controls reachable by scrolling instead of clipping the Retry target.
      ScrollView(.vertical) {
        VStack(spacing: Space.sm) {
          status()
          footer()
        }
      }
      .scrollIndicators(.hidden)
      .scrollBounceBehavior(.basedOnSize)
      .modifier(VideoFeedScrollEdges())
      .accessibilityIdentifier("videoControlsScroll")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct VideoFeedOverlayLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard subviews.count == 2 else { return .zero }
    let width = proposal.replacingUnspecifiedDimensions().width
    let footerSize = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
    let minimumStatus = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: 0))
    let minimumHeight = footerSize.height + minimumStatus.height + Space.sm
    return CGSize(width: width, height: max(proposal.height ?? minimumHeight, minimumHeight))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count == 2 else { return }
    let footerSize = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
    let statusHeight = max(0, bounds.height - footerSize.height - Space.sm)
    subviews[0].place(
      at: CGPoint(x: bounds.midX, y: bounds.minY + statusHeight / 2),
      anchor: .center,
      proposal: ProposedViewSize(width: bounds.width, height: statusHeight)
    )
    subviews[1].place(
      at: CGPoint(x: bounds.minX, y: bounds.maxY),
      anchor: .bottomLeading,
      proposal: ProposedViewSize(width: bounds.width, height: footerSize.height)
    )
  }
}

struct VideoFeedPlaybackStatus: View {
  let state: VideoFeedPlayerPool.PlaybackState
  let onRetry: () -> Void

  @ViewBuilder var body: some View {
    switch state {
    case .loading:
      ViewThatFits(in: .vertical) {
        ProgressView("Loading video")
          .padding(Space.lg)
          .background(CatbirdScrim.statusBackdrop, in: Radius.md.shape)
        ProgressView().accessibilityLabel("Loading video")
      }
      .tint(CatbirdScrim.inkPrimary)
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .allowsHitTesting(false)
    case .failed:
      ViewThatFits(in: .vertical) {
        VStack(spacing: Space.md) {
          failureText
          retryButton
        }
        .padding(Space.lg)
        .background(CatbirdScrim.statusBackdrop, in: Radius.md.shape)

        HStack(spacing: Space.md) {
          failureText.lineLimit(1)
          retryButton
        }
        .padding(Space.sm)
        .background(CatbirdScrim.statusBackdrop, in: Radius.md.shape)

        retryButton
      }
      .foregroundStyle(CatbirdScrim.inkPrimary)
    case .paused:
      Image(systemName: "play.fill")
        .catbirdSymbol(.hero)
        .foregroundStyle(CatbirdScrim.inkPrimary)
        .catbirdElevation(.floating)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    case .idle, .playing:
      EmptyView()
    }
  }

  private var failureText: some View {
    Text("Unable to play this video")
      .appFont(AppTextRole.subheadline)
      .multilineTextAlignment(.center)
  }

  private var retryButton: some View {
    Button("Retry", action: onRetry)
      .buttonStyle(.catbird(.primary, size: .md))
      .accessibilityLabel("Unable to play video. Retry")
      .accessibilityIdentifier("videoPlaybackRetry")
  }
}

// MARK: - Video controls presentation

struct VideoFeedNavigationControls: View {
  let title: String
  let isMuted: Bool
  let onBack: () -> Void
  let onMute: () -> Void

  init(
    title: String = String(localized: "The Vids", comment: "Default display title for Bluesky's canonical video feed"),
    isMuted: Bool,
    onBack: @escaping () -> Void,
    onMute: @escaping () -> Void
  ) {
    self.title = title
    self.isMuted = isMuted
    self.onBack = onBack
    self.onMute = onMute
  }

  var body: some View {
    HStack(spacing: Space.md) {
      CatbirdIconButton(
        systemImage: "chevron.backward",
        label: "Back",
        kind: .glass,
        size: .md,
        action: onBack
      )

      Spacer(minLength: 0)
      Text(title)
        .appFont(AppTextRole.headline.weight(.bold))
        .lineLimit(1)
      Spacer(minLength: 0)

      CatbirdIconButton(
        systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
        label: isMuted ? Text("Unmute") : Text("Mute"),
        kind: .glass,
        size: .md,
        action: onMute
      )
    }
    .foregroundStyle(CatbirdScrim.inkPrimary)
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.xs)
    .background {
      CatbirdScrim.topGradient
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }
    .catbirdForcedDarkTheme()
  }
}

private struct VideoFeedProgressSlot: View {
  let progress: VideoFeedPlaybackProgress
  let pool: VideoFeedPlayerPool
  let index: Int
  let isActive: Bool

  var body: some View {
    VideoProgressBar(
      currentTime: isActive ? progress.currentTime : 0,
      duration: isActive ? progress.duration : 0,
      bufferedTime: isActive ? progress.bufferedTime : 0,
      onSeek: { seconds in pool.seek(to: seconds, at: index) }
    )
    .disabled(!isActive || !progress.canSeek)
    .accessibilityIdentifier("videoProgress")
  }
}


struct VideoFeedOverlayControls<Author: View, Caption: View, Actions: View, Progress: View>: View {
  let pageSize: CGSize
  let hasCaption: Bool
  @ViewBuilder let author: (Bool) -> Author
  @ViewBuilder let caption: (Int) -> Caption
  @ViewBuilder let actions: (Bool) -> Actions
  @ViewBuilder let progress: () -> Progress
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private var compact: Bool {
    pageSize.height < 420 || pageSize.width < 300 || dynamicTypeSize.isAccessibilitySize
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if compact {
        author(true)
        if hasCaption, pageSize.height >= 320 { caption(1) }
        actions(true)
      } else {
        HStack(alignment: .bottom, spacing: Space.md) {
          VStack(alignment: .leading, spacing: Space.sm) {
            author(false)
            if hasCaption { caption(3) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          actions(false)
        }
      }
      progress()
    }
    .padding(.horizontal, Space.lg)
    .padding(.bottom, Space.sm)
    .foregroundStyle(CatbirdScrim.inkPrimary)
  }
}

struct VideoFeedSecondaryActions {
  let isBookmarked: Bool
  let isOwnPost: Bool
  let isPostHidden: Bool
  let canQuote: Bool
  let canSendViaChat: Bool
  let shareURL: URL?
  /// Opens the share sheet, where chats come first.
  let onSendViaChat: () -> Void
  let onCopyLink: () -> Void
  let onImageShare: () -> Void
  let canShareImage: () -> Bool
  let onNativeShare: () -> Void
  let onToggleBookmark: () -> Void
  let onQuotePost: () -> Void
  let onMuteUser: () -> Void
  let onToggleHidePost: () -> Void
  let onReportPost: () -> Void
}

struct VideoFeedReactionControls: View {
  let horizontal: Bool
  let isLiked: Bool
  let isReposted: Bool
  let replyCount: Int
  let likeCount: Int
  let repostCount: Int
  let canAct: Bool
  let onComments: () -> Void
  let onLike: () -> Void
  let onRepost: () -> Void
  var secondaryActions: VideoFeedSecondaryActions? = nil

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let safeReplyCount = max(0, replyCount)
    let safeLikeCount = max(0, likeCount)
    let safeRepostCount = max(0, repostCount)
    VideoFeedReactionLayout(horizontal: horizontal) {
      VideoFeedReactionButton(
        icon: "bubble.right.fill",
        count: replyCount,
        accessibilityLabel: String(
          localized: "Comments, \(safeReplyCount) replies",
          comment: "Accessibility label for the Comments button in the video feed — variable is the reply count"
        ),
        color: CatbirdScrim.inkPrimary,
        isActive: false,
        identifier: "videoComments",
        action: onComments
      )
      .accessibilityHint("Opens the thread")

      VideoFeedReactionButton(
        icon: isLiked ? "heart.fill" : "heart",
        count: likeCount,
        accessibilityLabel: isLiked
          ? String(
            localized: "Unlike, \(safeLikeCount) likes",
            comment: "Accessibility label for the Like button when already liked — variable is the number of likes"
          )
          : String(
            localized: "Like, \(safeLikeCount) likes",
            comment: "Accessibility label for the Like button — variable is the number of likes"
          ),
        color: isLiked ? theme.semantic(.danger) : CatbirdScrim.inkPrimary,
        isActive: isLiked,
        identifier: "videoLike",
        action: {
          CatbirdFeedback.play(isLiked ? .unlike : .like)
          onLike()
        }
      )
      .disabled(!canAct)
      .opacity(canAct ? 1 : 0.45)

      VideoFeedReactionButton(
        icon: "arrow.2.squarepath",
        count: repostCount,
        accessibilityLabel: isReposted
          ? String(
            localized: "Undo repost, \(safeRepostCount) reposts",
            comment: "Accessibility label for the Repost button in the video feed when already reposted — variable is the repost count"
          )
          : String(
            localized: "Repost, \(safeRepostCount) reposts",
            comment: "Accessibility label for the Repost button in the video feed — variable is the repost count"
          ),
        color: isReposted ? theme.semantic(.success) : CatbirdScrim.inkPrimary,
        isActive: isReposted,
        identifier: "videoRepost",
        action: {
          CatbirdFeedback.play(isReposted ? .unrepost : .repost)
          onRepost()
        }
      )
      .disabled(!canAct)
      .opacity(canAct ? 1 : 0.45)

      if let secondaryActions {
        VideoFeedShareMenuButton(actions: secondaryActions)
        VideoFeedMoreMenuButton(actions: secondaryActions, canAct: canAct)
      }
    }
  }
}

private struct VideoFeedShareMenuButton: View {
  let actions: VideoFeedSecondaryActions

  var body: some View {
    menu
      .buttonStyle(.plain)
      .catbirdForcedDarkTheme()
      .accessibilityLabel(Text("Share video", comment: "Accessibility label for the Share button in the video feed"))
      .accessibilityIdentifier("videoShare")
  }

  #if os(iOS)
    /// A tap opens the share sheet. Touch and hold offers the quick actions.
    private var menu: some View {
      Menu {
        copyLinkButton
        if actions.canShareImage() {
          Button("Share as Image", systemImage: "photo", action: actions.onImageShare)
        }
        Button("More…", systemImage: "square.and.arrow.up", action: actions.onNativeShare)
      } label: {
        icon
      } primaryAction: {
        if actions.canSendViaChat { actions.onSendViaChat() } else { actions.onNativeShare() }
      }
    }
  #else
    private var menu: some View {
      Menu {
        copyLinkButton
        if let url = actions.shareURL {
          ShareLink(item: url) {
            Label("More…", systemImage: "square.and.arrow.up")
          }
        }
      } label: {
        icon
      }
    }
  #endif

  private var copyLinkButton: some View {
    Button(action: actions.onCopyLink) {
      Label("Copy Link", systemImage: "link")
    }
    .disabled(actions.shareURL == nil)
  }

  private var icon: some View {
    Image(systemName: "square.and.arrow.up")
      .appFont(AppTextRole.title3.weight(.semibold))
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
      .catbirdGlass(.regular, in: Circle())
      .contentShape(Circle())
  }
}

private struct VideoFeedMoreMenuButton: View {
  let actions: VideoFeedSecondaryActions
  let canAct: Bool

  var body: some View {
    Menu {
      Button(action: actions.onToggleBookmark) {
        Label(
          actions.isBookmarked
            ? String(localized: "Remove Bookmark", comment: "Menu action to remove a bookmark in the video feed")
            : String(localized: "Bookmark", comment: "Menu action to bookmark a video post"),
          systemImage: actions.isBookmarked ? "bookmark.fill" : "bookmark"
        )
      }
      .disabled(!canAct)

      Button(action: actions.onQuotePost) {
        Label("Quote Post", systemImage: "quote.bubble")
      }
      .disabled(!actions.canQuote)

      if !actions.isOwnPost {
        Divider()

        Button(action: actions.onMuteUser) {
          Label("Mute User", systemImage: "speaker.slash")
        }

        Button(action: actions.onToggleHidePost) {
          Label(
            actions.isPostHidden
              ? String(localized: "Unhide Post", comment: "Menu action to unhide a post in the video feed")
              : String(localized: "Hide Post", comment: "Menu action to hide a post in the video feed"),
            systemImage: actions.isPostHidden ? "eye" : "eye.slash"
          )
        }

        Button(role: .destructive, action: actions.onReportPost) {
          Label("Report Post", systemImage: "flag")
        }
      }
    } label: {
      Image(systemName: "ellipsis")
        .appFont(AppTextRole.title3.weight(.semibold))
        .foregroundStyle(CatbirdScrim.inkPrimary)
        .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
        .catbirdGlass(.regular, in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .catbirdForcedDarkTheme()
    .accessibilityLabel(Text("More options", comment: "Accessibility label for the overflow menu button in the video feed"))
    .accessibilityIdentifier("videoMore")
  }
}

/// Centres the reaction buttons in a row (or a column) whose every slot starts on a whole point.
/// Centring on the 3x pixel grid lands on thirds of a point, which are not exactly representable, so
/// a 44 pt button placed on one reads back from accessibility, and from UI tests, as
/// 43.999999999999986. Whole points are on every pixel grid. A row spans the width it is offered,
/// as the full-width row it replaces did.
private struct VideoFeedReactionLayout: Layout {
  let horizontal: Bool
  private var spacing: CGFloat { horizontal ? Space.md : Space.sm }

  /// Each button's slot: its ideal size rounded up to whole points.
  private func slots(_ subviews: Subviews) -> [CGSize] {
    subviews.map { subview in
      let size = subview.sizeThatFits(.unspecified)
      return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
  }

  private func length(of slots: [CGSize], along keyPath: KeyPath<CGSize, CGFloat>) -> CGFloat {
    slots.reduce(0) { $0 + $1[keyPath: keyPath] } + spacing * CGFloat(max(0, slots.count - 1))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let slots = slots(subviews)
    guard horizontal else {
      return CGSize(width: slots.map(\.width).max() ?? 0, height: length(of: slots, along: \.height))
    }
    let width = length(of: slots, along: \.width)
    let offered = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? width
    return CGSize(width: max(width, offered), height: slots.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let slots = slots(subviews)
    if horizontal {
      var x = bounds.minX + ((bounds.width - length(of: slots, along: \.width)) / 2).rounded(.down)
      for (subview, slot) in zip(subviews, slots) {
        let y = bounds.minY + ((bounds.height - slot.height) / 2).rounded(.down)
        subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(slot))
        x += slot.width + spacing
      }
    } else {
      var y = bounds.minY
      for (subview, slot) in zip(subviews, slots) {
        let x = bounds.minX + ((bounds.width - slot.width) / 2).rounded(.down)
        subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(slot))
        y += slot.height + spacing
      }
    }
  }
}

private struct VideoFeedReactionButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  func makeBody(configuration: Configuration) -> some View {
    let reduceMotion = accessibilityPolicy.effectiveReduceMotion(
      systemReduceMotion: systemReduceMotion
    )
    configuration.label
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.90 : 1.0)
      .catbirdAnimation(Motion.instant, value: configuration.isPressed)
  }
}

private struct VideoFeedReactionButton: View {
  let icon: String
  let count: Int
  let accessibilityLabel: String
  let color: Color
  let isActive: Bool
  let identifier: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: Space.hairline) {
        Image(systemName: icon)
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(color)
          .catbirdSymbolBounce(value: isActive)
          .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
          .catbirdGlass(.regular, in: Circle())
          .catbirdReactionGlow(color: color, isActive: isActive)
        Text(max(0, count), format: .number.notation(.compactName))
          .appFont(AppTextRole.caption2.weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .lineLimit(1)
      }
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(VideoFeedReactionButtonStyle())
    .catbirdForcedDarkTheme()
    .accessibilityLabel(accessibilityLabel)
    .accessibilityIdentifier(identifier)
  }
}

// MARK: - Shared post actions

/// Keeps Vids on the same optimistic/shadow-state path as ordinary feed rows.
@MainActor @Observable
private final class VideoFeedPostActions {
  enum Action { case like, repost, bookmark }

  let state: PostInteractionState
  let accountDID: String
  private let operation = VideoFeedActionCoordinator()
  var errorMessage: String? {
    get { operation.errorMessage }
    set { operation.errorMessage = newValue }
  }
  private(set) var isReady = false
  private let post: AppBskyFeedDefs.PostView
  private let appState: AppState
  private let postViewModel: PostViewModel
  private let actions: ActionButtonViewModel

  var canAct: Bool { isReady && !operation.isBusy && appState.atProtoClient != nil }

  init(post: AppBskyFeedDefs.PostView, appState: AppState) {
    self.post = post
    self.appState = appState
    self.accountDID = appState.userDID
    self.state = PostInteractionState(post: post)
    self.postViewModel = PostViewModel(post: post, appState: appState)
    self.actions = ActionButtonViewModel(
      postId: post.uri.uriString(), postViewModel: postViewModel, appState: appState
    )
  }

  func observe() async {
    await postViewModel.initializeFromServerState(post: post)
    guard !Task.isCancelled else { return }
    for await _ in await appState.postShadowManager.shadowUpdates(forUri: post.uri.uriString()) {
      guard !Task.isCancelled else { return }
      await refresh()
      isReady = true
    }
  }

  func toggle(_ action: Action) {
    guard canAct else { return }
    operation.perform {
      do {
        guard let client = self.appState.atProtoClient,
              try await client.getDid() == self.accountDID else {
          throw PostViewModel.PostViewModelError.missingClient
        }
        try Task.checkCancellation()
        switch action {
        case .like: try await self.actions.toggleLike()
        case .repost: try await self.actions.toggleRepost()
        case .bookmark: _ = try await self.postViewModel.toggleBookmark()
        }
      } catch {
        await self.refresh()
        throw error
      }
      await self.refresh()
    }
  }

  func cancel() { operation.cancel() }

  func invalidate() {
    isReady = false
    operation.cancel()
  }

  private func refresh() async {
    let merged = await appState.postShadowManager.mergeShadow(post: post)
    state.update(from: merged)
    await postViewModel.checkInteractionState()
    postViewModel.updateCounts(from: merged)
  }
}

/// Serializes a page's interaction requests and owns their visible failure state.
/// The injected operation stays on the ordinary post-action path in production.
@MainActor @Observable
final class VideoFeedActionCoordinator {
  private(set) var isBusy = false
  var errorMessage: String?
  private var actionTask: Task<Void, Never>?

  func perform(_ operation: @escaping @MainActor () async throws -> Void) {
    guard !isBusy else { return }
    isBusy = true
    errorMessage = nil
    actionTask = Task {
      defer {
        self.isBusy = false
        self.actionTask = nil
      }
      do {
        try Task.checkCancellation()
        try await operation()
      } catch {
        if !Task.isCancelled {
          self.errorMessage = "Your action could not be completed. Please try again."
        }
      }
    }
  }

  func cancel() {
    actionTask?.cancel()
    errorMessage = nil
  }
}

/// Owns next-page requests independently of the selected video, so moving among
/// the last few videos cannot cancel/restart the same cursor task accidentally.
@MainActor @Observable
final class VideoFeedPaginationCoordinator {
  private(set) var isLoading = false
  private(set) var errorMessage: String?
  private var requestID: UUID?
  private var requestTask: Task<Void, Never>?

  func request(
    retrying: Bool = false,
    operation: @escaping @MainActor () async throws -> Void,
    onSuccess: @escaping @MainActor () -> Void
  ) {
    guard !isLoading, retrying || errorMessage == nil else { return }
    let id = UUID()
    requestID = id
    isLoading = true
    errorMessage = nil
    requestTask = Task {
      var succeeded = false
      defer {
        if self.requestID == id {
          self.requestID = nil
          self.requestTask = nil
          self.isLoading = false
          if succeeded { onSuccess() }
        }
      }
      do {
        try Task.checkCancellation()
        try await operation()
        try Task.checkCancellation()
        succeeded = true
      } catch {
        if self.requestID == id, !Task.isCancelled {
          self.errorMessage = "More videos couldn’t load."
        }
      }
    }
  }

  func cancel() {
    requestID = nil
    requestTask?.cancel()
    requestTask = nil
    isLoading = false
  }
}
