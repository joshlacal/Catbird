import OSLog
import Petrel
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
      let currentLifecycle = appStateManager.lifecycle

    ZStack {
      contentForLifecycle(currentLifecycle)

      if case .authenticated(let activeState) = currentLifecycle,
         activeState.isTransitioningAccounts {
        ContentViewLoadingView(message: accountSwitchMessage(for: activeState))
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
  @ViewBuilder
  func contentForLifecycle(_ lifecycle: AppLifecycle) -> some View {
    switch lifecycle {
    case .launching:
      launchingView
    case .unauthenticated:
      unauthenticatedView
    case .authenticated(let appState):
      authenticatedMainView(appState: appState)
    case .deactivated(let appState):
      AccountDeactivatedView(appState: appState)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        .environment(appStateManager)
    case .takendown(let appState):
      AccountTakedownView(appState: appState)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        .environment(appStateManager)
    }
  }

  @ViewBuilder
  func authenticatedMainView(appState: AppState) -> some View {
    MainContentView(selectedTab: $selectedTab)
      .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    .environment(appStateManager)
    .onAppear {
      // Finish extended launch measurement when main content appears
      if #available(iOS 26, macOS 26, *) {
        MetricKitManager.shared.finishExtendedLaunchMeasurement()
      }
    }
    .task(id: appState.userDID) {
      await evaluateWelcomeOnboarding(for: appState)
    }
    .modifier(CommunityStandardsGate(accountDID: appState.userDID) {
      await appStateManager.logout()
    })
    .background(FirstInstallSetupSheetHost())
  }

  /// Runs when an account's main content appears (this view is rebuilt for every account).
  /// Only accounts created on this device, joining via a starter pack, or explicitly requesting
  /// a manual replay get the welcome flow; existing accounts signing in here skip it, so it
  /// never offers to replace their avatar unexpectedly.
  func evaluateWelcomeOnboarding(for appState: AppState) async {
    let did = appState.userDID
    let onboarding = appState.onboardingManager
    let pendingReplay = onboarding.consumePendingWelcomeReplay(for: did)
    guard pendingReplay || !onboarding.hasCompletedWelcome(for: did) else { return }
    let isNewAccount = NewAccountOnboardingMarker.consumeRecentSignup()
    if pendingReplay {
      onboarding.isManualWelcomeReplay = true
      await onboarding.checkForWelcomeOnboarding(client: appState.client, for: did, isFirstLogin: true)
    } else if isNewAccount || StarterPackOnboardingManager.shared.pendingContext != nil {
      await onboarding.checkForWelcomeOnboarding(client: appState.client, for: did)
    } else {
      onboarding.completeWelcomeOnboarding(for: did)
    }
  }

  @ViewBuilder
  var launchingView: some View {
    ContentViewLoadingView(message: String(localized: "Loading…", comment: "Loading screen message while Catbird launches."))
  }

  @ViewBuilder
  var unauthenticatedView: some View {
    // If we have an expired account (session expired, needs re-auth), show login
    // If we have any auth alert pending, show login to handle it
    // Otherwise if we have registered accounts, show account switcher
    // Otherwise show login for new user
    if appStateManager.authentication.expiredAccountInfo != nil || appStateManager.authentication.pendingAuthAlert != nil {
      LoginView()
    } else if appStateManager.authentication.hasRegisteredAccounts {
      AccountSwitcherView(showsDismissButton: false)
    } else {
      LoginView()
    }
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

      VStack(spacing: 20) {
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

// MARK: - Main Content Container View

// Helper to apply matched transition source for zoom transitions
@available(iOS 18.0, *)
private struct ComposeSourceModifier: ViewModifier {
  let namespace: Namespace.ID

  func body(content: Content) -> some View {
    content
      .matchedTransitionSource(id: "compose", in: namespace)
  }
}

@available(iOS 18.0, *)
struct MainContentView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Binding var selectedTab: Int

  // Side drawer state for home tab
  @State private var isDrawerOpen = false
  @State private var isRootView = true
  @State private var selectedFeed: FetchType = .timeline
  @State private var currentFeedName: String = MainContentView.timelineFeedTitle

  // Add state for showing post composer
  @State private var showingPostComposer = false
  @State private var showingComposerDrafts = false
  @State private var pendingSelectedDraft: DraftPostViewModel?
  @State private var showingSettings = false
  @State private var showingNewMessageSheet = false
  @State private var newConversationRecipient: NewConversationRecipient?
  @State private var hasInitializedFeed = false
  @State private var showingOnboarding = false
  @State private var showingVerifyEmailCode: String?
  @State private var showingGroupChatCode: String?
  @State private var showingEncryptedGroupInviteFragment: String?
  @State private var isRestoringFeed = false // Prevent saving during account switch
  @State private var drawerNavigationPath = NavigationPath()
  // Snapshot the draft at presentation time so autosave mutations don't recreate the sheet content
  @State private var composerInitialDraft: PostComposerDraft?
  @State private var composerEditingClaim: ComposerDraftClaim?
  #if os(iOS)
  @State private var pendingCameraCapture: CameraCaptureMode?
  @State private var composerCapturedMedia: CapturedMedia?
  @State private var composeOverlayActions = MainComposeOverlayActions()
  #endif
  // Namespace for iOS 26 matched transitions
  @Namespace private var composeTransitionNamespace
  // chatMode is now stored per-account in appState.chatMode

  // Access the navigation manager directly
  private var navigationManager: AppNavigationManager {
    sceneContext.navigationManager
  }

  // Whether the drawer's native toolbar chrome (close button + bottom-bar
  // shortcuts) should be visible. The ToolbarItems themselves stay resident in
  // the view tree at all times; this only gates their opacity / hit-testing /
  // accessibility so the bar can fade with the drawer instead of being
  // structurally inserted and removed (which caused flicker).
  private var drawerChromeVisible: Bool {
    isDrawerOpen && selectedTab == 0
  }

   #if os(iOS)
   /// Whether the Profile tab should appear in the tab bar.
   ///
   /// Five tabs — Home / Search / Notifications / Profile / Messages — only fit
   /// in a regular-width scene (iPad, an unfolded iPhone Duo). In a compact
   /// scene (iPhone, a folded iPhone Duo, a narrow iPad Split View) Profile is
   /// dropped from the bar; it stays reachable from the avatar button and the
   /// drawer's Profile shortcut. Because the size class changes as the scene
   /// resizes, the tab can disappear while selected — see `body`.
   private var shouldShowProfileTab: Bool {
     horizontalSizeClass == .regular
   }
   #endif

  // macOS computed properties removed — MacOSMainView now handles sidebar navigation
  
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
  var body: some View {
    ZStack(alignment: .top) {
      #if os(iOS)
      SideDrawer(isHomeSelected: selectedTab == 0, isRootView: $isRootView, isDrawerOpen: $isDrawerOpen) {
        MainTabView(
          selectedTab: $selectedTab,
          selectedFeed: $selectedFeed,
          currentFeedName: $currentFeedName,
          isDrawerOpen: $isDrawerOpen,
          isRootView: $isRootView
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
      .onAppear {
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

        scheduleNuxEvaluation(delay: 500_000_000)
      }
      .sheet(isPresented: $showingPostComposer) {
        PlatformAgeProtectedContent(operation: .generalContent) {
          #if os(iOS)
          if let media = composerCapturedMedia {
            PostComposerViewUIKit(
              initialCapturedMedia: media,
              appState: appState,
              editingSession: sceneContext.composerEditingSession,
              editingClaim: composerEditingClaim
            )
          } else if let draft = composerInitialDraft {
            PostComposerViewUIKit(
              restoringFromDraft: draft,
              appState: appState,
              editingSession: sceneContext.composerEditingSession,
              editingClaim: composerEditingClaim
            )
          } else {
            PostComposerViewUIKit(
              appState: appState,
              editingSession: sceneContext.composerEditingSession,
              editingClaim: composerEditingClaim
            )
          }
          #else
          if let draft = composerInitialDraft {
            PostComposerViewUIKit(
              restoringFromDraft: draft,
              appState: appState,
              editingSession: sceneContext.composerEditingSession,
              editingClaim: composerEditingClaim
            )
          } else {
            PostComposerViewUIKit(
              appState: appState,
              editingSession: sceneContext.composerEditingSession,
              editingClaim: composerEditingClaim
            )
          }
          #endif
        }
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        .toastContainer(using: appState.toastManager)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .applyComposerNavigationTransition(
          enabled: (selectedTab == 0 || (selectedTab == 3 && shouldShowProfileTab)),
          sourceID: "compose",
          namespace: composeTransitionNamespace
        )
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
      #if os(iOS)
      .fullScreenCover(item: $pendingCameraCapture, onDismiss: {
        if composerCapturedMedia != nil {
          showingPostComposer = true
        }
      }) { mode in
        PlatformAgeProtectedContent(operation: .generalContent) {
          CameraCaptureView(
            mode: mode,
            onCapture: { media in
              composerCapturedMedia = media
              composerInitialDraft = nil
              composerEditingClaim = nil
              pendingCameraCapture = nil
            },
            onCancel: {
              pendingCameraCapture = nil
            }
          )
          .ignoresSafeArea()
        }
      }
      #endif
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
      .sheet(isPresented: welcomePresentation) {
        WelcomeOnboardingView(
          isReplay: appState.onboardingManager.isManualWelcomeReplay,
          initialStep: appState.onboardingManager.requestedWelcomeStartStep
        )
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
      }
      .sheet(isPresented: Binding(
        get: { showingVerifyEmailCode != nil },
        set: { if !$0 { showingVerifyEmailCode = nil; sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent() } }
      )) {
        if let code = showingVerifyEmailCode {
          VerifyEmailIntentView(code: code)
            .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        }
      }
      .sheet(isPresented: Binding(
        get: { showingGroupChatCode != nil },
        set: { if !$0 { showingGroupChatCode = nil; sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent() } }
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
        set: { if !$0 { showingEncryptedGroupInviteFragment = nil; sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent() } }
      )) {
        if let rawFragment = showingEncryptedGroupInviteFragment {
          MLSEncryptedGroupInviteSheet(rawFragment: rawFragment)
            .platformAgeProtected(.groupMessaging)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
        }
      }
      .modifier(
        NuxAnnouncementSheetModifier(
          showingOnboarding: showingOnboarding,
          showingPostComposer: showingPostComposer
        )
      )
      .onChange(of: appState.isAuthenticated, initial: true) { _, isAuth in
        if isAuth {
          sceneContext.urlHandler.externalIntentPresenter.flushPendingIntent(with: appState)
        }
      }
      .onChange(of: sceneContext.urlHandler.externalIntentPresenter.activeIntent, initial: true) { _, newIntent in
        guard let intent = newIntent else { return }
        switch intent {
        case .compose(let text):
          Task { @MainActor in
            await openFreshComposerWithPrefilledText(text ?? "")
            sceneContext.urlHandler.externalIntentPresenter.clearActiveIntent()
          }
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
      .onChange(of: showingOnboarding) { _, isShowing in
        if !isShowing {
          if appState.onboardingManager.showWelcomeSheet {
            Task { @MainActor in
              appState.onboardingManager.completeWelcomeOnboarding(for: appState.userDID)
            }
          }
          scheduleNuxEvaluation(delay: 300_000_000)
        }
      }
      .onChange(of: appState.onboardingManager.showWelcomeSheet, initial: true) { _, newValue in
        showingOnboarding = newValue
      }
      .onChange(of: showingPostComposer) { _, isPresented in
        if !isPresented {
          composerInitialDraft = nil
          composerEditingClaim = nil
          #if os(iOS)
          composerCapturedMedia = nil
          #endif
          scheduleNuxEvaluation(delay: 300_000_000)
        }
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
          // If currentFeedName is already known and valid (not empty and not placeholder "Feed"), skip network fetch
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
          // Fetch feed generator info to get display name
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

            registerTabSelection()

            scheduleNuxEvaluation(delay: 500_000_000)
          }
      }
      .equatable()
      .sheet(isPresented: welcomePresentation) {
        WelcomeOnboardingView(
          isReplay: appState.onboardingManager.isManualWelcomeReplay,
          initialStep: appState.onboardingManager.requestedWelcomeStartStep
        )
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
      }
      .onChange(of: appState.onboardingManager.showWelcomeSheet, initial: true) { _, newValue in
        showingOnboarding = newValue
      }
      .onChange(of: showingOnboarding) { _, newValue in
        if !newValue && appState.onboardingManager.showWelcomeSheet {
          Task { @MainActor in
            appState.onboardingManager.completeWelcomeOnboarding(for: appState.userDID)
          }
        }
        if !newValue {
          scheduleNuxEvaluation(delay: 300_000_000)
        }
      }
      #endif
      
      NetworkStatusIndicator()
    }
    #if targetEnvironment(macCatalyst)
    .sheet(isPresented: $showingSettings) {
      SettingsView()
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        .environment(appState)
    }
    .modifier(CatalystToolbarBridge(
      selectedTab: $selectedTab,
      isDrawerOpen: $isDrawerOpen,
      isRootView: $isRootView,
      showingPostComposer: $showingPostComposer,
      showingNewMessageSheet: $showingNewMessageSheet,
      showingSettings: $showingSettings,
      appState: appState,
      onRefresh: {
        let manager = FeedStateStore.shared.stateManager(for: selectedFeed, appState: appState)
        await manager.refresh()
      }
    ))
    #endif
    // Provide the composer transition namespace to descendants so reply buttons
    // and other triggers can participate in the zoom transition to the composer.
    .environment(\.composerTransitionNamespace, composeTransitionNamespace)
    .environment(\.compactProfileComposeAction, openComposerResumingDraft)
    .modifier(MainComposeOverlayEnvironmentModifier(actions: composeOverlayActionsIfAvailable))
  }
}

// MARK: - State Restoration Extensions

extension ContentView {
}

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
      // Defer the @Binding/@State write off the caller's synchronous stack so
      // route delivery triggered during window attachment, scene updates, or
      // window-focus notifications never mutates SwiftUI state inside a view update.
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

  private var welcomePresentation: Binding<Bool> {
    Binding(
      get: { showingOnboarding && appState.ageAccess.allows(.generalContent) },
      set: { showing in
        // A temporary platform restriction must not complete an unseen welcome flow.
        guard showing || appState.ageAccess.allows(.generalContent) else { return }
        showingOnboarding = showing
      }
    )
  }

  private func openComposerResumingDraft() {
    #if os(iOS)
    composerCapturedMedia = nil
    #endif
    let session = sceneContext.composerEditingSession
    guard !sceneContext.isInvalidated else { return }
    if let claim = session.activeClaim {
      guard session.resume(claim: claim) else {
        showComposerIssue(
          session.lastIssue ?? String(localized: "Could not reopen your draft", comment: "Toast error when minimized post draft cannot be reopened.")
        )
        return
      }
      composerEditingClaim = claim
      composerInitialDraft = session.currentDraft
    } else {
      composerEditingClaim = nil
      composerInitialDraft = nil
    }
    showingPostComposer = true
  }

  /// Re-evaluates pending NUX announcements shortly after a presentation-affecting
  /// state change settles (e.g. onboarding/composer dismissal), so an announcement
  /// never tries to present on top of an existing sheet.
  private func scheduleNuxEvaluation(delay nanoseconds: UInt64) {
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: nanoseconds)
      guard !Task.isCancelled, appState.ageAccess.allows(.generalContent) else { return }
      appState.nuxPresenter.evaluateAndPresentIfNeeded(
        isWelcomeShowing: showingOnboarding,
        isComposerShowing: showingPostComposer
      )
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

  /// Presents a fresh composer with no draft, discarding any stashed working draft first.
  private func openFreshComposerStashingDraft() async {
    await openFreshComposer(initialDraft: nil)
  }

  /// Presents a fresh composer prefilled with text, discarding any stashed working draft first.
  private func openFreshComposerWithPrefilledText(_ text: String) async {
    await openFreshComposer(initialDraft: PostComposerDraft(
      postText: text,
      mediaItems: [],
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [],
      isThreadMode: false,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    ))
  }

  private func openFreshComposer(initialDraft: PostComposerDraft?) async {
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
    #if os(iOS)
    composerCapturedMedia = nil
    #endif
    guard !sceneContext.isInvalidated else { return }
    composerInitialDraft = initialDraft
    composerEditingClaim = nil
    showingPostComposer = true
  }

  private func openComposerRestoring(_ draft: DraftPostViewModel) {
    guard !sceneContext.isInvalidated else { return }
    do {
      let session = sceneContext.composerEditingSession
      composerEditingClaim = try session.restoreSaved(draft)
      composerInitialDraft = session.currentDraft
      #if os(iOS)
      composerCapturedMedia = nil
      #endif
      showingPostComposer = true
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
    composeOverlayActions.clearDraft = {
      let session = sceneContext.composerEditingSession
      if let claim = session.activeClaim, !session.discard(claim: claim) {
        showComposerIssue(
          session.lastIssue ?? String(localized: "Could not discard your draft", comment: "Toast error when current post draft cannot be discarded.")
        )
      }
    }
  }
  #else
  private var composeOverlayActionsIfAvailable: MainComposeOverlayActions? { nil }
  #endif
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
  /// The drawer's content uses `.containerBackground(.clear, for: .navigation)`
  /// (applied to `FeedsStartPage` inside the stack) to clear the navigation
  /// container's content-area background.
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
  var clearDraft: () -> Void = {}
}

private struct MainComposeOverlayActionsKey: EnvironmentKey {
  static let defaultValue: MainComposeOverlayActions? = nil
}

extension EnvironmentValues {
  var mainComposeOverlayActions: MainComposeOverlayActions? {
    get { self[MainComposeOverlayActionsKey.self] }
    set { self[MainComposeOverlayActionsKey.self] = newValue }
  }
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
    FAB(
      composeAction: { actions.compose() },
      feedsAction: {},
      showFeedsButton: false,
      hasMinimizedComposer: sceneContext.composerEditingSession.hasMinimizedDraft,
      newPostAction: { actions.newPost() },
      showDraftsAction: { actions.showDrafts() },
      takePhotoAction: { actions.takePhoto() },
      recordVideoAction: { actions.recordVideo() },
      clearDraftAction: { actions.clearDraft() },
      askCatbirdAction: fabAskCatbirdAction,
      askCatbirdFeedAction: fabAskCatbirdFeedAction
    )
  }
}
#endif

// MARK: - Main Tab Bar & Drawer Containers (Isolated Selection & Layout)

#if os(iOS)
@available(iOS 18.0, *)
private struct MainTabView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Binding var selectedTab: Int
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool

  private var shouldShowProfileTab: Bool {
    horizontalSizeClass == .regular
  }

  private var tabSelectionBinding: Binding<Int> {
    Binding(
      get: { selectedTab },
      set: { newValue in
        if selectedTab == newValue {
          sceneContext.navigationManager.triggerTabReselection(for: newValue)
        } else {
          selectedTab = newValue
        }
      }
    )
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      // Tab order matches compact visual order (Home, Notifications, Messages, Search)
      // with hidden Profile placed at the end so UITabBar platter transitions never
      // straddle a hidden tab or reorder across role: .search.
      TabView(selection: tabSelectionBinding) {
        HomeTab(
          selectedFeed: $selectedFeed,
          currentFeedName: $currentFeedName,
          isDrawerOpen: $isDrawerOpen,
          isRootView: $isRootView
        )

        NotificationsTab()

        MessagesTab()

        SearchTab()

        MainProfileTab()
      }
      .modifier(MainTabBarPlatformModifier())
      .onChange(of: selectedTab, initial: true) { _, newValue in
        sceneContext.navigationManager.updateCurrentTab(newValue)
      }
      .onChange(of: shouldShowProfileTab) { _, isShown in
        // Folding an iPhone Duo or narrowing a split view removes the Profile
        // tab; if it was selected, land on Home rather than an absent tab.
        guard !isShown, selectedTab == 3 else { return }
        selectedTab = 0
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
            let did = appState.userDID
            sceneContext.navigationManager.navigate(to: .profile(did))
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
          } label: { Label("My Lists", systemImage: "list.bullet") }
            .opacity(drawerChromeVisible ? 1 : 0)
            .allowsHitTesting(drawerChromeVisible)
            .accessibilityHidden(!drawerChromeVisible)
            .accessibilityLabel("My Lists")
        }
      }
    }
    .drawerNavigationGlassChrome()
  }
}

// MARK: - Tab Content Subviews (Isolated Badge & Layout Updates)

private struct HomeTab: TabContent {
  typealias TabValue = Int
  @Environment(AppState.self) private var appState
  @Binding var selectedFeed: FetchType
  @Binding var currentFeedName: String
  @Binding var isDrawerOpen: Bool
  @Binding var isRootView: Bool

  var body: some TabContent<Int> {
    Tab("Home", systemImage: "house", value: 0) {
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
  typealias TabValue = Int
  @Environment(AppState.self) private var appState

  var body: some TabContent<Int> {
    Tab(value: 1, role: .search) {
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
  typealias TabValue = Int
  @Environment(AppState.self) private var appState

  var body: some TabContent<Int> {
    Tab("Notifications", systemImage: "bell", value: 2) {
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
  typealias TabValue = Int
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  var body: some TabContent<Int> {
    let profilePath = sceneContext.navigationManager.pathBinding(for: 3)
    Tab("Profile", systemImage: "person", value: 3) {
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
    .hidden(horizontalSizeClass != .regular)
    .accessibilityIdentifier("tab_profile")
  }
}

private struct ProfileComposeOverlayHost: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext

  var body: some View {
    if sceneContext.navigationManager.currentTabIndex == 3
      && !sceneContext.navigationManager.hasItems(in: 3)
      && appState.ageAccess.allows(.generalContent) {
      MainComposeOverlayView()
    }
  }
}

private struct MessagesTab: TabContent {
  typealias TabValue = Int
  @Environment(AppState.self) private var appState

  var body: some TabContent<Int> {
    Tab("Messages", systemImage: "envelope", value: 4) {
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
#endif

private struct NuxAnnouncementSheetModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  let showingOnboarding: Bool
  let showingPostComposer: Bool

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: Binding(
        get: {
          if showingOnboarding || showingPostComposer || !appState.ageAccess.allows(.generalContent) { return false }
          return appState.nuxPresenter.activeAnnouncement != nil
        },
        set: { if !$0 { appState.nuxPresenter.dismissActiveAnnouncement() } }
      )) {
        if let nuxID = appState.nuxPresenter.activeAnnouncement {
          NuxAnnouncementView(nuxID: nuxID) {
            appState.nuxPresenter.dismissActiveAnnouncement()
          }
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
        }
      }
  }
}

#Preview("ContentView") {
  AsyncPreviewContent { _ in
    MainContentView(selectedTab: .constant(0))
  }
}

@available(iOS 18.0, *)
extension MainContentView {
  /// A "Message" entry point with no existing conversation. On iOS it opens the chat screen
  /// for the person in the Messages tab, where the kind is a visible switch; elsewhere the new
  /// conversation sheet with the person picked.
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
