//
//  CatbirdAdaptiveSplitController+Pinning.swift
//  Catbird
//
//  Pin Detail Pane lifecycle, independent column routing, toolbar buttons,
//  and < 800pt collapse-to-docked-pill preservation for `CatbirdAdaptiveSplitController`.
//

#if os(iOS)
  import SwiftUI
  import UIKit

  extension CatbirdAdaptiveSplitController {
    static let pinButtonID = "split.pinDetailPane"
    static let replacePinnedButtonID = "split.replacePinnedPane"

    var isDetailPanePinned: Bool {
      self.pinnedDetailState.isPinned
    }

    var canPinOrUnpinDetail: Bool {
      guard case .wideAdaptive = self.policy, self.isSplitActive else { return false }
      return self.isDetailPanePinned || !self.currentRoutes.isEmpty
    }

    /// Dynamic binding handed to controllers inside `detailNavigationController`:
    /// routes to `pinnedDetailState` while pinned, and to `currentRoutes` when unpinned.
    var detailPathBinding: Binding<CatbirdNavigationPath> {
      Binding(
        get: { [weak self] in
          guard let self else { return CatbirdNavigationPath() }
          if self.isDetailPanePinned {
            return CatbirdNavigationPath(self.pinnedDetailState.pinnedRoutes)
          }
          return CatbirdNavigationPath(self.currentRoutes)
        },
        set: { [weak self] newPath in
          guard let self else { return }
          if self.isDetailPanePinned {
            self.applyPinnedRoutes(newPath.routes, animated: true)
          } else {
            self.apply(routes: newPath.routes, animated: true)
            self.notifyRoutesChanged(newPath.routes)
          }
        }
      )
    }

    // MARK: - Pin / Unpin Lifecycle

    /// Pins the currently displayed detail stack side-by-side so primary feed taps push locally
    /// while detail links stay inside the pinned column.
    @discardableResult
    func pinCurrentDetail(animated: Bool = true) -> Bool {
      guard case .wideAdaptive = self.policy, self.isSplitActive else { return false }
      guard !self.isDetailPanePinned, !self.currentRoutes.isEmpty else { return false }

      let routesToPin = self.currentRoutes
      let authorHandle = self.extractDetailAuthorHandle()
      self.pinnedDetailState.pin(routes: routesToPin, authorHandle: authorHandle)
      self.rebindDetailControllersToDetailPath()

      self.currentRoutes = []
      self.primaryNavigationController.apply(routes: [], animated: false)
      self.notifyRoutesChanged([])

      self.reconcileSplitLayout(animated: animated)
      self.syncPinToolbarButtons()
      self.onPinStateChanged?()
      return true
    }

    /// Opens or replaces the pinned detail column with `route` without disturbing the primary stack.
    func openInPinnedPane(_ route: CatbirdRoute, authorHandle: String? = nil, animated: Bool = true) {
      guard case .wideAdaptive = self.policy else { return }
      self.pinnedDetailState.pin(route: route, authorHandle: authorHandle)
      self.dockedThreadState?.clearCollapsedPinnedFallbackIfNeeded()

      if self.isSplitActive {
        let detailNav = self.ensureDetailNavigationController()
        detailNav.apply(routes: [route], animated: animated && self.isDetailMounted)
        self.reconcileSplitLayout(animated: animated)
      } else {
        self.surfaceCollapsedPinnedFallbackIfPossible()
      }
      self.syncPinToolbarButtons()
      self.onPinStateChanged?()
    }

    /// Replaces the pinned column with whatever is currently on top of the primary navigation stack.
    func replacePinnedPaneWithPrimaryTop(animated: Bool = true) {
      guard case .wideAdaptive = self.policy,
        self.isSplitActive,
        self.isDetailPanePinned,
        let topRoute = self.currentRoutes.last
      else { return }
      let primaryAuthor = self.extractAuthorHandle(from: self.primaryNavigationController.topViewController)
      self.currentRoutes = []
      self.primaryNavigationController.apply(routes: [], animated: animated)
      self.notifyRoutesChanged([])
      self.openInPinnedPane(topRoute, authorHandle: primaryAuthor, animated: animated)
    }

    /// Unpins and closes the pinned detail column.
    func unpinDetail(animated: Bool = true) {
      guard self.isDetailPanePinned else { return }
      self.pinnedDetailState.unpin()
      self.dockedThreadState?.clearCollapsedPinnedFallbackIfNeeded()
      self.detailNavigationController?.apply(routes: [], animated: false)

      if self.isSplitActive && !self.currentRoutes.isEmpty {
        let detached = self.primaryNavigationController.detachPushedStack()
        self.currentRoutes = detached.routes
        let detailNav = self.ensureDetailNavigationController()
        if !detached.controllers.isEmpty {
          detailNav.installPushedStack(
            routes: detached.routes,
            controllers: detached.controllers,
            animated: false
          )
        } else {
          detailNav.apply(routes: self.currentRoutes, animated: false)
        }
      }

      self.reconcileSplitLayout(animated: animated)
      self.syncPinToolbarButtons()
      self.onPinStateChanged?()
    }

    /// Toggles pin/unpin on the detail column (invoked by toolbar button and `Cmd+Shift+P`).
    @discardableResult
    func togglePinDetailPane(animated: Bool = true) -> Bool {
      if self.isDetailPanePinned {
        self.unpinDetail(animated: animated)
        return false
      }
      return self.pinCurrentDetail(animated: animated)
    }

    func applyPinnedRoutes(_ routes: [CatbirdRoute], animated: Bool) {
      if routes.isEmpty {
        self.unpinDetail(animated: animated)
        return
      }
      self.pinnedDetailState.setPinnedRoutes(routes)
      if self.isSplitActive {
        let detailNav = self.ensureDetailNavigationController()
        detailNav.apply(routes: routes, animated: animated && self.isDetailMounted)
        self.reconcileSplitLayout(animated: animated)
      }
      self.syncPinToolbarButtons()
      self.onPinStateChanged?()
    }

    func rebindDetailControllersToDetailPath() {
      guard let detailNav = self.detailNavigationController else { return }
      let detailBinding = self.detailPathBinding
      for controller in detailNav.viewControllers.dropFirst() {
        let unwrapped =
          (controller as? AgeProtectedContainerViewController)?.unwrappedContentController ?? controller
        if let threadVC = unwrapped as? ThreadViewController {
          threadVC.updateNavigationPath(detailBinding)
        }
      }
    }

    func extractDetailAuthorHandle() -> String? {
      self.extractAuthorHandle(from: self.detailNavigationController?.topViewController)
    }

    func extractAuthorHandle(from controller: UIViewController?) -> String? {
      guard let controller else { return nil }
      let unwrapped =
        (controller as? AgeProtectedContainerViewController)?.unwrappedContentController ?? controller
      if let threadVC = unwrapped as? ThreadViewController {
        let handle = threadVC.currentAnchorAuthorHandle
        return handle.isEmpty ? nil : handle
      }
      return nil
    }

    // MARK: - < 800pt Collapse Fallback

    func surfaceCollapsedPinnedFallbackIfPossible() {
      guard self.isDetailPanePinned, let dockedThreadState = self.dockedThreadState else { return }
      guard !dockedThreadState.isDocked else { return }

      if let topDetail = self.detailNavigationController?.topViewController {
        let unwrapped =
          (topDetail as? AgeProtectedContainerViewController)?.unwrappedContentController ?? topDetail
        if let threadVC = unwrapped as? ThreadViewController {
          threadVC.dockAsCollapsedPinnedFallback(sourceTabIndex: 0)
          return
        }
      }

      guard
        let threadRoute = self.pinnedDetailState.pinnedRoutes.reversed().first(where: { route in
          switch route {
          case .destination(.post), .destination(.circlePost):
            return true
          default:
            return false
          }
        })
      else {
        return
      }

      switch threadRoute {
      case .destination(.post(let uri)):
        dockedThreadState.dock(
          postURI: uri,
          visibilityContext: .public,
          authorHandle: self.pinnedDetailState.pinnedAuthorHandle ?? "",
          sourceTabIndex: 0,
          threadManager: nil,
          scrollState: .empty,
          isFromCollapsedPinnedPane: true
        )
      case .destination(.circlePost(let uri, let circle)):
        dockedThreadState.dock(
          postURI: uri,
          visibilityContext: .circle(circle),
          authorHandle: self.pinnedDetailState.pinnedAuthorHandle ?? circle.name,
          sourceTabIndex: 0,
          threadManager: nil,
          scrollState: .empty,
          isFromCollapsedPinnedPane: true
        )
      default:
        break
      }
    }

    // MARK: - Pin / Unpin Toolbar Chrome (>= 800pt)

    func syncPinToolbarButtons() {
      guard case .wideAdaptive = self.policy else { return }

      if let detailNav = self.detailNavigationController {
        for controller in detailNav.viewControllers {
          self.removeManagedBarButton(withIdentifier: Self.pinButtonID, from: controller.navigationItem)
        }
        if self.isSplitActive,
          detailNav.viewControllers.count > 1,
          let topDetail = detailNav.topViewController
        {
          let pinItem = self.makePinDetailBarButtonItem(isPinned: self.isDetailPanePinned)
          var items = topDetail.navigationItem.rightBarButtonItems ?? []
          items.append(pinItem)
          topDetail.navigationItem.rightBarButtonItems = items
        }
      }

      for controller in self.primaryNavigationController.viewControllers {
        self.removeManagedBarButton(
          withIdentifier: Self.replacePinnedButtonID,
          from: controller.navigationItem
        )
      }
      if self.isSplitActive,
        self.isDetailPanePinned,
        self.primaryNavigationController.viewControllers.count > 1,
        let topPrimary = self.primaryNavigationController.topViewController
      {
        let replaceItem = self.makeReplacePinnedBarButtonItem()
        var items = topPrimary.navigationItem.rightBarButtonItems ?? []
        items.append(replaceItem)
        topPrimary.navigationItem.rightBarButtonItems = items
      }
    }

    private func removeManagedBarButton(withIdentifier identifier: String, from navigationItem: UINavigationItem) {
      guard let existing = navigationItem.rightBarButtonItems,
        existing.contains(where: { $0.accessibilityIdentifier == identifier })
      else { return }
      let filtered = existing.filter { $0.accessibilityIdentifier != identifier }
      navigationItem.rightBarButtonItems = filtered.isEmpty ? nil : filtered
    }

    private func makePinDetailBarButtonItem(isPinned: Bool) -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: isPinned ? "pin.fill" : "pin"),
        primaryAction: UIAction { [weak self] _ in
          PlatformHaptics.light()
          self?.togglePinDetailPane(animated: true)
        }
      )
      item.tintColor =
        isPinned
        ? UIColor(self.shellEnvironment.catbirdTheme.accentChrome)
        : UIColor(self.shellEnvironment.catbirdTheme.text(.secondary))
      item.accessibilityLabel =
        isPinned
        ? String(
          localized: "Unpin Detail Pane",
          comment: "Toolbar button accessibility label to unpin the side-by-side detail column."
        )
        : String(
          localized: "Pin Detail Pane",
          comment: "Toolbar button accessibility label to pin the detail column side-by-side."
        )
      item.accessibilityIdentifier = Self.pinButtonID
      return item
    }

    private func makeReplacePinnedBarButtonItem() -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: "arrow.right.to.line"),
        primaryAction: UIAction { [weak self] _ in
          PlatformHaptics.light()
          self?.replacePinnedPaneWithPrimaryTop(animated: true)
        }
      )
      item.tintColor = UIColor(self.shellEnvironment.catbirdTheme.text(.secondary))
      item.accessibilityLabel = String(
        localized: "Open in Pinned Pane",
        comment: "Toolbar button accessibility label to move the current primary post into the pinned detail pane."
      )
      item.accessibilityIdentifier = Self.replacePinnedButtonID
      return item
    }
  }
#endif
