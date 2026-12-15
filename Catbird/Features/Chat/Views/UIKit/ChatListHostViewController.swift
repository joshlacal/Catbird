#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import OSLog
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - EmptyConversationViewController

  /// Detail placeholder mounted in `CatbirdAdaptiveSplitController(.regularSplit)` when
  /// no conversation is selected on regular-width layouts.
  @MainActor
  final class EmptyConversationViewController: UIViewController {
    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private var hostingController: CatbirdHostingController<EmptyConversationView>?

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))

      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: EmptyConversationView()
      )
      self.hostingController = host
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
  }

  // MARK: - ChatListHostViewController

  /// Direct UIKit primary controller for the Messages tab.
  ///
  /// Hosts the SwiftUI `ChatConversationListView` (rows, search results, banners, swipe/context menus),
  /// configures native `shellNavigationItem` (`UISearchController`, requests, menu, avatar), mounts
  /// `CatbirdFABHostView` wrapping `ChatFAB` on compact (`!isSplitActive`), and coordinates selection
  /// and deep-link routing with `CatbirdAdaptiveSplitController(.regularSplit)`.
  @MainActor
  final class ChatListHostViewController: UIViewController, CatbirdShellChildController,
    UISearchResultsUpdating, UISearchBarDelegate
  {
    let session: ChatTabSessionController
    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let makeConversationController:
      @MainActor (
        _ selectionID: String,
        _ isMLS: Bool,
        _ onDraftHandover: @escaping @MainActor (String, ChatConversationKind, String) -> Void
      ) -> UIViewController
    private let makeEmptyDetailController: @MainActor () -> UIViewController
    private let onPresentNewConversation: (@MainActor (NewConversationRecipient?, UIView?) -> Void)?

    weak var splitController: CatbirdAdaptiveSplitController?

    private let uiState = ChatListHostUIState()
    private let deviceApproval = DeviceApprovalModel()
    private let hostLogger = Logger(subsystem: "blue.catbird", category: "ChatListHostVC")

    private var listHostingController: CatbirdHostingController<ChatConversationListView>?
    private var fabHostView: CatbirdFABHostView?
    private var searchController: UISearchController?
    private var requestsToolbarHost: UIHostingController<CatbirdLeafRootView<MessageRequestsButton>>?
    private var avatarToolbarHost: UIHostingController<CatbirdLeafRootView<SettingsAvatarToolbarButton>>?
    private var requestsBarButtonItem: UIBarButtonItem?
    private var newMessageBarButtonItem: UIBarButtonItem?
    private var menuBarButtonItem: UIBarButtonItem?
    private var avatarBarButtonItem: UIBarButtonItem?

    private var activeSelectionID: String?
    private var activeSelectionController: UIViewController?
    private var activeCompactSelectionRoute: CatbirdRoute?
    private var pendingDraftHandoff: (selection: String, conversation: String)?
    private var lastObservedSplitActive: Bool?
    private var isReconcilingSplitTransition = false
    private var lastScenePhase: ScenePhase

    private var navigationObserver: UIKitStateObserver<AppNavigationManager>?
    private var chatManagerObserver: UIKitStateObserver<ChatManager>?
    private var sessionObserver: UIKitStateObserver<ChatTabSessionController>?
    private var shellEnvironmentObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var mlsLeftToken: NSObjectProtocol?
    private var mlsDeletedToken: NSObjectProtocol?
    private var traitRegistration: (any UITraitChangeRegistration)?

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      session: ChatTabSessionController? = nil,
      makeConversationController: (
        @MainActor (
          _ selectionID: String,
          _ isMLS: Bool,
          _ onDraftHandover: @escaping @MainActor (String, ChatConversationKind, String) -> Void
        ) -> UIViewController
      )? = nil,
      makeEmptyDetailController: (@MainActor () -> UIViewController)? = nil,
      onPresentNewConversation: (@MainActor (NewConversationRecipient?, UIView?) -> Void)? = nil
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.session = session ?? ChatTabSessionController()
      self.lastScenePhase = shellEnvironment.scenePhase
      self.onPresentNewConversation = onPresentNewConversation

      self.makeConversationController =
        makeConversationController
        ?? { selectionID, isMLS, onDraftHandover in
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

      self.makeEmptyDetailController =
        makeEmptyDetailController
        ?? {
          EmptyConversationViewController(
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment
          )
        }

      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.navigationObserver?.stopObserving()
      self.chatManagerObserver?.stopObserving()
      self.sessionObserver?.stopObserving()
      self.shellEnvironmentObserver?.stopObserving()
      if let mlsLeftToken = self.mlsLeftToken {
        NotificationCenter.default.removeObserver(mlsLeftToken)
      }
      if let mlsDeletedToken = self.mlsDeletedToken {
        NotificationCenter.default.removeObserver(mlsDeletedToken)
      }
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))

      self.setupListHost()
      self.setupSearchController()
      self.setupToolbarItems()
      self.setupFAB()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.startObserving()

      self.traitRegistration = self.registerForTraitChanges(
        [UITraitHorizontalSizeClass.self]
      ) { (controller: Self, _) in
        controller.resolvedSplitController()?.reconcileSplitLayout(animated: false)
        controller.syncSplitLayoutTransitionIfNeeded()
      }
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      self.syncSplitLayoutTransitionIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      self.syncSplitLayoutTransitionIfNeeded()
      self.clearCompactSelectionIfReturnedToRoot()

      self.session.handleOnAppear(
        appState: self.appState,
        hasPushedDestination: self.hasPushedDetailRoute,
        onMLSInitError: { [weak self] errorMessage in
          self?.uiState.mlsConversationPrompt = .status(
            title: String(
              localized: "Encrypted Chat",
              comment: "Alert title when encrypted chat setup fails"
            ),
            message: errorMessage
          )
        }
      )
      self.consumeNavigationRequests()
      self.publishOpenConversation()
      self.updateFABVisibility()
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      // On compact iPhone, pushing a conversation onto `primaryNavigationController`
      // triggers `viewDidDisappear` on the list while the Messages tab itself stays
      // on screen. Only pause polling & clear active conversation when leaving the tab.
      if !self.isMessagesTabStillVisibleInHierarchy() {
        self.session.handleOnDisappear(appState: self.appState)
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.syncSplitLayoutTransitionIfNeeded()
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
      self.listHostingController?.contentScrollView(for: edge) ?? super.contentScrollView(for: edge)
    }

    // MARK: - CatbirdShellChildController

    var fabZoomSourceView: UIView? {
      self.fabHostView?.zoomSourceView
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = String(
        localized: "Messages",
        comment: "Navigation bar title for Messages tab."
      )
      navigationItem.largeTitleDisplayMode = .always
      navigationItem.searchController = self.searchController
      navigationItem.hidesSearchBarWhenScrolling = true
      #if !targetEnvironment(macCatalyst)
        navigationItem.leftBarButtonItem = self.requestsBarButtonItem
        self.updateRightBarButtonItems(on: navigationItem)
      #endif
    }

    // MARK: - Public Selection & Split Integration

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
      self.session.selectedConvoId = convoId

      let isMLS = self.session.isMLSConversation(convoId)
      let detailController = self.makeConversationController(convoId, isMLS) {
        [weak self] sourceSelectionID, _, createdConversationID in
        self?.handleDraftHandover(
          fromSelectionID: sourceSelectionID,
          toConversationID: createdConversationID
        )
      }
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

    // MARK: - Setup

    private func setupListHost() {
      let state = self.uiState
      let listView = ChatConversationListView(
        session: self.session,
        deviceApproval: self.deviceApproval,
        mlsConversationPrompt: Binding(
          get: { state.mlsConversationPrompt },
          set: { state.mlsConversationPrompt = $0 }
        ),
        isSplitActive: state.isSplitActive,
        onSelectConversation: { [weak self] convoId in
          self?.selectConversation(convoId)
        },
        onNewMessage: { [weak self] in
          self?.presentNewConversation()
        }
      )
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: listView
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

    private func setupSearchController() {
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

    private func setupToolbarItems() {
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
          _ = await self.appState.chatManager.markAllConversationsAsRead()
          _ = await self.appState.markAllMLSConversationsAsRead()
        }
      }
      let chatSettings = UIAction(
        title: String(localized: "Chat Settings", comment: "Chat toolbar action to open chat settings"),
        image: UIImage(systemName: "gear")
      ) { [weak self] _ in
        self?.presentChatSettingsSheet()
      }
      return UIMenu(children: [
        markAllRead,
        UIMenu(options: .displayInline, children: [chatSettings])
      ])
    }

    private func updateRightBarButtonItems(on navigationItem: UINavigationItem) {
      #if !targetEnvironment(macCatalyst)
        var items: [UIBarButtonItem] = []
        if let avatarBarButtonItem = self.avatarBarButtonItem {
          items.append(avatarBarButtonItem)
        }
        if let menuBarButtonItem = self.menuBarButtonItem {
          items.append(menuBarButtonItem)
        }
        if self.uiState.isSplitActive, let newMessageBarButtonItem = self.newMessageBarButtonItem {
          items.append(newMessageBarButtonItem)
        }
        navigationItem.rightBarButtonItems = items
      #endif
    }

    private func setupFAB() {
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

    @objc private func handleToolbarNewMessageTap() {
      self.presentNewConversation(zoomSource: nil)
    }

    private func presentNewConversation(zoomSource: UIView? = nil) {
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

    // MARK: - Observation

    private func startObserving() {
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

      self.mlsLeftToken = NotificationCenter.default.addObserver(
        forName: Notification.Name("MLSConversationLeft"),
        object: nil,
        queue: .main
      ) { [weak self] note in
        MainActor.assumeIsolated {
          guard let self else { return }
          let previous = self.session.selectedConvoId
          self.session.handleMLSConversationLeftNotification(note)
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

    private var lastObservedReselectionCount = 0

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

    // MARK: - Split ↔ Compact Coordination

    private func syncSplitLayoutTransitionIfNeeded() {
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
        if let convoID = self.session.selectedConvoId,
          let detailNav = split.detailNavigationController,
          detailNav.viewControllers.count >= 2
        {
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
      } else if let convoID = self.session.selectedConvoId,
        let convoVC = self.activeSelectionController
      {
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
      self.updateFABVisibility()
    }

    private func handleDraftHandover(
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

    private func resolvePendingDraftHandoffIfReady() {
      guard self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex).isEmpty,
        let handoff = self.pendingDraftHandoff
      else { return }
      self.pendingDraftHandoff = nil
      if self.session.selectedConvoId == handoff.selection {
        self.selectConversation(handoff.conversation, animated: true)
      }
    }

    private func clearCompactSelectionIfReturnedToRoot() {
      guard let split = self.resolvedSplitController(),
        !split.isSplitActive,
        split.primaryNavigationController.viewControllers.count <= 1,
        self.session.selectedConvoId != nil
      else { return }
      self.clearSelectionStateOnly()
      self.sceneContext.navigationManager.clearPath(for: AppNavigationManager.chatTabIndex)
    }

    private func clearSelectionStateOnly() {
      self.session.selectedConvoId = nil
      self.activeSelectionID = nil
      self.activeSelectionController = nil
      self.activeCompactSelectionRoute = nil
    }

    private func compactRoute(for convoId: String, isMLS: Bool) -> CatbirdRoute {
      .destination(isMLS ? .mlsConversation(convoId) : .conversation(convoId))
    }

    private var hasPushedDetailRoute: Bool {
      !self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex).isEmpty
    }

    private func publishOpenConversation() {
      self.session.publishOpenConversation(
        appState: self.appState,
        hasPushedDestination: self.hasPushedDetailRoute
      )
    }

    private func updateFABVisibility() {
      let shouldShow =
        !self.uiState.isSplitActive
        && self.session.selectedConvoId == nil
        && !self.hasPushedDetailRoute
      self.fabHostView?.isHidden = !shouldShow
    }

    private func resolvedSplitController() -> CatbirdAdaptiveSplitController? {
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

    private func resolvedRootShellController() -> CatbirdRootShellViewController? {
      var current: UIViewController? = self.parent
      while let candidate = current {
        if let rootShell = candidate as? CatbirdRootShellViewController {
          return rootShell
        }
        current = candidate.parent
      }
      return nil
    }

    private func isMessagesTabStillVisibleInHierarchy() -> Bool {
      guard let split = self.resolvedSplitController(), split.viewIfLoaded?.window != nil else {
        return false
      }
      if let tabBar = self.tabBarController {
        return tabBar.selectedViewController === split
      }
      return true
    }

    // MARK: - UISearchResultsUpdating & UISearchBarDelegate

    func updateSearchResults(for searchController: UISearchController) {
      let query = searchController.searchBar.text ?? ""
      if self.session.searchText != query {
        self.session.searchText = query
        self.appState.chatManager.searchLocal(
          searchTerm: query,
          currentUserDID: self.appState.userDID
        )
      }
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
      if !self.session.searchText.isEmpty {
        self.session.searchText = ""
        self.appState.chatManager.searchLocal(
          searchTerm: "",
          currentUserDID: self.appState.userDID
        )
      }
    }
  }

  // MARK: - Observable List State

  @MainActor
  @Observable
  private final class ChatListHostUIState {
    var isSplitActive = false
    var mlsConversationPrompt: MLSConversationPrompt?
  }
#endif
