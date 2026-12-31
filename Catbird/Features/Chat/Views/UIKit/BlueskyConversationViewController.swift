#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  /// Direct UIKit controller for a Bluesky DM conversation.
  ///
  /// Embeds `ChatCollectionViewController<BlueskyConversationDataSource>` directly full-bleed
  /// (zero `UIHostingController` / `ChatCollectionViewBridge` intermediary), sets
  /// `hidesBottomBarWhenPushed = true`, registers `setShellContentScrollView(collectionView, for: .all)`,
  /// and owns native `shellNavigationItem` header/menu chrome, pending share/Siri drafts, and modal sheets.
  @MainActor
  final class BlueskyConversationViewController: UIViewController, CatbirdShellChildController {
    let convoId: String
    let isChatTabSelection: Bool

    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let controller: BlueskyConversationDetailController

    var collectionViewController: ChatCollectionViewController<BlueskyConversationDataSource>?
    var headerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    var stateOverlayHostController: CatbirdHostingController<BlueskyTranscriptStateOverlayView>?
    var actionStatusHostController: UIHostingController<CatbirdLeafRootView<ChatActionStatusBannerHostView>>?
    var footerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    var searchBarHostController: UIHostingController<CatbirdLeafRootView<ChatInlineSearchBar>>?
    var searchBottomBarHostController: UIHostingController<CatbirdLeafRootView<ChatSearchBottomBar>>?
    private let overhangTapView = UIView()

    let overlayState = BlueskyOverlayUIState()
    let actionStatusState = ChatActionStatusUIState()
    let searchState = ChatInConversationSearchState()
    var lastObservedActionStatusID: UUID?
    var actionStatusDismissTask: Task<Void, Never>?
    var searchTask: Task<Void, Never>?
    var draftAccountDID: String?
    var draftSceneID: UUID?
    private var loadTask: Task<Void, Never>?
    private var lastLoadedAccountDID: String?

    var controllerObserver: UIKitStateObserver<BlueskyConversationDetailController>?
    var chatManagerObserver: UIKitStateObserver<ChatManager>?
    var dataSourceObserver: UIKitStateObserver<BlueskyConversationDataSource>?
    var draftBoxObserver: UIKitStateObserver<MessageDraft<BlueskyConversationDraft>>?
    var shareStoreObserver: UIKitStateObserver<PendingChatShareStore>?
    var jumpStoreObserver: UIKitStateObserver<ChatMessageJumpTargetStore>?
    var sceneInvalidationObserver: UIKitStateObserver<SceneNavigationContext>?
    var shellEnvironmentObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var draftHandoffToken: NSObjectProtocol?

    init(
      convoId: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      isChatTabSelection: Bool = false
    ) {
      self.convoId = convoId
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.isChatTabSelection = isChatTabSelection
      self.controller = BlueskyConversationDetailController(convoId: convoId)
      super.init(nibName: nil, bundle: nil)
      self.hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.loadTask?.cancel()
      self.actionStatusDismissTask?.cancel()
      self.searchTask?.cancel()
      self.stopObservers()
      if let draftHandoffToken = self.draftHandoffToken {
        NotificationCenter.default.removeObserver(draftHandoffToken)
      }
      self.collectionViewController?.dismantle()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground(self.shellEnvironment.catbirdTheme)
      self.ensureUnifiedDataSource()
      self.setupCollectionViewControllerIfNeeded()
      self.setupActionStatusBannerHostIfNeeded()
      self.setupOverhangTapTarget()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.startObserving()
      self.refreshAllUIState()
      self.startInitialLoadIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      self.ensureUnifiedDataSource()
      self.consumePendingShareIfNeeded()
      self.consumePendingDraftIfNeeded()
      self.controller.handleOnAppear(
        appState: self.appState,
        isChatTabSelection: self.isChatTabSelection
      )
      self.refreshAllUIState()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      if let collectionView = self.collectionViewController?.collectionView {
        self.setShellContentScrollView(collectionView, for: .all)
      }
      self.consumePendingMessageJumpIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      if self.isMovingFromParent || self.isBeingDismissed {
        self.cancelActionStatusDismissTimer()
        self.controller.handleOnDisappear(appState: self.appState)
      }
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if !self.isMovingFromParent && !self.isBeingDismissed {
        self.cancelActionStatusDismissTimer()
        self.controller.handleOnDisappear(appState: self.appState)
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.updateFooterBottomInset()
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
      self.collectionViewController?.collectionView ?? super.contentScrollView(for: edge)
    }

    // MARK: - CatbirdShellChildController

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.conversationTitle
      navigationItem.largeTitleDisplayMode = .never
      self.updateHeaderView(on: navigationItem)
      self.updateTrailingMenu(on: navigationItem)
    }

    // MARK: - Setup

    private var chatNavigationPathBinding: Binding<CatbirdNavigationPath> {
      self.sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    }

    var isCurrentScene: Bool {
      !self.sceneContext.isInvalidated && self.sceneContext.accountDID == self.appState.userDID
    }

    func ensureUnifiedDataSource() {
      guard self.isCurrentScene else { return }
      if self.controller.dataSource == nil
        || self.draftAccountDID != self.sceneContext.accountDID
        || self.draftSceneID != self.sceneContext.sceneID
      {
        self.draftAccountDID = self.sceneContext.accountDID
        self.draftSceneID = self.sceneContext.sceneID
      }
      self.controller.ensureDataSource(appState: self.appState)
    }

    func setupCollectionViewControllerIfNeeded() {
      guard self.collectionViewController == nil, let dataSource = self.controller.dataSource else {
        return
      }
      let chatVC = ChatCollectionViewController(
        dataSource: dataSource,
        navigationPath: self.chatNavigationPathBinding,
        appState: self.appState,
        sceneContext: self.sceneContext
      )
      chatVC.onMessageLongPress = { _ in
        PlatformHaptics.soft()
      }
      chatVC.onRequestEmojiPicker = { [weak self] messageID in
        self?.presentEmojiPicker(for: messageID)
      }
      chatVC.onRetryMessage = dataSource.retryMessageHandler
      chatVC.onReply = { [weak dataSource] message in
        guard !message.isSystemMessage, message.canReply else { return }
        dataSource?.draft.value.replyTarget = message
      }
      chatVC.onDeleteMessage = { [weak self] message in
        self?.presentDeleteAlert(messageID: message.id)
      }
      chatVC.onReportMessage = { [weak self] message in
        self?.presentReportSheet(messageID: message.id)
      }
      chatVC.updateTranscriptTopInset(ChatConversationHeaderMetrics.overhang)
      chatVC.updatePrefetchSceneActivity(isActive: self.shellEnvironment.scenePhase == .active)

      self.collectionViewController = chatVC
      self.addChild(chatVC)
      chatVC.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(chatVC.view)
      NSLayoutConstraint.activate([
        chatVC.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        chatVC.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        chatVC.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        chatVC.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      chatVC.didMove(toParent: self)
      self.setShellContentScrollView(chatVC.collectionView, for: .all)
      self.setupStateOverlayHost(in: chatVC)
      self.setupActionStatusBannerHostIfNeeded()
      if self.overhangTapView.superview === self.view {
        self.view.bringSubviewToFront(self.overhangTapView)
      }
      self.observeDataSource(dataSource)
    }

    private func setupStateOverlayHost(
      in chatVC: ChatCollectionViewController<BlueskyConversationDataSource>
    ) {
      let overlayView = BlueskyTranscriptStateOverlayView(
        state: self.overlayState,
        onRetry: { [weak self] in
          guard let self else { return }
          Task { @MainActor in
            await self.controller.reloadMessages(appState: self.appState)
          }
        }
      )
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        usesTransparentBackground: true,
        rootView: overlayView
      )
      self.stateOverlayHostController = host
      host.view.isUserInteractionEnabled = false
      chatVC.embedPlaceholder(host)
    }

    private func setupOverhangTapTarget() {
      self.overhangTapView.translatesAutoresizingMaskIntoConstraints = false
      self.overhangTapView.backgroundColor = .clear
      self.overhangTapView.isAccessibilityElement = false
      let tap = UITapGestureRecognizer(target: self, action: #selector(self.handleHeaderTap))
      self.overhangTapView.addGestureRecognizer(tap)
      self.view.addSubview(self.overhangTapView)
      NSLayoutConstraint.activate([
        self.overhangTapView.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        self.overhangTapView.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
        self.overhangTapView.widthAnchor.constraint(equalToConstant: ChatConversationHeaderMetrics.titleMaxWidth),
        self.overhangTapView.heightAnchor.constraint(equalToConstant: ChatConversationHeaderMetrics.overhang)
      ])
    }

    @objc private func handleHeaderTap() {
      self.presentConversationInfo()
    }

    private func startInitialLoadIfNeeded() {
      let currentDID = self.appState.userDID
      guard self.lastLoadedAccountDID != currentDID else { return }
      self.lastLoadedAccountDID = currentDID
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        self.ensureUnifiedDataSource()
        self.consumePendingShareIfNeeded()
        self.consumePendingDraftIfNeeded()
        await self.controller.loadInitialMessages(appState: self.appState)
        guard !Task.isCancelled else { return }
        self.refreshAllUIState()
        self.consumePendingMessageJumpIfNeeded()
      }
    }

    func applyThemeBackground(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }
  }

  extension BlueskyConversationViewController {
    func setupActionStatusBannerHostIfNeeded() {
      if let existing = self.actionStatusHostController {
        self.view.bringSubviewToFront(existing.view)
        return
      }
      let bannerView = ChatActionStatusBannerHostView(state: self.actionStatusState) { [weak self] in
        self?.dismissActionStatus()
      }
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: bannerView
      )
      let host = UIHostingController(rootView: wrapped)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.translatesAutoresizingMaskIntoConstraints = false
      host.view.backgroundColor = .clear
      self.actionStatusHostController = host
      self.addChild(host)
      self.view.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(
          equalTo: self.view.safeAreaLayoutGuide.topAnchor,
          constant: ChatConversationHeaderMetrics.overhang + Space.sm
        ),
        host.view.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
        host.view.leadingAnchor.constraint(greaterThanOrEqualTo: self.view.leadingAnchor, constant: Space.md),
        host.view.trailingAnchor.constraint(lessThanOrEqualTo: self.view.trailingAnchor, constant: -Space.md)
      ])
      host.didMove(toParent: self)
    }

    func syncActionStatus(_ status: ChatActionStatus?) {
      self.actionStatusState.status = status
      let newID = status?.id
      guard newID != self.lastObservedActionStatusID else { return }
      self.lastObservedActionStatusID = newID
      self.actionStatusDismissTask?.cancel()
      self.actionStatusDismissTask = nil
      guard let newID else { return }
      self.actionStatusDismissTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(3.5))
        guard let self, !Task.isCancelled, self.controller.dataSource?.actionStatus?.id == newID else {
          return
        }
        self.controller.dataSource?.dismissActionStatus()
      }
    }

    func dismissActionStatus() {
      self.cancelActionStatusDismissTimer()
      self.actionStatusState.status = nil
      self.controller.dataSource?.dismissActionStatus()
    }

    func cancelActionStatusDismissTimer() {
      self.actionStatusDismissTask?.cancel()
      self.actionStatusDismissTask = nil
      self.lastObservedActionStatusID = nil
    }
  }
#endif
