#if os(iOS)
  import CatbirdMLSCore
  import SwiftUI
  import UIKit

  // MARK: - Gates & Transcript Setup

  extension MLSConversationViewController {
    func evaluateInitialGateState() {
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

    func reconcileContentPresentation() {
      if let eligibility = self.appState.spacesEligibility, !eligibility.eligible {
        self.presentSpacesEligibilityGate(eligibility)
        return
      }
      if !MLSConversationIdentityBoundary.isCanonicalStableID(self.conversationId) {
        self.presentInvalidIdentifierState()
        return
      }
      self.contentUnavailableConfiguration = nil

      if !self.hasResolvedRequestGate {
        self.presentIncomingRequestGate()
        return
      }

      self.removeGateHost()
      self.startConversationInitIfNeeded()
      self.setupTranscriptUIIfNeeded()
      self.refreshAllUIState()
    }

    private func presentSpacesEligibilityGate(_ eligibility: SpacesEligibilityStatus) {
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
    }

    private func presentInvalidIdentifierState() {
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
    }

    private func presentIncomingRequestGate() {
      self.removeTranscriptUI()
      self.mountGateHost(
        AnyView(
          MLSRequestConversationGate(
            conversationID: self.conversationId,
            onAccepted: { [weak self] _ in
              self?.handleRequestGateResolved()
            },
            content: {
              MLSRequestGateResolvedProbe { [weak self] in
                self?.handleRequestGateResolved()
              }
            }
          )
        )
      )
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

    func setupTranscriptUIIfNeeded() {
      guard let dataSource = self.controller.dataSource else { return }
      if self.collectionViewController == nil {
        self.installChatCollectionViewController(dataSource: dataSource)
      }
      self.setupEmptyCompanionHostIfNeeded()
      self.setupTopBannersHostIfNeeded()
      self.setupUnsendPillHostIfNeeded()
      self.setupOverhangTapTargetIfNeeded()
    }

    private func installChatCollectionViewController(dataSource: MLSConversationDataSource) {
      let chatVC = ChatCollectionViewController(
        dataSource: dataSource,
        navigationPath: self.chatNavigationPathBinding,
        appState: self.appState,
        sceneContext: self.sceneContext
      )
      self.configureChatCallbacks(on: chatVC, dataSource: dataSource)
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

    private func configureChatCallbacks(
      on chatVC: ChatCollectionViewController<MLSConversationDataSource>,
      dataSource: MLSConversationDataSource
    ) {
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

    @objc func handleHeaderTap() {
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
          self.installDebugFixtureConversation()
          return
        }
      #endif
      await self.controller.initializeConversation(appState: self.appState) { [weak self] in
        self?.consumePendingShareIfNeeded()
        self?.consumePendingChatDraft()
      }
    }
  }
#endif
