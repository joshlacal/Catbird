#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import OSLog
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

    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let controller: BlueskyConversationDetailController
    private let vcLogger = Logger(subsystem: "blue.catbird", category: "BlueskyConversationVC")

    private(set) var collectionViewController: ChatCollectionViewController<BlueskyConversationDataSource>?
    private var headerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    private var stateOverlayHostController: CatbirdHostingController<BlueskyTranscriptStateOverlayView>?
    private var footerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    private let overhangTapView = UIView()

    private let overlayState = BlueskyOverlayUIState()
    private var draftAccountDID: String?
    private var draftSceneID: UUID?
    private var shareAwaitingReplacement: PendingChatShare?
    private var loadTask: Task<Void, Never>?
    private var lastLoadedAccountDID: String?

    private var controllerObserver: UIKitStateObserver<BlueskyConversationDetailController>?
    private var chatManagerObserver: UIKitStateObserver<ChatManager>?
    private var dataSourceObserver: UIKitStateObserver<BlueskyConversationDataSource>?
    private var draftBoxObserver: UIKitStateObserver<MessageDraft<BlueskyConversationDraft>>?
    private var shareStoreObserver: UIKitStateObserver<PendingChatShareStore>?
    private var sceneInvalidationObserver: UIKitStateObserver<SceneNavigationContext>?
    private var shellEnvironmentObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var draftHandoffToken: NSObjectProtocol?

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
      self.setupStateOverlayHost()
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
      if let cv = self.collectionViewController?.collectionView {
        self.setShellContentScrollView(cv, for: .all)
      }
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      if self.isMovingFromParent || self.isBeingDismissed {
        self.controller.handleOnDisappear(appState: self.appState)
      }
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if !self.isMovingFromParent && !self.isBeingDismissed {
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

    private var isCurrentScene: Bool {
      !self.sceneContext.isInvalidated && self.sceneContext.accountDID == self.appState.userDID
    }

    private func ensureUnifiedDataSource() {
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

    private func setupCollectionViewControllerIfNeeded() {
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
      chatVC.onRetryMessage = { [weak dataSource] messageID in
        Task { await dataSource?.retryFailedSend(pendingID: messageID) }
      }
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
      self.observeDataSource(dataSource)
    }

    private func setupStateOverlayHost() {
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
      self.addChild(host)
      host.view.translatesAutoresizingMaskIntoConstraints = false
      host.view.isUserInteractionEnabled = false
      self.view.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
        host.view.centerYAnchor.constraint(equalTo: self.view.centerYAnchor),
        host.view.leadingAnchor.constraint(greaterThanOrEqualTo: self.view.leadingAnchor, constant: Space.lg),
        host.view.trailingAnchor.constraint(lessThanOrEqualTo: self.view.trailingAnchor, constant: -Space.lg)
      ])
      host.didMove(toParent: self)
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
      }
    }

    // MARK: - Observation

    private func startObserving() {
      self.controllerObserver = UIKitStateObserver(
        observing: self.controller,
        tracking: { observed in
          _ = (observed.dataSource, observed.isInitialized, observed.transcriptOverlayState)
        },
        onChange: { [weak self] _ in
          self?.setupCollectionViewControllerIfNeeded()
          self?.refreshAllUIState()
        }
      )

      self.chatManagerObserver = UIKitStateObserver(
        observing: self.appState.chatManager,
        tracking: { manager in
          _ = manager.conversations
        },
        onChange: { [weak self] _ in
          self?.refreshAllUIState()
        }
      )

      self.shareStoreObserver = UIKitStateObserver(
        observing: PendingChatShareStore.shared,
        tracking: { store in
          _ = store.revision
        },
        onChange: { [weak self] _ in
          self?.consumePendingShareIfNeeded()
        }
      )

      self.sceneInvalidationObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { context in
          _ = context.isInvalidated
        },
        onChange: { [weak self] context in
          if context.isInvalidated {
            self?.shareAwaitingReplacement = nil
          }
        }
      )

      self.shellEnvironmentObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = (environment.catbirdTheme, environment.scenePhase)
        },
        onChange: { [weak self] environment in
          guard let self else { return }
          self.applyThemeBackground(environment.catbirdTheme)
          self.collectionViewController?.updatePrefetchSceneActivity(
            isActive: environment.scenePhase == .active
          )
        }
      )

      self.draftHandoffToken = NotificationCenter.default.addObserver(
        forName: ChatDraftHandoff.didStoreDraft,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.consumePendingDraftIfNeeded()
        }
      }
    }

    private func observeDataSource(_ dataSource: BlueskyConversationDataSource) {
      self.dataSourceObserver?.stopObserving()
      self.dataSourceObserver = UIKitStateObserver(
        observing: dataSource,
        tracking: { source in
          _ = (source.messages.count, source.messageLoadState)
        },
        onChange: { [weak self] _ in
          self?.refreshAllUIState()
        }
      )

      self.draftBoxObserver?.stopObserving()
      self.draftBoxObserver = UIKitStateObserver(
        observing: dataSource.draft,
        tracking: { box in
          _ = (box.value.attachedEmbed, box.value.replyTarget?.id, box.value.text)
        },
        onChange: { [weak self] _ in
          self?.updateComposer()
        }
      )
    }

    private func stopObservers() {
      self.controllerObserver?.stopObserving()
      self.chatManagerObserver?.stopObserving()
      self.dataSourceObserver?.stopObserving()
      self.draftBoxObserver?.stopObserving()
      self.shareStoreObserver?.stopObserving()
      self.sceneInvalidationObserver?.stopObserving()
      self.shellEnvironmentObserver?.stopObserving()
    }

    // MARK: - State Sync

    private func refreshAllUIState() {
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.overlayState.overlay = self.controller.transcriptOverlayState
      switch self.overlayState.overlay {
      case .interrupted, .failed:
        self.stateOverlayHostController?.view.isUserInteractionEnabled = true
      case .none, .loading, .empty:
        self.stateOverlayHostController?.view.isUserInteractionEnabled = false
      }
      self.updateComposer()
      self.updateUnavailableFooter()
    }

    private func updateComposer() {
      guard let chatVC = self.collectionViewController,
        let dataSource = self.controller.dataSource
      else { return }
      let showsComposer = self.controller.showsComposer(
        in: self.appState.chatManager,
        currentUserDID: self.appState.userDID
      )
      guard showsComposer else {
        chatVC.updateComposer(config: nil)
        return
      }
      let draft = dataSource.draft.value
      let config = InlineComposerConfig(
        capabilities: .bluesky(characterLimit: ChatManager.maxMessageGraphemes),
        onSend: { [weak self, weak dataSource] _ in
          dataSource?.submitDraft()
          self?.consumePendingDraftIfNeeded()
        },
        onAttachTapped: {},
        onPostPicker: { [weak self] in
          self?.presentPostPicker()
        },
        attachment: draft.attachedEmbed.map(BlueskyConversationTranscript.attachment(for:)),
        onEmbedRemoved: { [weak dataSource] in
          dataSource?.draft.value.attachedEmbed = nil
          dataSource?.draft.value.postRef = nil
        },
        reply: draft.replyTarget.map {
          ChatComposerReply(senderName: $0.senderDisplayName, text: $0.text)
        },
        onCancelReply: { [weak dataSource] in
          dataSource?.draft.value.replyTarget = nil
        },
        boundText: draft.text,
        onTextChanged: { [weak self, weak dataSource] text in
          dataSource?.draftText = text
          if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self?.consumePendingDraftIfNeeded()
          }
        },
        draftKey: ChatComposerDraftKey(
          accountDID: self.sceneContext.accountDID,
          conversationID: self.convoId
        ),
        smartReply: ChatSmartReplyConversation(
          threadID: self.convoId,
          selfIDs: [self.sceneContext.accountDID]
        )
      )
      chatVC.updateComposer(config: config)
    }

    private func updateUnavailableFooter() {
      let chatManager = self.appState.chatManager
      let currentUserDID = self.appState.userDID
      let blockState = self.controller.conversationBlockState(
        in: chatManager,
        currentUserDID: currentUserDID
      )
      let isLocked = self.controller.isConversationLocked(in: chatManager)
      let isDeleted = self.controller.isOtherMemberDeleted(
        in: chatManager,
        currentUserDID: currentUserDID
      )

      let footerContent: AnyView?
      if blockState.isBlocked {
        footerContent = AnyView(
          BlockedConversationFooter(
            convoId: self.convoId,
            isGroup: self.currentConversation?.isGroupConversation ?? false,
            blockState: blockState,
            onUnblocked: { [weak self] in
              guard let self else { return }
              Task { @MainActor in
                await self.appState.chatManager.refreshConversation(convoId: self.convoId)
              }
            },
            onLeft: { [weak self] in
              self?.handleLeftBlockedConversation()
            }
          )
        )
      } else if isLocked {
        footerContent = AnyView(
          BlueskyConversationBanner(
            systemImage: "lock.fill",
            text: String(localized: "This group chat is locked", comment: "Locked Bluesky group chat notice")
          )
        )
      } else if isDeleted {
        footerContent = AnyView(
          BlueskyConversationBanner(
            systemImage: "person.slash",
            text: String(
              localized: "This account has been deleted",
              comment: "Deleted account notice in Bluesky DM"
            )
          )
        )
      } else {
        footerContent = nil
      }

      guard let footerContent else {
        self.removeFooterHost()
        return
      }
      self.mountOrUpdateFooterHost(content: footerContent)
    }

    private func mountOrUpdateFooterHost(content: AnyView) {
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: content
      )
      if let host = self.footerHostController {
        host.rootView = wrapped
        host.view.invalidateIntrinsicContentSize()
      } else {
        let host = UIHostingController(rootView: wrapped)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        self.footerHostController = host
        self.addChild(host)
        self.view.addSubview(host.view)
        NSLayoutConstraint.activate([
          host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
          host.view.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor)
        ])
        host.didMove(toParent: self)
      }
      self.view.setNeedsLayout()
      self.updateFooterBottomInset()
    }

    private func removeFooterHost() {
      if let host = self.footerHostController {
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        self.footerHostController = nil
      }
      self.collectionViewController?.updateTranscriptBottomInset(0)
    }

    private func updateFooterBottomInset() {
      guard let host = self.footerHostController, host.view.superview === self.view else {
        self.collectionViewController?.updateTranscriptBottomInset(0)
        return
      }
      let targetWidth = self.view.bounds.width
      guard targetWidth > 0 else { return }
      let height = host.view.systemLayoutSizeFitting(
        CGSize(width: targetWidth, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
      self.collectionViewController?.updateTranscriptBottomInset(height)
    }

    private func handleLeftBlockedConversation() {
      if !self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex).isEmpty {
        var routes = self.sceneContext.navigationManager.routes(in: AppNavigationManager.chatTabIndex)
        routes.removeLast()
        self.sceneContext.navigationManager.setRoutes(routes, for: AppNavigationManager.chatTabIndex)
      } else if self.navigationController?.viewControllers.count ?? 0 > 1 {
        self.navigationController?.popViewController(animated: true)
      } else {
        self.sceneContext.navigationManager.requestChatRoot()
      }
    }

    // MARK: - Pending Share & Draft Handoff

    private func consumePendingShareIfNeeded() {
      guard self.isCurrentScene,
        self.draftAccountDID == self.sceneContext.accountDID,
        self.draftSceneID == self.sceneContext.sceneID,
        let pending = PendingChatShareStore.shared.peek(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.sceneContext.accountDID,
          convoId: self.convoId
        ),
        let draft = self.controller.dataSource?.draft
      else { return }
      if let existing = draft.value.postRef, existing != pending.postRef {
        self.shareAwaitingReplacement = pending
        self.presentReplaceShareAlert()
        return
      }
      self.applyPendingShare(pending)
    }

    private func applyPendingShare(_ pending: PendingChatShare) {
      guard self.isCurrentScene,
        self.draftAccountDID == self.sceneContext.accountDID,
        self.draftSceneID == self.sceneContext.sceneID,
        let draft = self.controller.dataSource?.draft,
        let owned = PendingChatShareStore.shared.consume(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.sceneContext.accountDID,
          convoId: self.convoId,
          expectedID: pending.id
        )
      else { return }
      owned.apply(to: &draft.value)
    }

    private func attachPickedPost(_ post: AppBskyFeedDefs.PostView) {
      guard self.isCurrentScene, let draft = self.controller.dataSource?.draft else { return }
      draft.value.attachedEmbed = PendingChatShare.makePreviewEmbed(from: post)
      draft.value.postRef = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
    }

    private func consumePendingDraftIfNeeded() {
      guard self.isCurrentScene,
        self.draftAccountDID == self.sceneContext.accountDID,
        self.draftSceneID == self.sceneContext.sceneID,
        let dataSource = self.controller.dataSource,
        dataSource.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let pending = ChatDraftHandoff.shared.peek(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.sceneContext.accountDID,
          conversationID: self.convoId
        ),
        let owned = ChatDraftHandoff.shared.consume(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.sceneContext.accountDID,
          conversationID: self.convoId,
          expectedID: pending.id
        )
      else { return }
      dataSource.draftText = owned.text
    }

    // MARK: - Navigation Chrome

    private var currentConversation: ChatBskyConvoDefs.ConvoView? {
      self.controller.currentConversation(in: self.appState.chatManager)
    }

    private var conversationTitle: String {
      self.controller.conversationTitle(
        in: self.appState.chatManager,
        currentUserDID: self.appState.userDID,
        fallback: String(localized: "Chat", comment: "Fallback navigation title for a direct conversation")
      )
    }

    private var directPeerParticipant: MLSParticipantViewModel? {
      guard let convo = self.currentConversation,
        !convo.isGroupConversation,
        let member = convo.directDisplayMember(currentUserDID: self.appState.userDID),
        !member.isDeletedBlueskyChatAccount
      else {
        return nil
      }
      return MLSParticipantViewModel(
        id: member.did.didString(),
        handle: member.handle.description,
        displayName: member.displayName,
        avatarURL: member.finalAvatarURL()
      )
    }

    private func updateHeaderView(on navigationItem: UINavigationItem) {
      let convo = self.currentConversation
      let userDID = self.appState.userDID
      let title = self.conversationTitle
      let headerView = AnyView(
        ChatConversationHeader(
          title: title,
          onTap: { [weak self] in
            self?.presentConversationInfo()
          }
        ) {
          let size = ChatConversationHeaderMetrics.avatarSize
          if let convo, convo.isGroupConversation {
            MLSGroupAvatarView(
              participants: convo.displayMembersExcludingCurrentUser(currentUserDID: userDID).map { member in
                MLSParticipantViewModel(
                  id: member.did.didString(),
                  handle: member.handle.description,
                  displayName: member.displayName,
                  avatarURL: member.finalAvatarURL()
                )
              },
              size: size
            )
          } else {
            ChatProfileAvatarView(
              profile: convo?.directDisplayMember(currentUserDID: userDID),
              size: size
            )
          }
        }
      )
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: headerView
      )
      if let host = self.headerHostController {
        host.rootView = wrapped
        host.view.invalidateIntrinsicContentSize()
        host.view.sizeToFit()
      } else {
        let host = UIHostingController(rootView: wrapped)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.sizeToFit()
        self.headerHostController = host
        navigationItem.titleView = host.view
      }
    }

    private func updateTrailingMenu(on navigationItem: UINavigationItem) {
      var children: [UIMenuElement] = []
      if let convo = self.currentConversation {
        let markRead = UIAction(
          title: String(localized: "Mark as Read", comment: "Conversation menu mark as read"),
          image: UIImage(systemName: "envelope.open"),
          attributes: convo.unreadCount == 0 ? .disabled : []
        ) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            await self.appState.chatManager.markConversationAsRead(convoId: convo.id)
          }
        }
        let muteAction = UIAction(
          title: convo.muted
            ? String(localized: "Unmute", comment: "Unmute conversation")
            : String(localized: "Mute", comment: "Mute conversation"),
          image: UIImage(systemName: convo.muted ? "bell" : "bell.slash")
        ) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            if convo.muted {
              await self.appState.chatManager.unmuteConversation(convoId: convo.id)
            } else {
              await self.appState.chatManager.muteConversation(convoId: convo.id)
            }
          }
        }
        children.append(UIMenu(options: .displayInline, children: [markRead, muteAction]))

        var encryptedActions: [UIAction] = []
        if convo.isGroupConversation {
          encryptedActions.append(
            UIAction(
              title: String(localized: "Upgrade to Encrypted Group", comment: "Upgrade Bluesky group to MLS"),
              image: UIImage(systemName: "lock.shield.fill")
            ) { [weak self] _ in
              self?.presentUpgradeToEncrypted(convo: convo)
            }
          )
        } else if let peer = self.directPeerParticipant {
          encryptedActions.append(
            UIAction(
              title: String(localized: "Upgrade to Encrypted Chat", comment: "Upgrade Bluesky DM to MLS"),
              image: UIImage(systemName: "lock.shield.fill")
            ) { [weak self] _ in
              self?.presentUpgradeToEncrypted(convo: convo)
            }
          )
          encryptedActions.append(
            UIAction(
              title: String(localized: "Start Encrypted Group", comment: "Start MLS group with DM peer"),
              image: UIImage(systemName: "person.3.fill")
            ) { [weak self] _ in
              self?.presentStartEncryptedGroup(peer: peer)
            }
          )
        }
        if !encryptedActions.isEmpty {
          children.append(UIMenu(options: .displayInline, children: encryptedActions))
        }

        let infoAction = UIAction(
          title: String(localized: "Conversation Info", comment: "Open conversation management sheet"),
          image: UIImage(systemName: "info.circle")
        ) { [weak self] _ in
          self?.presentConversationInfo()
        }
        children.append(UIMenu(options: .displayInline, children: [infoAction]))
      }

      navigationItem.rightBarButtonItem = UIBarButtonItem(
        title: String(localized: "More", comment: "Conversation options menu button"),
        image: UIImage(systemName: "ellipsis"),
        menu: UIMenu(children: children)
      )
    }

    // MARK: - Sheets & Alerts

    private func presentConversationInfo() {
      guard let convo = self.currentConversation else { return }
      self.presentHostedSheet(ConversationManagementView(conversation: convo))
    }

    private func presentUpgradeToEncrypted(convo: ChatBskyConvoDefs.ConvoView) {
      let sheet = UpgradeBlueskyChatSheet(
        conversation: convo,
        currentUserDID: self.appState.userDID
      )
      .platformAgeProtected(.groupMessaging)
      self.presentHostedSheet(sheet)
    }

    private func presentStartEncryptedGroup(peer: MLSParticipantViewModel) {
      let sheet = NewConversationView(
        initialGroupPrefill: EncryptedGroupPrefill(participants: [peer])
      )
      .platformAgeProtected(.groupMessaging)
      self.presentHostedSheet(sheet)
    }

    private func presentPostPicker() {
      let sheet = MLSPostPickerView { [weak self] post in
        self?.attachPickedPost(post)
      }
      self.presentHostedSheet(sheet)
    }

    private func presentReportSheet(messageID: String) {
      guard !self.convoId.isEmpty,
        let originalMessage = self.appState.chatManager.originalMessagesMap[self.convoId]?[messageID]
      else { return }
      let sheet = ReportChatMessageView(
        message: originalMessage,
        convoId: self.convoId,
        onDismiss: { [weak self] in
          self?.presentedViewController?.dismiss(animated: true)
        }
      )
      self.presentHostedSheet(sheet)
    }

    private func presentEmojiPicker(for messageID: String) {
      let sheet = EmojiKitPickerSheet(title: "Emoji") { [weak self] emoji in
        self?.controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
      }
      self.presentHostedSheet(sheet, detents: [.medium(), .large()])
    }

    private func presentDeleteAlert(messageID: String) {
      self.controller.requestDeleteMessage(id: messageID)
      let alert = UIAlertController(
        title: String(localized: "Delete for Me?", comment: "Alert title confirming local message delete"),
        message: String(
          localized: "The message will be removed for you. Others in the conversation will still see it.",
          comment: "Alert message explaining local DM deletion"
        ),
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
          self?.controller.cancelDeleteMessage()
        }
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            await self.controller.confirmDeleteMessage(appState: self.appState)
          }
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentReplaceShareAlert() {
      let alert = UIAlertController(
        title: String(localized: "Replace Shared Post?", comment: "Alert title when replacing attached post in DM"),
        message: String(
          localized: "Your message already has a post attached. Your text and reply will be kept.",
          comment: "Alert body when replacing attached post in DM"
        ),
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Keep Current"), style: .cancel) { [weak self] _ in
          guard let self else { return }
          if self.isCurrentScene, let pending = self.shareAwaitingReplacement {
            PendingChatShareStore.shared.consume(
              sceneID: self.sceneContext.sceneID,
              accountDID: self.sceneContext.accountDID,
              convoId: self.convoId,
              expectedID: pending.id
            )
          }
          self.shareAwaitingReplacement = nil
        }
      )
      alert.addAction(
        UIAlertAction(title: String(localized: "Replace Post"), style: .default) { [weak self] _ in
          guard let self else { return }
          if let pending = self.shareAwaitingReplacement {
            self.applyPendingShare(pending)
          }
          self.shareAwaitingReplacement = nil
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentHostedSheet<Content: View>(
      _ content: Content,
      detents: [UISheetPresentationController.Detent] = [.large()]
    ) {
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: content
      )
      let container = CatbirdModalContainerController(child: host)
      if !detents.isEmpty, let sheet = container.sheetPresentationController {
        sheet.detents = detents
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func applyThemeBackground(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }
  }

  // MARK: - Supporting Views & State

  @MainActor
  @Observable
  private final class BlueskyOverlayUIState {
    var overlay: BlueskyConversationDetailController.TranscriptOverlayState = .none
  }

  private struct BlueskyTranscriptStateOverlayView: View {
    let state: BlueskyOverlayUIState
    let onRetry: () -> Void

    var body: some View {
      switch self.state.overlay {
      case .none:
        EmptyView()
      case .loading:
        ProgressView()
          .allowsHitTesting(false)
          .fixedSize(horizontal: false, vertical: true)
      case .empty:
        CatbirdEmptyState(
          "Say Hello",
          message: "This conversation is brand new. The first message is yours.",
          mood: .curious
        )
        .fixedSize(horizontal: false, vertical: true)
      case .interrupted:
        ContentUnavailableView {
          Label("Messages Not Loaded", systemImage: "bubble.left")
        } description: {
          Text("Try again to load this conversation.")
        } actions: {
          Button("Try Again", action: self.onRetry)
            .buttonStyle(.catbird(.primary, size: .md))
        }
        .fixedSize(horizontal: false, vertical: true)
      case .failed(let message):
        ContentUnavailableView {
          Label("Couldn’t Load Messages", systemImage: "wifi.exclamationmark")
        } description: {
          Text(verbatim: message)
            .appFont(AppTextRole.body)
        } actions: {
          Button("Try Again", action: self.onRetry)
            .buttonStyle(.catbird(.primary, size: .md))
        }
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private struct BlueskyConversationBanner: View {
    @Environment(\.catbirdTheme) private var theme

    let systemImage: String
    let text: String

    var body: some View {
      HStack(spacing: Space.sm) {
        Image(systemName: self.systemImage)
          .foregroundStyle(self.theme.text(.secondary))
        Text(verbatim: self.text)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(self.theme.text(.secondary))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.lg)
      .background(self.theme.surface(.canvas))
    }
  }
#endif
