#if os(macOS)
  import OSLog
  import Petrel
  import SwiftUI

  /// Routes the detail pane content based on the selected sidebar item.
  /// Each sidebar item gets its own NavigationStack with a preserved NavigationPath,
  /// bridged to `AppNavigationManager` for deep links and menu-bar Back (`⌘[`) support.
  struct MacOSDetailRouter: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme

    @Binding var selection: SidebarItem?

    /// Per-item navigation paths for custom feeds and Bookmarks, preserved across sidebar switches.
    @Binding var navigationPaths: [SidebarItem: CatbirdNavigationPath]

    /// Feed display names resolved by the sidebar so window/nav titles never show raw AT URIs.
    var resolvedFeedTitles: [String: String] = [:]

    /// Opens the New Conversation sheet from Chat empty/header actions.
    var onNewConversation: () -> Void = {}

    /// Moves the currently pushed primary detail route into the pinned column when replacing.
    var onReplacePinnedFromPrimary: (() -> Void)?

    private let logger = Logger(subsystem: "blue.catbird", category: "MacOSDetailRouter")

    var body: some View {
      HStack(spacing: 0) {
        primaryContent
          .frame(maxWidth: .infinity, maxHeight: .infinity)

        if sceneContext.pinnedDetailState.isShowingPinnedSplit,
          let pinnedRoot = sceneContext.pinnedDetailState.pinnedRootRoute
        {
          Rectangle()
            .fill(theme.border(.subtle))
            .frame(width: 1)
            .accessibilityHidden(true)

          MacOSPinnedDetailColumn(
            pinnedRoot: pinnedRoot,
            pinnedState: sceneContext.pinnedDetailState,
            onReplaceFromPrimary: onReplacePinnedFromPrimary
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        dockedReturnPillOverlay
      }
      .catbirdAnimation(MotionIntent.enter, value: sceneContext.pinnedDetailState.isShowingPinnedSplit)
    }

    @ViewBuilder
    private var dockedReturnPillOverlay: some View {
      if let descriptor = sceneContext.dockedThreadState.descriptor {
        DockedThreadPillView(
          title: descriptor.pillTitle,
          onRestore: { sceneContext.restoreDockedThread() },
          onDismiss: { sceneContext.dockedThreadState.dismiss() }
        )
        .padding(Space.lg)
      } else if sceneContext.pinnedDetailState.isCollapsedBelowThreshold,
        let collapsedRoute = sceneContext.pinnedDetailState.pinnedTopRoute
      {
        DockedThreadPillView(
          title: collapsedPinnedTitle(for: collapsedRoute),
          onRestore: { restoreCollapsedPinnedRoute(collapsedRoute) },
          onDismiss: { sceneContext.pinnedDetailState.unpin() }
        )
        .padding(Space.lg)
      }
    }

    private func collapsedPinnedTitle(for route: CatbirdRoute) -> String {
      if let handle = sceneContext.pinnedDetailState.pinnedAuthorHandle, !handle.isEmpty {
        return DockedThreadDescriptor.pillTitle(forAuthorHandle: handle)
      }
      let routeTitle = Self.title(for: route)
      return String(
        localized: "Return to \(routeTitle)",
        comment:
          "Floating return pill label when a pinned detail pane collapsed below 800pt; variable is destination title."
      )
    }

    private func restoreCollapsedPinnedRoute(_ route: CatbirdRoute) {
      sceneContext.pinnedDetailState.unpin()
      guard let item = selection else { return }
      if let targetTab = item.tabIndex {
        var updated = sceneContext.navigationManager.routes(in: targetTab)
        updated.append(route)
        sceneContext.navigationManager.setRoutes(updated, for: targetTab)
      } else {
        var path = navigationPaths[item] ?? CatbirdNavigationPath()
        path.routes.append(route)
        navigationPaths[item] = path
      }
    }

    static func title(for route: CatbirdRoute) -> String {
      switch route {
      case .destination(let destination):
        return NavigationHandler.titleForDestination(destination)
      case .profile:
        return String(localized: "Profile", comment: "Navigation title for a profile route in the pinned pane.")
      }
    }

    @ViewBuilder
    private var primaryContent: some View {
      Group {
        switch selection {
        case .feed(let fetchType):
          feedDetail(fetchType: fetchType)

        case .search:
          searchDetail

        case .notifications:
          notificationsDetail

        case .profile:
          profileDetail

        case .bookmarks:
          bookmarksDetail

        case .chat:
          chatDetail

        case nil:
          CatbirdEmptyState(
            "Nothing Open Yet",
            message: "Choose a feed, conversation, or section from the sidebar to open it here."
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.canvas))
        }
      }
    }

    // MARK: - Feed Detail

    struct FeedStackIdentity: Hashable {
      let accountDID: String
      let item: SidebarItem
    }

    static func feedStackIdentity(accountDID: String, fetchType: FetchType) -> FeedStackIdentity {
      FeedStackIdentity(accountDID: accountDID, item: .feed(fetchType))
    }

    @ViewBuilder
    private func feedDetail(fetchType: FetchType) -> some View {
      let sidebarItem = SidebarItem.feed(fetchType)
      let pathBinding: Binding<CatbirdNavigationPath> = {
        if let tabIndex = sidebarItem.tabIndex {
          return sceneContext.navigationManager.pathBinding(for: tabIndex)
        }
        return localPathBinding(for: sidebarItem)
      }()

      NavigationStack(path: pathBinding) {
        FeedView(
          fetch: fetchType,
          path: pathBinding
        )
        .navigationTitle(feedName(for: fetchType))
        .modifier(CatbirdRouteDestinationModifier(appState: appState, path: pathBinding))
      }
      .id(Self.feedStackIdentity(accountDID: appState.userDID, fetchType: fetchType))
    }

    private func feedName(for fetchType: FetchType) -> String {
      let cached: String? =
        switch fetchType {
        case .feed(let uri), .list(let uri): resolvedFeedTitles[uri.uriString()]
        default: nil
        }
      return SidebarItem.resolvedFeedTitle(for: fetchType, cachedTitle: cached)
    }

    // MARK: - Search Detail

    private var searchDetail: some View {
      RefinedSearchView(appState: appState)
    }

    // MARK: - Notifications Detail

    private var notificationsDetail: some View {
      NotificationsView(appState: appState)
    }

    // MARK: - Profile Detail

    private var profileDetail: some View {
      let pathBinding = sceneContext.navigationManager.pathBinding(for: 3)
      return NavigationStack(path: pathBinding) {
        UnifiedProfileView(
          appState: appState,
          path: pathBinding
        )
        .id(appState.userDID)
        .modifier(CatbirdRouteDestinationModifier(appState: appState, path: pathBinding))
      }
    }

    // MARK: - Bookmarks Detail

    private var bookmarksDetail: some View {
      let pathBinding = localPathBinding(for: .bookmarks)
      return NavigationStack(path: pathBinding) {
        BookmarksView(path: pathBinding)
          .id(appState.userDID)
          .modifier(CatbirdRouteDestinationModifier(appState: appState, path: pathBinding))
      }
    }

    // MARK: - Chat Detail

    private var chatDetail: some View {
      MacOSChatContentView(onExternalNewConversation: onNewConversation)
        .id(appState.userDID)
    }

    // MARK: - Path & Tab Selection Management

    private func localPathBinding(for item: SidebarItem) -> Binding<CatbirdNavigationPath> {
      Binding(
        get: { navigationPaths[item] ?? CatbirdNavigationPath() },
        set: { navigationPaths[item] = $0 }
      )
    }
  }
#endif
