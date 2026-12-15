#if os(iOS)
  import SwiftUI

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
#endif
