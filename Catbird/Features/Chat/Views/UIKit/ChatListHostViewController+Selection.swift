#if os(iOS)
  import UIKit

  // MARK: - Selection & Split Coordination

  extension ChatListHostViewController {
    /// Returns a pre-built detail controller when `CatbirdNavigationController` pushes a
    /// compact selection route, ensuring `ChatListHostViewController` retains identity (`===`).
    func controllerForCompactRoute(_ route: CatbirdRoute) -> UIViewController? {
      if let activeRoute = self.activeCompactSelectionRoute,
        activeRoute == route,
        let activeController = self.activeSelectionController
      {
        return activeController
      }
      return nil
    }

    /// Reconciles route mutations reported by `CatbirdAdaptiveSplitController`'s active navigation stack.
    func handleSplitRoutesChanged(_ updated: [CatbirdRoute]) {
      guard !self.isReconcilingSplitTransition else { return }
      let split = self.resolvedSplitController()

      if split?.isSplitActive == true {
        self.sceneContext.navigationManager.setRoutes(
          updated,
          for: AppNavigationManager.chatTabIndex
        )
      } else if self.activeCompactSelectionRoute != nil {
        if updated.isEmpty {
          self.clearSelectionStateOnly()
          self.sceneContext.navigationManager.setRoutes([], for: AppNavigationManager.chatTabIndex)
        } else {
          let nested = Array(updated.dropFirst())
          self.sceneContext.navigationManager.setRoutes(
            nested,
            for: AppNavigationManager.chatTabIndex
          )
        }
      } else {
        self.sceneContext.navigationManager.setRoutes(
          updated,
          for: AppNavigationManager.chatTabIndex
        )
      }

      self.publishOpenConversation()
      self.resolvePendingDraftHandoffIfReady()
      self.updateFABVisibility()
    }

    func selectConversation(_ convoId: String, animated: Bool = true) {
      self.pendingDraftHandoff = nil
      self.sceneContext.navigationManager.clearPath(for: AppNavigationManager.chatTabIndex)
      self.session.clearManualUnread(conversationID: convoId, appState: self.appState)
      self.session.selectedConvoId = convoId
      self.pendingWorkspaceRevealConvoID = convoId
      self.revealWorkspaceForSelectedChannel()

      let isMLS = self.session.isMLSConversation(convoId)
      let onDraftHandover: DraftHandoverCallback = { [weak self] sourceSelectionID, _, createdConversationID in
        self?.handleDraftHandover(
          fromSelectionID: sourceSelectionID,
          toConversationID: createdConversationID
        )
      }
      let detailController = self.makeConversationController(convoId, isMLS, onDraftHandover)
      detailController.hidesBottomBarWhenPushed = true

      self.activeSelectionID = convoId
      self.activeSelectionController = detailController

      if let split = self.resolvedSplitController() {
        if split.isSplitActive {
          self.activeCompactSelectionRoute = nil
          split.setDetailRootViewController(detailController)
        } else {
          let route = self.compactRoute(for: convoId, isMLS: isMLS)
          self.activeCompactSelectionRoute = route
          split.apply(routes: [route], animated: animated)
        }
      }

      self.publishOpenConversation()
      self.updateFABVisibility()
    }

    func returnToConversationList(animated: Bool = true) {
      self.pendingDraftHandoff = nil
      self.clearSelectionStateOnly()
      self.sceneContext.navigationManager.targetConversationId = nil
      self.sceneContext.navigationManager.targetMLSConversationId = nil
      self.sceneContext.navigationManager.clearPath(for: AppNavigationManager.chatTabIndex)

      if let split = self.resolvedSplitController() {
        if split.isSplitActive {
          split.setDetailRootViewController(self.makeEmptyDetailController())
        } else {
          split.apply(routes: [], animated: animated && split.viewIfLoaded?.window != nil)
        }
      }

      self.publishOpenConversation()
      self.updateFABVisibility()
    }

    func consumeNavigationRequests() {
      let navigation = self.sceneContext.navigationManager
      if navigation.consumeChatRootRequest() {
        self.returnToConversationList()
      }
      if let convoId = navigation.consumeTargetConversation() {
        self.selectConversation(convoId)
      }
      if let convoId = navigation.consumeTargetMLSConversation() {
        self.selectConversation(convoId)
      }
    }

    func syncSplitLayoutTransitionIfNeeded() {
      guard let split = self.resolvedSplitController() else { return }
      let isSplit = split.isSplitActive
      if self.uiState.isSplitActive != isSplit {
        self.uiState.isSplitActive = isSplit
        self.updateRightBarButtonItems(on: self.shellNavigationItem)
        self.updateFABVisibility()
      }

      defer { self.lastObservedSplitActive = isSplit }
      guard let previousSplit = self.lastObservedSplitActive, previousSplit != isSplit else {
        return
      }

      self.isReconcilingSplitTransition = true
      defer { self.isReconcilingSplitTransition = false }

      if isSplit {
        self.reconcileTransitionToSplit(split)
      } else {
        self.reconcileTransitionToCompact(split)
      }
      self.updateFABVisibility()
    }

    private func reconcileTransitionToSplit(_ split: CatbirdAdaptiveSplitController) {
      guard let convoID = self.session.selectedConvoId,
        let detailNav = split.detailNavigationController,
        detailNav.viewControllers.count >= 2
      else { return }
      let convoVC = detailNav.viewControllers[1]
      let nestedControllers = Array(detailNav.viewControllers.dropFirst(2))
      let nestedRoutes = Array(detailNav.renderedRoutes.dropFirst(1))
      self.activeSelectionID = convoID
      self.activeSelectionController = convoVC
      self.activeCompactSelectionRoute = nil
      split.setDetailRootViewController(convoVC)
      if !nestedRoutes.isEmpty {
        detailNav.installPushedStack(
          routes: nestedRoutes,
          controllers: nestedControllers,
          animated: false
        )
        split.currentRoutes = nestedRoutes
      }
    }

    private func reconcileTransitionToCompact(_ split: CatbirdAdaptiveSplitController) {
      guard let convoID = self.session.selectedConvoId,
        let convoVC = self.activeSelectionController
      else { return }
      let isMLS = self.session.isMLSConversation(convoID)
      let route = self.compactRoute(for: convoID, isMLS: isMLS)
      self.activeCompactSelectionRoute = route
      convoVC.hidesBottomBarWhenPushed = true
      let nestedRoutes = self.sceneContext.navigationManager.routes(
        in: AppNavigationManager.chatTabIndex
      )
      let nestedControllers = Array(split.primaryNavigationController.viewControllers.dropFirst())
      if nestedControllers.count == nestedRoutes.count {
        split.primaryNavigationController.installPushedStack(
          routes: [route] + nestedRoutes,
          controllers: [convoVC] + nestedControllers,
          animated: false
        )
        split.currentRoutes = [route] + nestedRoutes
      } else {
        split.apply(routes: [route] + nestedRoutes, animated: false)
      }
    }

    func handleDraftHandover(
      fromSelectionID selectionID: String,
      toConversationID createdConversationID: String
    ) {
      guard self.session.selectedConvoId == selectionID else { return }
      if self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex).isEmpty {
        self.selectConversation(createdConversationID, animated: true)
      } else {
        self.pendingDraftHandoff = (selectionID, createdConversationID)
      }
    }

    func resolvePendingDraftHandoffIfReady() {
      guard self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex).isEmpty,
        let handoff = self.pendingDraftHandoff
      else { return }
      self.pendingDraftHandoff = nil
      if self.session.selectedConvoId == handoff.selection {
        self.selectConversation(handoff.conversation, animated: true)
      }
    }

    func clearCompactSelectionIfReturnedToRoot() {
      guard let split = self.resolvedSplitController(),
        !split.isSplitActive,
        split.primaryNavigationController.viewControllers.count <= 1,
        self.session.selectedConvoId != nil
      else { return }
      self.clearSelectionStateOnly()
      self.sceneContext.navigationManager.clearPath(for: AppNavigationManager.chatTabIndex)
    }

    /// Points the rail and sidebar at the workspace that owns the opened channel, so Back
    /// returns to its channel list. A channel opened before workspaces loaded is retried then.
    func revealWorkspaceForSelectedChannel() {
      guard let convoID = self.pendingWorkspaceRevealConvoID,
        convoID == self.session.selectedConvoId,
        self.appState.workspaceStore.selectWorkspace(owningConversation: convoID)
      else { return }
      self.pendingWorkspaceRevealConvoID = nil
    }

    func clearSelectionStateOnly() {
      self.pendingWorkspaceRevealConvoID = nil
      self.session.selectedConvoId = nil
      self.activeSelectionID = nil
      self.activeSelectionController = nil
      self.activeCompactSelectionRoute = nil
    }

    func compactRoute(for convoId: String, isMLS: Bool) -> CatbirdRoute {
      .destination(isMLS ? .mlsConversation(convoId) : .conversation(convoId))
    }
  }
#endif
