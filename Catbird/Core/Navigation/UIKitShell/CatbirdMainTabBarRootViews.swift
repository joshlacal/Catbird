#if os(iOS)
  import CatbirdShared
  import Observation
  import Petrel
  import SwiftUI

  struct HomeTabRootView: View {
    let appState: AppState
    @Bindable var feedState: HomeFeedShellState

    var body: some View {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_home_\(appState.userDID)") {
        HomeView(
          selectedFeed: $feedState.selectedFeed,
          currentFeedName: $feedState.currentFeedName,
          isDrawerOpen: $feedState.isDrawerOpen,
          isRootView: $feedState.isRootView,
          hostsNavigationStack: false
        )
        .id(appState.userDID)
      }
      .equatable()
    }
  }

  struct ProfileTabRootView: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    let appState: AppState
    let path: Binding<CatbirdNavigationPath>
    @State private var hasMountedOverlay = false

    var body: some View {
      let isActiveTab = sceneContext.navigationManager.currentTabIndex == 3
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_profile_\(appState.userDID)") {
        UnifiedProfileView(appState: appState, path: path)
          .id(appState.userDID)
      }
      .equatable()
      .overlay(alignment: .bottomTrailing) {
        if (isActiveTab || hasMountedOverlay)
          && !sceneContext.navigationManager.hasItems(in: 3)
          && appState.ageAccess.allows(.generalContent)
        {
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

  struct NotificationsTabRootView: View {
    let appState: AppState

    var body: some View {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_notifications_\(appState.userDID)") {
        NotificationsView(appState: appState, hostsNavigationStack: false)
          .id(appState.userDID)
      }
      .equatable()
    }
  }

  struct SearchTabRootView: View {
    let appState: AppState

    var body: some View {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_search_\(appState.userDID)") {
        RefinedSearchView(appState: appState, hostsNavigationStack: false)
          .id(appState.userDID)
      }
      .equatable()
    }
  }

  struct MessagesTabRootView: View {
    let appState: AppState

    var body: some View {
      PlatformAgeProtectedContent(operation: .directMessaging, identityKey: "tab_messages_\(appState.userDID)") {
        ChatTabView()
          .id(appState.userDID)
      }
      .equatable()
    }
  }

  struct IPadSidebarLibraryRootView: View {
    enum Kind {
      case bookmarks
      case lists
      case circles
    }

    @Environment(SceneNavigationContext.self) private var sceneContext
    let kind: Kind
    @Bindable var slot: SidebarRouteSlot

    var body: some View {
      PlatformAgeProtectedContent(operation: .generalContent) {
        switch kind {
        case .bookmarks:
          BookmarksView(path: $slot.path)
            .navigationTitle(Text("Bookmarks", comment: "Navigation bar title for saved bookmarks."))
            .toolbarTitleDisplayMode(.large)
        case .lists:
          ListsManagerView()
            .navigationTitle(
              Text("Lists & Packs", comment: "Navigation bar title for managing lists and starter packs.")
            )
            .toolbarTitleDisplayMode(.large)
        case .circles:
          CirclesFeedView(path: $slot.path)
        }
      }
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          SettingsAvatarToolbarButton {
            sceneContext.presentSettings(.home)
          }
        }
      }
    }
  }

  struct IPadSidebarFeedRootView: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    let entry: IPadSidebarFeedEntry
    @Bindable var slot: SidebarRouteSlot
    @State private var showingQuickFilter = false
    @State private var feedContext = HomeFeedContextModel()

    var body: some View {
      let capturedAppState = appState
      PlatformAgeProtectedContent(
        operation: .generalContent, identityKey: "sidebar_feed_\(appState.userDID)_\(entry.id)"
      ) {
        FeedView(fetch: entry.fetchType, path: $slot.path)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
          .platformIgnoresSafeArea()
          .overlay(alignment: .bottomTrailing) {
            if slot.path.isEmpty { MainComposeOverlayView() }
          }
          .navigationTitle(entry.title)
          .toolbarTitleDisplayMode(.large)
          .modifier(HomeFeedTitleMenuModifier(fetchType: entry.fetchType, model: feedContext))
          .toolbar {
            ToolbarItem(placement: .primaryAction) {
              HomeQuickFilterToolbarButton { showingQuickFilter = true }
            }
            ToolbarItem(placement: .primaryAction) {
              SettingsAvatarToolbarButton { sceneContext.presentSettings(.home) }
            }
          }
      }
      .equatable()
      .sheet(isPresented: $showingQuickFilter) {
        QuickFilterSheet()
          .applyAppStateEnvironment(capturedAppState)
          .environment(sceneContext)
          .environment(capturedAppState)
      }
      .modifier(
        HomeFeedContextSheetsModifier(
          fetchType: entry.fetchType, feedTitle: entry.title,
          model: feedContext, navigationPath: $slot.path
        )
      )
      .task(id: "\(appState.userDID)-\(entry.id)") {
        await feedContext.loadMetadata(for: entry.fetchType, appState: appState)
      }
    }
  }
#endif
