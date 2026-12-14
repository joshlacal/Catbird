#if os(macOS)
import OSLog
import Petrel
import SwiftUI

/// Top-level macOS view replacing TabView. Uses NavigationSplitView with a unified
/// sidebar (functional items + feeds) and a detail pane routed by SidebarItem selection.
struct MacOSMainView: View {
  @Environment(AppState.self) private var appState
  @Environment(AppStateManager.self) private var appStateManager
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.openWindow) private var openWindow

  @State private var selectedItem: SidebarItem? = .feed(.timeline)
    @State private var navigationPaths: [SidebarItem: CatbirdNavigationPath] = [:]
  @State private var showingResumableLensTuner = false
  @State private var resolvedFeedTitles: [String: String] = [:]
  @State private var newConversationRecipient: NewConversationRecipient?
  @State private var showingNewConversationSheet = false
  @State private var showingAccountSwitcher = false

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSMainView")

  init(initialSelection: SidebarItem = .feed(.timeline)) {
    _selectedItem = State(initialValue: initialSelection)
  }

  var body: some View {
    mainSplitView
      .frame(minWidth: 900, minHeight: 600)
      .macOSThemedWindowSurface()
      .onKeyPress(.escape) { handleEscape() }
      .focusedSceneValue(\.macOSWindowActions, isContentConcealedByAppLock ? nil : windowActions)
      .modifier(MacOSDeepLinkHandlers(selectedItem: $selectedItem, appState: appState))
      .onReceive(NotificationCenter.default.publisher(for: .onboardingRouteToEditorialCalmFeed)) { note in
        guard let targetDID = note.object as? String, targetDID == appState.userDID else { return }
        selectedItem = .feed(.feed(EditorialCalmFeedGenerator.defaultURI))
      }
      .safeAreaInset(edge: .top, spacing: 0) {
          VStack(spacing: 0) {
            if let pendingRetry = appState.onboardingManager.pendingCommitRetry, !pendingRetry.isEmpty {
              OnboardingCommitRetryBanner(
                pendingState: pendingRetry,
                isRetrying: appState.onboardingManager.isRetryingPendingCommit,
                onRetry: {
                  appState.onboardingManager.retryPendingCommit(
                    for: appState.userDID,
                    atProtoClient: appState.atProtoClient,
                    graphManager: appState.graphManager,
                    feedLibraryActions: appState.feedLibraryActions
                  )
                },
                onDismiss: {
                  appState.onboardingManager.clearPendingCommitRetry(for: appState.userDID)
                }
              )
            }
            if appState.onboardingManager.showResumableLensPill {
              ResumableLensPill(
                onOpen: { showingResumableLensTuner = true },
                onDismiss: { appState.onboardingManager.dismissResumableLensPill(for: appState.userDID) }
              )
            }
          }
      }
      .sheet(isPresented: $showingResumableLensTuner) {
        NavigationStack {
          SceneIntelligenceOnboardingView(
            mode: .tuneExistingFeed,
            onComplete: {
              appState.onboardingManager.dismissResumableLensPill(for: appState.userDID)
              showingResumableLensTuner = false
            },
            onSkip: { showingResumableLensTuner = false }
          )
        }
        .frame(minWidth: 680, minHeight: 560)
        .applyAppStateEnvironment(appState)
      }
      .onAppear {
        registerNavigationCallbacks()
        updateInspectorContextOffer(for: selectedItem)
      }
      .onChange(of: selectedItem) { _, newValue in
        if let tabIndex = newValue?.tabIndex {
          sceneContext.navigationManager.updateCurrentTab(tabIndex)
        }
        updateInspectorContextOffer(for: newValue)
      }
      .onChange(of: sceneContext.navigationManager.pendingNewConversationRecipient) { _, recipient in
        guard let recipient else { return }
        sceneContext.navigationManager.pendingNewConversationRecipient = nil
        newConversationRecipient = recipient
      }
      .sheet(item: $newConversationRecipient) { recipient in
        PlatformAgeProtectedContent(operation: .directMessaging) {
          NewConversationView(preselectedRecipient: recipient)
        }
        .frame(minWidth: 460, minHeight: 500)
      }
      .sheet(isPresented: $showingNewConversationSheet) {
        PlatformAgeProtectedContent(operation: .directMessaging) {
          NewConversationView()
        }
        .frame(minWidth: 460, minHeight: 500)
      }
      .sheet(isPresented: $showingAccountSwitcher) {
        AccountSwitcherView()
          .environment(appStateManager)
          .environment(sceneContext)
      }
  }

  private var mainSplitView: some View {
    NavigationSplitView {
      MacOSUnifiedSidebar(
        selection: $selectedItem,
        resolvedFeedTitles: $resolvedFeedTitles,
        onSwitchAccount: { showingAccountSwitcher = true },
        onOpenSettings: { openWindow(id: "settings") }
      )
      .navigationSplitViewColumnWidth(min: 224, ideal: 256, max: 320)
    } detail: {
      MacOSDetailRouter(
        selection: $selectedItem,
        navigationPaths: $navigationPaths,
        resolvedFeedTitles: resolvedFeedTitles,
        onNewConversation: { showingNewConversationSheet = true }
      )
    }
    .navigationSplitViewStyle(.balanced)
    .navigationTitle(windowTitle)
    .toolbar {
      refreshToolbarItem
      composeToolbarItem
      askCatbirdToolbarItem
      settingsToolbarItem
    }
    .inspector(isPresented: copilotInspectorPresented) {
      Group {
        if let request = sceneContext.copilotRequest {
          PlatformAgeProtectedContent(operation: .generalContent) {
            CatbirdCopilotSheet(
              requestID: request.id,
              context: request.context,
              contextPreview: request.contextPreview,
              offeredContext: request.offeredContext,
              initialPrompt: request.initialPrompt,
              autoSend: request.autoSend,
              seedTurns: request.seedTurns,
              isInspector: true,
              onCloseInspector: { sceneContext.copilotRequest = nil },
              imageModerationSource: request.imageModerationSource,
              onConfirmedAction: request.onConfirmedAction,
              onDedicatedAction: request.onDedicatedAction
            )
          }
          .applyAppStateEnvironment(appState)
          .environment(appStateManager)
          .environment(sceneContext)
          .toastContainer(using: appState.toastManager)
        }
      }
      .inspectorColumnWidth(min: 340, ideal: 380, max: 480)
    }
  }

  private var canUseAskCatbird: Bool {
    CopilotAvailability.isAvailable
      && !appState.userDID.isEmpty
      && appState.ageAccess.allows(.generalContent)
  }

  private var copilotInspectorPresented: Binding<Bool> {
    Binding(
      get: { sceneContext.copilotRequest != nil },
      set: { isPresented in
        if !isPresented {
          sceneContext.copilotRequest = nil
        }
      }
    )
  }

  private func toggleAskCatbirdInspector() {
    guard canUseAskCatbird else { return }
    if sceneContext.copilotRequest != nil {
      sceneContext.copilotRequest = nil
    } else {
      sceneContext.presentCopilot(context: .general)
    }
  }

  private func updateInspectorContextOffer(for item: SidebarItem?) {
    switch item {
    case .feed(.feed(let uri)):
      let name = cachedTitle(for: .feed(uri)) ?? String(localized: "Feed", comment: "Fallback feed title for Ask Catbird context offer.")
      sceneContext.inspectorOfferedContext = (.feed(uri: uri.uriString(), name: name), nil)
    case .bookmarks:
      sceneContext.inspectorOfferedContext = (.bookmarks, nil)
    case .notifications:
      sceneContext.inspectorOfferedContext = (.notifications(filter: nil), nil)
    case .feed(.timeline), .feed(.list), .feed(.author), .feed(.likes), .search, .profile, .chat, nil:
      sceneContext.inspectorOfferedContext = nil
    }
  }

  // MARK: - Focused Window Actions (Wired to Native Menu Bar Commands)

  private var windowActions: MacOSWindowActions {
    MacOSWindowActions(
      selectItem: { item in
        if selectedItem == item {
          popToRoot(for: item)
        } else {
          selectedItem = item
        }
      },
      navigateBack: {
        _ = popActiveStack()
      },
      canNavigateBack: canPopActiveStack,
      refreshActiveView: {
        MacOSRefreshScope.postRefresh(for: sceneContext.sceneID)
      },
      newConversation: {
        selectedItem = .chat
        showingNewConversationSheet = true
      },
      openAccountSwitcher: {
        showingAccountSwitcher = true
      },
      toggleAskCatbird: {
        toggleAskCatbirdInspector()
      },
      canUseAskCatbird: canUseAskCatbird
    )
  }

  // MARK: - Navigation Manager Bridge

  private func registerNavigationCallbacks() {
    sceneContext.navigationManager.registerTabSelectionCallback { tabIndex in
      guard let item = SidebarItem(tabIndex: tabIndex) else { return }
      selectedItem = item
    }
    sceneContext.navigationManager.settingsPresenter = { route in
      MacOSSettingsRouteCoordinator.shared.request(route)
      openWindow(id: "settings")
    }
    if let tabIndex = selectedItem?.tabIndex {
      sceneContext.navigationManager.updateCurrentTab(tabIndex)
    }
  }

  // MARK: - Toolbar Items

  private var refreshToolbarItem: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      Button {
        MacOSRefreshScope.postRefresh(for: sceneContext.sceneID)
      } label: {
        Label("Refresh", systemImage: "arrow.clockwise")
      }
      .help(Text("Refresh (⌘R)", comment: "Tooltip for the macOS toolbar refresh button."))
    }
  }

  private var composeToolbarItem: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      Button {
        openWindow(id: "compose")
      } label: {
        Label("New Post", systemImage: "square.and.pencil")
      }
      .help(Text("New Post (⌥⌘N)", comment: "Tooltip for the macOS toolbar compose button."))
    }
  }

  @ToolbarContentBuilder
  private var askCatbirdToolbarItem: some ToolbarContent {
    if canUseAskCatbird {
      ToolbarItem(placement: .primaryAction) {
        Button {
          toggleAskCatbirdInspector()
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }
        .help(Text("Ask Catbird (⌘K)", comment: "Tooltip for the macOS toolbar Ask Catbird button."))
        .accessibilityIdentifier("macos.toolbar.askCatbird")
      }
    }
  }

  private var settingsToolbarItem: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      SettingsAvatarToolbarButton {
        openWindow(id: "settings")
      }
      .help(Text("Settings (⌘,) · Hold to switch accounts", comment: "Tooltip for the macOS toolbar account and settings button."))
    }
  }

  // MARK: - Window Title

  private var windowTitle: String {
    switch selectedItem {
    case .search:
      return String(localized: "Search", comment: "macOS window title for Search section.")
    case .notifications:
      return String(localized: "Notifications", comment: "macOS window title for Notifications section.")
    case .chat:
      return String(localized: "Chat", comment: "macOS window title for Chat section.")
    case .profile:
      return String(localized: "Profile", comment: "macOS window title for Profile section.")
    case .bookmarks:
      return String(localized: "Bookmarks", comment: "macOS window title for Bookmarks section.")
    case .feed(let type):
      return SidebarItem.resolvedFeedTitle(for: type, cachedTitle: cachedTitle(for: type))
    case nil:
      return String(localized: "Catbird", comment: "macOS window title when no sidebar item is selected.")
    }
  }

  private func cachedTitle(for type: FetchType) -> String? {
    switch type {
    case .feed(let uri), .list(let uri):
      return resolvedFeedTitles[uri.uriString()]
    default:
      return nil
    }
  }

  // MARK: - Stack Navigation & Keyboard Back

  private var canPopActiveStack: Bool {
    guard let item = selectedItem else { return false }
    if let tabIndex = sharedTabIndexForPath(of: item) {
      return sceneContext.navigationManager.hasItems(in: tabIndex)
    }
    return navigationPaths[item]?.isEmpty == false
  }

  @discardableResult
  private func popActiveStack() -> Bool {
    guard let item = selectedItem else { return false }
    if let tabIndex = sharedTabIndexForPath(of: item) {
      let binding = sceneContext.navigationManager.pathBinding(for: tabIndex)
      guard !binding.wrappedValue.isEmpty else { return false }
      var path = binding.wrappedValue
      path.removeLast()
      binding.wrappedValue = path
      return true
    }
    if let path = navigationPaths[item], !path.isEmpty {
      var mutablePath = path
      mutablePath.removeLast()
      navigationPaths[item] = mutablePath
      return true
    }
    return false
  }

  private func popToRoot(for item: SidebarItem) {
    if let tabIndex = sharedTabIndexForPath(of: item) {
      sceneContext.navigationManager.clearPath(for: tabIndex)
    } else {
        navigationPaths[item] = CatbirdNavigationPath()
    }
  }

  private func sharedTabIndexForPath(of item: SidebarItem) -> Int? {
    switch item {
    case .feed(.timeline): return 0
    case .search: return 1
    case .notifications: return 2
    case .profile: return 3
    case .chat: return 4
    case .bookmarks, .feed: return nil
    }
  }

  private var isContentConcealedByAppLock: Bool {
    appStateManager.appLock.shouldConcealContent(for: appStateManager.lifecycle)
  }

  private func handleEscape() -> KeyPress.Result {
    guard !isContentConcealedByAppLock else { return .ignored }
    if popActiveStack() {
      return .handled
    }
    if sceneContext.copilotRequest != nil {
      sceneContext.copilotRequest = nil
      return .handled
    }
    return .ignored
  }
}

// MARK: - Deep Link Handlers Modifier

private struct MacOSDeepLinkHandlers: ViewModifier {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Binding var selectedItem: SidebarItem?
  let appState: AppState

  func body(content: Content) -> some View {
    content
      .onChange(of: sceneContext.navigationManager.targetConversationId) { _, newValue in
        if newValue != nil {
          selectedItem = .chat
        }
      }
      .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, newValue in
        if newValue != nil {
          selectedItem = .chat
        }
      }
  }
}
#endif
