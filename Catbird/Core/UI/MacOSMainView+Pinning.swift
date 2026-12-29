//
//  MacOSMainView+Pinning.swift
//  Catbird
//
//  Pinned Detail Pane and Docked Thread restoration coordination for `MacOSMainView`.
//

#if os(macOS)
  import SwiftUI

  extension MacOSMainView {
    func sharedTabIndexForPath(of item: SidebarItem) -> Int? {
      switch item {
      case .feed(.timeline): return 0
      case .search: return 1
      case .notifications: return 2
      case .profile: return 3
      case .chat: return 4
      case .bookmarks, .feed: return nil
      }
    }

    func popToRoot(for item: SidebarItem) {
      if let tabIndex = sharedTabIndexForPath(of: item) {
        sceneContext.navigationManager.clearPath(for: tabIndex)
      } else {
        navigationPaths[item] = CatbirdNavigationPath()
      }
    }

    func handleEscape() -> KeyPress.Result {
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

    var canTogglePinDetailPane: Bool {
      guard sceneContext.pinnedDetailState.canSplitForCurrentWidth else { return false }
      return sceneContext.pinnedDetailState.isPinned || canPopActiveStack
    }

    func syncPinnedCapabilities() {
      let canPin = sceneContext.pinnedDetailState.canSplitForCurrentWidth
      let isPinned = sceneContext.pinnedDetailState.isPinned
      if sceneContext.canPinDetailPane != canPin {
        sceneContext.canPinDetailPane = canPin
      }
      if sceneContext.isDetailPanePinned != isPinned {
        sceneContext.isDetailPanePinned = isPinned
      }
    }

    func activeStackRoutes() -> [CatbirdRoute] {
      guard let item = selectedItem else { return [] }
      if let tabIndex = sharedTabIndexForPath(of: item) {
        return sceneContext.navigationManager.routes(in: tabIndex)
      }
      return navigationPaths[item]?.routes ?? []
    }

    func togglePinDetailPane() {
      let pinned = sceneContext.pinnedDetailState
      if pinned.isPinned {
        pinned.unpin()
        syncPinnedCapabilities()
        return
      }
      guard pinned.canSplitForCurrentWidth else { return }
      let routes = activeStackRoutes()
      guard !routes.isEmpty else { return }
      pinned.pin(routes: routes)
      if let item = selectedItem {
        popToRoot(for: item)
      }
      syncPinnedCapabilities()
    }

    func replacePinnedPaneFromPrimary() {
      guard sceneContext.pinnedDetailState.canSplitForCurrentWidth,
        let topRoute = activeStackRoutes().last
      else { return }
      sceneContext.pinnedDetailState.pin(route: topRoute)
      if let item = selectedItem {
        popToRoot(for: item)
      }
      syncPinnedCapabilities()
    }

    func registerSpatialHandlers() {
      sceneContext.openInPinnedPaneHandler = { route, authorHandle in
        sceneContext.pinnedDetailState.pin(route: route, authorHandle: authorHandle)
        syncPinnedCapabilities()
      }
      sceneContext.togglePinDetailPaneHandler = {
        togglePinDetailPane()
      }
      sceneContext.dockedThreadRestoreHandler = { descriptor in
        let route: CatbirdRoute
        switch descriptor.visibilityContext {
        case .public:
          route = .destination(.post(descriptor.postURI))
        case .circle(let circle):
          route = .destination(.circlePost(descriptor.postURI, circle))
        }
        guard let item = selectedItem else { return }
        if let tabIndex = sharedTabIndexForPath(of: item) {
          var updated = sceneContext.navigationManager.routes(in: tabIndex)
          updated.append(route)
          sceneContext.navigationManager.setRoutes(updated, for: tabIndex)
        } else {
          var path = navigationPaths[item] ?? CatbirdNavigationPath()
          path.routes.append(route)
          navigationPaths[item] = path
        }
      }
      syncPinnedCapabilities()
    }
  }
#endif
