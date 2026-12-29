//
//  CatbirdMainTabBarController+SpatialContext.swift
//  Catbird
//
//  Bridges the active wide-adaptive split controller with scene-level Pinned Detail Pane
//  and Ephemeral Docked Thread restoration handlers.
//

#if os(iOS)
  import UIKit

  extension CatbirdMainTabBarController {
    /// Counts mean "new for you", so they are cinnamon instead of the system's red.
    func applyBadgeColor() {
      let appearance = self.tabBar.standardAppearance
      for layout in [
        appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance,
        appearance.compactInlineLayoutAppearance
      ] {
        layout.normal.badgeBackgroundColor = CatbirdHue.uiNewCount
        layout.selected.badgeBackgroundColor = CatbirdHue.uiNewCount
      }
      self.tabBar.standardAppearance = appearance
    }

    var activeWideAdaptiveSplitController: CatbirdAdaptiveSplitController? {
      let selectedVC = self.selectedTab?.viewController ?? self.selectedViewController
      guard let split = selectedVC as? CatbirdAdaptiveSplitController,
        case .wideAdaptive = split.policy
      else {
        return nil
      }
      return split
    }

    func syncActiveSplitSceneCapabilities() {
      let activeSplit = self.activeWideAdaptiveSplitController
      let canPin = activeSplit?.isSplitActive == true
      let isPinned = activeSplit?.isDetailPanePinned == true
      if self.sceneContext.canPinDetailPane != canPin {
        self.sceneContext.canPinDetailPane = canPin
      }
      if self.sceneContext.isDetailPanePinned != isPinned {
        self.sceneContext.isDetailPanePinned = isPinned
      }
    }

    func installSceneSpatialHandlers() {
      self.sceneContext.openInPinnedPaneHandler = { [weak self] route, authorHandle in
        guard let self, let split = self.activeWideAdaptiveSplitController else { return }
        split.openInPinnedPane(route, authorHandle: authorHandle, animated: true)
      }
      self.sceneContext.togglePinDetailPaneHandler = { [weak self] in
        guard let self, let split = self.activeWideAdaptiveSplitController else { return }
        _ = split.togglePinDetailPane(animated: true)
      }
      self.sceneContext.dockedThreadRestoreHandler = { [weak self] descriptor in
        self?.restoreDockedThread(descriptor)
      }
    }

    private func restoreDockedThread(_ descriptor: DockedThreadDescriptor) {
      let route: CatbirdRoute
      switch descriptor.visibilityContext {
      case .public:
        route = .destination(.post(descriptor.postURI))
      case .circle(let circle):
        route = .destination(.circlePost(descriptor.postURI, circle))
      }

      if let activeSplit = self.activeWideAdaptiveSplitController {
        activeSplit.navigateFromPrimary(route, animated: true)
        return
      }
      switch route {
      case .destination(let destination):
        self.sceneContext.navigationManager.navigate(to: destination, in: descriptor.sourceTabIndex)
      case .profile:
        break
      }
    }
  }
#endif
