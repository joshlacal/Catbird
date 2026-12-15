#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import OSLog
  import Petrel
  import PhotosUI
  import SwiftUI
  import UIKit
  import UniformTypeIdentifiers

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

    private let appState: AppState
    private let appStateManager: AppStateManager
    private let sceneContext: SceneNavigationContext
    private let shellEnvironment: CatbirdShellEnvironment
    private let controller: MLSConversationDetailController
    private let vcLogger = Logger(subsystem: "blue.catbird", category: "MLSConversationVC")

    private(set) var collectionViewController: ChatCollectionViewController<MLSConversationDataSource>?
    private var gateHostController: CatbirdHostingController<AnyView>?
    private var emptyHostController: CatbirdHostingController<MLSEmptyCompanionOverlayView>?
    private var topBannersHostController: UIHostingController<CatbirdLeafRootView<MLSTopBannersView>>?
    private var headerHostController: UIHostingController<CatbirdLeafRootView<AnyView>>?
    private var unsendPillHostController: UIHostingController<CatbirdLeafRootView<MLSUnsendStatusPillView>>?
    private let overhangTapView = UIView()

    private let bannerState = MLSBannerUIState()
    private let emptyState = MLSEmptyCompanionUIState()
    private let unsendState = MLSUnsendStatusUIState()

    private var editSession = MLSMessageEditSession() {
      didSet {
        self.updateComposer()
      }
    }
    private var imageSender: MLSImageSender?
    private var voiceSender = MLSVoiceSender()
    private var embedPreviewUIImage: PlatformImage?
    private var pendingDraftText: String?
    private var shareAwaitingReplacement: PendingChatShare?
    private var hasResolvedRequestGate = false
    private var isGateBlocking = false
    private var lastLoadedAccountDID: String?

    private var initTask: Task<Void, Never>?
    private var unsendDismissTask: Task<Void, Never>?

    private var controllerObserver: UIKitStateObserver<MLSConversationDetailController>?
    private var dataSourceObserver: UIKitStateObserver<MLSConversationDataSource>?
    private var appStateObserver: UIKitStateObserver<AppState>?
    private var voiceObserver: UIKitStateObserver<MLSVoiceSender>?
    private var shareStoreObserver: UIKitStateObserver<PendingChatShareStore>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var shellEnvironmentObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var coordinatorObserver: UIKitStateObserver<MLSClientCoordinator>?

    private var draftHandoffToken: NSObjectProtocol?
    private var openInfoToken: NSObjectProtocol?
    private var defaultsToken: NSObjectProtocol?
    private var lastScenePhase: ScenePhase
    private var smartReplyPreferenceRevision = 0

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
      if let cv = self.collectionViewController?.collectionView {
        self.setShellContentScrollView(cv, for: .all)
      }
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

    // MARK: - Gates & Initialization

    private var chatNavigationPathBinding: Binding<CatbirdNavigationPath> {
      self.sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
    }

    private var isChatTabActive: Bool {
      self.sceneContext.navigationManager.currentTabIndex == AppNavigationManager.chatTabIndex
    }

    private var isCurrentScene: Bool {
      !self.sceneContext.isInvalidated && self.sceneContext.accountDID == self.appState.userDID
    }

    private var smartReplyInEncryptedChats: Bool {
      _ = self.smartReplyPreferenceRevision
      return ChatSmartReplyPreference.allowsEncryptedChats(for: self.appState.userDID)
    }

    private var showsComposer: Bool {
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

    private func evaluateInitialGateState() {
      #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--mls-detail-ui-fixture") {
          self.hasResolvedRequestGate = true
          self.isGateBlocking = false
          return
        }
      #endif
      let classification = MLSRequestClassificationStore.shared.classification(
        of: self.conversationId,
        accountDID: self.appState.userDID
      )
      self.hasResolvedRequestGate = (classification == .notIncomingRequest)
      self.isGateBlocking = !self.hasResolvedRequestGate
    }

    private func reconcileContentPresentation() {
      if let eligibility = self.appState.spacesEligibility, !eligibility.eligible {
        self.removeTranscriptUI()
        self.mountGateHost(
          AnyView(
            MLSSpacesRequiredGateView(
              eligibility: eligibility,
              onReauthorizeScopes: { [weak self] present in
                await self?.appState.reauthorizeSpacesForMLS(present: present)
              },
              onRefreshCheck: { [weak self] in
                try? await self?.appState.initializeMLS()
              }
            )
          )
        )
        return
      }

      if !MLSConversationIdentityBoundary.isCanonicalStableID(self.conversationId) {
        self.removeTranscriptUI()
        self.removeGateHost()
        var config = UIContentUnavailableConfiguration.empty()
        config.text = String(localized: "Conversation Unavailable", comment: "Invalid MLS chat ID title")
        config.secondaryText = String(
          localized: "This conversation identifier is not a valid canonical MLS chat ID.",
          comment: "Invalid MLS chat ID description"
        )
        config.image = UIImage(systemName: "lock.slash")
        self.contentUnavailableConfiguration = config
        return
      }
      self.contentUnavailableConfiguration = nil

      if !self.hasResolvedRequestGate {
        self.removeTranscriptUI()
        self.mountGateHost(
          AnyView(
            MLSRequestConversationGate(
              conversationID: self.conversationId,
              onAccepted: { [weak self] _ in
                self?.handleRequestGateResolved()
              }
            ) {
              MLSRequestGateResolvedProbe { [weak self] in
                self?.handleRequestGateResolved()
              }
            }
          )
        )
        return
      }

      self.removeGateHost()
      self.startConversationInitIfNeeded()
      self.setupTranscriptUIIfNeeded()
      self.refreshAllUIState()
    }

    private func handleRequestGateResolved() {
      guard !self.hasResolvedRequestGate else { return }
      self.hasResolvedRequestGate = true
      self.isGateBlocking = false
      self.reconcileContentPresentation()
    }

    private func mountGateHost(_ rootView: AnyView) {
      if let existing = self.gateHostController {
        existing.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: rootView
        )
        return
      }
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      self.gateHostController = host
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

    private func removeGateHost() {
      guard let host = self.gateHostController else { return }
      host.willMove(toParent: nil)
      host.view.removeFromSuperview()
      host.removeFromParent()
      self.gateHostController = nil
    }

    private func setupTranscriptUIIfNeeded() {
      guard let dataSource = self.controller.dataSource else { return }
      if self.collectionViewController == nil {
        let chatVC = ChatCollectionViewController(
          dataSource: dataSource,
          navigationPath: self.chatNavigationPathBinding,
          appState: self.appState,
          sceneContext: self.sceneContext
        )
        chatVC.onEditMessage = { [weak self, weak dataSource] message in
          guard let self, message.canEdit else { return }
          dataSource?.replyTarget = nil
          self.editSession.begin(message)
        }
        chatVC.onReportMessage = { [weak self] message in
          self?.handleReportMessage(message)
        }
        chatVC.onReply = { [weak self, weak dataSource] message in
          guard let self, !message.isSystemMessage, message.canReply else { return }
          self.editSession.cancel()
          dataSource?.replyTarget = message
        }
        chatVC.onDeleteMessage = { [weak self] message in
          guard message.canDeleteForMe else { return }
          self?.presentDeleteForMeAlert(messageID: message.id)
        }
        chatVC.onRestoreFromBackup = { [weak self] in
          self?.presentLabyrinthSettings()
        }
        chatVC.onUnsendMessage = { [weak self, weak dataSource] message in
          guard let self, let dataSource else { return }
          Task { @MainActor [weak self] in
            let messageID = message.id
            await dataSource.deleteMessage(messageID: messageID)
            self?.showUnsendStatus(dataSource.message(for: messageID) == nil ? .unsent : .failed)
          }
        }
        chatVC.onRequestEmojiPicker = { [weak self] messageID in
          self?.presentEmojiPicker(for: messageID)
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

      self.setupEmptyCompanionHostIfNeeded()
      self.setupTopBannersHostIfNeeded()
      self.setupUnsendPillHostIfNeeded()
      self.setupOverhangTapTargetIfNeeded()
    }

    private func removeTranscriptUI() {
      if let chatVC = self.collectionViewController {
        chatVC.dismantle()
        chatVC.willMove(toParent: nil)
        chatVC.view.removeFromSuperview()
        chatVC.removeFromParent()
        self.collectionViewController = nil
        self.setShellContentScrollView(nil, for: .all)
      }
      if let emptyHost = self.emptyHostController {
        emptyHost.willMove(toParent: nil)
        emptyHost.view.removeFromSuperview()
        emptyHost.removeFromParent()
        self.emptyHostController = nil
      }
      if let bannersHost = self.topBannersHostController {
        bannersHost.willMove(toParent: nil)
        bannersHost.view.removeFromSuperview()
        bannersHost.removeFromParent()
        self.topBannersHostController = nil
      }
      if let pillHost = self.unsendPillHostController {
        pillHost.willMove(toParent: nil)
        pillHost.view.removeFromSuperview()
        pillHost.removeFromParent()
        self.unsendPillHostController = nil
      }
      self.overhangTapView.removeFromSuperview()
    }

    private func setupEmptyCompanionHostIfNeeded() {
      guard self.emptyHostController == nil else { return }
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        usesTransparentBackground: true,
        rootView: MLSEmptyCompanionOverlayView(state: self.emptyState)
      )
      self.emptyHostController = host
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

    private func setupTopBannersHostIfNeeded() {
      guard self.topBannersHostController == nil else { return }
      let bannersView = MLSTopBannersView(
        conversationId: self.conversationId,
        controller: self.controller,
        state: self.bannerState,
        onReviewDevices: { [weak self] in self?.presentDeviceManagementSheet() },
        onReviewPeerKey: { [weak self] peerDID in self?.presentPeerRepinSheet(peerDID: peerDID) },
        onSendSoloViaBluesky: { [weak self] link in self?.presentSoloDMShareSheet(inviteLink: link) },
        onInvitePeople: { [weak self] in self?.presentAddMembersSheet() },
        onOpenJoinRequests: { [weak self] in self?.presentJoinRequestsSheet() },
        onCancelPendingCreation: { [weak self] in
          guard let self else { return }
          Task { @MainActor in await self.cancelPendingCreation() }
        },
        onOpenChatCheckup: { [weak self] in self?.presentChatCheckupSheet() }
      )
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: bannersView
      )
      let host = UIHostingController(rootView: wrapped)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.translatesAutoresizingMaskIntoConstraints = false
      host.view.backgroundColor = .clear
      self.topBannersHostController = host
      self.addChild(host)
      self.view.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor)
      ])
      host.didMove(toParent: self)
    }

    private func setupUnsendPillHostIfNeeded() {
      guard self.unsendPillHostController == nil else { return }
      let pillView = MLSUnsendStatusPillView(state: self.unsendState) { [weak self] in
        self?.dismissUnsendStatus()
      }
      let wrapped = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: pillView
      )
      let host = UIHostingController(rootView: wrapped)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.translatesAutoresizingMaskIntoConstraints = false
      host.view.backgroundColor = .clear
      self.unsendPillHostController = host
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

    private func setupOverhangTapTargetIfNeeded() {
      guard self.overhangTapView.superview !== self.view else { return }
      self.overhangTapView.translatesAutoresizingMaskIntoConstraints = false
      self.overhangTapView.backgroundColor = .clear
      self.overhangTapView.isAccessibilityElement = false
      if self.overhangTapView.gestureRecognizers?.isEmpty ?? true {
        let tap = UITapGestureRecognizer(target: self, action: #selector(self.handleHeaderTap))
        self.overhangTapView.addGestureRecognizer(tap)
      }
      self.view.addSubview(self.overhangTapView)
      NSLayoutConstraint.activate([
        self.overhangTapView.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        self.overhangTapView.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
        self.overhangTapView.widthAnchor.constraint(equalToConstant: ChatConversationHeaderMetrics.titleMaxWidth),
        self.overhangTapView.heightAnchor.constraint(equalToConstant: ChatConversationHeaderMetrics.overhang)
      ])
    }

    @objc private func handleHeaderTap() {
      self.presentGroupInfoSheet()
    }

    private func startConversationInitIfNeeded() {
      let currentDID = self.appState.userDID
      guard self.lastLoadedAccountDID != currentDID else { return }
      self.lastLoadedAccountDID = currentDID
      self.initTask?.cancel()
      self.initTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.initializeConversation()
        guard !Task.isCancelled else { return }
        self.setupTranscriptUIIfNeeded()
        self.refreshAllUIState()
      }
    }

    private func initializeConversation() async {
      #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--mls-detail-ui-fixture") {
          self.controller.dataSource?.stopObserving()
          let noopPerformer = MLSMessageActionPerformer(
            edit: { _, _, _ in },
            unsend: { _, _ in },
            react: { _, _, _, _ in }
          )
          let fixtureSource = MLSConversationDataSource(
            conversationId: self.conversationId,
            currentUserDID: self.appState.userDID,
            appState: nil,
            actionPerformer: noopPerformer
          )
          fixtureSource.setActionConsentForTesting(resolved: true, pending: false)
          let peerDID = "did:plc:bob234567234567234567234"
          fixtureSource.ingestConfirmedMessageForTesting(
            MLSMessageAdapter(
              id: "mls-fixture-msg-1",
              convoID: self.conversationId,
              text: "Welcome to Project Labyrinth — Space epoch 3 end-to-end encrypted.",
              senderDID: peerDID,
              currentUserDID: self.appState.userDID,
              sentAt: Date().addingTimeInterval(-120),
              senderProfile: .init(displayName: "Bob", avatarURL: nil, handle: "bob.test"),
              reactions: [
                MLSMessageReaction(
                  messageId: "mls-fixture-msg-1",
                  reaction: "🔒",
                  senderDID: self.appState.userDID,
                  reactedAt: Date().addingTimeInterval(-90)
                )
              ],
              embed: nil,
              sendState: .sent,
              epoch: 3,
              sequence: 1
            )
          )
          fixtureSource.ingestConfirmedMessageForTesting(
            MLSMessageAdapter(
              id: "mls-fixture-msg-2",
              convoID: self.conversationId,
              text: "Resurrected MLS composer, voice, images, reactions, and Passkey PRF ready!",
              senderDID: self.appState.userDID,
              currentUserDID: self.appState.userDID,
              sentAt: Date().addingTimeInterval(-30),
              senderProfile: .init(
                displayName: "Local Messages Viewer",
                avatarURL: nil,
                handle: "messages-viewer.test"
              ),
              reactions: [
                MLSMessageReaction(
                  messageId: "mls-fixture-msg-2",
                  reaction: "🎉",
                  senderDID: peerDID,
                  reactedAt: Date().addingTimeInterval(-15)
                )
              ],
              embed: nil,
              sendState: .read,
              epoch: 3,
              sequence: 2
            )
          )
          self.controller.groupTitle = "Project Labyrinth (E2EE)"
          self.controller.memberDIDs = [self.appState.userDID, peerDID]
          fixtureSource.updateMembers(self.controller.memberDIDs)
          self.controller.dataSource = fixtureSource
          self.consumePendingChatDraft()
          return
        }
      #endif
      await self.controller.initializeConversation(appState: self.appState) { [weak self] in
        self?.consumePendingShareIfNeeded()
        self?.consumePendingChatDraft()
      }
    }

    // MARK: - Observation

    private func startObserving() {
      self.controllerObserver = UIKitStateObserver(
        observing: self.controller,
        tracking: { observed in
          _ = (
            observed.dataSource,
            observed.groupTitle,
            observed.memberDIDs,
            observed.isInviteLinkAdmin,
            observed.pendingCreationStatus,
            observed.isMutatingPendingCreation,
            observed.groupInfoError,
            observed.joinRequests,
            observed.unexpectedOwnLeafDeviceIDs,
            observed.peerKeyChangeDIDs,
            observed.hasLocalConversationRow
          )
        },
        onChange: { [weak self] _ in
          self?.reconcileContentPresentation()
        }
      )

      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = (
            state.spacesEligibility,
            state.mlsSyncIncompleteConversationIDs,
            state.mlsCoordinator?.lastChangeEvent,
            state.mlsCoordinator?.securityEventRevision
          )
        },
        onChange: { [weak self] state in
          guard let self else { return }
          self.observeCoordinatorIfNeeded(state.mlsCoordinator)
          self.controller.handleCoordinatorChangeEvent(
            state.mlsCoordinator?.lastChangeEvent,
            appState: state
          )
          self.controller.syncSecurityAlerts(
            from: state.mlsCoordinator,
            currentUserDID: state.userDID
          )
          self.reconcileContentPresentation()
        }
      )
      self.observeCoordinatorIfNeeded(self.appState.mlsCoordinator)

      self.voiceObserver = UIKitStateObserver(
        observing: self.voiceSender,
        tracking: { sender in
          _ = (
            sender.voiceMode,
            sender.voicePreviewURL,
            sender.recordingDuration,
            sender.isUploading,
            sender.voiceError
          )
        },
        onChange: { [weak self] _ in
          self?.updateComposer()
        }
      )

      self.shareStoreObserver = UIKitStateObserver(
        observing: PendingChatShareStore.shared,
        tracking: { store in _ = store.revision },
        onChange: { [weak self] _ in self?.consumePendingShareIfNeeded() }
      )

      self.sceneObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { context in
          _ = (context.isInvalidated, context.navigationManager.currentTabIndex)
        },
        onChange: { [weak self] context in
          guard let self else { return }
          if context.isInvalidated {
            self.shareAwaitingReplacement = nil
          }
          self.controller.handleChatTabActiveChange(self.isChatTabActive)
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
          let newPhase = environment.scenePhase
          if newPhase != self.lastScenePhase {
            self.lastScenePhase = newPhase
            self.controller.handleScenePhaseChange(
              newPhase,
              isChatTabActive: self.isChatTabActive,
              appState: self.appState
            )
            if newPhase == .active {
              self.consumePendingChatDraft()
            }
          }
        }
      )

      self.draftHandoffToken = NotificationCenter.default.addObserver(
        forName: ChatDraftHandoff.didStoreDraft,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.consumePendingChatDraft() }
      }

      self.openInfoToken = NotificationCenter.default.addObserver(
        forName: Notification.Name("MLSOpenConversationInfo"),
        object: nil,
        queue: .main
      ) { [weak self] note in
        MainActor.assumeIsolated {
          guard let self, let targetID = note.object as? String, targetID == self.conversationId else {
            return
          }
          self.presentGroupInfoSheet()
        }
      }

      self.defaultsToken = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.smartReplyPreferenceRevision &+= 1
          self?.updateComposer()
        }
      }
    }

    private func observeCoordinatorIfNeeded(_ coordinator: MLSClientCoordinator?) {
      self.coordinatorObserver?.stopObserving()
      guard let coordinator else {
        self.coordinatorObserver = nil
        return
      }
      self.coordinatorObserver = UIKitStateObserver(
        observing: coordinator,
        tracking: { observed in
          _ = (observed.lastChangeEvent, observed.securityEventRevision)
        },
        onChange: { [weak self] observed in
          guard let self else { return }
          self.controller.handleCoordinatorChangeEvent(observed.lastChangeEvent, appState: self.appState)
          self.controller.syncSecurityAlerts(
            from: observed,
            currentUserDID: self.appState.userDID
          )
        }
      )
    }

    private func observeDataSource(_ dataSource: MLSConversationDataSource) {
      self.dataSourceObserver?.stopObserving()
      self.dataSourceObserver = UIKitStateObserver(
        observing: dataSource,
        tracking: { source in
          _ = (
            source.messages.count,
            source.isLoading,
            source.isPendingRequest,
            source.hasResolvedConsent,
            source.isRemovedFromGroup,
            source.isWaitingForGroupMembers,
            source.conversationRecoveryState,
            source.leavePresentation,
            source.attachedEmbed,
            source.replyTarget?.id,
            source.composerPlaceholder
          )
        },
        onChange: { [weak self] _ in
          self?.refreshAllUIState()
        }
      )
    }

    private func stopObservers() {
      self.controllerObserver?.stopObserving()
      self.dataSourceObserver?.stopObserving()
      self.appStateObserver?.stopObserving()
      self.voiceObserver?.stopObserving()
      self.shareStoreObserver?.stopObserving()
      self.sceneObserver?.stopObserving()
      self.shellEnvironmentObserver?.stopObserving()
      self.coordinatorObserver?.stopObserving()
    }

    // MARK: - UI State Sync

    private func refreshAllUIState() {
      self.configureShellNavigationItem(self.shellNavigationItem)
      guard let dataSource = self.controller.dataSource else { return }
      self.emptyState.isVisible = self.shouldShowEmptyCompanion(for: dataSource)
      self.bannerState.isUploading = (self.imageSender?.isUploading == true)
      self.bannerState.syncIncomplete = self.appState.mlsSyncIncompleteConversationIDs.contains(
        self.conversationId
      )
      self.bannerState.revision &+= 1
      self.updateTopBannerInset()

      if !self.showsComposer {
        self.voiceSender.cancelOrDiscard()
        self.editSession.cancel()
      }
      self.updateComposer()
    }

    private func shouldShowEmptyCompanion(for dataSource: MLSConversationDataSource) -> Bool {
      dataSource.messages.isEmpty
        && !dataSource.isLoading
        && !dataSource.isPendingRequest
        && dataSource.hasResolvedConsent
        && self.controller.hasLocalConversationRow
        && !MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(self.conversationId)
        && self.controller.pendingCreationStatus == nil
        && !self.appState.mlsSyncIncompleteConversationIDs.contains(self.conversationId)
        && !SendBlockedNotice.hidesComposer(
          for: dataSource.conversationRecoveryState,
          leave: dataSource.leavePresentation
        )
        && MLSSoloGroupInviteBannerStore.shared.link(for: self.conversationId) == nil
    }

    private func updateTopBannerInset() {
      guard let chatVC = self.collectionViewController else { return }
      guard let bannersHost = self.topBannersHostController,
        let dataSource = self.controller.dataSource,
        MLSTopBannersView.hasAnyBanner(
          conversationId: self.conversationId,
          controller: self.controller,
          dataSource: dataSource,
          state: self.bannerState,
          syncIncomplete: self.appState.mlsSyncIncompleteConversationIDs.contains(self.conversationId)
        )
      else {
        self.topBannersHostController?.view.isHidden = true
        chatVC.updateTranscriptTopInset(ChatConversationHeaderMetrics.overhang)
        return
      }
      bannersHost.view.isHidden = false
      let width = self.view.bounds.width
      guard width > 0 else {
        chatVC.updateTranscriptTopInset(ChatConversationHeaderMetrics.overhang)
        return
      }
      bannersHost.view.invalidateIntrinsicContentSize()
      let measuredHeight = bannersHost.view.systemLayoutSizeFitting(
        CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
      chatVC.updateTranscriptTopInset(max(ChatConversationHeaderMetrics.overhang, measuredHeight))
    }

    // MARK: - Composer Configuration

    private func updateComposer() {
      guard let chatVC = self.collectionViewController,
        let dataSource = self.controller.dataSource
      else { return }
      chatVC.updateComposer(config: self.makeComposerConfig(for: dataSource))
    }

    private func makeComposerConfig(for dataSource: MLSConversationDataSource) -> InlineComposerConfig? {
      guard dataSource.hasResolvedConsent, !dataSource.isPendingRequest else { return nil }
      guard self.showsComposer else {
        return InlineComposerConfig(
          unavailableReason: dataSource.composerPlaceholder,
          onSend: { _ in },
          onAttachTapped: {}
        )
      }
      return InlineComposerConfig(
        capabilities: .encrypted,
        placeholderText: dataSource.composerPlaceholder,
        isSendBlocked: dataSource.isSendBlockedByRecovery
          || dataSource.isWaitingForGroupMembers
          || self.voiceSender.isUploading
          || (self.imageSender?.isUploading == true),
        onSend: { [weak self, weak dataSource] text in
          guard let self, let dataSource else { return }
          if let messageToEdit = self.editSession.prepareSubmission(draftText: text) {
            Task { @MainActor [weak self] in
              let succeeded = await dataSource.editMessage(
                messageID: messageToEdit.id,
                newText: text
              )
              self?.editSession.finish(succeeded: succeeded)
            }
          } else {
            self.embedPreviewUIImage = nil
            Task { @MainActor in
              await dataSource.sendMessage(text: text)
            }
          }
        },
        onAttachTapped: { [weak dataSource] in
          dataSource?.warmSendServiceAuthIfNeeded()
        },
        onFocus: { [weak dataSource] in
          dataSource?.warmSendServiceAuthIfNeeded()
        },
        onTypingChanged: { [weak dataSource] isTyping in
          if isTyping { dataSource?.warmSendServiceAuthIfNeeded() }
        },
        onPhotoPicker: { [weak self, weak dataSource] in
          guard let self, self.showsComposer else { return }
          dataSource?.warmSendServiceAuthIfNeeded()
          self.presentPhotoPicker()
        },
        onGifPicker: { [weak self, weak dataSource] in
          guard let self, self.showsComposer else { return }
          dataSource?.warmSendServiceAuthIfNeeded()
          self.presentGifPicker()
        },
        onPostPicker: { [weak self, weak dataSource] in
          guard let self, self.showsComposer else { return }
          dataSource?.warmSendServiceAuthIfNeeded()
          self.presentPostPicker()
        },
        onPasteImage: { [weak self, weak dataSource] data in
          guard let self, self.showsComposer else { return }
          dataSource?.warmSendServiceAuthIfNeeded()
          self.attachImage { sender in
            await sender.processImage(
              data: data,
              convoId: self.conversationId,
              coordinator: self.appState.mlsCoordinator
            )
          }
        },
        attachment: self.composerAttachment(for: dataSource.attachedEmbed),
        onEmbedRemoved: { [weak self, weak dataSource] in
          dataSource?.attachedEmbed = nil
          self?.embedPreviewUIImage = nil
        },
        reply: dataSource.replyTarget.map {
          ChatComposerReply(
            senderName: $0.senderDisplayName,
            text: dataSource.replyPreviewText(for: $0)
          )
        },
        onCancelReply: { [weak dataSource] in
          dataSource?.replyTarget = nil
        },
        draftKey: ChatComposerDraftKey(
          accountDID: self.appState.userDID,
          conversationID: self.conversationId
        ),
        voiceMode: self.voiceSender.voiceMode,
        voicePreviewURL: self.voiceSender.voicePreviewURL,
        voiceRecordingDuration: self.voiceSender.recordingDuration,
        onVoiceRecordingStarted: { [weak self, weak dataSource] in
          guard let self, let dataSource, self.showsComposer, !dataSource.isSendBlockedByRecovery else {
            return
          }
          dataSource.warmSendServiceAuthIfNeeded()
          self.voiceSender.startRecording()
        },
        onVoiceRecordingLocked: { [weak self] in
          self?.voiceSender.lockRecording()
        },
        onVoiceRecordingStopped: { [weak self] in
          guard let self else { return }
          Task { @MainActor in await self.voiceSender.stopRecordingToPreview() }
        },
        onVoiceRecordingCancelled: { [weak self] in
          self?.voiceSender.cancelOrDiscard()
        },
        onVoicePreviewSend: { [weak self, weak dataSource] in
          guard let self, let dataSource else { return }
          Task { @MainActor in
            if let audioEmbed = await self.voiceSender.sendPreview(
              convoId: self.conversationId,
              coordinator: self.appState.mlsCoordinator
            ) {
              await dataSource.sendVoiceMessage(audioEmbed)
            } else {
              let message =
                self.voiceSender.voiceError
                ?? String(
                  localized: "Your voice message couldn’t be sent. Try again.",
                  comment: "Fallback alert message when sending an encrypted voice message fails"
                )
              self.presentSimpleAlert(
                title: String(
                  localized: "Couldn’t Send Voice Message",
                  comment: "Alert title when sending voice message fails"
                ),
                message: message
              )
            }
          }
        },
        onVoicePreviewDiscard: { [weak self] in
          self?.voiceSender.cancelOrDiscard()
        },
        isEditMode: self.editSession.message != nil,
        editMessageText: self.editSession.draftText,
        onCancelEdit: { [weak self] in
          self?.editSession.cancel()
        },
        prefillText: self.pendingDraftText,
        onPrefillApplied: { [weak self] in
          self?.pendingDraftText = nil
        },
        hintMessage: self.voiceSender.voiceError,
        onHintShown: { [weak self] in
          Task { @MainActor in self?.voiceSender.voiceError = nil }
        },
        smartReply: self.smartReplyInEncryptedChats
          ? ChatSmartReplyConversation(threadID: self.conversationId, selfIDs: [self.appState.userDID])
          : nil
      )
    }

    private func composerAttachment(for embed: MLSEmbedData?) -> ChatComposerAttachment? {
      switch embed {
      case .image: return ChatComposerAttachment(kind: .photo, thumbnail: self.embedPreviewUIImage)
      case .gif: return ChatComposerAttachment(kind: .gif, thumbnail: self.embedPreviewUIImage)
      case .post: return ChatComposerAttachment(kind: .post, thumbnail: self.embedPreviewUIImage)
      case .audio: return ChatComposerAttachment(kind: .voice)
      case .link, .groupInvitation, .unknown:
        return ChatComposerAttachment(kind: .post, thumbnail: self.embedPreviewUIImage)
      case nil: return nil
      }
    }

    private func attachImage(_ process: @escaping @MainActor (MLSImageSender) async -> MLSImageEmbed?) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        if self.imageSender == nil {
          self.imageSender = MLSImageSender(
            client: self.appState.client,
            coordinator: self.appState.mlsCoordinator
          )
        }
        guard let sender = self.imageSender else { return }
        self.refreshAllUIState()
        if let embed = await process(sender) {
          self.controller.dataSource?.attachedEmbed = .image(embed)
          self.embedPreviewUIImage = sender.lastPreviewImage
        } else {
          let message =
            sender.uploadError
            ?? String(
              localized: "Could not attach image. Please try again.",
              comment: "Fallback alert message when encrypting or uploading an MLS chat image fails"
            )
          self.presentSimpleAlert(
            title: String(
              localized: "Couldn’t Attach Image",
              comment: "Alert title when image attachment fails"
            ),
            message: message
          )
        }
        self.refreshAllUIState()
      }
    }

    // MARK: - Navigation Chrome

    private var nonSelfParticipantDIDs: [String] {
      self.controller.nonSelfParticipantDIDs(currentUserDID: self.appState.userDID)
    }

    private var headerTitle: String {
      self.controller.displayTitle(
        currentUserDID: self.appState.userDID,
        fallback: String(
          localized: "Encrypted Chat",
          comment: "Fallback navigation title for an unnamed MLS encrypted chat"
        )
      )
    }

    private var headerParticipants: [MLSParticipantViewModel] {
      self.controller.nonSelfParticipants(currentUserDID: self.appState.userDID)
    }

    private func updateHeaderView(on navigationItem: UINavigationItem) {
      let participants = self.headerParticipants
      let title = self.headerTitle
      let userDID = self.appState.userDID
      let headerView = AnyView(
        ChatConversationHeader(
          title: title,
          isEncrypted: true,
          onTap: { [weak self] in
            self?.presentGroupInfoSheet()
          }
        ) {
          if participants.count == 1, let peer = participants.first {
            CatbirdAvatar(
              url: peer.avatarURL,
              displayName: peer.displayName,
              handle: peer.handle,
              size: ChatConversationHeaderMetrics.avatarSize,
              did: peer.id
            )
          } else {
            MLSGroupAvatarView(
              participants: participants,
              size: ChatConversationHeaderMetrics.avatarSize,
              currentUserDID: userDID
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
      let infoAction = UIAction(
        title: String(localized: "Chat Info & Metadata", comment: "MLS menu item to open chat info"),
        image: UIImage(systemName: "info.circle")
      ) { [weak self] _ in
        self?.presentGroupInfoSheet()
      }

      var primaryActions: [UIMenuElement] = [infoAction]
      let participants = self.headerParticipants
      if participants.count == 1, let peer = participants.first {
        primaryActions.append(
          UIAction(
            title: String(localized: "Start Group with @\(peer.handle)…", comment: "Start MLS group with peer"),
            image: UIImage(systemName: "person.3.fill")
          ) { [weak self] _ in
            self?.presentStartGroupSheet(prefill: EncryptedGroupPrefill(participants: [peer]))
          }
        )
      }
      primaryActions.append(
        UIAction(
          title: String(localized: "Encrypted Chat Backups", comment: "Open Labyrinth backups"),
          image: UIImage(systemName: "key.shield")
        ) { [weak self] _ in
          self?.presentLabyrinthSettings()
        }
      )

      let moderationMenu = self.makeModerationMenu()
      let leaveAction = UIAction(
        title: String(localized: "Leave Conversation", comment: "Leave encrypted conversation"),
        image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
        attributes: .destructive
      ) { [weak self] _ in
        self?.presentLeaveConfirmationAlert()
      }

      let item = UIBarButtonItem(
        title: String(localized: "More", comment: "MLS conversation menu"),
        image: UIImage(systemName: "ellipsis"),
        menu: UIMenu(children: [
          UIMenu(options: .displayInline, children: primaryActions),
          UIMenu(options: .displayInline, children: moderationMenu),
          UIMenu(options: .displayInline, children: [leaveAction])
        ])
      )
      item.accessibilityIdentifier = "mlsConversation.menu"
      navigationItem.rightBarButtonItem = item
    }

    private func makeModerationMenu() -> [UIMenuElement] {
      let participants = self.nonSelfParticipantDIDs
      if participants.count == 1, let peerDID = participants.first {
        let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
          MLSProfileEnricher.canonicalDID(peerDID)
        ]
        let handleLabel = profile.map { "@\($0.handle)" }
        let displayName = profile?.displayName ?? handleLabel ?? peerDID
        let report = UIAction(
          title: String(localized: "Report Account…", comment: "Report MLS peer account"),
          image: UIImage(systemName: "exclamationmark.bubble")
        ) { [weak self] _ in
          self?.presentReportSheet(
            did: peerDID,
            handle: profile?.handle,
            displayName: displayName,
            messageId: nil
          )
        }
        let block = UIAction(
          title: String(localized: "Block Account…", comment: "Block MLS peer account"),
          image: UIImage(systemName: "hand.raised"),
          attributes: .destructive
        ) { [weak self] _ in
          self?.presentBlockSheet(
            did: peerDID,
            handle: profile?.handle,
            displayName: profile?.displayName
          )
        }
        return [report, block]
      } else if participants.count > 1 {
        let reportActions = participants.map { peerDID in
          let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
            MLSProfileEnricher.canonicalDID(peerDID)
          ]
          let handleLabel = profile.map { "@\($0.handle)" }
          let label = profile?.displayName ?? handleLabel ?? peerDID
          return UIAction(title: label) { [weak self] _ in
            self?.presentReportSheet(
              did: peerDID,
              handle: profile?.handle,
              displayName: label,
              messageId: nil
            )
          }
        }
        let blockActions = participants.map { peerDID in
          let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
            MLSProfileEnricher.canonicalDID(peerDID)
          ]
          let handleLabel = profile.map { "@\($0.handle)" }
          let label = profile?.displayName ?? handleLabel ?? peerDID
          return UIAction(title: label, attributes: .destructive) { [weak self] _ in
            self?.presentBlockSheet(
              did: peerDID,
              handle: profile?.handle,
              displayName: profile?.displayName
            )
          }
        }
        return [
          UIMenu(
            title: String(localized: "Report Participant…", comment: "Submenu to report group participant"),
            image: UIImage(systemName: "exclamationmark.bubble"),
            children: reportActions
          ),
          UIMenu(
            title: String(localized: "Block Participant…", comment: "Submenu to block group participant"),
            image: UIImage(systemName: "hand.raised"),
            children: blockActions
          )
        ]
      } else {
        return [
          UIAction(
            title: String(localized: "Report or Block Participant…", comment: "Open info to moderate"),
            image: UIImage(systemName: "hand.raised")
          ) { [weak self] _ in
            self?.presentGroupInfoSheet()
          }
        ]
      }
    }

    // MARK: - Pickers, Sheets & Alerts

    private func presentPhotoPicker() {
      var configuration = PHPickerConfiguration(photoLibrary: .shared())
      configuration.filter = .images
      configuration.selectionLimit = 1
      let picker = PHPickerViewController(configuration: configuration)
      picker.delegate = self
      self.present(picker, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      picker.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled)
      guard let provider = results.first?.itemProvider,
        provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
      else { return }
      provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
        guard let data else { return }
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.attachImage { sender in
            await sender.processImage(
              data: data,
              convoId: self.conversationId,
              coordinator: self.appState.mlsCoordinator
            )
          }
        }
      }
    }

    private func presentGifPicker() {
      let sheet = GifPickerView { [weak self] gif in
        guard let self else { return }
        self.controller.attachGIF(gif)
        self.embedPreviewUIImage = nil
      }
      self.presentHostedSheet(sheet)
    }

    private func presentPostPicker() {
      let sheet = MLSPostPickerView { [weak self] post in
        guard let self else { return }
        self.controller.attachPost(post)
        self.embedPreviewUIImage = nil
      }
      self.presentHostedSheet(sheet)
    }

    private func presentEmojiPicker(for messageID: String) {
      let sheet = EmojiKitPickerSheet(title: "Emoji") { [weak self] emoji in
        self?.controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
      }
      self.presentHostedSheet(sheet, detents: [.medium(), .large()])
    }

    private func presentGroupInfoSheet() {
      self.controller.syncMuteState(userDID: self.appState.userDID)
      let sheet = MLSConversationInfoHostSheet(
        conversationId: self.conversationId,
        appState: self.appState,
        controller: self.controller,
        onSelectMember: { [weak self] member in
          guard let self else { return }
          self.presentedViewController?.dismiss(animated: true) {
            self.sceneContext.navigationManager.navigate(
              to: .profile(member.id),
              in: AppNavigationManager.chatTabIndex
            )
          }
        },
        onAddMembers: { [weak self] in
          guard let self else { return }
          self.presentedViewController?.dismiss(animated: true) {
            self.presentAddMembersSheet()
          }
        },
        onStartGroup: { [weak self] peer in
          guard let self else { return }
          self.presentedViewController?.dismiss(animated: true) {
            self.presentStartGroupSheet(prefill: EncryptedGroupPrefill(participants: [peer]))
          }
        },
        onReport: { [weak self] member in
          guard let self else { return }
          self.presentedViewController?.dismiss(animated: true) {
            self.presentReportSheet(
              did: member.id,
              handle: member.handle,
              displayName: MLSConversationInfoSheet<EmptyView>.name(of: member),
              messageId: nil
            )
          }
        },
        onBlock: { [weak self] member in
          guard let self else { return }
          self.presentedViewController?.dismiss(animated: true) {
            self.presentBlockSheet(
              did: member.id,
              handle: member.handle,
              displayName: MLSConversationInfoSheet<EmptyView>.name(of: member)
            )
          }
        },
        onLeave: { [weak self] in
          guard let self else { return }
          self.presentedViewController?.dismiss(animated: true) {
            Task { @MainActor in await self.leaveCurrentConversation() }
          }
        },
        onDone: { [weak self] in
          self?.presentedViewController?.dismiss(animated: true)
        }
      )
      self.presentHostedSheet(sheet)
    }

    private func presentAddMembersSheet() {
      let existing = Set(
        self.controller.memberDIDs.map { MLSProfileEnricher.canonicalDID($0) }
          + [MLSProfileEnricher.canonicalDID(self.appState.userDID)]
      )
      let sheet = MLSAddGroupMembersSheet(
        conversationId: self.conversationId,
        groupTitle: self.controller.groupTitle
          ?? String(
            localized: "Encrypted Group",
            comment: "Fallback title when adding members to an encrypted group"
          ),
        existingMemberDIDs: existing,
        onMembersUpdated: { [weak self] in
          guard let self else { return }
          await self.controller.refreshMetadata(appState: self.appState)
          await self.appState.loadMLSConversations()
        }
      )
      self.presentHostedSheet(sheet)
    }

    private func presentStartGroupSheet(prefill: EncryptedGroupPrefill) {
      let sheet = NewConversationView(initialGroupPrefill: prefill)
        .platformAgeProtected(.groupMessaging)
      self.presentHostedSheet(sheet)
    }

    private func presentSoloDMShareSheet(inviteLink: MLSInviteRoutingLink) {
      let sheet = MLSSoloSendViaBlueskySheet(
        groupTitle: self.controller.groupTitle
          ?? String(
            localized: "New Group",
            comment: "Fallback title when sharing solo group invite via Bluesky DM"
          ),
        inviteLink: inviteLink
      )
      self.presentHostedSheet(sheet)
    }

    private func presentChatCheckupSheet() {
      let sheet = NavigationStack {
        ChatCheckupView()
          .catbirdSheetToolbar(
            cancelTitle: "Done",
            onCancel: { [weak self] in
              self?.presentedViewController?.dismiss(animated: true)
            }
          )
      }
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      self.presentHostedSheet(sheet)
    }

    private func presentJoinRequestsSheet() {
      let controller = self.controller
      let sheet = NavigationStack {
        MLSJoinRequestsQueueView(
          conversationId: self.conversationId,
          requests: Binding(
            get: { controller.joinRequests },
            set: { controller.joinRequests = $0 }
          ),
          onRefresh: { [weak self] in
            guard let self else { return }
            await self.controller.refreshInviteLinksAndRequests(appState: self.appState)
          }
        )
        .catbirdSheetToolbar(
          cancelTitle: "Done",
          onCancel: { [weak self] in
            self?.presentedViewController?.dismiss(animated: true)
          }
        )
      }
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      self.presentHostedSheet(sheet)
    }

    private func presentLabyrinthSettings() {
      let sheet = NavigationStack {
        LabyrinthSettingsAndRestoreView(
          coordinator: self.appState.mlsCoordinator,
          currentDeviceId: self.appState.resolvedMLSDeviceID()
        )
        .id(self.appState.mlsCoordinator?.accountDidHash)
        .catbirdSheetToolbar(
          onCancel: { [weak self] in
            self?.presentedViewController?.dismiss(animated: true)
          }
        )
      }
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      self.presentHostedSheet(sheet)
    }

    private func presentDeviceManagementSheet() {
      let sheet = NavigationStack {
        DeviceManagementView(showsModalDoneButton: true)
      }
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      self.presentHostedSheet(sheet)
    }

    private func presentPeerRepinSheet(peerDID: String) {
      let target = MLSPeerRepinTarget(
        peerDID: peerDID,
        displayName: self.controller.peerDisplayName(for: peerDID)
      )
      let sheet = MLSPeerRepinSheet(
        target: target,
        coordinator: self.appState.mlsCoordinator
      ) { [weak self] repinnedDID in
        self?.controller.markPeerRepinned(repinnedDID)
      }
      self.presentHostedSheet(sheet)
    }

    private func handleReportMessage(_ message: MLSMessageAdapter) {
      let rootDID = MLSCredentialBinding.credentialRootDID(message.senderID)
      let resolvedDID = rootDID.isEmpty ? message.senderID : rootDID
      guard !MLSCredentialBinding.isSameAccount(resolvedDID, as: self.appState.userDID) else { return }
      let profile = self.controller.dataSource?.enrichedProfilesSnapshot[
        MLSProfileEnricher.canonicalDID(resolvedDID)
      ]
      self.presentReportSheet(
        did: resolvedDID,
        handle: profile?.handle,
        displayName: message.senderDisplayName ?? profile?.displayName ?? resolvedDID,
        messageId: message.id
      )
    }

    private func presentReportSheet(
      did: String,
      handle: String?,
      displayName: String,
      messageId: String?
    ) {
      let sheet = MLSReportSpamSheet(
        conversationId: self.conversationId,
        reportedDid: did,
        reportedDisplayName: displayName,
        messageId: messageId
      )
      self.presentHostedSheet(sheet)
    }

    private func presentBlockSheet(did: String, handle: String?, displayName: String?) {
      let sheet = BlockChatSenderSheet(
        senderDid: did,
        senderHandle: handle,
        senderDisplayName: displayName,
        conversationId: self.conversationId,
        onBlocked: { [weak self] in
          guard let self else { return }
          NotificationCenter.default.post(
            name: Notification.Name("MLSConversationLeft"),
            object: self.conversationId
          )
          self.dismissOrPopSelf()
        }
      )
      self.presentHostedSheet(sheet)
    }

    private func presentDeleteForMeAlert(messageID: String) {
      let explanation: String =
        if self.controller.historyBackupEnabled == false {
          String(
            localized:
              "This erases the message and its attachments from this device. Others in the conversation will still have it.",
            comment: "Delete for Me confirmation body when history backup is off"
          )
        } else {
          String(
            localized:
              "This erases the message and its attachments from all your devices. Others in the conversation will still have it.",
            comment: "Delete for Me confirmation body when history backup is on"
          )
        }
      let alert = UIAlertController(
        title: String(localized: "Delete for Me?", comment: "Alert title confirming MLS local delete"),
        message: explanation,
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
          guard let dataSource = self?.controller.dataSource else { return }
          Task { @MainActor in
            await dataSource.deleteMessageForMe(messageID: messageID)
          }
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentLeaveConfirmationAlert() {
      let alert = UIAlertController(
        title: String(
          localized: "Leave Encrypted Conversation?",
          comment: "Alert title confirming leaving an encrypted conversation"
        ),
        message: String(
          localized: "You will stop receiving new encrypted messages in this conversation on this account.",
          comment: "Alert body confirming leaving an encrypted conversation"
        ),
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: String(localized: "Leave"), style: .destructive) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in await self.leaveCurrentConversation() }
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentReplaceShareAlert() {
      let alert = UIAlertController(
        title: String(localized: "Replace Shared Post?", comment: "Alert title replacing attached post"),
        message: String(
          localized: "Your message already has an attachment. Your typed text will be kept.",
          comment: "Alert body replacing attached post"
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
              convoId: self.conversationId,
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

    private func presentSimpleAlert(title: String, message: String) {
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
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

    // MARK: - Pending Share, Draft & Leave Helpers

    private func consumePendingShareIfNeeded() {
      guard self.isCurrentScene,
        let dataSource = self.controller.dataSource,
        let pending = PendingChatShareStore.shared.peek(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.sceneContext.accountDID,
          convoId: self.conversationId
        )
      else { return }
      if dataSource.attachedEmbed != nil {
        self.shareAwaitingReplacement = pending
        self.presentReplaceShareAlert()
        return
      }
      self.applyPendingShare(pending)
    }

    private func applyPendingShare(_ pending: PendingChatShare) {
      guard self.isCurrentScene,
        let dataSource = self.controller.dataSource,
        let owned = PendingChatShareStore.shared.consume(
          sceneID: self.sceneContext.sceneID,
          accountDID: self.sceneContext.accountDID,
          convoId: self.conversationId,
          expectedID: pending.id
        )
      else { return }
      dataSource.attachedEmbed = .post(owned.resolvedMLSPostEmbed())
      self.embedPreviewUIImage = nil
    }

    private func consumePendingChatDraft() {
      let account = self.appState.userDID
      guard !account.isEmpty else { return }
      guard
        let draft = try? ChatDraftHandoff.shared.consumeDurably(
          for: self.conversationId,
          accountDID: account
        ), !draft.isEmpty
      else { return }
      self.pendingDraftText = draft
      self.updateComposer()
    }

    private func leaveCurrentConversation() async {
      if await self.controller.leaveCurrentConversation(appState: self.appState) {
        self.dismissOrPopSelf()
      } else if self.controller.groupInfoError != nil {
        self.presentGroupInfoSheet()
      }
    }

    private func cancelPendingCreation() async {
      if await self.controller.cancelPendingCreation(appState: self.appState) {
        self.dismissOrPopSelf()
      }
    }

    private func dismissOrPopSelf() {
      if (self.navigationController?.viewControllers.count ?? 0) > 1 {
        self.navigationController?.popViewController(animated: true)
      } else {
        self.sceneContext.navigationManager.requestChatRoot()
      }
    }

    private func showUnsendStatus(_ status: MLSUnsendStatus) {
      self.unsendDismissTask?.cancel()
      self.unsendState.status = status
      self.unsendDismissTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(3.5))
        guard !Task.isCancelled else { return }
        self?.unsendState.status = nil
      }
    }

    private func dismissUnsendStatus() {
      self.unsendDismissTask?.cancel()
      self.unsendDismissTask = nil
      self.unsendState.status = nil
    }

    private func applyThemeBackground(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }
  }

  // MARK: - Supporting Views & State

  private struct MLSRequestGateResolvedProbe: View {
    let onResolved: () -> Void
    var body: some View {
      Color.clear
        .onAppear(perform: self.onResolved)
    }
  }

  @MainActor
  @Observable
  private final class MLSEmptyCompanionUIState {
    var isVisible = false
  }

  private struct MLSEmptyCompanionOverlayView: View {
    let state: MLSEmptyCompanionUIState

    var body: some View {
      if self.state.isVisible {
        CatbirdEmptyState(
          "Say Hello",
          message: "Messages are end-to-end encrypted.",
          mood: .curious
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private enum MLSUnsendStatus {
    case unsent
    case failed

    var message: LocalizedStringResource {
      switch self {
      case .unsent:
        return LocalizedStringResource(
          "Message unsent for everyone.",
          comment: "Status banner when an encrypted message is successfully unsent"
        )
      case .failed:
        return LocalizedStringResource(
          "Message could not be unsent. Try again.",
          comment: "Status banner when unsending an encrypted message fails"
        )
      }
    }

    var systemImage: String {
      switch self {
      case .unsent: return "checkmark.circle.fill"
      case .failed: return "exclamationmark.triangle.fill"
      }
    }
  }

  @MainActor
  @Observable
  private final class MLSUnsendStatusUIState {
    var status: MLSUnsendStatus?
  }

  private struct MLSUnsendStatusPillView: View {
    @Environment(\.catbirdTheme) private var theme
    let state: MLSUnsendStatusUIState
    let onDismiss: () -> Void

    var body: some View {
      if let status = self.state.status {
        HStack(spacing: Space.sm) {
          Label {
            Text(status.message)
          } icon: {
            Image(systemName: status.systemImage)
              .foregroundStyle(
                status == .failed ? self.theme.semantic(.danger) : self.theme.semantic(.success)
              )
          }
          .appFont(AppTextRole.footnote)

          Button(action: self.onDismiss) {
            Image(systemName: "xmark")
              .appFont(AppTextRole.caption2.weight(.semibold))
              .foregroundStyle(self.theme.text(.secondary))
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            Text(
              "Dismiss status",
              comment: "Accessibility label for dismissing the unsend confirmation pill"
            )
          )
        }
        .padding(.leading, Space.md)
        .padding(.trailing, Space.xs)
        .catbirdGlass(.regular, in: Capsule())
        .accessibilityLabel(Text(status.message))
        .accessibilityIdentifier("mls-unsend-status")
        .transition(.opacity)
      }
    }
  }

  @MainActor
  @Observable
  private final class MLSBannerUIState {
    var isUploading = false
    var syncIncomplete = false
    var revision = 0
  }

  private struct MLSTopBannersView: View {
    @Environment(AppState.self) private var appState
    let conversationId: String
    @Bindable var controller: MLSConversationDetailController
    let state: MLSBannerUIState
    let onReviewDevices: () -> Void
    let onReviewPeerKey: (String) -> Void
    let onSendSoloViaBluesky: (MLSInviteRoutingLink) -> Void
    let onInvitePeople: () -> Void
    let onOpenJoinRequests: () -> Void
    let onCancelPendingCreation: () -> Void
    let onOpenChatCheckup: () -> Void

    static func hasAnyBanner(
      conversationId: String,
      controller: MLSConversationDetailController,
      dataSource: MLSConversationDataSource,
      state: MLSBannerUIState,
      syncIncomplete: Bool
    ) -> Bool {
      let blockedNotice =
        dataSource.isRemovedFromGroup
        ? nil
        : SendBlockedNotice.notice(
          for: dataSource.conversationRecoveryState,
          leave: dataSource.leavePresentation
        )
      let soloLink = MLSSoloGroupInviteBannerStore.shared.link(for: conversationId)
      let hasSoloInvite = soloLink?.inviteUrl != nil
      let showsWaitingForMembers =
        dataSource.isWaitingForGroupMembers
        && !hasSoloInvite
        && !dataSource.isRemovedFromGroup
        && blockedNotice == nil
      let showsAwaitingWelcome =
        MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(conversationId)
        || (!controller.hasLocalConversationRow
          && !dataSource.isPendingRequest
          && !dataSource.hasResolvedConsent)
      let pendingJoinCount = controller.joinRequests.filter { $0.status == "pending" }.count
      let showsPendingJoinRequests = controller.isInviteLinkAdmin && pendingJoinCount > 0
      let showsSecurityBanners =
        !controller.unexpectedOwnLeafDeviceIDs.isEmpty || !controller.peerKeyChangeDIDs.isEmpty

      return dataSource.isRemovedFromGroup
        || showsSecurityBanners
        || blockedNotice != nil
        || hasSoloInvite
        || showsWaitingForMembers
        || showsAwaitingWelcome
        || showsPendingJoinRequests
        || controller.pendingCreationStatus != nil
        || controller.groupInfoError != nil
        || state.isUploading
        || syncIncomplete
    }

    var body: some View {
      let _ = self.state.revision
      if let dataSource = self.controller.dataSource {
        let blockedNotice =
          dataSource.isRemovedFromGroup
          ? nil
          : SendBlockedNotice.notice(
            for: dataSource.conversationRecoveryState,
            leave: dataSource.leavePresentation
          )
        let soloLink = MLSSoloGroupInviteBannerStore.shared.link(for: self.conversationId)
        let hasSoloInvite = soloLink?.inviteUrl != nil
        let showsWaitingForMembers =
          dataSource.isWaitingForGroupMembers
          && !hasSoloInvite
          && !dataSource.isRemovedFromGroup
          && blockedNotice == nil
        let showsAwaitingWelcome =
          MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(self.conversationId)
          || (!self.controller.hasLocalConversationRow
            && !dataSource.isPendingRequest
            && !dataSource.hasResolvedConsent)
        let pendingJoinCount = self.controller.joinRequests.filter { $0.status == "pending" }.count
        let showsPendingJoinRequests = self.controller.isInviteLinkAdmin && pendingJoinCount > 0
        let showsSecurityBanners =
          !self.controller.unexpectedOwnLeafDeviceIDs.isEmpty
          || !self.controller.peerKeyChangeDIDs.isEmpty

        if Self.hasAnyBanner(
          conversationId: self.conversationId,
          controller: self.controller,
          dataSource: dataSource,
          state: self.state,
          syncIncomplete: self.state.syncIncomplete
        ) {
          VStack(spacing: Space.sm) {
            if showsSecurityBanners {
              MLSConversationSecurityBanners(
                unexpectedOwnLeafDeviceIDs: self.controller.unexpectedOwnLeafDeviceIDs,
                peerKeyChangeDIDs: self.controller.peerKeyChangeDIDs,
                peerDisplayName: { self.controller.peerDisplayName(for: $0) },
                onReviewDevices: self.onReviewDevices,
                onReviewPeerKey: self.onReviewPeerKey
              )
            }
            if dataSource.isRemovedFromGroup {
              CatbirdNotice(
                tone: .warning,
                title: "You Were Removed From This Group",
                message:
                  "You can still read your saved messages here, but you can no longer send messages or receive new ones."
              )
              .accessibilityIdentifier("mls-removed-from-group-banner")
            } else if let blockedNotice {
              CatbirdNotice(
                tone: blockedNotice.offersReset ? .error : .warning,
                title: Text(blockedNotice.title),
                message: Text(blockedNotice.detail)
              )
              .accessibilityIdentifier("mls-send-blocked-banner")
            }
            if let soloLink, let inviteURL = soloLink.inviteUrl {
              MLSSoloGroupInviteHeroBanner(
                groupTitle: self.controller.groupTitle
                  ?? String(localized: "New Group", comment: "Fallback title for solo invite banner"),
                inviteURLString: inviteURL,
                mode: soloLink.mode,
                onCopyFeedback: {
                  self.appState.toastManager.show(
                    ToastItem(
                      message: String(
                        localized: "Invite link copied",
                        comment: "Toast shown when copying solo group invite link"
                      ),
                      icon: "checkmark.circle.fill"
                    )
                  )
                },
                onSendViaBlueskyDM: {
                  if let inviteLink = MLSInviteRoutingLink(soloLink) {
                    self.onSendSoloViaBluesky(inviteLink)
                  }
                },
                onDismiss: {
                  MLSSoloGroupInviteBannerStore.shared.dismiss(for: self.conversationId)
                }
              )
            } else if showsWaitingForMembers {
              VStack(alignment: .leading, spacing: Space.sm) {
                CatbirdNotice(
                  tone: .info,
                  title: Text(
                    "Waiting for Members",
                    comment: "Banner title in an encrypted group before any other member joins"
                  ),
                  message: Text(
                    "Messages can be sent once at least one other person joins this encrypted group.",
                    comment: "Banner body explaining why sending is paused until another member joins"
                  )
                )
                if self.controller.isInviteLinkAdmin {
                  Button(action: self.onInvitePeople) {
                    Label("Invite People", systemImage: "person.badge.plus")
                  }
                  .buttonStyle(.catbird(.tonal, size: .sm))
                  .accessibilityIdentifier("mlsThread.waitingInvitePeople")
                }
              }
              .accessibilityIdentifier("mlsThread.waitingForMembersBanner")
            }
            if showsAwaitingWelcome {
              MLSAwaitingWelcomeBanner(
                groupName: self.controller.groupTitle
                  ?? MLSAwaitingWelcomeBannerStore.shared.awaitingTitle(for: self.conversationId)
                  ?? String(
                    localized: "this group",
                    comment: "Fallback group name in waiting-for-Welcome banner"
                  )
              )
            }
            if showsPendingJoinRequests {
              MLSPendingJoinRequestsPill(pendingCount: pendingJoinCount, onReview: self.onOpenJoinRequests)
            }
            if let pendingCreationStatus = self.controller.pendingCreationStatus {
              MLSPendingGroupCreationBanner(
                status: pendingCreationStatus,
                isBusy: self.controller.isMutatingPendingCreation,
                onRetry: {
                  Task { await self.controller.retryPendingCreation(appState: self.appState) }
                },
                onCancel: self.onCancelPendingCreation
              )
            }
            if let groupInfoError = self.controller.groupInfoError {
              CatbirdNotice(
                tone: .danger,
                message: Text(verbatim: groupInfoError),
                onDismiss: { self.controller.groupInfoError = nil }
              )
            }
            if self.state.isUploading {
              HStack(spacing: Space.xs) {
                ProgressView()
                  .controlSize(.small)
                Text("Encrypting & uploading image…")
                  .appFont(AppTextRole.footnote)
              }
              .padding(.horizontal, Space.sm)
              .padding(.vertical, Space.xs)
              .catbirdGlass(in: Capsule())
              .accessibilityIdentifier("mls-image-uploading-status")
            }
            if self.state.syncIncomplete {
              Button(action: self.onOpenChatCheckup) {
                Label(
                  "Couldn't update this conversation. Tap to check chat.",
                  systemImage: "exclamationmark.arrow.triangle.2.circlepath"
                )
                .appFont(AppTextRole.footnote)
              }
              .buttonStyle(.catbird(.tonal, size: .sm))
              .accessibilityHint(Text("Opens Chat Checkup, which tries again and shows what's wrong."))
              .accessibilityIdentifier("mls-sync-incomplete-status")
            }
          }
          .padding(.top, ChatConversationHeaderMetrics.overhang)
          .padding(.horizontal, Space.md)
          .padding(.bottom, Space.xs)
        }
      }
    }
  }

  private struct MLSConversationInfoHostSheet: View {
    @Environment(AppState.self) private var appState
    let conversationId: String
    let appStateRef: AppState
    @Bindable var controller: MLSConversationDetailController
    let onSelectMember: (MLSParticipantViewModel) -> Void
    let onAddMembers: () -> Void
    let onStartGroup: (MLSParticipantViewModel) -> Void
    let onReport: (MLSParticipantViewModel) -> Void
    let onBlock: (MLSParticipantViewModel) -> Void
    let onLeave: () -> Void
    let onDone: () -> Void

    @State private var confirmingHistoryBackup = false

    init(
      conversationId: String,
      appState: AppState,
      controller: MLSConversationDetailController,
      onSelectMember: @escaping (MLSParticipantViewModel) -> Void,
      onAddMembers: @escaping () -> Void,
      onStartGroup: @escaping (MLSParticipantViewModel) -> Void,
      onReport: @escaping (MLSParticipantViewModel) -> Void,
      onBlock: @escaping (MLSParticipantViewModel) -> Void,
      onLeave: @escaping () -> Void,
      onDone: @escaping () -> Void
    ) {
      self.conversationId = conversationId
      self.appStateRef = appState
      self.controller = controller
      self.onSelectMember = onSelectMember
      self.onAddMembers = onAddMembers
      self.onStartGroup = onStartGroup
      self.onReport = onReport
      self.onBlock = onBlock
      self.onLeave = onLeave
      self.onDone = onDone
    }

    var body: some View {
      let participants = self.controller.nonSelfParticipants(currentUserDID: self.appState.userDID)
      MLSConversationInfoSheet(
        conversationID: self.conversationId,
        members: participants,
        title: self.$controller.groupTitle,
        groupDescription: self.$controller.groupDescription,
        spaceURI: self.controller.spaceURI,
        isMuted: self.controller.isMuted,
        canManageGroup: self.controller.isInviteLinkAdmin,
        errorMessage: self.controller.groupInfoError,
        onToggleMute: { self.controller.toggleMute(appState: self.appState) },
        onSaveDetails: { await self.controller.saveGroupMetadata(appState: self.appState) },
        onSelectMember: self.onSelectMember,
        onAddMembers: self.controller.isInviteLinkAdmin ? self.onAddMembers : nil,
        onStartGroup: self.onStartGroup,
        onReport: self.onReport,
        onBlock: self.onBlock,
        onRemove: { member in
          await self.controller.removeMemberAsAdmin(member.id, appState: self.appState)
        },
        onLeave: self.onLeave,
        onDone: self.onDone
      ) {
        MLSGroupInviteSettingsSection(
          conversationId: self.conversationId,
          groupTitle: self.controller.groupTitle ?? "",
          groupDescription: self.controller.groupDescription,
          inviteLinks: self.$controller.inviteLinks,
          joinRequests: self.$controller.joinRequests,
          isAdmin: self.controller.isInviteLinkAdmin,
          onRefresh: { await self.controller.refreshInviteLinksAndRequests(appState: self.appState) }
        )
        if let historyBackupEnabled = self.controller.historyBackupEnabled {
          Section {
            Toggle(
              "Back Up New Messages",
              isOn: Binding(
                get: { historyBackupEnabled },
                set: { enabled in
                  if enabled {
                    self.confirmingHistoryBackup = true
                  } else {
                    Task { await self.controller.updateHistoryBackup(false, appState: self.appState) }
                  }
                }
              )
            )
            .disabled(self.controller.isUpdatingHistoryBackup)
            .accessibilityIdentifier("chatInfo.historyBackup")
            LabeledContent("This device") {
              Text(
                "Supports this setting",
                comment: "Capability status for this device in group history backup settings"
              )
            }
          } header: {
            Text("Group History Backup")
          } footer: {
            Text(
              "This setting applies to future messages for everyone using a compatible client. Members can still save messages or media. Existing backups and uploaded media remain available."
            )
          }
        }
      }
      .confirmationDialog(
        "Resume Backups for This Group?",
        isPresented: self.$confirmingHistoryBackup,
        titleVisibility: .visible
      ) {
        Button("Resume Group Backups") {
          Task { await self.controller.updateHistoryBackup(true, appState: self.appState) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Members will see this change. Compatible clients can back up new messages again.")
      }
      .task {
        await self.controller.refreshMetadata(appState: self.appState)
      }
    }
  }
#endif
