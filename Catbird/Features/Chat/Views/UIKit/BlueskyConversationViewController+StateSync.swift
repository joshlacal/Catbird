#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Observation, State Sync & Draft Handoff

  extension BlueskyConversationViewController {
    func startObserving() {
      self.startObservingControllerAndChat()
      self.startObservingEnvironmentAndHandoffs()
    }

    private func startObservingControllerAndChat() {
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
    }

    private func startObservingEnvironmentAndHandoffs() {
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

    func observeDataSource(_ dataSource: BlueskyConversationDataSource) {
      self.dataSourceObserver?.stopObserving()
      self.dataSourceObserver = UIKitStateObserver(
        observing: dataSource,
        tracking: { source in
          _ = (source.messages.count, source.messageLoadState, source.actionStatus)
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

    func stopObservers() {
      self.controllerObserver?.stopObserving()
      self.chatManagerObserver?.stopObserving()
      self.dataSourceObserver?.stopObserving()
      self.draftBoxObserver?.stopObserving()
      self.shareStoreObserver?.stopObserving()
      self.sceneInvalidationObserver?.stopObserving()
      self.shellEnvironmentObserver?.stopObserving()
    }

    // MARK: - State Sync

    func refreshAllUIState() {
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.overlayState.overlay = self.controller.transcriptOverlayState
      switch self.overlayState.overlay {
      case .interrupted, .failed:
        self.stateOverlayHostController?.view.isUserInteractionEnabled = true
      case .none, .loading, .empty:
        self.stateOverlayHostController?.view.isUserInteractionEnabled = false
      }
      self.syncActionStatus(self.controller.dataSource?.actionStatus)
      self.updateComposer()
      self.updateUnavailableFooter()
    }

    func updateComposer() {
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
      chatVC.updateComposer(config: self.makeInlineComposerConfig(for: dataSource))
    }

    private func makeInlineComposerConfig(for dataSource: BlueskyConversationDataSource) -> InlineComposerConfig {
      let draft = dataSource.draft.value
      return InlineComposerConfig(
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
        ),
        mentionSource: dataSource.makeMentionSource()
      )
    }

    private func updateUnavailableFooter() {
      guard let footerContent = self.makeUnavailableFooterContent() else {
        self.removeFooterHost()
        return
      }
      self.mountOrUpdateFooterHost(content: footerContent)
    }

    private func makeUnavailableFooterContent() -> AnyView? {
      let chatManager = self.appState.chatManager
      let currentUserDID = self.appState.userDID
      let blockState = self.controller.conversationBlockState(
        in: chatManager,
        currentUserDID: currentUserDID
      )
      if blockState.isBlocked {
        return AnyView(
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
      }
      if self.controller.isConversationLocked(in: chatManager) {
        return AnyView(
          BlueskyConversationBanner(
            systemImage: "lock.fill",
            text: String(localized: "This group chat is locked", comment: "Locked Bluesky group chat notice")
          )
        )
      }
      if self.controller.isOtherMemberDeleted(in: chatManager, currentUserDID: currentUserDID) {
        return AnyView(
          BlueskyConversationBanner(
            systemImage: "person.slash",
            text: String(
              localized: "This account has been deleted",
              comment: "Deleted account notice in Bluesky DM"
            )
          )
        )
      }
      return nil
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

    func updateFooterBottomInset() {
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

    func consumePendingShareIfNeeded() {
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

    func applyPendingShare(_ pending: PendingChatShare) {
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

    func attachPickedPost(_ post: AppBskyFeedDefs.PostView) {
      guard self.isCurrentScene, let draft = self.controller.dataSource?.draft else { return }
      draft.value.attachedEmbed = PendingChatShare.makePreviewEmbed(from: post)
      draft.value.postRef = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
    }

    func consumePendingDraftIfNeeded() {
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
  }
#endif
