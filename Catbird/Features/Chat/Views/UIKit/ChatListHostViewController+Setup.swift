#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Setup & Presentation

  extension ChatListHostViewController {
    static func defaultConversationControllerFactory(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment
    ) -> ConversationControllerFactory {
      { selectionID, isMLS, onDraftHandover in
        if let recipientDID = MLSDirectDraftRoute.recipientDID(fromSelectionID: selectionID) {
          let draftVC = DirectChatDraftViewController(
            recipientDID: recipientDID,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            onOpenConversation: { kind, conversationID in
              onDraftHandover(selectionID, kind, conversationID)
            }
          )
          let container = AgeProtectedContainerViewController(
            operation: .directMessaging,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            contentController: draftVC
          )
          container.hidesBottomBarWhenPushed = true
          return container
        }
        let route: CatbirdRoute = .destination(
          isMLS ? .mlsConversation(selectionID) : .conversation(selectionID)
        )
        let factory = CatbirdDestinationViewControllerFactory(
          appState: appState,
          appStateManager: appStateManager,
          sceneContext: sceneContext,
          shellEnvironment: shellEnvironment,
          onSettingsRoute: { settingsRoute in
            sceneContext.presentSettings(settingsRoute)
          }
        )
        return factory.makeViewController(
          for: route,
          pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
        )
      }
    }

    func setupListHost() {
      let shellView = ChatWorkspacesShellView(
        session: self.session,
        deviceApproval: self.deviceApproval,
        uiState: self.uiState,
        onSelectConversation: { [weak self] convoId in
          self?.selectConversation(convoId)
        },
        onNewMessage: { [weak self] in
          self?.presentNewConversation()
        },
        onPresentAccountSwitcher: { [weak self] in
          self?.sceneContext.presentAccountSwitcher()
        }
      )
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: shellView
      )
      self.listHostingController = host
      self.addChild(host)
      host.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      host.didMove(toParent: self)
    }

    func setupSearchController() {
      let search = UISearchController(searchResultsController: nil)
      search.obscuresBackgroundDuringPresentation = false
      search.searchResultsUpdater = self
      search.searchBar.delegate = self
      search.searchBar.placeholder = String(
        localized: "Search",
        comment: "Search placeholder in Messages tab."
      )
      self.searchController = search
    }

    func setupToolbarItems() {
      #if !targetEnvironment(macCatalyst)
        let requestsHost = self.makeToolbarHostingController(rootView: MessageRequestsButton())
        self.requestsToolbarHost = requestsHost
        self.requestsBarButtonItem = UIBarButtonItem(customView: requestsHost.view)

        let avatarHost = self.makeToolbarHostingController(
          rootView: SettingsAvatarToolbarButton { [weak self] in
            self?.sceneContext.presentSettings(.home)
          }
        )
        self.avatarToolbarHost = avatarHost
        self.avatarBarButtonItem = UIBarButtonItem(customView: avatarHost.view)

        self.workspacesBarButtonItem = UIBarButtonItem(
          title: String(localized: "Workspaces", comment: "Compact header button to create or join a workspace"),
          image: UIImage(systemName: "building.2"),
          target: self,
          action: #selector(self.handleToolbarWorkspacesTap)
        )
        self.workspacesBarButtonItem?.accessibilityIdentifier = "chat.header.workspaces"

        self.newMessageBarButtonItem = UIBarButtonItem(
          title: String(localized: "New Message", comment: "New message toolbar button title"),
          image: UIImage(systemName: "square.and.pencil"),
          target: self,
          action: #selector(self.handleToolbarNewMessageTap)
        )

        self.menuBarButtonItem = UIBarButtonItem(
          title: String(localized: "More", comment: "Chat options menu button"),
          image: UIImage(systemName: "ellipsis"),
          menu: self.makeChatOptionsMenu()
        )
      #endif
    }

    private func makeToolbarHostingController<Content: View>(
      rootView: Content
    ) -> UIHostingController<CatbirdLeafRootView<Content>> {
      let leaf = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: rootView
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      host.view.sizeToFit()
      return host
    }

    private func makeChatOptionsMenu() -> UIMenu {
      let markAllRead = UIAction(
        title: String(localized: "Mark All as Read", comment: "Chat toolbar action to mark all conversations read"),
        image: UIImage(systemName: "envelope.open")
      ) { [weak self] _ in
        guard let self else { return }
        Task { @MainActor in
          self.session.clearAllManualUnread(appState: self.appState)
          _ = await self.appState.chatManager.markAllConversationsAsRead()
          _ = await self.appState.markAllMLSConversationsAsRead()
        }
      }
      let workspacesAction = UIAction(
        title: String(localized: "Workspaces…", comment: "Chat toolbar action to create or join a workspace"),
        image: UIImage(systemName: "building.2")
      ) { [weak self] _ in
        self?.uiState.showingWorkspaceCreateJoinSheet = true
      }
      let chatSettings = UIAction(
        title: String(localized: "Chat Settings", comment: "Chat toolbar action to open chat settings"),
        image: UIImage(systemName: "gear")
      ) { [weak self] _ in
        self?.presentChatSettingsSheet()
      }
      return UIMenu(children: [
        markAllRead,
        UIMenu(options: .displayInline, children: [workspacesAction, chatSettings])
      ])
    }

    func updateRightBarButtonItems(on navigationItem: UINavigationItem) {
      #if !targetEnvironment(macCatalyst)
        var items: [UIBarButtonItem] = []
        if let avatarBarButtonItem = self.avatarBarButtonItem {
          items.append(avatarBarButtonItem)
        }
        if let menuBarButtonItem = self.menuBarButtonItem {
          items.append(menuBarButtonItem)
        }
        if !self.uiState.isSplitActive,
          !self.appState.workspaceStore.shouldShowRail,
          let workspacesBarButtonItem = self.workspacesBarButtonItem
        {
          items.append(workspacesBarButtonItem)
        }
        if self.uiState.isSplitActive, let newMessageBarButtonItem = self.newMessageBarButtonItem {
          items.append(newMessageBarButtonItem)
        }
        navigationItem.rightBarButtonItems = items
      #endif
    }

    func setupFAB() {
      #if !targetEnvironment(macCatalyst)
        let host = CatbirdFABHostView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ) { [weak self] in
          ChatFAB(
            newMessageAction: { [weak self] in
              self?.presentNewConversation()
            },
            matchedSourceID: "compose"
          )
          .nuxNudge(id: .groupChatsAnnouncement)
        }
        host.install(in: self, trailingInset: Space.xl, bottomInset: Space.xl)
        self.fabHostView = host
        self.updateFABVisibility()
      #endif
    }

    @objc func handleToolbarWorkspacesTap() {
      self.uiState.showingWorkspaceCreateJoinSheet = true
    }

    @objc func handleToolbarNewMessageTap() {
      self.presentNewConversation(zoomSource: nil)
    }

    func presentNewConversation(zoomSource: UIView? = nil) {
      let source = zoomSource ?? (self.uiState.isSplitActive ? nil : self.fabHostView?.zoomSourceView)
      if let onPresentNewConversation = self.onPresentNewConversation {
        onPresentNewConversation(nil, source)
        return
      }
      if let rootShell = self.resolvedRootShellController() {
        rootShell.modalCoordinator.presentNewConversation(
          preselectedRecipient: nil,
          zoomSource: source
        )
        return
      }

      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: PlatformAgeProtectedContent(operation: .directMessaging) {
          NewConversationView()
        }
      )
      let container = CatbirdModalContainerController(child: hosting)
      if let sheet = container.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      if #available(iOS 26.0, *), !CatbirdUIMotion.isReduceMotionEnabled, let source {
        container.preferredTransition = .zoom { [weak source] _ in
          guard let source, source.window != nil else { return nil }
          return source
        }
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentChatSettingsSheet() {
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: ChatSettingsView()
      )
      let container = CatbirdModalContainerController(child: hosting)
      if let sheet = container.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }
  }
#endif
