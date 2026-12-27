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
    .modifier(
      ContentViewModifiers(
        appStateManager: appStateManager
      ))
  }
}

extension ContentView {
  fileprivate func accountSwitchMessage(for appState: AppState) -> String {
    if let label = accountSwitchLabel(for: appState) {
      return String(
        localized: "Switching to \(label)",
        comment:
          "Full-screen loading message while switching accounts — variable is target account display name or @handle.")
    }
    return String(localized: "Switching accounts", comment: "Full-screen loading message while switching accounts.")
  }

  fileprivate func accountSwitchLabel(for appState: AppState) -> String? {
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
  struct IPadSidebarFeedEntry: Identifiable, Hashable {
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
  final class IPadSidebarFeedStore {
    var pinnedEntries: [IPadSidebarFeedEntry] = []
    var savedEntries: [IPadSidebarFeedEntry] = []

    @ObservationIgnored private var viewModel: FeedsStartPageViewModel?
    @ObservationIgnored private var loadedAccountDID: String?

    func resetForAccountSwitch() {
      loadedAccountDID = nil
      viewModel = nil
      pinnedEntries = []
      savedEntries = []
    }

    func loadAndObserve(appState: AppState, modelContext: ModelContext) async {
      guard !Task.isCancelled else { return }
      let did = appState.userDID
      if loadedAccountDID != did {
        resetForAccountSwitch()
        loadedAccountDID = did
        let model = FeedsStartPageViewModel(appState: appState)
        viewModel = model
        await model.initializeWithModelContext(modelContext)
      }
      guard !Task.isCancelled else { return }
      await reloadFeeds()
      guard !Task.isCancelled else { return }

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
      guard let model = viewModel else { return }
      await model.updateCaches()
      guard !Task.isCancelled, viewModel === model else { return }
      let pinnedRaw = model.cachedPinnedFeeds.filter { !SystemFeedTypes.isTimelineFeed($0) }
      let pinnedSet = Set(model.cachedPinnedFeeds)
      let savedRaw = model.cachedSavedFeeds.filter { !pinnedSet.contains($0) && !SystemFeedTypes.isTimelineFeed($0) }

      pinnedEntries = pinnedRaw.compactMap { makeEntry(for: $0, model: model) }
      savedEntries = savedRaw.compactMap { makeEntry(for: $0, model: model) }
    }

    private func makeEntry(for uriString: String, model: FeedsStartPageViewModel) -> IPadSidebarFeedEntry? {
      guard let uri = try? ATProtocolURI(uriString: uriString) else { return nil }
      let isList = uriString.contains("/app.bsky.graph.list/")
      let fetchType: FetchType = isList ? .list(uri) : .feed(uri)
      let title: String
      if let generator = model.feedGenerators[uri], !generator.displayName.isEmpty {
        title = generator.displayName
      } else if let list = model.listDetails[uri], !list.name.isEmpty {
        title = list.name
      } else if let cached = FetchType.lookupCachedGeneratorName(for: uri), !cached.isEmpty {
        title = cached
      } else if let rkey = uri.recordKey, !rkey.isEmpty {
        title = rkey
      } else {
        title =
          isList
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

struct MainContentView: View {
  private let logger = Logger(subsystem: "blue.catbird", category: "MainContentView")
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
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
    @State private var rootShellController: CatbirdRootShellViewController?
    @State private var isShellModalBlocked = false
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
  @State private var isRestoringFeed = false  // Prevent saving during account switch

  private var navigationManager: AppNavigationManager {
    sceneContext.navigationManager
  }

  private var isBlockedByOtherModal: Bool {
    #if os(iOS)
      return isShellModalBlocked || sceneContext.isAccountSwitcherPresented
    #else
      return showingComposerDrafts
        || showingNewMessageSheet
        || showingVerifyEmailCode != nil
        || showingGroupChatCode != nil
        || showingEncryptedGroupInviteFragment != nil
        || sceneContext.isAccountSwitcherPresented
    #endif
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
      let uri = try? ATProtocolURI(uriString: firstPinnedFeed)
    {
      if firstPinnedFeed.contains("/app.bsky.graph.list/") {
        selectedFeed = .list(uri)
        currentFeedName = FetchType.list(uri).displayName
      } else {
        selectedFeed = .feed(uri)
        currentFeedName = FetchType.feed(uri).displayName  // Will be updated by .task(id: selectedFeed)
      }
    } else {
      // Fallback to timeline
      selectedFeed = .timeline
      currentFeedName = Self.timelineFeedTitle
    }
  }

  var body: some View {
    ZStack(alignment: .top) {
      platformMainContent
      NetworkStatusIndicator()
    }
    .modifier(StartupPresentationQueueModifier(isBlockedByOtherModal: isBlockedByOtherModal))
    .modifier(StarterPackJoinStatusBannerModifier())
    .modifier(ComposerOutboxBannerModifier(onReviewQueue: openDraftsBrowser))
    .modifier(
      CrossPlatformExternalIntentsModifier(
        showingVerifyEmailCode: $showingVerifyEmailCode,
        showingGroupChatCode: $showingGroupChatCode,
        showingEncryptedGroupInviteFragment: $showingEncryptedGroupInviteFragment,
        onComposeIntent: { prefillText in
          handleExternalComposeIntent(prefillText)
        }
      )
    )
    .modifier(
      CatalystToolbarHostModifier(
        selectedTab: $selectedTab,
        isDrawerOpen: catalystDrawerOpenBinding,
        isRootView: catalystRootViewBinding,
        showingNewMessageSheet: catalystNewMessageBinding,
        appState: appState,
        openComposerResumingDraft: openComposerResumingDraft,
        onRefresh: {
          let targetFeed = activeFeedForRefresh
          let manager = FeedStateStore.shared.stateManager(for: targetFeed, appState: appState)
          await manager.refresh()
        }
      )
    )
    .modifier(MainComposeOverlayEnvironmentModifier(actions: composeOverlayActionsIfAvailable))
    .onChange(of: appState.networkMonitor.restorationGeneration) { _, _ in
      guard appState.networkMonitor.isConnected else { return }
      let capturedAppState = appState
      Task { @MainActor in
        await ComposerOutbox.shared.ensureLoaded()
        guard ComposerOutbox.shared.hasRetryableItems(for: capturedAppState.userDID) else { return }
        await ComposerOutbox.shared.processAll(appState: capturedAppState, forceRetry: true)
      }
    }
    .onChange(of: appState.userDID) { _, newDID in
      guard !newDID.isEmpty,
        appState.networkMonitor.isConnected
      else { return }
      let capturedAppState = appState
      Task { @MainActor in
        await ComposerOutbox.shared.ensureLoaded()
        guard capturedAppState.userDID == newDID,
          ComposerOutbox.shared.hasRetryableItems(for: newDID)
        else { return }
        await ComposerOutbox.shared.processAll(appState: capturedAppState)
      }
    }
    .onChange(of: ComposerOutbox.shared.lastPauseEvent) { _, event in
      handleOutboxPauseEvent(event)
    }
    .sheet(isPresented: $showingComposerDrafts) {
      DraftsListView(
        appState: appState,
        editingSession: sceneContext.composerEditingSession,
        onSelectDraft: { draft in
          showingComposerDrafts = false
          openComposerRestoring(draft)
        }
      )
      .modifier(DraftsSheetFrameModifier())
      .applyAppStateEnvironment(appState)
      .environment(appStateManager)
      .environment(sceneContext)
      .toastContainer(using: appState.toastManager)
    }
  }

  @ViewBuilder
  private var platformMainContent: some View {
    #if os(iOS)
      CatbirdMainShellRepresentable(
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        composeOverlayActions: composeOverlayActions,
        selectedTab: $selectedTab,
        onShellReady: { shell in
          rootShellController = shell
        },
        onExternalComposeIntent: { prefillText in
          handleExternalComposeIntent(prefillText)
        },
        onModalBlockedChange: { blocked in
          isShellModalBlocked = blocked
        }
      )
      .ignoresSafeArea()
      .scrollDismissesKeyboard(.interactively)
      .toastContainer(using: appState.toastManager)
      .onAppear {
        registerTabSelection()
        syncComposeOverlayActions()
      }
      .onChange(of: sceneContext.navigationManager.pendingNewConversationRecipient) { _, recipient in
        guard let recipient else { return }
        sceneContext.navigationManager.pendingNewConversationRecipient = nil
        openNewConversation(with: recipient)
      }
      .onChange(of: appState.userDID) { _, _ in
        syncComposeOverlayActions()
      }
      .onChange(of: sceneContext.activityRegistrationID) { _, _ in
        registerTabSelection()
        syncComposeOverlayActions()
      }

    #elseif os(macOS)
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "macos_main_\(appState.userDID)") {
        MacOSMainView()
          .id(appState.userDID)
          .toastContainer(using: appState.toastManager)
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
    selectedTab: Binding<Int>,
    onTabSelectionRequested: (@MainActor (Int) -> Void)? = nil
  ) {
    let manager = context.navigationManager
    manager.registerTabSelectionCallback { [weak context, weak manager] newTab in
      guard let context, !context.isInvalidated else { return }
      if onTabSelectionRequested == nil, selectedTab.wrappedValue == newTab { return }
      Task { @MainActor [weak context, weak manager] in
        guard let context, !context.isInvalidated, let manager else { return }
        let targetTab = manager.currentTabIndex
        if selectedTab.wrappedValue != targetTab {
          selectedTab.wrappedValue = targetTab
        }
        onTabSelectionRequested?(targetTab)
      }
    }
  }

  private func registerTabSelection() {
    #if os(iOS)
      let shellBinding = $rootShellController
      Self.bindTabSelection(
        context: sceneContext,
        selectedTab: $selectedTab,
        onTabSelectionRequested: { targetTab in
          if let shell = shellBinding.wrappedValue,
            shell.mainTabBarController.currentPrimaryTabIndex != targetTab
          {
            shell.selectPrimaryTab(index: targetTab)
          }
        }
      )
    #else
      Self.bindTabSelection(context: sceneContext, selectedTab: $selectedTab)
    #endif
  }

  private var shouldUseFABZoomTransition: Bool {
    #if os(iOS)
      return rootShellController?.mainTabBarController.isComposeZoomEligibleTab ?? true
    #else
      return false
    #endif
  }

  private var activeFeedForRefresh: FetchType {
    #if os(iOS)
      return rootShellController?.mainTabBarController.feedSelectionState.selectedFeed ?? selectedFeed
    #else
      return selectedFeed
    #endif
  }

  private var catalystDrawerOpenBinding: Binding<Bool> {
    #if os(iOS)
      Binding(
        get: { rootShellController?.sideDrawerController.isOpen ?? isDrawerOpen },
        set: { newValue in
          isDrawerOpen = newValue
          rootShellController?.sideDrawerController.setOpen(newValue, animated: true)
        }
      )
    #else
      $isDrawerOpen
    #endif
  }

  private var catalystRootViewBinding: Binding<Bool> {
    #if os(iOS)
      Binding(
        get: { rootShellController?.mainTabBarController.feedSelectionState.isRootView ?? isRootView },
        set: { isRootView = $0 }
      )
    #else
      $isRootView
    #endif
  }

  private var catalystNewMessageBinding: Binding<Bool> {
    #if os(iOS)
      Binding(
        get: { rootShellController?.modalCoordinator.activeNewConversationController != nil },
        set: { newValue in
          if newValue {
            rootShellController?.modalCoordinator.presentNewConversation()
          } else if let controller = rootShellController?.modalCoordinator.activeNewConversationController,
            controller.presentingViewController != nil
          {
            controller.dismiss(animated: true)
          }
        }
      )
    #else
      $showingNewMessageSheet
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
          session.lastIssue
            ?? String(
              localized: "Could not reopen your draft",
              comment: "Toast error when minimized post draft cannot be reopened.")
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
      clearAfterSave: {}  // The session detaches only the successfully saved snapshot.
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
          message: String(
            localized: "Could not save your current draft",
            comment: "Toast error when current post draft cannot be saved before starting a new action."),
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
      logger.error("Failed to restore saved draft: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(
          localized: "open your saved draft", comment: "Action phrase when restoring a saved post draft fails")
      ) {
        showComposerIssue(message)
      }
    }
  }

  private func showComposerIssue(_ message: String) {
    appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }

  private func handleOutboxPauseEvent(_ event: ComposerOutboxPauseEvent?) {
    guard let event,
      let toast = ComposerOutboxPauseToast.makeToast(
        for: event,
        activeAccountDID: appState.userDID,
        onReview: { openDraftsBrowser() }
      )
    else { return }
    appState.toastManager.show(toast)
  }

  private func openDraftsBrowser() {
    #if os(iOS)
      if let modalCoordinator = rootShellController?.modalCoordinator {
        modalCoordinator.presentDrafts { draft in
          openComposerRestoring(draft)
        }
        return
      }
    #endif
    showingComposerDrafts = true
  }

  #if os(iOS)
    private func beginCameraCapture(_ mode: CameraCaptureMode) async {
      let cameraAvailable = UIImagePickerController.isSourceTypeAvailable(.camera)
      let result = await stashWorkingDraft(destinationAvailable: cameraAvailable)
      guard result != .destinationUnavailable else {
        appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Camera is unavailable on this device",
              comment: "Toast error when device camera is unavailable."),
            icon: "camera.fill"
          )
        )
        return
      }
      guard result.allowsTransition else {
        appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Could not save your current draft",
              comment: "Toast error when current post draft cannot be saved before starting a new action."),
            icon: "exclamationmark.triangle.fill"
          )
        )
        return
      }
      rootShellController?.modalCoordinator.presentCamera(mode: mode) { media in
        presentUnifiedComposer(capturedMedia: media)
      }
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
            currentSession.lastIssue
              ?? String(
                localized: "Could not revert your draft changes",
                comment: "Toast error when reverting minimized draft changes fails.")
          )
        }
      }
      composeOverlayActions.clearDraft = {
        let currentSession = sceneContext.composerEditingSession
        if let claim = currentSession.activeClaim, !currentSession.discard(claim: claim) {
          showComposerIssue(
            currentSession.lastIssue
              ?? String(
                localized: "Could not discard your draft",
                comment: "Toast error when current post draft cannot be discarded.")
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
    #if os(iOS)
      content
        .onChange(of: appState.isAuthenticated, initial: true) { _, isAuth in
          if isAuth {
            sceneContext.urlHandler.externalIntentPresenter.flushPendingIntent(with: appState)
          }
        }
    #else
      macOSIntentsBody(content: content)
    #endif
  }

  #if !os(iOS)
    private func macOSIntentsBody(content: Content) -> some View {
      content
        .sheet(isPresented: clearIntentBinding($showingVerifyEmailCode)) {
          if let code = showingVerifyEmailCode {
            VerifyEmailIntentView(code: code)
              .applyAppStateEnvironment(appState)
              .environment(sceneContext)
          }
        }
        .sheet(isPresented: clearIntentBinding($showingGroupChatCode)) {
          if let code = showingGroupChatCode {
            PlatformAgeProtectedContent(operation: .groupMessaging) {
              GroupChatJoinIntentView(code: code)
            }
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
          }
        }
        .sheet(isPresented: clearIntentBinding($showingEncryptedGroupInviteFragment)) {
          if let rawFragment = showingEncryptedGroupInviteFragment {
            MLSEncryptedGroupInviteSheet(rawFragment: rawFragment)
              .platformAgeProtected(.groupMessaging)
              .applyAppStateEnvironment(appState)
              .environment(sceneContext)
          }
        }
        .onChange(of: appState.isAuthenticated, initial: true) { _, isAuth in
          if isAuth { sceneContext.urlHandler.externalIntentPresenter.flushPendingIntent(with: appState) }
        }
        .onChange(of: sceneContext.urlHandler.externalIntentPresenter.activeIntent, initial: true) { _, newIntent in
          guard let intent = newIntent else { return }
          handleExternalIntent(intent)
        }
    }

    private func clearIntentBinding(_ value: Binding<String?>) -> Binding<Bool> {
      Binding(
        get: { value.wrappedValue != nil },
        set: {
          if !$0 {
            value.wrappedValue = nil
            sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
          }
        }
      )
    }

    private func handleExternalIntent(_ intent: ExternalURLIntent) {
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
  #endif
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
      content.modifier(
        CatalystToolbarBridge(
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

// MARK: - Scroll Edge Effect Style

private struct SoftScrollEdgeEffectModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS) && compiler(>=6.2)
      if #available(macOS 26.0, *) {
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
        .applyTheme(appState.themeManager, appSettings: appState.appSettings)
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
    var selectedFeed: FetchType?
    var currentFeedName: String?
    var matchedSourceID: String = "compose"
    var embedsInUIKitHost: Bool = false

    var body: some View {
      #if !targetEnvironment(macCatalyst)
        if let actions {
          FloatingButtonContainer { fab(actions: actions) }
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
      let offered = fabCurrentFeedCopilotContext
      return {
        sceneContext.presentCopilot(context: .general, offeredContext: offered)
      }
    }

    /// The custom feed or list on screen, which Ask Catbird offers to attach.
    private var fabCurrentFeedCopilotContext: CopilotContext? {
      guard let selectedFeed, let currentFeedName else { return nil }
      let trimmedName = currentFeedName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedName.isEmpty else { return nil }
      switch selectedFeed {
      case .feed(let uri):
        return .feed(uri: uri.uriString(), name: trimmedName)
      case .list(let uri):
        return .list(uri: uri.uriString(), name: trimmedName, description: nil)
      default:
        return nil
      }
    }

    private func fab(actions: MainComposeOverlayActions) -> some View {
      let session = sceneContext.composerEditingSession
      let outbox = ComposerOutbox.shared
      return FAB(
        composeAction: { actions.compose() },
        feedsAction: {},
        showFeedsButton: false,
        hasMinimizedComposer: session.hasMinimizedDraft,
        outboxPendingCount: outbox.pendingItemCount(for: appState.userDID),
        outboxPausedCount: outbox.pausedItemCount(for: appState.userDID),
        newPostAction: { actions.newPost() },
        showDraftsAction: { actions.showDrafts() },
        takePhotoAction: { actions.takePhoto() },
        recordVideoAction: { actions.recordVideo() },
        isEditingSavedDraft: session.savedDraftID != nil,
        revertDraftAction: { actions.revertDraft() },
        clearDraftAction: { actions.clearDraft() },
        askCatbirdAction: fabAskCatbirdAction,
        matchedSourceID: matchedSourceID,
        embedsInUIKitHost: embedsInUIKitHost
      )
    }
  }
#endif

private struct DraftsSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 520, minHeight: 460)
    #else
      content
    #endif
  }
}

#if DEBUG
  #Preview("ContentView") {
    AsyncPreviewContent { _ in
      MainContentView(selectedTab: .constant(0))
    }
  }
#endif
