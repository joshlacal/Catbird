#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Observation & Hierarchy Helpers

  extension ChatListHostViewController {
    func startObserving() {
      self.startObservingNavigationAndChat()
      self.startObservingSessionAndEnvironment()
      self.startObservingWorkspaceStore()
      self.startObservingMLSNotifications()
    }

    func syncWorkspacesContextOnAppear() {
      let resolution = self.appState.workspaceSessionIdentityResolution()
      self.appState.workspaceStore.syncAccountContext(
        accountDID: self.appState.userDID,
        resolution: resolution
      )
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.updateFABVisibility()
      Task { @MainActor [weak self] in
        guard let self else { return }
        _ = await self.appState.workspaceStore.refreshIfPermitted(appState: self.appState)
      }
    }

    private func startObservingWorkspaceStore() {
      self.workspaceStoreObserver = UIKitStateObserver(
        observing: self.appState.workspaceStore,
        tracking: { store in
          _ = (store.shouldShowRail, store.selection, store.sessionResolution, store.workspaces.count)
          _ = store.allChannelConversationIDs.count
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.revealWorkspaceForSelectedChannel()
          self.configureShellNavigationItem(self.shellNavigationItem)
          self.updateFABVisibility()
        }
      )
    }

    private func startObservingNavigationAndChat() {
      self.navigationObserver = UIKitStateObserver(
        observing: self.sceneContext.navigationManager,
        tracking: { manager in
          _ = (
            manager.targetConversationId,
            manager.targetMLSConversationId,
            manager.chatRootRequestID,
            manager.reselectionCount(for: AppNavigationManager.chatTabIndex),
            manager.routes(in: AppNavigationManager.chatTabIndex)
          )
        },
        onChange: { [weak self] manager in
          self?.handleNavigationManagerChange(manager)
        }
      )

      self.chatManagerObserver = UIKitStateObserver(
        observing: self.appState.chatManager,
        tracking: { manager in
          _ = (manager.acceptedConversations, manager.errorState)
        },
        onChange: { [weak self] manager in
          guard let self else { return }
          if self.session.isTabVisible {
            self.session.syncAcceptedConversations(
              manager.acceptedConversations,
              appState: self.appState
            )
          }
          self.session.handleErrorStateChange(oldError: nil, newError: manager.errorState)
        }
      )
    }

    private func startObservingSessionAndEnvironment() {
      self.sessionObserver = UIKitStateObserver(
        observing: self.session,
        tracking: { session in
          _ = session.selectedConvoId
        },
        onChange: { [weak self] session in
          guard let self else { return }
          if session.selectedConvoId == nil && self.activeSelectionID != nil {
            self.returnToConversationList()
          }
          self.publishOpenConversation()
          self.updateFABVisibility()
        }
      )

      self.shellEnvironmentObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = (environment.catbirdTheme, environment.scenePhase)
        },
        onChange: { [weak self] environment in
          guard let self else { return }
          self.view.backgroundColor = UIColor(environment.catbirdTheme.surface(.canvas))
          let newPhase = environment.scenePhase
          if newPhase == .active, self.lastScenePhase != .active {
            self.session.handleSceneBecameActive(appState: self.appState)
          }
          self.lastScenePhase = newPhase
        }
      )
    }

    private func startObservingMLSNotifications() {
      self.mlsLeftToken = NotificationCenter.default.addObserver(
        forName: Notification.Name("MLSConversationLeft"),
        object: nil,
        queue: .main
      ) { [weak self] note in
        MainActor.assumeIsolated {
          guard let self else { return }
          let previous = self.session.selectedConvoId
          self.session.handleMLSConversationLeftNotification(note, appState: self.appState)
          if previous != nil, self.session.selectedConvoId == nil {
            self.returnToConversationList()
          }
        }
      }

      self.mlsDeletedToken = NotificationCenter.default.addObserver(
        forName: Notification.Name("MLSConversationDeleted"),
        object: nil,
        queue: .main
      ) { [weak self] note in
        MainActor.assumeIsolated {
          guard let self else { return }
          let previous = self.session.selectedConvoId
          self.session.handleMLSConversationDeletedNotification(note, appState: self.appState)
          if previous != nil, self.session.selectedConvoId == nil {
            self.returnToConversationList()
          }
        }
      }
    }

    private func handleNavigationManagerChange(_ manager: AppNavigationManager) {
      if self.session.isTabVisible,
        manager.reselectionCount(for: AppNavigationManager.chatTabIndex) != self.lastObservedReselectionCount
      {
        self.lastObservedReselectionCount = manager.reselectionCount(
          for: AppNavigationManager.chatTabIndex
        )
        manager.requestChatRoot()
      }
      self.consumeNavigationRequests()
      self.applyNavigationManagerRoutes(manager.routes(in: AppNavigationManager.chatTabIndex))
      self.publishOpenConversation()
      self.resolvePendingDraftHandoffIfReady()
      self.updateFABVisibility()
    }

    private func applyNavigationManagerRoutes(_ routes: [CatbirdRoute]) {
      guard let split = self.resolvedSplitController(), !self.isReconcilingSplitTransition else {
        return
      }
      if split.isSplitActive {
        split.apply(routes: routes, animated: true)
      } else if let selectionRoute = self.activeCompactSelectionRoute {
        split.apply(routes: [selectionRoute] + routes, animated: true)
      } else {
        split.apply(routes: routes, animated: true)
      }
    }

    var hasPushedDetailRoute: Bool {
      !self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex).isEmpty
    }

    func publishOpenConversation() {
      self.session.publishOpenConversation(
        appState: self.appState,
        hasPushedDestination: self.hasPushedDetailRoute
      )
    }

    func updateFABVisibility() {
      let isViewingDirectMessages = self.appState.workspaceStore.selection == .directMessages
      let allowsRuntime = self.appState.workspaceStore.sessionResolution.allowsMLSRuntime
      let shouldShow =
        !self.uiState.isSplitActive
        && isViewingDirectMessages
        && allowsRuntime
        && self.session.selectedConvoId == nil
        && !self.hasPushedDetailRoute
      self.fabHostView?.isHidden = !shouldShow
    }

    func resolvedSplitController() -> CatbirdAdaptiveSplitController? {
      if let splitController = self.splitController {
        return splitController
      }
      var current: UIViewController? = self.parent
      while let candidate = current {
        if let split = candidate as? CatbirdAdaptiveSplitController {
          self.splitController = split
          return split
        }
        current = candidate.parent
      }
      return nil
    }

    func resolvedRootShellController() -> CatbirdRootShellViewController? {
      var current: UIViewController? = self.parent
      while let candidate = current {
        if let rootShell = candidate as? CatbirdRootShellViewController {
          return rootShell
        }
        current = candidate.parent
      }
      return nil
    }

    func isMessagesTabStillVisibleInHierarchy() -> Bool {
      guard let split = self.resolvedSplitController(), split.viewIfLoaded?.window != nil else {
        return false
      }
      if let tabBar = self.tabBarController {
        return tabBar.selectedViewController === split
      }
      return true
    }
  }
#endif
