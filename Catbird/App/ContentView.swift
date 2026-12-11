import OSLog
import Observation
import Petrel
import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ContentView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppStateManager.self) private var appStateManager
  @State private var selectedTab = 0

  private let logger = Logger(subsystem: "blue.catbird", category: "ContentView")

  var body: some View {
    mainContent
      .modifier(SoftScrollEdgeEffectModifier())
  }

  @ViewBuilder
  private var mainContent: some View {
    let activeAppState: AppState = {
      if case .authenticated(let state) = appStateManager.lifecycle {
        return state
      }
      return appState
    }()

    ZStack {
      MainContentView(selectedTab: $selectedTab)
      .applyAppStateEnvironment(activeAppState)
      .environment(sceneContext)
      .environment(appStateManager)
      .onAppear {
        // Finish extended launch measurement when main content appears
        if #available(iOS 26, macOS 26, *) {
          MetricKitManager.shared.finishExtendedLaunchMeasurement()
        }
      }

      if activeAppState.isTransitioningAccounts {
        ContentViewLoadingView(message: accountSwitchMessage(for: activeAppState))
          .transition(.opacity)
          .zIndex(1)
          .ignoresSafeArea()
      }
    }
    .modifier(ContentViewModifiers(
      appStateManager: appStateManager
    ))
  }
}

private extension ContentView {
  func accountSwitchMessage(for appState: AppState) -> String {
    if let label = accountSwitchLabel(for: appState) {
      return String(localized: "Switching to \(label)", comment: "Full-screen loading message while switching accounts — variable is target account display name or @handle.")
    }
    return String(localized: "Switching accounts", comment: "Full-screen loading message while switching accounts.")
  }

  func accountSwitchLabel(for appState: AppState) -> String? {
    // First check if we have a loaded profile
    if let profile = appState.currentUserProfile {
      let handle = profile.handle.description
      if let displayName = profile.displayName, !displayName.isEmpty {
        return displayName
      } else {
        return "@\(handle)"
      }
    }

    // Fall back to cached account info from authentication manager
    if let account = appStateManager.authentication.availableAccounts.first(where: { $0.did == appState.userDID }) {
      // Prefer cached display name, then cached handle, then credential handle
      if let displayName = account.cachedDisplayName, !displayName.isEmpty {
        return displayName
      } else if let handle = account.cachedHandle, !handle.isEmpty {
        return "@\(handle)"
      } else if let handle = account.handle, !handle.isEmpty {
        return "@\(handle)"
      }
    }

    return nil
  }
}

// MARK: - Loading View

struct ContentViewLoadingView: View {
  let message: String
  @Environment(\.colorScheme) private var colorScheme
  @Environment(AppState.self) private var appState: AppState?

  init(message: String) {
    self.message = message
  }

  var body: some View {
    ZStack {
      // Full-screen themed background - no gaps
      // Use themed background if appState available, otherwise use system background
      if let appState = appState {
        Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme)
          .ignoresSafeArea()
      } else {
        #if os(iOS)
        Color(uiColor: .systemBackground)
          .ignoresSafeArea()
        #elseif os(macOS)
        Color(nsColor: .windowBackgroundColor)
          .ignoresSafeArea()
        #endif
      }

      VStack(spacing: Space.xl) {
        ProgressView()
          .scaleEffect(1.5)

        Text(message)
          .appFont(AppTextRole.headline)
          .foregroundStyle(.secondary)
          .textScale(.secondary)
      }
    }
    .contentShape(Rectangle())
    .allowsHitTesting(true)
  }
}

// MARK: - iPadOS / iOS Sidebar Selection & Feed Store

#if os(iOS)
private enum MainTabSelection: Hashable {
  case home
  case search
  case notifications
  case profile
  case messages
  case bookmarks
  case lists
  case circles
  case feed(String)

  init(tabIndex: Int) {
    switch tabIndex {
    case 0: self = .home
    case 1: self = .search
    case 2: self = .notifications
    case 3: self = .profile
    case 4: self = .messages
    default: self = .home
    }
  }

  var primaryTabIndex: Int? {
    switch self {
    case .home: return 0
    case .search: return 1
    case .notifications: return 2
    case .profile: return 3
    case .messages: return 4
    case .bookmarks, .lists, .circles, .feed: return nil
    }
  }
}

private struct IPadSidebarFeedEntry: Identifiable, Hashable {
  let id: String
  let title: String
  let systemImage: String
  let fetchType: FetchType
}

private final class IPadFeedListObserver: StateInvalidationSubscriber {
  let continuation: AsyncStream<Void>.Continuation

  init(continuation: AsyncStream<Void>.Continuation) {
    self.continuation = continuation
  }

  func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
    if case .feedListChanged = event { return true }
    return false
  }

  func handleStateInvalidation(_ event: StateInvalidationEvent) async {
    continuation.yield()
  }
}

@MainActor
@Observable
private final class IPadSidebarFeedStore {
  var pinnedEntries: [IPadSidebarFeedEntry] = []
  var savedEntries: [IPadSidebarFeedEntry] = []

  @ObservationIgnored private var viewModel: FeedsStartPageViewModel?
  @ObservationIgnored private var loadedAccountDID: String?

  func loadAndObserve(appState: AppState, modelContext: ModelContext) async {
    let did = appState.userDID
    if loadedAccountDID != did {
      loadedAccountDID = did
      pinnedEntries = []
      savedEntries = []
      let vm = FeedsStartPageViewModel(appState: appState)
      viewModel = vm
      await vm.initializeWithModelContext(modelContext)
    }
    await reloadFeeds()

    let bus = appState.stateInvalidationBus
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let observer = IPadFeedListObserver(continuation: continuation)
    bus.subscribe(observer)
    defer {
      bus.unsubscribe(observer)
      continuation.finish()
    }
    for await _ in stream {
      guard !Task.isCancelled else { break }
      await reloadFeeds()
    }
  }

  private func reloadFeeds() async {
    guard let vm = viewModel else { return }
    await vm.updateCaches()
    let pinnedRaw = vm.cachedPinnedFeeds.filter { !SystemFeedTypes.isTimelineFeed($0) }
    let pinnedSet = Set(vm.cachedPinnedFeeds)
    let savedRaw = vm.cachedSavedFeeds.filter { !pinnedSet.contains($0) && !SystemFeedTypes.isTimelineFeed($0) }

    pinnedEntries = pinnedRaw.compactMap { makeEntry(for: $0, vm: vm) }
    savedEntries = savedRaw.compactMap { makeEntry(for: $0, vm: vm) }
  }

  private func makeEntry(for uriString: String, vm: FeedsStartPageViewModel) -> IPadSidebarFeedEntry? {
    guard let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
    let isList = uriString.contains("/app.bsky.graph.list/")
    let fetchType: FetchType = isList ? .list(uri) : .feed(uri)
    let title: String
    if let generator = vm.feedGenerators[uri], !generator.displayName.isEmpty {
      title = generator.displayName
    } else if let list = vm.listDetails[uri], !list.name.isEmpty {
      title = list.name
    } else if let cached = FetchType.lookupCachedGeneratorName(for: uri), !cached.isEmpty {
      title = cached
    } else if let rkey = uri.recordKey, !rkey.isEmpty {
      title = rkey
    } else {
      title = isList
        ? String(localized: "List", comment: "Fallback display name for an unnamed list feed.")
        : String(localized: "Feed", comment: "Fallback display name for an unnamed custom feed.")
    }
    return IPadSidebarFeedEntry(
      id: uriString,
      title: title,
      systemImage: isList ? "list.bullet" : "number",
      fetchType: fetchType
    )
  }
}
#endif

// MARK: - Main Content Container View

@available(iOS 18.0, *)
struct MainContentView: View {
  private let logger = Logger(subsystem: "blue.catbird", category: "MainContentView")
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.modelContext) private var modelContext
  @Environment(\.openWindow) private var openWindow
  @Binding var selectedTab: Int

  // Side drawer state for home tab (compact iPhone only)
  @State private var isDrawerOpen = false
  @State private var isRootView = true
  @State private var selectedFeed: FetchType = .timeline
  @State private var currentFeedName: String = MainContentView.timelineFeedTitle

  #if os(iOS)
  @State private var sidebarSelection: MainTabSelection = .home
  @State private var sidebarFeedStore = IPadSidebarFeedStore()
  @State private var pendingCameraCapture: CameraCaptureMode?
  @State private var capturedMediaForComposer: CapturedMedia?
  @State private var composeOverlayActions = MainComposeOverlayActions()
  #endif

  // Auxiliary sheets
  @State private var showingComposerDrafts = false
  @State private var pendingSelectedDraft: DraftPostViewModel?
  @State private var showingNewMessageSheet = false
  @State private var newConversationRecipient: NewConversationRecipient?
  @State private var hasInitializedFeed = false
  @State private var showingVerifyEmailCode: String?
  @State private var showingGroupChatCode: String?
  @State private var showingEncryptedGroupInviteFragment: String?
  @State private var isRestoringFeed = false // Prevent saving during account switch
  @State private var drawerNavigationPath = NavigationPath()

  private var navigationManager: AppNavigationManager {
    sceneContext.navigationManager
  }

  private var isRegularSidebarLayout: Bool {
    horizontalSizeClass == .regular
  }

  // Whether the drawer's native toolbar chrome (close button + bottom-bar
  // shortcuts) should be visible. Keeping ToolbarItems resident and fading
  // them lets the bar animate smoothly with the drawer slide.
  private var drawerChromeVisible: Bool {
    !isRegularSidebarLayout && isDrawerOpen && selectedTab == 0
  }

  private var hasPendingCameraCapture: Bool {
    #if os(iOS)
    return pendingCameraCapture != nil
    #else
    return false
    #endif
  }

  private var isBlockedByOtherModal: Bool {
    showingComposerDrafts
      || showingNewMessageSheet
      || showingVerifyEmailCode != nil
      || showingGroupChatCode != nil
      || showingEncryptedGroupInviteFragment != nil
      || hasPendingCameraCapture
  }

  // MARK: - Per-Account Feed Memory

  /// Save the currently selected feed for the current account
  private func saveLastFeedForAccount() {
    // Don't save if we're in the middle of restoring/switching accounts
    guard !isRestoringFeed else { return }
    let userDID = appState.userDID
    let key = "lastSelectedFeed_\(userDID)"
    UserDefaults.standard.set(selectedFeed.identifier, forKey: key)
    logger.debug("💾 Saved last feed for account \(userDID): \(selectedFeed.identifier)")
  }

  /// Synchronously seed the saved feed & display title if available in UserDefaults so the
  /// first rendered frame shows the target feed without a second-frame state thrash.
  /// Returns `true` when resolved synchronously, or `false` when async fallback is required.
  @discardableResult
  private func seedSavedFeedSynchronouslyIfAvailable() -> Bool {
    let userDID = appState.userDID
    let key = "lastSelectedFeed_\(userDID)"
    guard let savedFeedIdentifier = UserDefaults.standard.string(forKey: key) else {
      return false
    }
    if savedFeedIdentifier == "timeline" {
      if selectedFeed != .timeline { selectedFeed = .timeline }
      if currentFeedName != Self.timelineFeedTitle { currentFeedName = Self.timelineFeedTitle }
      return true
    } else if savedFeedIdentifier.hasPrefix("feed:") {
      let uriString = String(savedFeedIdentifier.dropFirst("feed:".count))
      if let uri = try? ATProtocolURI(uriString: uriString) {
        let target: FetchType = .feed(uri)
        if selectedFeed != target { selectedFeed = target }
        let resolvedName = FetchType.lookupCachedGeneratorName(for: uri) ?? target.displayName
        if currentFeedName != resolvedName { currentFeedName = resolvedName }
        return true
      }
    } else if savedFeedIdentifier.hasPrefix("list:") {
      let remainder = String(savedFeedIdentifier.dropFirst("list:".count))
      let candidate: String
      if let range = remainder.range(of: "at://") {
        candidate = String(remainder[range.lowerBound...])
      } else {
        candidate = remainder
      }
      if let uri = try? ATProtocolURI(uriString: candidate) {
        let target: FetchType = .list(uri)
        if selectedFeed != target { selectedFeed = target }
        let resolvedName = FetchType.lookupCachedGeneratorName(for: uri) ?? target.displayName
        if currentFeedName != resolvedName { currentFeedName = resolvedName }
        return true
      }
    }
    return false
  }

  /// Restore the last selected feed for the current account
  private func restoreLastFeedForAccount() async {
    isRestoringFeed = true
    defer { isRestoringFeed = false }

    if seedSavedFeedSynchronouslyIfAvailable() {
      return
    }
    await loadDefaultFeed()
  }

  /// Load the default feed (first pinned feed or timeline)
  private func loadDefaultFeed() async {
    // First check for a pinned feed to use as default
    if let preferences = try? await appState.preferencesManager.getPreferences(),
       let firstPinnedFeed = preferences.pinnedFeeds.first,
       let uri = try? ATProtocolURI(uriString: firstPinnedFeed) {
      if firstPinnedFeed.contains("/app.bsky.graph.list/") {
        selectedFeed = .list(uri)
        currentFeedName = FetchType.list(uri).displayName
      } else {
        selectedFeed = .feed(uri)
        currentFeedName = FetchType.feed(uri).displayName // Will be updated by .task(id: selectedFeed)
      }
    } else {
      // Fallback to timeline
      selectedFeed = .timeline
      currentFeedName = Self.timelineFeedTitle
    }
  }
  #if os(iOS)
  private func handleRegularToCompactHandoff() {
    switch sidebarSelection {
    case .home, .search, .notifications, .messages:
      break
    case .profile:
      sidebarSelection = .home
      selectedTab = 0
      navigationManager.updateCurrentTab(0)
      navigationManager.navigate(to: .profile(appState.userDID), in: 0)
    case .feed(let uriString):
      if let entry = (sidebarFeedStore.pinnedEntries + sidebarFeedStore.savedEntries).first(where: { $0.id == uriString }) {
        selectedFeed = entry.fetchType
        currentFeedName = entry.title
      } else if let uri = try? ATProtocolURI(uriString: uriString) {
        selectedFeed = uriString.contains("/app.bsky.graph.list/") ? .list(uri) : .feed(uri)
      }
      sidebarSelection = .home
      selectedTab = 0
      navigationManager.updateCurrentTab(0)
    case .bookmarks:
      sidebarSelection = .home
      selectedTab = 0
      navigationManager.updateCurrentTab(0)
      navigationManager.navigate(to: .bookmarks, in: 0)
    case .lists:
      sidebarSelection = .home
      selectedTab = 0
      navigationManager.updateCurrentTab(0)
      navigationManager.navigate(to: .listManager, in: 0)
    case .circles:
      sidebarSelection = .home
      selectedTab = 0
      navigationManager.updateCurrentTab(0)
      navigationManager.navigate(to: .circlesFeed, in: 0)
    }
  }
  #endif

  var body: some View {
    ZStack(alignment: .top) {
      platformMainContent
      VStack(spacing: Space.xs) {
        NetworkStatusIndicator()
        ComposerOutboxBanner(
          onRetry: { item in
            Task { @MainActor in
              await ComposerOutbox.shared.retryNow(id: item.id, appState: appState)
            }
          },
          onEdit: { item in
            openComposerEditingOutboxItem(item)
          },
          onDiscard: { item in
            ComposerOutbox.shared.discard(id: item.id, appState: appState)
          }
        )
      }
    }
    .onChange(of: appState.networkMonitor.restorationGeneration) { _, _ in
      guard appState.networkMonitor.isConnected else { return }
      Task { @MainActor in
        await ComposerOutbox.shared.processAll(appState: appState, ignoreBackoff: true)
      }
    }
    .onChange(of: appState.userDID) { _, newDID in
      guard appState.networkMonitor.isConnected,
            ComposerOutbox.shared.hasPendingItems(for: newDID) else { return }
      Task { @MainActor in
        await ComposerOutbox.shared.processAll(appState: appState)
      }
    }
    .modifier(StartupPresentationQueueModifier(isBlockedByOtherModal: isBlockedByOtherModal))
    .modifier(CrossPlatformExternalIntentsModifier(
      showingVerifyEmailCode: $showingVerifyEmailCode,
      showingGroupChatCode: $showingGroupChatCode,
      showingEncryptedGroupInviteFragment: $showingEncryptedGroupInviteFragment,
      onComposeIntent: { prefillText in
        handleExternalComposeIntent(prefillText)
      }
    ))
    .modifier(CatalystToolbarHostModifier(
      selectedTab: $selectedTab,
      isDrawerOpen: $isDrawerOpen,
      isRootView: $isRootView,
      showingNewMessageSheet: $showingNewMessageSheet,
      appState: appState,
      openComposerResumingDraft: openComposerResumingDraft,
      onRefresh: {
        let manager = FeedStateStore.shared.stateManager(for: selectedFeed, appState: appState)
        await manager.refresh()
      }
    ))
    .modifier(MainComposeOverlayEnvironmentModifier(actions: composeOverlayActionsIfAvailable))
  }

  @ViewBuilder
  private var platformMainContent: some View {
    #if os(iOS)
    SideDrawer(
      isHomeSelected: selectedTab == 0,
      isRootView: $isRootView,
      isDrawerOpen: $isDrawerOpen,
      isEnabled: !isRegularSidebarLayout
    ) {
      MainTabView(
        selectedTab: $selectedTab,
        sidebarSelection: $sidebarSelection,
        selectedFeed: $selectedFeed,
        currentFeedName: $currentFeedName,
        isDrawerOpen: $isDrawerOpen,
        isRootView: $isRootView,
        isRegularSidebarLayout: isRegularSidebarLayout,
        sidebarFeedStore: sidebarFeedStore
      )
    } drawer: {
      MainDrawerContent(
        drawerNavigationPath: $drawerNavigationPath,
        selectedFeed: $selectedFeed,
        currentFeedName: $currentFeedName,
        isDrawerOpen: $isDrawerOpen,
        drawerChromeVisible: drawerChromeVisible
      )
    }
    .platformIgnoresSafeArea()
    .scrollDismissesKeyboard(.interactively)
    .toastContainer(using: appState.toastManager)
    .task(id: "\(appState.userDID)-\(isRegularSidebarLayout)") {
      guard isRegularSidebarLayout else { return }
      await sidebarFeedStore.loadAndObserve(appState: appState, modelContext: modelContext)
    }
    .onAppear {
      if !isRegularSidebarLayout && selectedTab == 3 {
        selectedTab = 0
        navigationManager.updateCurrentTab(0)
      }
      sidebarSelection = MainTabSelection(tabIndex: selectedTab)
      if !hasInitializedFeed {
        hasInitializedFeed = true
        isRestoringFeed = true
        let resolvedSync = seedSavedFeedSynchronouslyIfAvailable()
        isRestoringFeed = false
        if !resolvedSync {
          Task {
            await restoreLastFeedForAccount()
          }
        }
      }

      registerTabSelection()
      syncComposeOverlayActions()
    }
    .onChange(of: selectedTab) { _, newTab in
      if !isRegularSidebarLayout && newTab == 3 {
        selectedTab = 0
        sidebarSelection = .home
        navigationManager.updateCurrentTab(0)
        navigationManager.navigate(to: .profile(appState.userDID), in: 0)
        return
      }
      let mapped = MainTabSelection(tabIndex: newTab)
      if sidebarSelection.primaryTabIndex != newTab {
        sidebarSelection = mapped
      }
    }
    .onChange(of: horizontalSizeClass) { _, newSizeClass in
      if newSizeClass == .regular {
        if isDrawerOpen {
          isDrawerOpen = false
        }
      } else {
        handleRegularToCompactHandoff()
      }
    }
    .sheet(isPresented: $showingComposerDrafts, onDismiss: {
      if let draft = pendingSelectedDraft {
        pendingSelectedDraft = nil
        openComposerRestoring(draft)
      }
    }) {
      DraftsListView(appState: appState) { draftViewModel in
        pendingSelectedDraft = draftViewModel
        showingComposerDrafts = false
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
    .fullScreenCover(item: $pendingCameraCapture, onDismiss: {
      if let media = capturedMediaForComposer {
        capturedMediaForComposer = nil
        presentUnifiedComposer(capturedMedia: media)
      }
    }) { mode in
      PlatformAgeProtectedContent(operation: .generalContent) {
        CameraCaptureView(
          mode: mode,
          onCapture: { media in
            capturedMediaForComposer = media
            pendingCameraCapture = nil
          },
          onCancel: {
            pendingCameraCapture = nil
          }
        )
        .ignoresSafeArea()
      }
    }
    .sheet(isPresented: $showingNewMessageSheet, onDismiss: { newConversationRecipient = nil }) {
      PlatformAgeProtectedContent(operation: .directMessaging) {
        NewConversationView(preselectedRecipient: newConversationRecipient)
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .presentationDetents([.large])
      .presentationDragIndicator(.visible)
    }
    .onChange(of: sceneContext.navigationManager.pendingNewConversationRecipient) { _, recipient in
      guard let recipient else { return }
      sceneContext.navigationManager.pendingNewConversationRecipient = nil
      openNewConversation(with: recipient)
    }
    .onChange(of: isDrawerOpen) { _, newValue in
      // When drawer closes, reset the drawer navigation path to prevent stale state
      if !newValue {
        drawerNavigationPath = NavigationPath()
      }
    }
    .onChange(of: drawerNavigationPath) { _, newPath in
      // When navigating inside the drawer, update isRootView so the sidebar
      // button and SideDrawer canOpen stay in sync.
      if isDrawerOpen && newPath.count > 0 {
        isRootView = false
      } else if newPath.count == 0 && !sceneContext.navigationManager.hasItems(in: 0) {
        isRootView = true
      }
    }
    .onChange(of: appState.userDID) { oldDID, newDID in
      // Account switched - restore last feed for this account
      guard oldDID != newDID else { return }
      logger.debug("🔄 Account switched from \(oldDID) to \(newDID) - restoring last feed")

      syncComposeOverlayActions()

      // Set flag to prevent saving during restoration
      isRestoringFeed = true

      // IMMEDIATELY reset feed synchronously to prevent overlay
      selectedFeed = .timeline
      currentFeedName = Self.timelineFeedTitle

      // Reset initialization flag
      hasInitializedFeed = false

      // Clear drawer state
      isDrawerOpen = false
      drawerNavigationPath = NavigationPath()

      // THEN restore last feed for new account asynchronously
      Task {
        await restoreLastFeedForAccount()
      }
    }
    .onChange(of: sceneContext.activityRegistrationID) { _, _ in
      syncComposeOverlayActions()
    }
    .onChange(of: selectedFeed) { oldFeed, newFeed in
      // Save the selected feed for the current account whenever it changes
      if oldFeed.identifier != newFeed.identifier {
        saveLastFeedForAccount()
      }
    }
    .task(id: selectedFeed) {
      // Fetch feed name when selectedFeed changes to a custom feed
      if case .feed(let uri) = selectedFeed {
        if !currentFeedName.isEmpty
          && currentFeedName != "Feed"
          && currentFeedName != Self.fallbackFeedTitle
          && currentFeedName != "Timeline"
          && currentFeedName != Self.timelineFeedTitle {
          return
        }
        if let cachedName = FetchType.lookupCachedGeneratorName(for: uri) {
          currentFeedName = cachedName
          return
        }
        if let client = appState.atProtoClient {
          do {
            let result = try await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri))
            if result.responseCode == 200, let data = result.data {
              await MainActor.run {
                currentFeedName = data.view.displayName ?? Self.fallbackFeedTitle
              }
            } else {
              await MainActor.run {
                currentFeedName = FetchType.feed(uri).displayName
              }
            }
          } catch {
            logger.error("Failed to fetch feed name: \(error.localizedDescription)")
            await MainActor.run {
              currentFeedName = FetchType.feed(uri).displayName
            }
          }
        }
      } else if case .timeline = selectedFeed {
        await MainActor.run {
          currentFeedName = Self.timelineFeedTitle
        }
      } else if case .list(let uri) = selectedFeed {
        if !currentFeedName.isEmpty
          && currentFeedName != "List"
          && currentFeedName != Self.fallbackListTitle
          && currentFeedName != "Timeline"
          && currentFeedName != Self.timelineFeedTitle {
          return
        }
        if let cachedName = FetchType.lookupCachedGeneratorName(for: uri) {
          currentFeedName = cachedName
          return
        }
        do {
          let listDetails = try await appState.listManager.getListDetails(uri.uriString())
          await MainActor.run {
            currentFeedName = listDetails.name
          }
        } catch {
          logger.error("Failed to fetch list name: \(error.localizedDescription)")
          await MainActor.run {
            currentFeedName = FetchType.list(uri).displayName
          }
        }
      }
    }

    #elseif os(macOS)
    PlatformAgeProtectedContent(operation: .generalContent, identityKey: "macos_main_\(appState.userDID)") {
      MacOSMainView()
        .id(appState.userDID)
        .onAppear {
          Task {
            if !hasInitializedFeed {
              hasInitializedFeed = true
              await restoreLastFeedForAccount()
            }
          }
        }
    }
    .equatable()
    #endif
  }
}

// MARK: - MainContentView Actions

extension MainContentView {
  private static var timelineFeedTitle: String {
    String(localized: "Timeline", comment: "Display name for the primary Following timeline feed.")
  }

  private static var fallbackFeedTitle: String {
    String(localized: "Feed", comment: "Fallback display name for an unnamed custom feed.")
  }

  private static var fallbackListTitle: String {
    String(localized: "List", comment: "Fallback display name for an unnamed list feed.")
  }

  static func bindTabSelection(
    context: SceneNavigationContext,
    selectedTab: Binding<Int>
  ) {
    let manager = context.navigationManager
    manager.registerTabSelectionCallback { [weak context, weak manager] newTab in
      guard let context, !context.isInvalidated else { return }
      guard selectedTab.wrappedValue != newTab else { return }
      Task { @MainActor [weak context, weak manager] in
        guard let context, !context.isInvalidated, let manager else { return }
        let targetTab = manager.currentTabIndex
        if selectedTab.wrappedValue != targetTab {
          selectedTab.wrappedValue = targetTab
        }
      }
    }
  }

  private func registerTabSelection() {
    Self.bindTabSelection(context: sceneContext, selectedTab: $selectedTab)
  }

  private var shouldUseFABZoomTransition: Bool {
    #if os(iOS)
    switch sidebarSelection {
    case .home, .profile, .feed:
      return true
    default:
      return false
    }
    #else
    return false
    #endif
  }

  private func handleExternalComposeIntent(_ prefillText: String?) {
    #if os(macOS)
    let trimmed = prefillText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty {
      openWindow(id: "compose")
    } else {
      sceneContext.presentPostComposer(initialText: prefillText)
    }
    #else
    Task { @MainActor in
      await openFreshComposerWithPrefilledText(prefillText ?? "")
    }
    #endif
  }

  private func presentUnifiedComposer(
    initialText: String? = nil,
    editingClaim: ComposerDraftClaim? = nil,
    useZoomTransition: Bool = false
  ) {
    guard !sceneContext.isInvalidated else { return }
    let request = ScenePostComposerRequest(
      initialText: initialText,
      editingClaim: editingClaim
    )
    if useZoomTransition {
      SceneComposerPresentationBridge.shared.markZoomTransition(for: request.id)
    }
    sceneContext.postComposerRequest = request
  }

  #if os(iOS)
  private func presentUnifiedComposer(capturedMedia: CapturedMedia) {
    guard !sceneContext.isInvalidated else { return }
    let request = ScenePostComposerRequest()
    SceneComposerPresentationBridge.shared.registerCapturedMedia(capturedMedia, for: request.id)
    sceneContext.postComposerRequest = request
  }
  #endif

  private func openComposerResumingDraft() {
    let session = sceneContext.composerEditingSession
    guard !sceneContext.isInvalidated else { return }
    if let claim = session.activeClaim {
      guard session.resume(claim: claim) else {
        showComposerIssue(
          session.lastIssue ?? String(localized: "Could not reopen your draft", comment: "Toast error when minimized post draft cannot be reopened.")
        )
        return
      }
      presentUnifiedComposer(editingClaim: claim, useZoomTransition: shouldUseFABZoomTransition)
    } else {
      presentUnifiedComposer(useZoomTransition: shouldUseFABZoomTransition)
    }
  }

  private func stashWorkingDraft(
    destinationAvailable: Bool = true
  ) async -> WorkingDraftStashPolicy.Result {
    let session = sceneContext.composerEditingSession
    let snapshot = session.snapshot()
    return await WorkingDraftStashPolicy.perform(
      hasWorkingDraft: snapshot != nil,
      destinationAvailable: destinationAvailable,
      save: {
        guard let snapshot else { return false }
        do {
          try session.stash(snapshot)
          return true
        } catch {
          return false
        }
      },
      clearAfterSave: {} // The session detaches only the successfully saved snapshot.
    )
  }

  /// Presents a fresh composer with no draft, stashing any active working draft first.
  private func openFreshComposerStashingDraft() async {
    await openFreshComposer(initialText: nil)
  }

  /// Presents a fresh composer prefilled with text, stashing any active working draft first.
  private func openFreshComposerWithPrefilledText(_ text: String) async {
    await openFreshComposer(initialText: text.isEmpty ? nil : text)
  }

  private func openFreshComposer(initialText: String?) async {
    let result = await stashWorkingDraft()
    guard result.allowsTransition else {
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "Could not save your current draft", comment: "Toast error when current post draft cannot be saved before starting a new action."),
          icon: "exclamationmark.triangle.fill"
        )
      )
      return
    }
    guard !sceneContext.isInvalidated else { return }
    presentUnifiedComposer(initialText: initialText, useZoomTransition: shouldUseFABZoomTransition)
  }

  private func openComposerRestoring(_ draft: DraftPostViewModel) {
    guard !sceneContext.isInvalidated else { return }
    do {
      let session = sceneContext.composerEditingSession
      let claim = try session.restoreSaved(draft)
      presentUnifiedComposer(editingClaim: claim)
    } catch {
      showComposerIssue(error.localizedDescription)
    }
  }

  private func openComposerEditingOutboxItem(_ item: ComposerOutboxItem) {
    guard !sceneContext.isInvalidated, item.accountDID == appState.userDID else { return }
    do {
      let claim = try sceneContext.composerEditingSession.beginNew(draft: item.draft)
      // Remove from the outbox only after the editing session claims the draft so
      // queued media references remain continuously protected.
      ComposerOutbox.shared.takeForEditing(id: item.id)
      presentUnifiedComposer(editingClaim: claim)
    } catch {
      showComposerIssue(error.localizedDescription)
    }
  }

  private func showComposerIssue(_ message: String) {
    appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }

  private func openDraftsBrowser() {
    showingComposerDrafts = true
  }

  #if os(iOS)
  private func beginCameraCapture(_ mode: CameraCaptureMode) async {
    let cameraAvailable = UIImagePickerController.isSourceTypeAvailable(.camera)
    let result = await stashWorkingDraft(destinationAvailable: cameraAvailable)
    guard result != .destinationUnavailable else {
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "Camera is unavailable on this device", comment: "Toast error when device camera is unavailable."),
          icon: "camera.fill"
        )
      )
      return
    }
    guard result.allowsTransition else {
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "Could not save your current draft", comment: "Toast error when current post draft cannot be saved before starting a new action."),
          icon: "exclamationmark.triangle.fill"
        )
      )
      return
    }
    pendingCameraCapture = mode
  }
  #endif

  #if os(iOS)
  private var composeOverlayActionsIfAvailable: MainComposeOverlayActions? {
    composeOverlayActions
  }

  private func syncComposeOverlayActions() {
    composeOverlayActions.compose = { openComposerResumingDraft() }
    composeOverlayActions.newPost = {
      Task { @MainActor in
        await openFreshComposerStashingDraft()
      }
    }
    composeOverlayActions.showDrafts = { openDraftsBrowser() }
    composeOverlayActions.takePhoto = {
      Task { @MainActor in
        await beginCameraCapture(.photo)
      }
    }
    composeOverlayActions.recordVideo = {
      Task { @MainActor in
        await beginCameraCapture(.video)
      }
    }
    composeOverlayActions.revertDraft = {
      let currentSession = sceneContext.composerEditingSession
      if let claim = currentSession.activeClaim, !currentSession.revert(claim: claim) {
        showComposerIssue(
          currentSession.lastIssue ?? String(localized: "Could not revert your draft changes", comment: "Toast error when reverting minimized draft changes fails.")
        )
      }
    }
    composeOverlayActions.clearDraft = {
      let currentSession = sceneContext.composerEditingSession
      if let claim = currentSession.activeClaim, !currentSession.discard(claim: claim) {
        showComposerIssue(
          currentSession.lastIssue ?? String(localized: "Could not discard your draft", comment: "Toast error when current post draft cannot be discarded.")
        )
      }
    }
  }
  #else
  private var composeOverlayActionsIfAvailable: MainComposeOverlayActions? { nil }
  #endif

  /// A "Message" entry point with no existing conversation.
  @MainActor
  func openNewConversation(with recipient: NewConversationRecipient) {
    #if os(iOS)
    let navigation = sceneContext.navigationManager
    MLSDirectDraftRoute.rememberRecipient(recipient, accountDID: appState.userDID)
    navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
    navigation.tabSelection?(AppNavigationManager.chatTabIndex)
    navigation.targetMLSConversationId = MLSDirectDraftRoute.selectionID(recipientDID: recipient.did)
    #else
    newConversationRecipient = recipient
    showingNewMessageSheet = true
    #endif
  }
}

// MARK: - Cross-Platform External URL Intents Modifier

private struct CrossPlatformExternalIntentsModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  @Binding var showingVerifyEmailCode: String?
  @Binding var showingGroupChatCode: String?
  @Binding var showingEncryptedGroupInviteFragment: String?
  let onComposeIntent: (String?) -> Void

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: Binding(
        get: { showingVerifyEmailCode != nil },
        set: {
          if !$0 {
            showingVerifyEmailCode = nil
            sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
          }
        }
      )) {
        if let code = showingVerifyEmailCode {
          VerifyEmailIntentView(code: code)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
        }
      }
      .sheet(isPresented: Binding(
        get: { showingGroupChatCode != nil },
        set: {
          if !$0 {
            showingGroupChatCode = nil
            sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
          }
        }
      )) {
        if let code = showingGroupChatCode {
          PlatformAgeProtectedContent(operation: .groupMessaging) {
            GroupChatJoinIntentView(code: code)
          }
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
      }
      .sheet(isPresented: Binding(
        get: { showingEncryptedGroupInviteFragment != nil },
        set: {
          if !$0 {
            showingEncryptedGroupInviteFragment = nil
            sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
          }
        }
      )) {
        if let rawFragment = showingEncryptedGroupInviteFragment {
          MLSEncryptedGroupInviteSheet(rawFragment: rawFragment)
            .platformAgeProtected(.groupMessaging)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
        }
      }
      .onChange(of: appState.isAuthenticated, initial: true) { _, isAuth in
        if isAuth {
          sceneContext.urlHandler.externalIntentPresenter.flushPendingIntent(with: appState)
        }
      }
      .onChange(of: sceneContext.urlHandler.externalIntentPresenter.activeIntent, initial: true) { _, newIntent in
        guard let intent = newIntent else { return }
        switch intent {
        case .compose(let text):
          onComposeIntent(text)
          sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
        case .verifyEmail(let code):
          showingVerifyEmailCode = code
        case .groupChatJoin(let code):
          showingGroupChatCode = code
        case .encryptedGroupJoin(let rawFragment):
          showingEncryptedGroupInviteFragment = rawFragment
        @unknown default:
          break
        }
      }
  }
}

// MARK: - Platform Helper Modifiers

private struct CatalystToolbarHostModifier: ViewModifier {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Binding var selectedTab: Int
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool
  @Binding var showingNewMessageSheet: Bool
  let appState: AppState
  let openComposerResumingDraft: @MainActor () -> Void
  let onRefresh: () async -> Void

  func body(content: Content) -> some View {
    #if targetEnvironment(macCatalyst)
    content.modifier(CatalystToolbarBridge(
      selectedTab: $selectedTab,
      isDrawerOpen: $isDrawerOpen,
      isRootView: $isRootView,
      showingPostComposer: Binding(
        get: { sceneContext.postComposerRequest != nil },
        set: { isPresented in
          if isPresented {
            openComposerResumingDraft()
          } else {
            sceneContext.postComposerRequest = nil
          }
        }
      ),
      showingNewMessageSheet: $showingNewMessageSheet,
      showingSettings: Binding(
        get: { sceneContext.settingsRequest != nil },
        set: { isPresented in
          if isPresented {
            sceneContext.presentSettings(.home)
          } else {
            sceneContext.settingsRequest = nil
          }
        }
      ),
      appState: appState,
      onRefresh: onRefresh
    ))
    #else
    content
    #endif
  }
}

// MARK: - Conditional Navigation Transition Helper

extension View {
  @available(iOS 18.0, macOS 15.0, *)
  @ViewBuilder
  func applyComposerNavigationTransition(enabled: Bool, sourceID: String, namespace: Namespace.ID) -> some View {
    #if os(iOS)
    if enabled {
      self.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
    } else {
      self
    }
    #else
    self
    #endif
  }
}

#if os(iOS)
private extension View {
  /// Hides the navigation bar and bottom bar materials for the drawer's
  /// `NavigationStack`, so the underlying `DrawerGlassSurface` shows through.
  func drawerNavigationGlassChrome() -> some View {
    self
      .toolbarBackground(.hidden, for: .navigationBar)
      .toolbarBackground(.hidden, for: .bottomBar)
  }
}
#endif

// MARK: - Scroll Edge Effect Style

private struct SoftScrollEdgeEffectModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if compiler(>=6.2)
    if #available(iOS 26.0, macOS 26.0, *) {
      content.scrollEdgeEffectStyle(.soft, for: .all)
    } else {
      content
    }
    #else
    content
    #endif
  }
}

// MARK: - ContentViewModifiers

private struct ContentViewModifiers: ViewModifier {
  let appStateManager: AppStateManager

  // Auth alerts are presented by CatbirdApp's scene root so they also show over the sign-in screen.
  func body(content: Content) -> some View {
    content
      .onChange(of: appStateManager.lifecycle) { _, newValue in
        if case .authenticated = newValue {
          Task { @MainActor in
            await FeedStateStore.shared.triggerPostAuthenticationFeedLoad()
          }
        }
      }
      .modifier(AppStateThemeModifier(appStateManager: appStateManager))
  }
}

// Helper modifier to apply theme/font only when authenticated
private struct AppStateThemeModifier: ViewModifier {
  let appStateManager: AppStateManager

  func body(content: Content) -> some View {
    if let appState = appStateManager.lifecycle.appState {
      content
        .applyTheme(appState.themeManager)
        .fontManager(appState.fontManager)
        .environment(\.toastManager, appState.toastManager)
    } else {
      content
    }
  }
}

// MARK: - Main Compose Overlay Environment

@MainActor
final class MainComposeOverlayActions {
  var compose: () -> Void = {}
  var newPost: () -> Void = {}
  var showDrafts: () -> Void = {}
  var takePhoto: () -> Void = {}
  var recordVideo: () -> Void = {}
  var revertDraft: () -> Void = {}
  var clearDraft: () -> Void = {}
}

extension EnvironmentValues {
  @Entry var mainComposeOverlayActions: MainComposeOverlayActions? = nil
}

private struct MainComposeOverlayEnvironmentModifier: ViewModifier {
  let actions: MainComposeOverlayActions?

  func body(content: Content) -> some View {
    content.environment(\.mainComposeOverlayActions, actions)
  }
}

#if os(iOS)
/// Renders the floating compose FAB using actions injected via environment so
/// tab descriptors and tab root views do not carry closure or AnyView properties.
struct MainComposeOverlayView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.mainComposeOverlayActions) private var actions
  var selectedFeed: FetchType? = nil
  var currentFeedName: String? = nil
  var matchedSourceID: String = "compose"

  var body: some View {
    #if !targetEnvironment(macCatalyst)
    if let actions {
      Group {
        if #available(iOS 26.0, *) {
          GlassEffectContainer(spacing: Space.xl) {
            fab(actions: actions)
          }
        } else {
          fab(actions: actions)
        }
      }
      .ignoresSafeArea(.keyboard, edges: .bottom)
    }
    #endif
  }

  private var canShowFABAskCatbird: Bool {
    FAB.allowsAskCatbird(
      isAvailable: CopilotAvailability.isAvailable,
      userDID: appState.userDID,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent)
    )
  }

  private var fabAskCatbirdAction: (() -> Void)? {
    guard canShowFABAskCatbird else { return nil }
    return {
      sceneContext.presentCopilot(context: .general)
    }
  }

  private var fabAskCatbirdFeedAction: (name: String, action: () -> Void)? {
    guard canShowFABAskCatbird,
          let selectedFeed,
          let currentFeedName
    else { return nil }
    let trimmedName = currentFeedName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else { return nil }
    switch selectedFeed {
    case .feed(let uri):
      return (
        name: trimmedName,
        action: {
          sceneContext.presentCopilot(context: .feed(uri: uri.uriString(), name: trimmedName))
        }
      )
    case .list(let uri):
      return (
        name: trimmedName,
        action: {
          sceneContext.presentCopilot(context: .list(uri: uri.uriString(), name: trimmedName, description: nil))
        }
      )
    default:
      return nil
    }
  }

  private func fab(actions: MainComposeOverlayActions) -> some View {
    let session = sceneContext.composerEditingSession
    return FAB(
      composeAction: { actions.compose() },
      feedsAction: {},
      showFeedsButton: false,
      hasMinimizedComposer: session.hasMinimizedDraft,
      newPostAction: { actions.newPost() },
      showDraftsAction: { actions.showDrafts() },
      takePhotoAction: { actions.takePhoto() },
      recordVideoAction: { actions.recordVideo() },
      isEditingSavedDraft: session.savedDraftID != nil,
      revertDraftAction: { actions.revertDraft() },
      clearDraftAction: { actions.clearDraft() },
      askCatbirdAction: fabAskCatbirdAction,
      askCatbirdFeedAction: fabAskCatbirdFeedAction,
      matchedSourceID: matchedSourceID
    )
  }
}
#endif

// MARK: - Main Tab Bar & Drawer Containers (Isolated Selection & Layout)

#if os(iOS)
@available(iOS 18.0, *)
private struct MainTabView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Binding var selectedTab: Int
  @Binding var sidebarSelection: MainTabSelection
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool
  let isRegularSidebarLayout: Bool
  let sidebarFeedStore: IPadSidebarFeedStore

  private var mainTabSelectionBinding: Binding<MainTabSelection> {
    Binding(
      get: { sidebarSelection },
      set: { newValue in
        if let newTab = newValue.primaryTabIndex {
          if sidebarSelection == newValue && selectedTab == newTab {
            sceneContext.navigationManager.triggerTabReselection(for: newTab)
          } else {
            sidebarSelection = newValue
            selectedTab = newTab
            sceneContext.navigationManager.updateCurrentTab(newTab)
          }
        } else {
          sidebarSelection = newValue
          // Keep currentTabIndex anchored on Home (0) for cross-app routes from sidebar sections.
          sceneContext.navigationManager.updateCurrentTab(0)
        }
      }
    )
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      // Compact mode keeps 4 tabs only (Home, Notifications, Messages, Search), with Profile
      // accessed via the Feeds Start Page header and avatar menu. Regular width adds Profile
      // alongside the sidebar library and feeds sections. Keep role: .search last so UITabBar
      // platter transitions never reorder across search.
      TabView(selection: mainTabSelectionBinding) {
        HomeTab(
          selectedFeed: $selectedFeed,
          currentFeedName: $currentFeedName,
          isDrawerOpen: $isDrawerOpen,
          isRootView: $isRootView
        )

        NotificationsTab()

        if isRegularSidebarLayout {
          MainProfileTab()
        }

        MessagesTab()

        SearchTab()

        // iPadOS Sidebar-only Library Section (mirrors MacOSUnifiedSidebar)
        if isRegularSidebarLayout {
          TabSection("Library") {
            Tab("Bookmarks", systemImage: "bookmark", value: MainTabSelection.bookmarks) {
              IPadSidebarLibraryTabView(kind: .bookmarks)
                .id("sidebar_bookmarks_\(appState.userDID)")
            }
            .tabPlacement(.sidebarOnly)

            Tab("Lists & Packs", systemImage: "list.bullet.rectangle", value: MainTabSelection.lists) {
              IPadSidebarLibraryTabView(kind: .lists)
                .id("sidebar_lists_\(appState.userDID)")
            }
            .tabPlacement(.sidebarOnly)

            if appState.circlesEnabled {
              Tab("Circles", systemImage: "person.2.circle", value: MainTabSelection.circles) {
                IPadSidebarLibraryTabView(kind: .circles)
                  .id("sidebar_circles_\(appState.userDID)")
              }
              .tabPlacement(.sidebarOnly)
            }
          }
          .tabPlacement(.sidebarOnly)
        }

        // iPadOS Sidebar-only Pinned Feeds Section
        if isRegularSidebarLayout && !sidebarFeedStore.pinnedEntries.isEmpty {
          TabSection("Pinned") {
            ForEach(sidebarFeedStore.pinnedEntries) { entry in
              Tab(entry.title, systemImage: entry.systemImage, value: MainTabSelection.feed(entry.id)) {
                IPadSidebarFeedTabView(entry: entry)
                  .id("sidebar_pinned_\(appState.userDID)_\(entry.id)")
              }
              .tabPlacement(.sidebarOnly)
            }
          }
          .tabPlacement(.sidebarOnly)
        }

        // iPadOS Sidebar-only Saved Feeds Section
        if isRegularSidebarLayout && !sidebarFeedStore.savedEntries.isEmpty {
          TabSection("Saved") {
            ForEach(sidebarFeedStore.savedEntries) { entry in
              Tab(entry.title, systemImage: entry.systemImage, value: MainTabSelection.feed(entry.id)) {
                IPadSidebarFeedTabView(entry: entry)
                  .id("sidebar_saved_\(appState.userDID)_\(entry.id)")
              }
              .tabPlacement(.sidebarOnly)
            }
          }
          .tabPlacement(.sidebarOnly)
        }
      }
      .modifier(MainTabBarPlatformModifier())
      .onChange(of: selectedTab, initial: true) { _, newValue in
        if sceneContext.navigationManager.currentTabIndex != newValue {
          sceneContext.navigationManager.updateCurrentTab(newValue)
        }
      }
    }
  }
}

private struct MainTabBarPlatformModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if targetEnvironment(macCatalyst)
    content
      .toolbar(.hidden, for: .tabBar)
      .tabViewStyle(.sidebarAdaptable)
    #else
    content
      .tabViewStyle(.sidebarAdaptable)
    #endif
  }
}

private struct MainDrawerContent: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Binding var drawerNavigationPath: NavigationPath
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  let drawerChromeVisible: Bool

  var body: some View {
    NavigationStack(path: $drawerNavigationPath) {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "drawer_\(appState.userDID)") {
        FeedsStartPage(
          appState: appState,
          selectedFeed: $selectedFeed,
          currentFeedName: $currentFeedName,
          isDrawerOpen: $isDrawerOpen
        )
        // A new identity per account rebuilds the drawer's view model and profile header.
        .id(appState.userDID)
      }
      .equatable()
      .containerBackground(.clear, for: .navigation)
      .navigationDestination(for: NavigationDestination.self) { destination in
        NavigationHandler.viewForDestination(
          destination,
          path: $drawerNavigationPath,
          appState: appState
        )
      }
      // Native toolbar items for the drawer. These are ALWAYS present in
      // the view tree — visibility is driven by opacity / hit-testing /
      // accessibility, never by conditional structural insertion. Toggling
      // ToolbarItem membership on `isDrawerOpen` made SwiftUI tear down and
      // rebuild the NavigationStack's bars as the drawer animated open/closed,
      // which produced the toolbar flicker. Keeping them resident and fading
      // them lets the bar animate smoothly with the drawer slide.
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button { isDrawerOpen = false } label: { Image(systemName: "xmark") }
            .opacity(drawerChromeVisible ? 1 : 0)
            .allowsHitTesting(drawerChromeVisible)
            .accessibilityHidden(!drawerChromeVisible)
            .accessibilityLabel("Close Feeds Menu")
        }
        ToolbarItem(placement: .bottomBar) {
          Button {
            let userDID = appState.userDID
            sceneContext.navigationManager.navigate(to: .profile(userDID), in: 0)
            isDrawerOpen = false
          } label: { Label("Profile", systemImage: "person") }
            .opacity(drawerChromeVisible ? 1 : 0)
            .allowsHitTesting(drawerChromeVisible)
            .accessibilityHidden(!drawerChromeVisible)
            .accessibilityLabel("Profile")
        }
        ToolbarItem(placement: .bottomBar) {
          Button {
            sceneContext.navigationManager.navigate(to: .bookmarks)
            isDrawerOpen = false
          } label: { Label("Bookmarks", systemImage: "bookmark") }
            .opacity(drawerChromeVisible ? 1 : 0)
            .allowsHitTesting(drawerChromeVisible)
            .accessibilityHidden(!drawerChromeVisible)
            .accessibilityLabel("Bookmarks")
            .nuxNudge(id: .bookmarksAnnouncement)
        }
        ToolbarItem(placement: .bottomBar) {
          Button {
            sceneContext.navigationManager.navigate(to: .listManager)
            isDrawerOpen = false
          } label: { Label("Lists & Packs", systemImage: "list.bullet") }
            .opacity(drawerChromeVisible ? 1 : 0)
            .allowsHitTesting(drawerChromeVisible)
            .accessibilityHidden(!drawerChromeVisible)
            .accessibilityLabel("Lists & Packs")
        }
      }
    }
    .drawerNavigationGlassChrome()
  }
}

// MARK: - Tab Content Subviews (Isolated Badge & Layout Updates)

private struct HomeTab: TabContent {
  typealias TabValue = MainTabSelection
  @Environment(AppState.self) private var appState
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool

  var body: some TabContent<MainTabSelection> {
    Tab("Home", systemImage: "house", value: MainTabSelection.home) {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_home_\(appState.userDID)") {
        HomeView(
          selectedFeed: $selectedFeed,
          currentFeedName: $currentFeedName,
          isDrawerOpen: $isDrawerOpen,
          isRootView: $isRootView
        )
        .id(appState.userDID)
      }
      .equatable()
    }
    .accessibilityIdentifier("tab_home")
  }
}

private struct SearchTab: TabContent {
  typealias TabValue = MainTabSelection
  @Environment(AppState.self) private var appState

  var body: some TabContent<MainTabSelection> {
    Tab(value: MainTabSelection.search, role: .search) {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_search_\(appState.userDID)") {
        RefinedSearchView(appState: appState)
          .id(appState.userDID)
      }
      .equatable()
    }
    .accessibilityIdentifier("tab_search")
  }
}

private struct NotificationsTab: TabContent {
  typealias TabValue = MainTabSelection
  @Environment(AppState.self) private var appState

  var body: some TabContent<MainTabSelection> {
    Tab("Notifications", systemImage: "bell", value: MainTabSelection.notifications) {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_notifications_\(appState.userDID)") {
        NotificationsView(appState: appState)
          .id(appState.userDID)
      }
      .equatable()
    }
    .badge(appState.notificationManager.unreadCount > 0 ? appState.notificationManager.unreadCount : 0)
    .accessibilityIdentifier("tab_notifications")
  }
}

private struct MainProfileTab: TabContent {
  typealias TabValue = MainTabSelection
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  var body: some TabContent<MainTabSelection> {
    let profilePath = sceneContext.navigationManager.pathBinding(for: 3)
    Tab("Profile", systemImage: "person", value: MainTabSelection.profile) {
      AdaptiveDetailNavigationStack(path: profilePath) { listPath in
        PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_profile_\(appState.userDID)") {
          UnifiedProfileView(
            appState: appState,
            path: listPath
          )
          .id(appState.userDID)
        }
        .equatable()
        .overlay(alignment: .bottomTrailing) {
          ProfileComposeOverlayHost()
        }
      } destination: { destination, detailPath in
        NavigationHandler.viewForDestination(
          destination,
          path: detailPath,
          appState: appState
        )
      } detailDestinations: { detailPath in
        ProfileNavigationDestinationModifier(
          appState: appState,
          path: detailPath
        )
      }
    }
    .accessibilityIdentifier("tab_profile")
  }
}

private struct ProfileComposeOverlayHost: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @State private var hasMountedOverlay = false

  var body: some View {
    let isActiveTab = sceneContext.navigationManager.currentTabIndex == 3
    Group {
      if (isActiveTab || hasMountedOverlay)
        && !sceneContext.navigationManager.hasItems(in: 3)
        && appState.ageAccess.allows(.generalContent) {
        MainComposeOverlayView(
          matchedSourceID: isActiveTab ? "compose" : "compose.inactive.profile"
        )
      }
    }
    .onChange(of: isActiveTab, initial: true) { _, active in
      if active && !hasMountedOverlay {
        hasMountedOverlay = true
      }
    }
  }
}

private struct MessagesTab: TabContent {
  typealias TabValue = MainTabSelection
  @Environment(AppState.self) private var appState

  var body: some TabContent<MainTabSelection> {
    Tab("Messages", systemImage: "envelope", value: MainTabSelection.messages) {
      PlatformAgeProtectedContent(operation: .directMessaging, identityKey: "tab_messages_\(appState.userDID)") {
        ChatTabView()
          .id(appState.userDID)
      }
      .equatable()
    }
    .badge(appState.totalMessagesUnreadCount > 0 ? appState.totalMessagesUnreadCount : 0)
    .accessibilityIdentifier("tab_messages")
  }
}

// MARK: - iPadOS Sidebar Tab Views

private struct IPadSidebarLibraryTabView: View {
  enum Kind {
    case bookmarks
    case lists
    case circles
  }

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  let kind: Kind

  @State private var path = NavigationPath()

  var body: some View {
    AdaptiveDetailNavigationStack(path: $path) { listPath in
      PlatformAgeProtectedContent(operation: .generalContent) {
        rootContent(path: listPath)
      }
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          SettingsAvatarToolbarButton {
            sceneContext.presentSettings(.home)
          }
        }
      }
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
  private func rootContent(path: Binding<NavigationPath>) -> some View {
    switch kind {
    case .bookmarks:
      BookmarksView(path: path)
        .navigationTitle(Text("Bookmarks", comment: "Navigation bar title for saved bookmarks."))
        .toolbarTitleDisplayMode(.large)
    case .lists:
      ListsManagerView()
        .navigationTitle(Text("Lists & Packs", comment: "Navigation bar title for managing lists and starter packs."))
        .toolbarTitleDisplayMode(.large)
    case .circles:
      CirclesFeedView(path: path)
    }
  }
}

private struct IPadSidebarFeedTabView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  let entry: IPadSidebarFeedEntry

  @State private var path = NavigationPath()
  @State private var showingQuickFilter = false
  @State private var feedContext = HomeFeedContextModel()

  var body: some View {
    let capturedAppState = appState
    AdaptiveDetailNavigationStack(path: $path) { listPath in
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "sidebar_feed_\(appState.userDID)_\(entry.id)") {
        FeedView(
          fetch: entry.fetchType,
          path: listPath
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .platformIgnoresSafeArea()
        .overlay(alignment: .bottomTrailing) {
          if path.isEmpty {
            MainComposeOverlayView()
          }
        }
        .navigationTitle(entry.title)
        .ensureNavigationFonts()
        .toolbarTitleDisplayMode(.large)
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            HomeFeedContextMenuButton(
              fetchType: entry.fetchType,
              feedTitle: entry.title,
              model: feedContext,
              navigationPath: listPath,
              onOpenQuickFilters: {
                showingQuickFilter = true
              }
            )
          }
          ToolbarItem(placement: .primaryAction) {
            SettingsAvatarToolbarButton(
              onOpenQuickFilters: {
                showingQuickFilter = true
              }
            ) {
              sceneContext.presentSettings(.home)
            }
          }
        }
      }
      .equatable()
    } destination: { destination, detailPath in
      NavigationHandler.viewForDestination(
        destination,
        path: detailPath,
        appState: appState
      )
      .ensureDeepNavigationFonts()
    }
    .sheet(isPresented: $showingQuickFilter) {
      QuickFilterSheet()
        .applyAppStateEnvironment(capturedAppState)
        .environment(sceneContext)
        .environment(capturedAppState)
    }
    .modifier(HomeFeedContextSheetsModifier(
      fetchType: entry.fetchType,
      feedTitle: entry.title,
      model: feedContext,
      navigationPath: $path
    ))
    .task(id: "\(appState.userDID)-\(entry.id)") {
      await feedContext.loadMetadata(for: entry.fetchType, appState: appState)
    }
  }
}
#endif

#Preview("ContentView") {
  AsyncPreviewContent { _ in
    MainContentView(selectedTab: .constant(0))
  }
}
