#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import OSLog
  import Petrel
  import PhotosUI
  import SwiftUI
  import UIKit

  /// Direct UIKit controller for an encrypted MLS conversation.
  ///
  /// Embeds `ChatCollectionViewController<MLSConversationDataSource>` directly full-bleed
  /// (zero `UIHostingController` / `ChatCollectionViewBridge` intermediary) once any
  /// Spaces eligibility / incoming-request gate clears, sets `hidesBottomBarWhenPushed = true`,
  /// registers `setShellContentScrollView(collectionView, for: .all)`, and owns native
  /// `shellNavigationItem` header/menu chrome, top status banners, composer attachments, and sheets.
  @MainActor
  final class MLSConversationViewController: UIViewController, CatbirdShellChildController,
    PHPickerViewControllerDelegate
  {
    let conversationId: String

    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let controller: MLSConversationDetailController
    let vcLogger = Logger(subsystem: "blue.catbird", category: "MLSConversationVC")

    var collectionViewController: ChatCollectionViewController<MLSConversationDataSource>?
    var gateHostController: CatbirdHostingController<AnyView>?
    var emptyHostController: CatbirdHostingController<MLSTranscriptOverlayHostView>?
    var topBannersHostController: UIHostingController<CatbirdLeafRootView<MLSTopBannersView>>?
    var searchBarHostController: UIHostingController<CatbirdLeafRootView<ChatInlineSearchBar>>?
    var searchBottomBarHostController: UIHostingController<CatbirdLeafRootView<ChatSearchBottomBar>>?
    var headerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    var unsendPillHostController: UIHostingController<CatbirdLeafRootView<MLSActionStatusBannerHostView>>?
    let overhangTapView = UIView()

    let bannerState = MLSBannerUIState()
    let overlayState = MLSTranscriptOverlayUIState()
    let actionStatusState = MLSActionStatusUIState()
    let searchState = ChatInConversationSearchState()
    var lastObservedActionStatusID: UUID?

    var editSession = MLSMessageEditSession() {
      didSet {
        self.updateComposer()
      }
    }
    var imageSender: MLSImageSender?
    var voiceSender = MLSVoiceSender()
    var embedPreviewUIImage: PlatformImage?
    var pendingDraftText: String?
    var hasResolvedRequestGate = false
    var isGateBlocking = false
    var lastLoadedAccountDID: String?

    var initTask: Task<Void, Never>?
    var unsendDismissTask: Task<Void, Never>?
    var searchTask: Task<Void, Never>?

    var controllerObserver: UIKitStateObserver<MLSConversationDetailController>?
    var dataSourceObserver: UIKitStateObserver<MLSConversationDataSource>?
    var appStateObserver: UIKitStateObserver<AppState>?
    var voiceObserver: UIKitStateObserver<MLSVoiceSender>?
    var shareStoreObserver: UIKitStateObserver<PendingChatShareStore>?
    var jumpStoreObserver: UIKitStateObserver<ChatMessageJumpTargetStore>?
    var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    var shellEnvironmentObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var coordinatorObserver: UIKitStateObserver<MLSClientCoordinator>?

    var draftHandoffToken: NSObjectProtocol?
    var openInfoToken: NSObjectProtocol?
    var defaultsToken: NSObjectProtocol?
    var lastScenePhase: ScenePhase
    var smartReplyPreferenceRevision = 0

    init(
      conversationId: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment
    ) {
      self.conversationId = conversationId
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.lastScenePhase = shellEnvironment.scenePhase
      self.controller = MLSConversationDetailController(conversationId: conversationId)
      super.init(nibName: nil, bundle: nil)
      self.hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.initTask?.cancel()
      self.unsendDismissTask?.cancel()
      self.searchTask?.cancel()
      self.stopObservers()
      if let draftHandoffToken = self.draftHandoffToken {
        NotificationCenter.default.removeObserver(draftHandoffToken)
      }
      if let openInfoToken = self.openInfoToken {
        NotificationCenter.default.removeObserver(openInfoToken)
      }
      if let defaultsToken = self.defaultsToken {
        NotificationCenter.default.removeObserver(defaultsToken)
      }
      self.collectionViewController?.dismantle()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground(self.shellEnvironment.catbirdTheme)
      self.evaluateInitialGateState()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.startObserving()
      self.reconcileContentPresentation()
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      self.controller.handleOnAppear(isChatTabActive: self.isChatTabActive)
      self.consumePendingShareIfNeeded()
      self.consumePendingChatDraft()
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
        self.controller.handleOnDisappear()
        self.voiceSender.cancelOrDiscard()
      }
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if !self.isMovingFromParent && !self.isBeingDismissed {
        self.controller.handleOnDisappear()
        self.voiceSender.cancelOrDiscard()
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.updateTopBannerInset()
    }

    override func contentScrollView(for edge: NSDirectionalRectEdge) -> UIScrollView? {
      self.collectionViewController?.collectionView ?? super.contentScrollView(for: edge)
    }

    // MARK: - CatbirdShellChildController

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.headerTitle
      navigationItem.largeTitleDisplayMode = .never
      self.updateHeaderView(on: navigationItem)
      self.updateTrailingMenu(on: navigationItem)
    }

    // MARK: - Shared Computed Properties

    var chatNavigationPathBinding: Binding<CatbirdNavigationPath> {
      self.sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    }

    var isChatTabActive: Bool {
      self.sceneContext.navigationManager.currentTabIndex == AppNavigationManager.chatTabIndex
    }

    var isCurrentScene: Bool {
      !self.sceneContext.isInvalidated && self.sceneContext.accountDID == self.appState.userDID
    }

    var smartReplyInEncryptedChats: Bool {
      _ = self.smartReplyPreferenceRevision
      return ChatSmartReplyPreference.allowsEncryptedChats(for: self.appState.userDID)
    }

    var showsComposer: Bool {
      guard !self.controller.isComposerBlockedByPostPolicy else { return false }
      guard let dataSource = self.controller.dataSource,
        dataSource.hasResolvedConsent,
        !dataSource.isPendingRequest,
        !dataSource.isRemovedFromGroup
      else { return false }
      return !SendBlockedNotice.hidesComposer(
        for: dataSource.conversationRecoveryState,
        leave: dataSource.leavePresentation
      )
    }

    func applyThemeBackground(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }
  }
#endif
