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
  @Binding var navigationPaths: [SidebarItem: NavigationPath]

  /// Feed display names resolved by the sidebar so window/nav titles never show raw AT URIs.
  var resolvedFeedTitles: [String: String] = [:]

  /// Opens the New Conversation sheet from Chat empty/header actions.
  var onNewConversation: () -> Void = {}

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSDetailRouter")

  var body: some View {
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
        ContentUnavailableView {
          Label("Catbird", systemImage: "bird")
        } description: {
          Text("Select an item from the sidebar")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface(.canvas))
      }
    }
  }

  // MARK: - Feed Detail

  @ViewBuilder
  private func feedDetail(fetchType: FetchType) -> some View {
    let sidebarItem = SidebarItem.feed(fetchType)
    let pathBinding: Binding<NavigationPath> = {
      if case .timeline = fetchType {
        return sceneContext.navigationManager.pathBinding(for: 0)
      }
      return localPathBinding(for: sidebarItem)
    }()

    NavigationStack(path: pathBinding) {
      FeedView(
        fetch: fetchType,
        path: pathBinding,
        selectedTab: selectedTabBinding
      )
      .navigationTitle(feedName(for: fetchType))
      .navigationDestination(for: NavigationDestination.self) { destination in
        NavigationHandler.viewForDestination(
          destination,
          path: pathBinding,
          appState: appState,
          selectedTab: selectedTabBinding
        )
      }
    }
  }

  private func feedName(for fetchType: FetchType) -> String {
    let cached: String? = switch fetchType {
    case .feed(let uri), .list(let uri): resolvedFeedTitles[uri.uriString()]
    default: nil
    }
    return SidebarItem.resolvedFeedTitle(for: fetchType, cachedTitle: cached)
  }

  // MARK: - Search Detail

  private var searchDetail: some View {
    RefinedSearchView(
      appState: appState,
      selectedTab: selectedTabBinding,
      lastTappedTab: .constant(nil)
    )
  }

  // MARK: - Notifications Detail

  private var notificationsDetail: some View {
    NotificationsView(
      appState: appState,
      selectedTab: selectedTabBinding,
      lastTappedTab: .constant(nil)
    )
  }

  // MARK: - Profile Detail

  private var profileDetail: some View {
    let pathBinding = sceneContext.navigationManager.pathBinding(for: 3)
    return NavigationStack(path: pathBinding) {
      UnifiedProfileView(
        appState: appState,
        selectedTab: selectedTabBinding,
        lastTappedTab: .constant(nil),
        path: pathBinding
      )
      .id(appState.userDID)
      .navigationDestination(for: NavigationDestination.self) { destination in
        NavigationHandler.viewForDestination(
          destination,
          path: pathBinding,
          appState: appState,
          selectedTab: selectedTabBinding
        )
      }
    }
  }

  // MARK: - Bookmarks Detail

  private var bookmarksDetail: some View {
    let pathBinding = localPathBinding(for: .bookmarks)
    return NavigationStack(path: pathBinding) {
      BookmarksView(path: pathBinding)
        .navigationDestination(for: NavigationDestination.self) { destination in
          NavigationHandler.viewForDestination(
            destination,
            path: pathBinding,
            appState: appState,
            selectedTab: selectedTabBinding
          )
        }
    }
  }

  // MARK: - Chat Detail

  private var chatDetail: some View {
    MacOSChatContentView(onExternalNewConversation: onNewConversation)
      .id(appState.userDID)
  }

  // MARK: - Path & Tab Selection Management

  private var selectedTabBinding: Binding<Int> {
    Binding(
      get: { selection?.tabIndex ?? sceneContext.navigationManager.currentTabIndex },
      set: { newTab in
        sceneContext.navigationManager.updateCurrentTab(newTab)
        if let item = SidebarItem(tabIndex: newTab) {
          selection = item
        }
      }
    )
  }

  private func localPathBinding(for item: SidebarItem) -> Binding<NavigationPath> {
    Binding(
      get: { navigationPaths[item] ?? NavigationPath() },
      set: { navigationPaths[item] = $0 }
    )
  }
}
#endif
