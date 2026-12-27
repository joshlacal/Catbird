#if os(macOS)
  import Petrel
  import SwiftUI

  /// Top-level macOS view replacing TabView. Uses NavigationSplitView with a unified
  /// sidebar (functional items + feeds) and a detail pane routed by SidebarItem selection.
  struct MacOSMainView: View {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // AppKit positions the toolbar divider using the system title bar, which can
    // differ from Catbird’s language. Only the split follows the window chrome.
    private static let splitDirection: LayoutDirection = {
      let direction = NSApp.windows.first?.windowTitlebarLayoutDirection ?? NSApp.userInterfaceLayoutDirection
      return direction == .rightToLeft ? .rightToLeft : .leftToRight
    }()

    @State private var selectedItem: SidebarItem? = .feed(.timeline)
    @State private var navigationPaths: [SidebarItem: CatbirdNavigationPath] = [:]
    @State private var showingResumableLensTuner = false
    @State private var resolvedFeedTitles: [String: String] = [:]
    @State private var newConversationRecipient: NewConversationRecipient?
    @State private var showingNewConversationSheet = false
    @State private var showingAccountSwitcher = false
    @State private var showingQuickFilters = false
    @State private var showingDraftsSheet = false
    @State private var outboxBannerDismissal = ComposerOutboxBannerDismissalState()
    @State private var searchCommand: MacOSSearchCommand?

    init(initialSelection: SidebarItem = .feed(.timeline)) {
      _selectedItem = State(initialValue: initialSelection)
    }

    var body: some View {
      mainSplitView
        .frame(minWidth: 900, minHeight: 600)
        .macOSThemedWindowSurface()
        .onKeyPress(.escape) { handleEscape() }
        .focusedSceneValue(\.macOSWindowActions, isContentConcealedByAppLock ? nil : windowActions)
        .modifier(MacOSDeepLinkHandlers(selectedItem: $selectedItem))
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
            if shouldShowOutboxBanner {
              ComposerOutboxBanner(
                onReviewQueue: { showingDraftsSheet = true },
                onDismiss: {
                  Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
                    outboxBannerDismissal.dismiss(for: appState.userDID)
                  }
                }
              )
              .padding(.horizontal, Space.screenMargin)
              .padding(.vertical, Space.sm)
              .accessibilityIdentifier("macos.outbox.banner")
            }
          }
        }
        .onChange(of: ComposerOutbox.shared.lastPauseEvent) { _, event in
          guard let event else { return }
          outboxBannerDismissal.handlePauseEvent(event)
        }
        .onChange(of: hasActiveOutboxItems) { _, hasItems in
          outboxBannerDismissal.reconcile(accountDID: appState.userDID, hasItems: hasItems)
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
        .sheet(isPresented: $showingQuickFilters) {
          QuickFilterSheet()
            .controlSize(.large)
            .onExitCommand { showingQuickFilters = false }
            .frame(minWidth: 460, minHeight: 300)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
        }
        .sheet(isPresented: $showingAccountSwitcher) {
          AccountSwitcherView()
            .environment(appStateManager)
            .environment(sceneContext)
        }
        .sheet(isPresented: $showingDraftsSheet) {
          DraftsListView(
            appState: appState,
            editingSession: sceneContext.composerEditingSession,
            onSelectDraft: { draft in
              showingDraftsSheet = false
              restoreSavedDraft(draft)
            }
          )
          .frame(minWidth: 520, minHeight: 460)
          .applyAppStateEnvironment(appState)
          .environment(appStateManager)
          .environment(sceneContext)
          .toastContainer(using: appState.toastManager)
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
        .environment(\.layoutDirection, layoutDirection)
        .navigationSplitViewColumnWidth(min: 224, ideal: 256, max: 320)
      } detail: {
        MacOSDetailRouter(
          selection: $selectedItem,
          navigationPaths: $navigationPaths,
          resolvedFeedTitles: resolvedFeedTitles,
          onNewConversation: { showingNewConversationSheet = true }
        )
        .environment(\.layoutDirection, layoutDirection)
        .navigationTitle(windowTitle)
        .environment(\.macOSSearchCommand, $searchCommand)
        .toolbar {
          MacOSMainToolbar(
            actions: windowActions,
            openFeedFilters: openFeedFilters,
            outboxPendingCount: outboxPendingCount,
            outboxPausedCount: outboxPausedCount
          )
        }
      }
      .navigationSplitViewStyle(.balanced)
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
        .environment(\.layoutDirection, layoutDirection)
        .inspectorColumnWidth(min: 340, ideal: 380, max: 480)
      }
      .environment(\.layoutDirection, Self.splitDirection)
    }

    private var hasActiveOutboxItems: Bool {
      ComposerOutbox.shared.hasPendingItems(for: appState.userDID)
    }

    private var outboxPendingCount: Int {
      ComposerOutbox.shared.pendingItemCount(for: appState.userDID)
    }

    private var outboxPausedCount: Int {
      ComposerOutbox.shared.pausedItemCount(for: appState.userDID)
    }

    private var shouldShowOutboxBanner: Bool {
      !appState.userDID.isEmpty
        && hasActiveOutboxItems
        && !outboxBannerDismissal.isDismissed(for: appState.userDID)
    }

    private func restoreSavedDraft(_ draft: DraftPostViewModel) {
      guard !sceneContext.isInvalidated else { return }
      do {
        let claim = try sceneContext.composerEditingSession.restoreSaved(draft)
        sceneContext.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
      } catch {
        if let message = UserFacingError.message(
          for: error,
          action: String(
            localized: "open your saved draft",
            comment: "Action phrase when restoring a saved post draft fails."
          )
        ) {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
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
        let name =
          cachedTitle(for: .feed(uri))
          ?? String(localized: "Feed", comment: "Fallback feed title for Ask Catbird context offer.")
        sceneContext.inspectorOfferedContext = (.feed(uri: uri.uriString(), name: name), nil)
      case .bookmarks:
        sceneContext.inspectorOfferedContext = (.bookmarks, nil)
      case .notifications:
        sceneContext.inspectorOfferedContext = (.notifications(filter: nil), nil)
      case .feed(.timeline), .feed(.list), .feed(.author), .feed(.likes), .search, .profile, .chat, nil:
        sceneContext.inspectorOfferedContext = nil
      }
    }
  }

  // MARK: - Focused window actions and navigation

  extension MacOSMainView {
    private var windowActions: MacOSWindowActions {
      MacOSWindowActions(
        selectItem: { item in
          if selectedItem == item {
            popToRoot(for: item)
          } else {
            selectedItem = item
          }
        },
        findInSearch: {
          popToRoot(for: .search)
          selectedItem = .search
          searchCommand = .focus
        },
        navigateBack: {
          _ = popActiveStack()
        },
        canNavigateBack: canPopActiveStack,
        refreshActiveView: {
          switch MacOSRefreshScope.route(for: selectedItem, hasDetail: canPopActiveStack) {
          case .search:
            searchCommand = .refresh
          case .notifications:
            sceneContext.navigationManager.triggerTabReselection(for: 2)
          case .activeContent:
            MacOSRefreshScope.postRefresh(for: sceneContext.sceneID)
          }
        },
        newConversation: {
          selectedItem = .chat
          showingNewConversationSheet = true
        },
        openDraftsAndOutbox: {
          showingDraftsSheet = true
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

    private var openFeedFilters: (() -> Void)? {
      guard case .feed = selectedItem, !canPopActiveStack else { return nil }
      return { showingQuickFilters = true }
    }

    // MARK: - Window Title

    private var windowTitle: String {
      guard let selectedItem else {
        return String(localized: "Catbird", comment: "macOS window title when no sidebar item is selected.")
      }
      if case .feed(let type) = selectedItem {
        return SidebarItem.resolvedFeedTitle(for: type, cachedTitle: cachedTitle(for: type))
      }
      return selectedItem.label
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

  private struct MacOSDeepLinkHandlers: ViewModifier {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Binding var selectedItem: SidebarItem?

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
