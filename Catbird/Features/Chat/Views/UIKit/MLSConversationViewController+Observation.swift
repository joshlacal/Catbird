#if os(iOS)
  import CatbirdMLSCore
  import UIKit

  // MARK: - Observation & UI State Sync

  extension MLSConversationViewController {
    func startObserving() {
      self.startObservingControllerAndAppState()
      self.startObservingVoiceAndShares()
      self.startObservingSceneAndEnvironment()
      self.startObservingNotifications()
    }

    private func startObservingControllerAndAppState() {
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
            observed.hasLocalConversationRow,
            observed.workspaceChannelContext,
            observed.isReconcilingWorkspaceDrift
          )
        },
        onChange: { [weak self] _ in
          self?.reconcileContentPresentation()
        }
      )

      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          let effective = state.effectiveMLSAppState
          _ = (
            effective.spacesEligibility,
            effective.mlsSyncIncompleteConversationIDs,
            effective.mlsCoordinator?.lastChangeEvent,
            effective.mlsCoordinator?.securityEventRevision
          )
        },
        onChange: { [weak self] state in
          guard let self else { return }
          let effective = state.effectiveMLSAppState
          self.observeCoordinatorIfNeeded(effective.mlsCoordinator)
          self.controller.handleCoordinatorChangeEvent(
            effective.mlsCoordinator?.lastChangeEvent,
            appState: state
          )
          self.controller.syncSecurityAlerts(
            from: effective.mlsCoordinator,
            currentUserDID: effective.userDID
          )
          self.reconcileContentPresentation()
        }
      )
      self.observeCoordinatorIfNeeded(self.appState.effectiveMLSAppState.mlsCoordinator)
    }

    private func startObservingVoiceAndShares() {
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

      self.jumpStoreObserver = UIKitStateObserver(
        observing: ChatMessageJumpTargetStore.shared,
        tracking: { store in _ = store.revision },
        onChange: { [weak self] _ in self?.consumePendingMessageJumpIfNeeded() }
      )
    }

    private func startObservingSceneAndEnvironment() {
      self.sceneObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { context in
          _ = (context.isInvalidated, context.navigationManager.currentTabIndex)
        },
        onChange: { [weak self] context in
          guard let self else { return }
          if context.isInvalidated {
            self.controller.clearShareReplacementPrompt()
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
    }

    private func startObservingNotifications() {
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
            currentUserDID: self.appState.effectiveMLSAppState.userDID
          )
        }
      )
    }

    func observeDataSource(_ dataSource: MLSConversationDataSource) {
      self.dataSourceObserver?.stopObserving()
      self.dataSourceObserver = UIKitStateObserver(
        observing: dataSource,
        tracking: { source in
          _ = (
            source.messages.count,
            source.isLoading,
            source.transcriptLoadState,
            source.hasCompletedInitialLoad,
            source.actionStatus,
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
          self?.consumePendingMessageJumpIfNeeded()
        }
      )
    }

    func stopObservers() {
      self.controllerObserver?.stopObserving()
      self.dataSourceObserver?.stopObserving()
      self.appStateObserver?.stopObserving()
      self.voiceObserver?.stopObserving()
      self.shareStoreObserver?.stopObserving()
      self.jumpStoreObserver?.stopObserving()
      self.sceneObserver?.stopObserving()
      self.shellEnvironmentObserver?.stopObserving()
      self.coordinatorObserver?.stopObserving()
    }

    // MARK: - UI State Sync

    func refreshAllUIState() {
      self.configureShellNavigationItem(self.shellNavigationItem)
      guard let dataSource = self.controller.dataSource else { return }
      let syncIncomplete = self.appState.effectiveMLSAppState.mlsSyncIncompleteConversationIDs.contains(
        self.conversationId
      )
      let nextOverlay = self.controller.transcriptOverlayState(
        for: dataSource,
        syncIncomplete: syncIncomplete
      )
      self.overlayState.overlay = nextOverlay
      switch nextOverlay {
      case .interrupted, .failed:
        self.emptyHostController?.view.isUserInteractionEnabled = true
      case .none, .empty:
        self.emptyHostController?.view.isUserInteractionEnabled = false
      }
      self.syncActionStatus(dataSource.actionStatus)
      self.bannerState.uploadKind =
        if self.voiceSender.isUploading {
          .voice
        } else if self.imageSender?.isUploading == true {
          .image
        } else {
          nil
        }
      self.bannerState.syncIncomplete = syncIncomplete
      self.bannerState.revision &+= 1
      self.updateTopBannerInset()

      if !self.showsComposer {
        self.voiceSender.cancelOrDiscard()
        self.editSession.cancel()
      }
      self.updateComposer()
    }

    func updateTopBannerInset() {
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
  }
#endif
