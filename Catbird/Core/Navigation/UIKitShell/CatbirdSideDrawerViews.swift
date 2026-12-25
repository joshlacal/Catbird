#if os(iOS)
  import CatbirdShared
  import Observation
  import SwiftUI
  import UIKit

  @MainActor
  @Observable
  final class SideDrawerBridgeState {
    var selectedFeed: FetchType
    var currentFeedName: String
    var isDrawerOpen: Bool = false
    var isSearchingFeeds = false
    var drawerViewportSize: CGSize = .zero

    init(selectedFeed: FetchType, currentFeedName: String) {
      self.selectedFeed = selectedFeed
      self.currentFeedName = currentFeedName
    }
  }

  struct SideDrawerFeedsRootView: View {
    let appState: AppState
    @Bindable var bridge: SideDrawerBridgeState
    let onFeedSelected: @MainActor (FetchType, String) -> Void
    let onSetOpen: @MainActor (Bool) -> Void

    var body: some View {
      FeedsStartPage(
        appState: appState,
        selectedFeed: Binding(
          get: { bridge.selectedFeed },
          set: {
            bridge.selectedFeed = $0
            onFeedSelected($0, bridge.currentFeedName)
          }),
        currentFeedName: Binding(
          get: { bridge.currentFeedName },
          set: {
            bridge.currentFeedName = $0
            onFeedSelected(bridge.selectedFeed, $0)
          }),
        isDrawerOpen: Binding(get: { bridge.isDrawerOpen }, set: { onSetOpen($0) }),
        isSearchBarVisible: $bridge.isSearchingFeeds
      )
      .id(appState.userDID)
      .environment(\.inSideDrawer, true)
      .environment(\.containerViewportSize, bridge.drawerViewportSize)
    }
  }

  final class SideDrawerOverlayView: UIView {
    var shouldAcceptTouches: () -> Bool = { false }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      guard self.shouldAcceptTouches() else { return false }
      return super.point(inside: point, with: event)
    }
  }

  extension CatbirdSideDrawerController {
    /// A button in the drawer's bottom bar.
    func makeShortcutItem(_ title: LocalizedStringResource, image: String, action: Selector) -> UIBarButtonItem {
      let title = String(localized: title)
      let item = UIBarButtonItem(title: title, image: UIImage(systemName: image), target: self, action: action)
      item.accessibilityLabel = title
      return item
    }
  }
#endif
