import Foundation
import OSLog
import Observation
import Petrel
import SwiftUI

#if os(iOS)
/// The main home view that displays feeds and handles sidebar/drawer functionality
struct HomeView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.scenePhase) private var scenePhase

  // Navigation and state bindings
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool

  // Local state
  @State private var showsAdjacentDetail = false
  @State private var showingQuickFilter = false
  @State private var feedContext = HomeFeedContextModel()
  @State private var catchUpState: HomeCatchUpState?
  @State private var catchUpDateCache = HomeCatchUpPostDateCache()

  // For logging
  private let id = "home"
  private static let logger = Logger(subsystem: "blue.catbird", category: "HomeView")
  private var logger: Logger { Self.logger }

  var body: some View {
    // Capture appState early to ensure it's available for sheet presentations
    let capturedAppState = appState
    let navigationPath = sceneContext.navigationManager.pathBinding(for: 0)

    ZStack {
      mainNavigationView(navigationPath: navigationPath)
        .sheet(isPresented: $showingQuickFilter) {
          QuickFilterSheet()
            .applyAppStateEnvironment(capturedAppState)
            .environment(sceneContext)
            .environment(capturedAppState)
        }
        .modifier(HomeFeedContextSheetsModifier(
          fetchType: selectedFeed,
          feedTitle: currentFeedName,
          model: feedContext,
          navigationPath: navigationPath
        ))
    }
    .task(id: "\(appState.userDID)-\(selectedFeed.identifier)") {
      await feedContext.loadMetadata(for: selectedFeed, appState: appState)
    }
    .onAppear {
      // Sync isRootView on appear to recover from any stale or pre-populated state
      let expectedIsRoot = navigationPath.wrappedValue.isEmpty || showsAdjacentDetail
      if isRootView != expectedIsRoot {
        isRootView = expectedIsRoot
      }
    }
    .onChange(of: selectedFeed) { oldValue, newValue in
      handleSelectedFeedChange(oldValue: oldValue, newValue: newValue)
    }
    .onChange(of: sceneContext.navigationManager.reselectionCount(for: 0)) { _, _ in
      sceneContext.tabTappedAgain = 0
    }
    .onChange(of: navigationPath.wrappedValue) { oldPath, newPath in
      handleNavigationChange(oldCount: oldPath.count, newCount: newPath.count)
    }
    .onChange(of: isDrawerOpen) { _, newValue in
      // When drawer closes, re-sync isRootView from the tab navigation path
      // to recover from any state corruption during drawer navigation
      if !newValue {
        let tabPathCount = navigationPath.wrappedValue.count
        if (tabPathCount == 0 || showsAdjacentDetail) && !isRootView {
          isRootView = true
          logger.debug("[\(id)] Restored isRootView to true after drawer close")
        }
      }
    }
    .onChange(of: scenePhase) { oldPhase, newPhase in
      if oldPhase != .background && newPhase == .background {
        AskCatbirdSettings.shared.recordFeedVisit(for: appState.userDID)
      } else if newPhase == .active {
        refreshCatchUpStateFromCache()
      }
    }
    .onChange(of: appState.userDID) { _, _ in
      catchUpDateCache.dates.removeAll(keepingCapacity: false)
      if catchUpState != nil {
        catchUpState = nil
      }
    }
    .onChange(of: AskCatbirdSettings.shared.offerCatchUpAfterTimeAway) { _, enabled in
      if !enabled {
        catchUpDateCache.dates.removeAll(keepingCapacity: false)
        if catchUpState != nil {
          catchUpState = nil
        }
      } else {
        refreshCatchUpStateFromCache()
      }
    }
    .onChange(of: CopilotAvailability.isAvailable) { _, _ in
      if AskCatbirdSettings.shared.offerCatchUpAfterTimeAway {
        refreshCatchUpStateFromCache()
      }
    }
  }

  @ViewBuilder
  private func mainNavigationView(navigationPath: Binding<NavigationPath>) -> some View {
    AdaptiveDetailNavigationStack(path: navigationPath, onDetailVisibilityChange: { isVisible in
      showsAdjacentDetail = isVisible
      isRootView = navigationPath.wrappedValue.isEmpty || isVisible
    }) { listPath in
      feedContentView(navigationPath: listPath)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .platformIgnoresSafeArea()
        // Let the navigation content own bar clearance from the first layout.
        .overlay(alignment: .bottomTrailing) {
          HomeComposeOverlayHost(
            isRootView: $isRootView,
            selectedFeed: selectedFeed,
            currentFeedName: currentFeedName
          )
        }
        .navigationTitle(currentFeedName)
        .ensureNavigationFonts()
        .modifier(HomeLargeToolbarTitleModifier())
        .modifier(HomeNavigationToolbarModifier(
          showsLeadingDrawerButton: horizontalSizeClass != .regular,
          isRootView: isRootView,
          selectedFeed: selectedFeed,
          currentFeedName: currentFeedName,
          feedContext: feedContext,
          navigationPath: listPath,
          onOpenDrawer: { isDrawerOpen = true },
          onOpenQuickFilter: { showingQuickFilter = true },
          onOpenSettings: { sceneContext.presentSettings(.home) }
        ))
    } destination: { destination, detailPath in
      NavigationHandler.viewForDestination(
        destination,
        path: detailPath,
        appState: appState
      )
      .ensureDeepNavigationFonts()
    }
  }

  @ViewBuilder
  private func feedContentView(navigationPath: Binding<NavigationPath>) -> some View {
    nativeFeedView(navigationPath: navigationPath)
  }

  @ViewBuilder
  private func nativeFeedView(navigationPath: Binding<NavigationPath>) -> some View {
    FeedView(
      fetch: selectedFeed,
      path: navigationPath,
      onPostsUpdated: { posts in
        handlePostsUpdated(posts)
      }
    )
    .environment(\.feedHeaderView, homeCatchUpHeader)
  }

  private var isPublicCatchUpFeed: Bool {
    switch selectedFeed {
    case .timeline, .feed:
      return true
    case .list, .author, .likes:
      return false
    }
  }

  private func handlePostsUpdated(_ posts: [CachedFeedViewPost]) {
    let settings = AskCatbirdSettings.shared
    guard settings.offerCatchUpAfterTimeAway, isPublicCatchUpFeed else {
      if !catchUpDateCache.dates.isEmpty {
        catchUpDateCache.dates.removeAll(keepingCapacity: false)
      }
      if catchUpState != nil {
        catchUpState = nil
      }
      return
    }
    let now = Date()
    guard let lastVisit = settings.lastFeedVisitDate(for: appState.userDID),
          now.timeIntervalSince(lastVisit) >= AskCatbirdSettings.minimumCatchUpAbsenceInterval else {
      if !catchUpDateCache.dates.isEmpty {
        catchUpDateCache.dates.removeAll(keepingCapacity: false)
      }
      if catchUpState != nil {
        catchUpState = nil
      }
      return
    }
    var dates: [Date] = []
    dates.reserveCapacity(posts.count)
    var unreadCount = 0
    for post in posts {
      let createdAt = post.createdAt
      dates.append(createdAt)
      if createdAt >= lastVisit {
        unreadCount += 1
      }
    }
    catchUpDateCache.dates = dates
    updateCatchUpState(unreadCount: unreadCount, now: now)
  }

  private func refreshCatchUpStateFromCache() {
    let settings = AskCatbirdSettings.shared
    guard settings.offerCatchUpAfterTimeAway, isPublicCatchUpFeed else {
      if !catchUpDateCache.dates.isEmpty {
        catchUpDateCache.dates.removeAll(keepingCapacity: false)
      }
      if catchUpState != nil {
        catchUpState = nil
      }
      return
    }
    let now = Date()
    guard let lastVisit = settings.lastFeedVisitDate(for: appState.userDID),
          now.timeIntervalSince(lastVisit) >= AskCatbirdSettings.minimumCatchUpAbsenceInterval else {
      if catchUpState != nil {
        catchUpState = nil
      }
      return
    }
    let unreadCount = AskCatbirdCatchUpPolicy.recentPostCount(
      in: catchUpDateCache.dates,
      since: lastVisit,
      now: now
    )
    updateCatchUpState(unreadCount: unreadCount, now: now)
  }

  private func updateCatchUpState(unreadCount: Int, now: Date) {
    let nextState: HomeCatchUpState?
    if isPublicCatchUpFeed,
       AskCatbirdCatchUpPolicy.isEligible(
         isCopilotAvailable: CopilotAvailability.isAvailable,
         accountDID: appState.userDID,
         isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
         allowsGeneralContent: appState.ageAccess.allows(.generalContent),
         unreadCount: unreadCount,
         now: now
       ) {
      nextState = HomeCatchUpState(
        accountDID: appState.userDID,
        feed: selectedFeed,
        feedName: currentFeedName,
        unreadCount: unreadCount
      )
    } else {
      nextState = nil
    }
    if catchUpState != nextState {
      catchUpState = nextState
    }
  }

  private var homeCatchUpHeader: AnyView? {
    guard let state = catchUpState,
          state.accountDID == appState.userDID,
          !appState.isAccountSwitchSuspended,
          appState.ageAccess.allows(.generalContent) else {
      return nil
    }
    let accountDID = state.accountDID
    let count = state.unreadCount
    let feed = state.feed
    let feedName = state.feedName
    return AnyView(
      AskCatbirdCatchUpPill(
        title: AskCatbirdCatchUpPolicy.homeTitle(unreadCount: count),
        onCatchUp: {
          guard appState.userDID == accountDID,
                !appState.isAccountSwitchSuspended,
                appState.ageAccess.allows(.generalContent) else { return }
          AskCatbirdSettings.shared.dismissCatchUp(for: accountDID)
          catchUpState = nil
          let copilotContext: CopilotContext
          switch feed {
          case .feed(let uri):
            copilotContext = .feed(uri: uri.uriString(), name: feedName)
          default:
            copilotContext = .general
          }
          sceneContext.presentCopilot(
            context: copilotContext,
            initialPrompt: String(
              localized: "Catch me up on what I missed",
              comment: "Auto-sent prompt when tapping the opt-in Home Catch-Up pill."
            ),
            autoSend: true
          )
        },
        onDismiss: {
          guard appState.userDID == accountDID, !appState.isAccountSwitchSuspended else { return }
          AskCatbirdSettings.shared.dismissCatchUp(for: accountDID)
          catchUpState = nil
        }
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .catbirdMeasure(.feed)
    )
  }

  private func handleSelectedFeedChange(oldValue: FetchType, newValue: FetchType) {
    if oldValue != newValue {
      if !catchUpDateCache.dates.isEmpty {
        catchUpDateCache.dates.removeAll(keepingCapacity: false)
      }
      if catchUpState != nil {
        catchUpState = nil
      }
      // FeedView now handles its own model updates when feed changes
      logger.debug("[\(id)] Feed changed from \(oldValue.identifier) to \(newValue.identifier)")
    }
  }

  private func handleNavigationChange(oldCount: Int, newCount: Int) {
    let expectedIsRoot = newCount == 0 || showsAdjacentDetail
    if isRootView != expectedIsRoot {
      isRootView = expectedIsRoot
    }

    // Log navigation state changes for debugging
    logger.debug(
      "[\(id)] Navigation changed: oldCount=\(oldCount), newCount=\(newCount), isRootView=\(isRootView)"
    )
  }
}

// MARK: - Catch-Up State

private struct HomeCatchUpState: Equatable {
  let accountDID: String
  let feed: FetchType
  let feedName: String
  let unreadCount: Int
}

@MainActor
private final class HomeCatchUpPostDateCache {
  var dates: [Date] = []
}

// MARK: - Platform Toolbar Modifiers

private struct HomeLargeToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    content.toolbarTitleDisplayMode(.large)
  }
}

private struct HomeNavigationToolbarModifier: ViewModifier {
  @Environment(\.catbirdTheme) private var catbirdTheme

  let showsLeadingDrawerButton: Bool
  let isRootView: Bool
  let selectedFeed: FetchType
  let currentFeedName: String
  let feedContext: HomeFeedContextModel
  let navigationPath: Binding<NavigationPath>
  let onOpenDrawer: () -> Void
  let onOpenQuickFilter: () -> Void
  let onOpenSettings: () -> Void

  private var showsContextualFeedMenu: Bool {
    switch selectedFeed {
    case .feed, .list:
      return true
    default:
      return false
    }
  }

  func body(content: Content) -> some View {
    #if targetEnvironment(macCatalyst)
    content
    #else
    content.toolbar {
      if showsLeadingDrawerButton {
        ToolbarItem(placement: .topBarLeading) {
          Button(action: onOpenDrawer) {
            Image(systemName: "square.grid.3x3.fill")
              .foregroundStyle(isRootView ? catbirdTheme.accentChrome : catbirdTheme.text(.secondary))
          }
          .disabled(!isRootView)
          .accessibilityLabel("Feed selector")
          .accessibilityHint("Opens feed selection drawer")
        }
      }

      if showsContextualFeedMenu {
        ToolbarItem(placement: .primaryAction) {
          HomeFeedContextMenuButton(
            fetchType: selectedFeed,
            feedTitle: currentFeedName,
            model: feedContext,
            navigationPath: navigationPath
          )
        }
      }

      ToolbarItem(placement: .primaryAction) {
        HomeQuickFilterToolbarButton(action: onOpenQuickFilter)
      }

      ToolbarItem(placement: .primaryAction) {
        SettingsAvatarToolbarButton(action: onOpenSettings)
      }
    }
    #endif
  }
}

// MARK: - Badged Quick Filter Toolbar Button

/// Toolbar button opening `QuickFilterSheet` with a live badge reflecting active local filters,
/// synced Bluesky `feedViewPref` filters, and reading language filtering.
struct HomeQuickFilterToolbarButton: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme

  let action: () -> Void

  @State private var activeFilterCount: Int = 0

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.xs) {
        Image(
          systemName: activeFilterCount > 0
            ? "line.3.horizontal.decrease.circle.fill"
            : "line.3.horizontal.decrease.circle"
        )
        .foregroundStyle(activeFilterCount > 0 ? catbirdTheme.accentChrome : catbirdTheme.text(.secondary))

        if activeFilterCount > 0 {
          CatbirdBadge(Text(activeFilterCount, format: .number), tone: .accent)
            .monospacedDigit()
        }
      }
    }
    .accessibilityLabel("Filter feed")
    .accessibilityValue(
      activeFilterCount > 0
        ? String(localized: "\(activeFilterCount) active", comment: "Accessibility value showing number of active feed filters.")
        : String(localized: "None active", comment: "Accessibility value when no feed filters are active.")
    )
    .accessibilityHint("Opens quick filter options")
    .accessibilityIdentifier("home.quickFilter")
    .task(id: appState.userDID) {
      refreshActiveFilterCount()
    }
    .onChange(of: appState.feedFilterSettings.activeFilterSignature) { _, _ in
      refreshActiveFilterCount()
    }
    .onChange(of: appState.appSettings.hideNonPreferredLanguages) { _, _ in
      refreshActiveFilterCount()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FeedFiltersChanged"))) { _ in
      refreshActiveFilterCount()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("LanguagePreferencesChanged"))) { _ in
      refreshActiveFilterCount()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AppSettingsChanged"))) { _ in
      refreshActiveFilterCount()
    }
  }

  private func refreshActiveFilterCount() {
    let local = appState.feedFilterSettings
    let synced = (try? appState.preferencesManager.getLocalPreferences())?.feedViewPref

    var count = 0
    if local.isFilterEnabled(name: "Hide Reposts") || synced?.hideReposts == true {
      count += 1
    }
    if local.isFilterEnabled(name: "Hide Replies") || synced?.hideReplies == true {
      count += 1
    }
    if local.isFilterEnabled(name: "Hide Quote Posts") || synced?.hideQuotePosts == true {
      count += 1
    }
    if local.isFilterEnabled(name: "Hide Link Posts") {
      count += 1
    }
    if local.isFilterEnabled(name: "Only Text Posts") {
      count += 1
    }
    if local.isFilterEnabled(name: "Only Media Posts") {
      count += 1
    }
    if local.isFilterEnabled(name: "Filter by Language") || appState.appSettings.hideNonPreferredLanguages {
      count += 1
    }
    if let threshold = synced?.hideRepliesByLikeCount, threshold > 0 {
      count += 1
    }
    if local.hideReplyGatedPosts {
      count += 1
    }

    if activeFilterCount != count {
      activeFilterCount = count
    }
  }
}

// MARK: - Contextual Feed / List Menu & Info Sheet

@MainActor
@Observable
final class HomeFeedContextModel {
  var generator: AppBskyFeedDefs.GeneratorView?
  var listDetails: AppBskyGraphDefs.ListView?
  var isLiked = false
  var likeRecordURI: ATProtocolURI?
  var isLiking = false
  var isUpdatingMembership = false
  var showingFeedInfo = false
  var showingCopilot = false
  var showingReportSheet = false
  var pendingDedicatedProposal: CopilotProposal?

  private var baseLikeCount = 0
  private var loadedIdentifier: String?
  private let logger = Logger(subsystem: "blue.catbird", category: "HomeFeedContext")

  var displayedLikeCount: Int {
    max(0, baseLikeCount + (isLiked ? 1 : 0))
  }

  func loadMetadata(for fetchType: FetchType, appState: AppState) async {
    let identifier = fetchType.identifier
    if loadedIdentifier != identifier {
      loadedIdentifier = identifier
      generator = nil
      listDetails = nil
      isLiked = false
      likeRecordURI = nil
      baseLikeCount = 0
    }

    switch fetchType {
    case .feed(let uri):
      let uriString = uri.uriString()
      if let cached = appState.feedGeneratorInfoCache.generator(for: uriString) {
        applyGenerator(cached)
      }
      await appState.feedLibraryActions.refresh()
      guard let client = appState.atProtoClient else { return }
      do {
        let response = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
        guard !Task.isCancelled, loadedIdentifier == identifier else { return }
        if response.responseCode == 200, let data = response.data {
          applyGenerator(data.view)
          appState.feedGeneratorInfoCache.store(data.view, forFeedURI: uriString)
        }
      } catch {
        logger.debug("Failed to load feed generator metadata: \(error.localizedDescription)")
      }

    case .list(let uri):
      await appState.feedLibraryActions.refresh()
      do {
        let details = try await appState.listManager.getListDetails(uri.uriString())
        guard !Task.isCancelled, loadedIdentifier == identifier else { return }
        listDetails = details
      } catch {
        logger.debug("Failed to load list metadata: \(error.localizedDescription)")
      }

    default:
      break
    }
  }

  private func applyGenerator(_ view: AppBskyFeedDefs.GeneratorView) {
    generator = view
    guard !isLiking else { return }
    let viewerLike = view.viewer?.like
    isLiked = viewerLike != nil
    likeRecordURI = viewerLike
    let rawCount = max(0, view.likeCount ?? 0)
    baseLikeCount = max(0, rawCount - (viewerLike != nil ? 1 : 0))
  }

  func shareURL(for fetchType: FetchType) -> URL? {
    switch fetchType {
    case .feed(let uri):
      guard let rkey = uri.recordKey else { return nil }
      let authority = generator?.creator.handle.description ?? uri.authority
      guard !authority.isEmpty else { return nil }
      return URL(string: "https://bsky.app/profile/\(authority)/feed/\(rkey)")
    case .list(let uri):
      guard let rkey = uri.recordKey else { return nil }
      let authority = listDetails?.creator.handle.description ?? uri.authority
      guard !authority.isEmpty else { return nil }
      return URL(string: "https://bsky.app/profile/\(authority)/lists/\(rkey)")
    default:
      return nil
    }
  }

  func isDefaultFeed(_ uri: ATProtocolURI, appState: AppState) -> Bool {
    appState.feedLibraryActions.pinnedFeeds.first == uri.uriString()
  }

  func togglePin(uri: ATProtocolURI, appState: AppState) async {
    guard !isUpdatingMembership else { return }
    isUpdatingMembership = true
    defer { isUpdatingMembership = false }
    let isPinned = appState.feedLibraryActions.membership(for: uri) == .pinned
    do {
      _ = try await appState.feedLibraryActions.add(uri, to: isPinned ? .unpinned : .pinned)
      appState.toastManager.show(ToastItem(
        message: isPinned
          ? String(localized: "Unpinned feed", comment: "Toast message when a feed is unpinned.")
          : String(localized: "Pinned feed", comment: "Toast message when a feed is pinned."),
        icon: isPinned ? "pin.slash" : "pin.fill"
      ))
    } catch {
      appState.toastManager.show(ToastItem(
        message: error.localizedDescription,
        icon: "exclamationmark.triangle.fill"
      ))
    }
  }

  func makeDefault(uri: ATProtocolURI, appState: AppState) async {
    guard !isUpdatingMembership else { return }
    isUpdatingMembership = true
    defer { isUpdatingMembership = false }
    let key = uri.uriString()
    do {
      if appState.feedLibraryActions.membership(for: uri) != .pinned {
        _ = try await appState.feedLibraryActions.add(uri, to: .pinned)
      }
      var reordered = appState.feedLibraryActions.pinnedFeeds.filter { $0 != key }
      reordered.insert(key, at: 0)
      try await appState.feedLibraryActions.reorderPinned(reordered)
      appState.toastManager.show(ToastItem(
        message: String(localized: "Set as default feed", comment: "Toast message when setting a feed as the default home feed."),
        icon: "star.fill"
      ))
    } catch {
      appState.toastManager.show(ToastItem(
        message: error.localizedDescription,
        icon: "exclamationmark.triangle.fill"
      ))
    }
  }

  func toggleLike(uri: ATProtocolURI, appState: AppState) async {
    guard !isLiking, let generator, let client = appState.atProtoClient else { return }
    isLiking = true
    defer { isLiking = false }

    if isLiked {
      guard let likeRecordURI, let rkey = likeRecordURI.recordKey else { return }
      do {
        let did = try await client.getDid()
        let input = ComAtprotoRepoDeleteRecord.Input(
          repo: try ATIdentifier(string: did),
          collection: try NSID(nsidString: "app.bsky.feed.like"),
          rkey: try RecordKey(keyString: rkey)
        )
        let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
        if code == 200 {
          isLiked = false
          self.likeRecordURI = nil
          CatbirdFeedback.play(.unlike)
          let feedURI = uri.uriString()
          appState.feedGeneratorInfoCache.updateLikeState(
            forFeedURI: feedURI,
            likeURI: nil,
            likeCount: displayedLikeCount
          )
        } else {
          appState.toastManager.show(ToastItem(
            message: String(localized: "Couldn’t unlike this feed. Try again.", comment: "Error toast when unliking a feed fails."),
            icon: "exclamationmark.triangle.fill"
          ))
        }
      } catch {
        logger.error("Unlike feed failed for uri=\(uri.uriString()): \(error.localizedDescription)")
        if let message = UserFacingError.message(for: error, action: "unlike this feed") {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
      }
    } else {
      do {
        let likeRecord = AppBskyFeedLike(
          subject: ComAtprotoRepoStrongRef(uri: generator.uri, cid: generator.cid),
          createdAt: ATProtocolDate(date: Date()),
          via: nil
        )
        let did = try await client.getDid()
        let input = ComAtprotoRepoCreateRecord.Input(
          repo: try ATIdentifier(string: did),
          collection: try NSID(nsidString: "app.bsky.feed.like"),
          record: .knownType(likeRecord)
        )
        let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
        if code == 200 {
          isLiked = true
          likeRecordURI = data?.uri
          CatbirdFeedback.play(.like)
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
            message: String(localized: "Couldn’t like this feed. Try again.", comment: "Error toast when liking a feed fails."),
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
  }
}

struct HomeFeedContextMenuButton: View {
  @Environment(AppState.self) private var appState

  let fetchType: FetchType
  let feedTitle: String
  @Bindable var model: HomeFeedContextModel
  let navigationPath: Binding<NavigationPath>

  var body: some View {
    Menu {
      menuItems
    } label: {
      Image(systemName: "ellipsis.circle")
    }
    .accessibilityLabel("Feed Options")
    .accessibilityIdentifier("home.feedOptions")
  }

  @ViewBuilder
  private var menuItems: some View {
    switch fetchType {
    case .feed(let uri):
      let isPinned = appState.feedLibraryActions.membership(for: uri) == .pinned
      let isDefault = model.isDefaultFeed(uri, appState: appState)

      Button {
        model.showingFeedInfo = true
      } label: {
        Label("Feed Info", systemImage: "info.circle")
      }

      Button {
        Task { await model.togglePin(uri: uri, appState: appState) }
      } label: {
        Label(isPinned ? "Unpin Feed" : "Pin Feed", systemImage: isPinned ? "pin.slash" : "pin")
      }
      .disabled(model.isUpdatingMembership)

      Button {
        Task { await model.makeDefault(uri: uri, appState: appState) }
      } label: {
        Label(isDefault ? "Default Feed" : "Make Default", systemImage: isDefault ? "star.fill" : "star")
      }
      .disabled(isDefault || model.isUpdatingMembership)

      if model.generator != nil {
        Button {
          Task { await model.toggleLike(uri: uri, appState: appState) }
        } label: {
          Label(likeMenuTitle, systemImage: model.isLiked ? "heart.fill" : "heart")
        }
        .disabled(model.isLiking)
      }

      if let shareURL = model.shareURL(for: fetchType) {
        ShareLink(item: shareURL) {
          Label("Share Feed", systemImage: "square.and.arrow.up")
        }
      }

      if CopilotAvailability.isAvailable {
        Button {
          model.showingCopilot = true
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }
      }

      if model.generator != nil {
        Divider()
        Button(role: .destructive) {
          PlatformHaptics.light()
          model.showingReportSheet = true
        } label: {
          Label("Report Feed", systemImage: "exclamationmark.circle")
        }
      }

    case .list(let uri):
      let isPinned = appState.feedLibraryActions.membership(for: uri) == .pinned
      let isDefault = model.isDefaultFeed(uri, appState: appState)

      Button {
        model.showingFeedInfo = true
      } label: {
        Label("Feed Info", systemImage: "info.circle")
      }

      Button {
        navigationPath.wrappedValue.append(NavigationDestination.listMembers(uri))
      } label: {
        Label("View List Members", systemImage: "person.2")
      }

      Button {
        Task { await model.togglePin(uri: uri, appState: appState) }
      } label: {
        Label(isPinned ? "Unpin Feed" : "Pin Feed", systemImage: isPinned ? "pin.slash" : "pin")
      }
      .disabled(model.isUpdatingMembership)

      Button {
        Task { await model.makeDefault(uri: uri, appState: appState) }
      } label: {
        Label(isDefault ? "Default Feed" : "Make Default", systemImage: isDefault ? "star.fill" : "star")
      }
      .disabled(isDefault || model.isUpdatingMembership)

      if let shareURL = model.shareURL(for: fetchType) {
        ShareLink(item: shareURL) {
          Label("Share List", systemImage: "square.and.arrow.up")
        }
      }

      if model.listDetails != nil {
        Divider()
        Button(role: .destructive) {
          PlatformHaptics.light()
          model.showingReportSheet = true
        } label: {
          Label("Report List", systemImage: "exclamationmark.circle")
        }
      }

    default:
      EmptyView()
    }
  }

  private var likeMenuTitle: String {
    if model.displayedLikeCount > 0 {
      let formatted = FeedCountFormatter.compact(model.displayedLikeCount)
      return model.isLiked
        ? String(localized: "Unlike Feed (\(formatted))", comment: "Menu action to unlike a custom feed showing its compact like count.")
        : String(localized: "Like Feed (\(formatted))", comment: "Menu action to like a custom feed showing its compact like count.")
    }
    return model.isLiked
      ? String(localized: "Unlike Feed", comment: "Menu action to remove a like from a custom feed.")
      : String(localized: "Like Feed", comment: "Menu action to like a custom feed.")
  }
}

struct HomeFeedContextSheetsModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  let fetchType: FetchType
  let feedTitle: String
  @Bindable var model: HomeFeedContextModel
  let navigationPath: Binding<NavigationPath>

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $model.showingFeedInfo) {
        HomeFeedInfoSheet(
          fetchType: fetchType,
          feedTitle: feedTitle,
          model: model,
          onOpenProfile: { did in
            model.showingFeedInfo = false
            navigationPath.wrappedValue.append(NavigationDestination.profile(did))
          },
          onOpenFullPage: { destination in
            model.showingFeedInfo = false
            navigationPath.wrappedValue.append(destination)
          }
        )
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
      }
      .sheet(isPresented: $model.showingCopilot) {
        if case .feed(let uri) = fetchType {
          let feedURI = uri.uriString()
          CatbirdCopilotSheet(
            context: .feed(uri: feedURI, name: feedTitle),
            onConfirmedAction: { proposal in
              try await CopilotProposalCoordinator.executeConfirmed(
                proposal,
                context: .feed(uri: feedURI, name: feedTitle),
                expectedAccountDID: appState.userDID,
                appState: appState
              )
              await appState.feedLibraryActions.refresh()
            },
            onDedicatedAction: { proposal in
              model.pendingDedicatedProposal = proposal
            }
          )
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
      }
      .onChange(of: model.showingCopilot) { wasShowing, isShowing in
        if wasShowing && !isShowing, let proposal = model.pendingDedicatedProposal {
          model.pendingDedicatedProposal = nil
          if case .preparePostDraft(let text) = proposal {
            sceneContext.presentPostComposer(initialText: text)
          }
        }
      }
      .sheet(isPresented: $model.showingReportSheet) {
        if let client = appState.atProtoClient {
          let reportingService = ReportingService(client: client)
          switch fetchType {
          case .feed:
            if let generator = model.generator {
              ReportFormView(
                reportingService: reportingService,
                subject: reportingService.createFeedSubject(uri: generator.uri, cid: generator.cid),
                contentDescription: String(
                  localized: "Feed: \(generator.displayName)",
                  comment: "Report sheet target description for a custom feed — variable is the feed display name."
                )
              )
              .applyAppStateEnvironment(appState)
              .environment(sceneContext)
            }
          case .list(let uri):
            if let listDetails = model.listDetails {
              ReportFormView(
                reportingService: reportingService,
                subject: reportingService.createListSubject(uri: uri, cid: listDetails.cid),
                contentDescription: String(
                  localized: "List \"\(listDetails.name)\"",
                  comment: "Report sheet target description for a user list — variable is the list name."
                )
              )
              .applyAppStateEnvironment(appState)
              .environment(sceneContext)
            }
          default:
            EmptyView()
          }
        }
      }
  }
}

private struct HomeFeedInfoSheet: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  let fetchType: FetchType
  let feedTitle: String
  let model: HomeFeedContextModel
  let onOpenProfile: (String) -> Void
  let onOpenFullPage: (NavigationDestination) -> Void

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          headerCard

          if let description = resolvedDescription, !description.isEmpty {
            VStack(alignment: .leading, spacing: Space.sm) {
              CatbirdSectionHeader("About")
              Text(description)
                .appFont(AppTextRole.body)
                .foregroundStyle(catbirdTheme.text(.primary))
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .catbirdCard(.panel, radius: .lg)
          }

          actionButtons
        }
        .padding(Space.screenMargin)
      }
      .background(catbirdTheme.surface(.canvas))
      .navigationTitle(isList ? "List Info" : "Feed Info")
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }

  private var isList: Bool {
    if case .list = fetchType { return true }
    return false
  }

  private var resolvedTitle: String {
    if let name = model.generator?.displayName, !name.isEmpty { return name }
    if let name = model.listDetails?.name, !name.isEmpty { return name }
    return feedTitle
  }

  private var resolvedDescription: String? {
    model.generator?.description ?? model.listDetails?.description
  }

  private var resolvedAvatarURL: URL? {
    if let uri = model.generator?.avatar?.uriString() { return URL(string: uri) }
    if let uri = model.listDetails?.avatar?.uriString() { return URL(string: uri) }
    return nil
  }

  private var creatorInfo: (did: String, handle: String, displayName: String?)? {
    if let creator = model.generator?.creator {
      return (creator.did.didString(), creator.handle.description, creator.displayName)
    }
    if let creator = model.listDetails?.creator {
      return (creator.did.didString(), creator.handle.description, creator.displayName)
    }
    return nil
  }

  private var headerCard: some View {
    HStack(alignment: .top, spacing: Space.md) {
      CatbirdAvatar(
        url: resolvedAvatarURL,
        displayName: resolvedTitle,
        handle: creatorInfo?.handle,
        size: AvatarSize.xl,
        shape: .squircle(.md)
      )

      VStack(alignment: .leading, spacing: Space.xs) {
        Text(resolvedTitle)
          .appFont(AppTextRole.title3.weight(.bold))
          .foregroundStyle(catbirdTheme.text(.primary))

        if let creator = creatorInfo {
          Button {
            onOpenProfile(creator.did)
          } label: {
            Text(verbatim: "@\(creator.handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.accentText)
          }
          .buttonStyle(.plain)
          .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
        }

        if case .feed = fetchType, model.displayedLikeCount > 0 {
          CatbirdBadge(
            Text("\(FeedCountFormatter.compact(model.displayedLikeCount)) likes", comment: "Like count badge in feed info sheet."),
            systemImage: "heart.fill",
            tone: .neutral
          )
        } else if case .list = fetchType, let count = model.listDetails?.listItemCount {
          CatbirdBadge(
            Text("\(count) members", comment: "Member count badge in list info sheet."),
            systemImage: "person.2",
            tone: .neutral
          )
        }
      }

      Spacer(minLength: 0)
    }
    .padding(Space.lg)
    .catbirdCard(.panel, radius: .lg)
  }

  @ViewBuilder
  private var actionButtons: some View {
    VStack(spacing: Space.sm) {
      switch fetchType {
      case .feed(let uri):
        Button {
          onOpenFullPage(.feed(uri))
        } label: {
          Text("Open Feed Page")
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

      case .list(let uri):
        Button {
          onOpenFullPage(.listMembers(uri))
        } label: {
          Text("View List Members")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

        Button {
          onOpenFullPage(.list(uri))
        } label: {
          Text("Open List Details")
        }
        .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))

      default:
        EmptyView()
      }
    }
  }
}

private struct HomeComposeOverlayHost: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Binding var isRootView: Bool
  let selectedFeed: FetchType
  let currentFeedName: String

  var body: some View {
    if isRootView {
      let isActiveTab = sceneContext.navigationManager.currentTabIndex == 0
      MainComposeOverlayView(
        selectedFeed: selectedFeed,
        currentFeedName: currentFeedName,
        matchedSourceID: isActiveTab ? "compose" : "compose.inactive.home"
      )
    }
  }
}

#Preview("Home View") {
  HomeView(
    selectedFeed: .constant(.timeline),
    currentFeedName: .constant("Following"),
    isDrawerOpen: .constant(false),
    isRootView: .constant(true)
  )
  .previewWithAuthenticatedState()
}
#endif
