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
    typealias DraftHandoverCallback = @MainActor (String, ChatConversationKind, String) -> Void
    typealias ConversationControllerFactory =
      @MainActor (
        _ selectionID: String,
        _ isMLS: Bool,
        _ onDraftHandover: @escaping DraftHandoverCallback
      ) -> UIViewController

    let session: ChatTabSessionController
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let makeConversationController: ConversationControllerFactory
    let makeEmptyDetailController: @MainActor () -> UIViewController
    let onPresentNewConversation: (@MainActor (NewConversationRecipient?, UIView?) -> Void)?

    weak var splitController: CatbirdAdaptiveSplitController?

    let uiState = ChatListHostUIState()
    let deviceApproval = DeviceApprovalModel()
    let hostLogger = Logger(subsystem: "blue.catbird", category: "ChatListHostVC")

    var listHostingController: CatbirdHostingController<ChatWorkspacesShellView>?
    var fabHostView: CatbirdFABHostView?
    var searchController: UISearchController?
    var requestsToolbarHost: UIHostingController<CatbirdLeafRootView<MessageRequestsButton>>?
    var avatarToolbarHost: UIHostingController<CatbirdLeafRootView<SettingsAvatarToolbarButton>>?
    var requestsBarButtonItem: UIBarButtonItem?
    var workspacesBarButtonItem: UIBarButtonItem?
    var newMessageBarButtonItem: UIBarButtonItem?
    var menuBarButtonItem: UIBarButtonItem?
    var avatarBarButtonItem: UIBarButtonItem?

    var activeSelectionID: String?
    var activeSelectionController: UIViewController?
    var activeCompactSelectionRoute: CatbirdRoute?
    var pendingDraftHandoff: (selection: String, conversation: String)?
    var lastObservedSplitActive: Bool?
    var isReconcilingSplitTransition = false
    var lastScenePhase: ScenePhase
    var lastObservedReselectionCount = 0

    var navigationObserver: UIKitStateObserver<AppNavigationManager>?
    var chatManagerObserver: UIKitStateObserver<ChatManager>?
    var sessionObserver: UIKitStateObserver<ChatTabSessionController>?
    var shellEnvironmentObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var workspaceStoreObserver: UIKitStateObserver<WorkspaceStore>?
    var pendingWorkspaceRevealConvoID: String?
    var mlsLeftToken: NSObjectProtocol?
    var mlsDeletedToken: NSObjectProtocol?
    private var traitRegistration: (any UITraitChangeRegistration)?

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      session: ChatTabSessionController? = nil,
      makeConversationController: ConversationControllerFactory? = nil,
      makeEmptyDetailController: (@MainActor () -> UIViewController)? = nil,
      onPresentNewConversation: (@MainActor (NewConversationRecipient?, UIView?) -> Void)? = nil
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      let resolvedSession = session ?? ChatTabSessionController(sceneID: sceneContext.sceneID)
      resolvedSession.bindScene(id: sceneContext.sceneID)
      self.session = resolvedSession
      self.lastScenePhase = shellEnvironment.scenePhase
      self.onPresentNewConversation = onPresentNewConversation
      self.makeConversationController =
        makeConversationController
        ?? Self.defaultConversationControllerFactory(
          appState: appState,
          appStateManager: appStateManager,
          sceneContext: sceneContext,
          shellEnvironment: shellEnvironment
        )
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
      self.workspaceStoreObserver?.stopObserving()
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
          self?.uiState.inboxPrompt = .status(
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
      self.syncWorkspacesContextOnAppear()
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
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
      let isViewingWorkspace = self.appState.workspaceStore.selection != .directMessages
      navigationItem.title = String(
        localized: "Messages",
        comment: "Navigation bar title for Messages tab."
      )
      navigationItem.largeTitleDisplayMode = isViewingWorkspace ? .never : .always
      navigationItem.searchController =
        self.appState.workspaceStore.selection == .directMessages ? self.searchController : nil
      navigationItem.hidesSearchBarWhenScrolling = true
      #if !targetEnvironment(macCatalyst)
        navigationItem.leftBarButtonItem = self.requestsBarButtonItem
        self.updateRightBarButtonItems(on: navigationItem)
      #endif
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
  final class ChatListHostUIState {
    var isSplitActive = false
    var inboxPrompt: ChatInboxPrompt?
    var showingWorkspaceCreateJoinSheet = false
    var settingsWorkspace: WorkspaceSettingsTarget?
  }
#endif
