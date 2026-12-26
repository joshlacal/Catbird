#if os(iOS)
  import SwiftUI

  struct NotificationsTabRootView: View {
    let appState: AppState

    var body: some View {
      PlatformAgeProtectedContent(operation: .generalContent, identityKey: "tab_notifications_\(appState.userDID)") {
        NotificationsView(appState: appState, hostsNavigationStack: false)
          .id(appState.userDID)
          .modifier(NotificationsSoftTopEdgeModifier())
      }
      .equatable()
    }
  }

  /// Fades Notifications softly under its top bar, like Home and Messages. The filter
  /// control below the bar otherwise makes the system draw the hard, lined edge.
  private struct NotificationsSoftTopEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
      if #available(iOS 26.0, macOS 26.0, *) {
        content.scrollEdgeEffectStyle(.soft, for: .top)
      } else {
        content
      }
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
          ListsManagerView(path: $slot.path)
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
