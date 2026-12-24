#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import AuthenticationServices
  import OSLog
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Observation, Loading & Actions

  extension DirectChatDraftViewController {
    func startObservingEnvironment() {
      self.themeObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { environment in
          _ = environment.catbirdTheme
        },
        onChange: { [weak self] environment in
          self?.applyThemeBackground(environment.catbirdTheme)
        }
      )

      self.mlsAllowedObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = state.isMLSRuntimeAllowed
        },
        onChange: { [weak self] _ in
          guard let self, let model = self.viewState.model else { return }
          self.readinessTask?.cancel()
          self.readinessTask = Task { @MainActor in
            await model.refreshReadiness()
          }
        }
      )
    }

    private func observeModel(_ model: DirectChatDraftModel) {
      self.modelObserver?.stopObserving()
      self.modelObserver = UIKitStateObserver(
        observing: model,
        tracking: { observed in
          _ = observed.selectedKind
          _ = observed.isSendBlocked
          _ = observed.text
          _ = observed.handover
          _ = observed.isSelectionSettled
          _ = observed.isSending
        },
        onChange: { [weak self] observed in
          self?.handleModelChanged(observed)
        }
      )
    }

    func startLoading() {
      self.loadTask?.cancel()
      let accountDID = self.appState.userDID
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        let draft = MLSDirectComposeDraftStore.open(
          accountDID: accountDID,
          recipientDID: self.recipientDID
        )
        if let fixtureRecipient = self.fixtureRecipient {
          self.viewState.recipient = fixtureRecipient
        } else if let handle = draft.recipientHandle {
          self.viewState.recipient = NewConversationRecipient(
            did: self.recipientDID,
            handle: handle,
            displayName: draft.recipientDisplayName,
            avatarURL: draft.recipientAvatarURL
          )
        }
        self.configureShellNavigationItem(self.shellNavigationItem)

        let model = DirectChatDraftModel(
          text: draft.submitted ? "" : draft.text,
          textKind: .encrypted,
          services: self.services ?? .live(appState: self.appState, recipientDID: self.recipientDID)
        )
        self.viewState.model = model
        self.observeModel(model)
        self.syncComposerFromModel()
        self.configureShellNavigationItem(self.shellNavigationItem)

        async let profileTask: Void = self.fixtureRecipient == nil ? self.loadRecipient(accountDID: accountDID) : ()
        async let modelLoad: Void = model.load()
        _ = await (profileTask, modelLoad)
        guard !Task.isCancelled else { return }
        self.handleModelChanged(model)
      }
    }

    private func loadRecipient(accountDID: String) async {
      guard let client = self.appState.atProtoClient,
        let actor = try? ATIdentifier(string: self.recipientDID)
      else { return }
      let response = try? await client.app.bsky.actor.getProfile(
        input: AppBskyActorGetProfile.Parameters(actor: actor)
      )
      guard let profile = response?.1, !Task.isCancelled, self.appState.userDID == accountDID else {
        return
      }
      let loaded = NewConversationRecipient(profile: profile)
      self.viewState.recipient = loaded
      MLSDirectDraftRoute.rememberRecipient(loaded, accountDID: accountDID)
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.composerView.refreshMentionsIfActive()
    }

    private func handleModelChanged(_ model: DirectChatDraftModel) {
      self.syncComposerFromModel()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.saveDraft(for: model)

      if let handover = model.handover, !self.hasDeliveredHandover {
        self.hasDeliveredHandover = true
        self.onOpenConversation(handover.kind, handover.conversationID)
      }
    }

    func syncComposerFromModel() {
      guard let model = self.viewState.model else { return }
      let capabilities = ChatComposerCapabilities.firstMessage(model.selectedKind)
      if self.composerView.capabilities != capabilities {
        self.composerView.capabilities = capabilities
      }
      if self.composerView.text != model.text {
        self.composerView.text = model.text
      }
      if self.composerView.isSendBlocked != model.isSendBlocked {
        self.composerView.isSendBlocked = model.isSendBlocked
      }
      let placeholder = DirectChatDraftComposer.placeholder(for: model.selectedKind)
      if self.composerView.placeholderText != placeholder {
        self.composerView.placeholderText = placeholder
      }
      self.composerView.configureMentionSource(self.makeMentionSource(for: model.selectedKind))
    }

    private func makeMentionSource(for kind: ChatConversationKind) -> ChatMentionSource {
      let selfDID = self.appState.userDID
      let localProvider: @MainActor @Sendable () -> [ChatMentionCandidate] = { [weak self] in
        guard let recipient = self?.viewState.recipient,
          let candidate = ChatMentionCandidate.validated(
            did: recipient.did,
            handle: recipient.handle,
            displayName: recipient.displayName,
            avatarURL: recipient.avatarURL,
            isLocalMember: true
          )
        else { return [] }
        return [candidate]
      }

      switch kind {
      case .encrypted:
        return .encryptedLocalOnly(
          currentUserDID: selfDID,
          members: localProvider
        )
      case .bluesky:
        let manager = self.appState.chatManager
        return .bluesky(
          currentUserDID: selfDID,
          localMembers: localProvider,
          remoteSearch: { [weak manager] query in
            guard let manager else { return [] }
            return await manager.searchMentionCandidates(query: query, currentUserDID: selfDID)
          },
          onDidSelectCandidate: { [weak manager] candidate in
            manager?.cacheMentionResolution(handle: candidate.handle, didString: candidate.did)
          }
        )
      }
    }

    private func saveDraft(for model: DirectChatDraftModel) {
      guard !model.isSending, model.handover == nil, model.isSelectionSettled else { return }
      var draft = MLSDirectComposeDraftStore.open(
        accountDID: self.appState.userDID,
        recipientDID: self.recipientDID
      )
      guard !draft.submitted else { return }
      let text = model.selectedKind == .encrypted ? model.text : ""
      guard draft.text != text else { return }
      draft.text = text
      MLSDirectComposeDraftStore.save(draft)
    }

    // MARK: - Actions & Presentations

    func selectKind(_ kind: ChatConversationKind) {
      guard let model = self.viewState.model else { return }
      let action = Motion.withAnimation(Motion.instant, reduceMotion: CatbirdUIMotion.isReduceMotionEnabled) {
        model.select(kind)
      }
      switch action {
      case .none:
        break
      case .presentIntroduction:
        self.presentMLSIntroduction()
      case .presentChatSettingsPointer:
        self.presentChatSettingsPointerAlert()
      case .presentAccountNotEligible(let message):
        self.presentNotEligibleAlert(message: message)
      }
    }

    func openProfile() {
      self.sceneContext.navigationManager.navigate(
        to: .profile(self.recipientDID),
        in: AppNavigationManager.chatTabIndex
      )
    }

    private func presentMLSIntroduction() {
      let intro = MLSIntroSheet(
        onContinue: { [weak self] session in
          self?.presentedViewController?.dismiss(animated: true)
          self?.respondToIntroduction(session: session)
        },
        onNotNow: { [weak self] in
          self?.presentedViewController?.dismiss(animated: true)
          self?.respondToIntroduction(session: nil)
        }
      )
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: intro
      )
      let container = CatbirdModalContainerController(child: host)
      if let sheet = container.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func respondToIntroduction(session: WebAuthenticationSession?) {
      let accountDID = self.appState.userDID
      Task { @MainActor [weak self] in
        guard let self, self.appState.userDID == accountDID else { return }
        do {
          if let session {
            try await self.appState.optInToMLSChat(using: session)
          } else {
            try await self.appState.optOutOfMLSChat()
          }
        } catch {
          self.draftLogger.error("Encrypted chat preference change from DirectChatDraftViewController failed")
        }
        guard self.appState.userDID == accountDID, let model = self.viewState.model else { return }
        await model.refreshReadiness()
        if session != nil, model.encryptedOption == .available {
          _ = model.select(.encrypted)
        }
      }
    }

    private func presentChatSettingsPointerAlert() {
      let alert = UIAlertController(
        title: String(
          localized: "Encrypted Chat Is Off",
          comment: "Alert title when encrypted chat setting is disabled"
        ),
        message: String(
          localized: "Turn on encrypted chat in Settings > Messages to start an encrypted chat.",
          comment: "Alert message explaining where to turn on encrypted chat"
        ),
        preferredStyle: .alert
      )
      alert.addAction(
        UIAlertAction(
          title: String(localized: "Open Chat Settings", comment: "Button to open chat settings"),
          style: .default
        ) { [weak self] _ in
          self?.presentChatSettingsSheet()
        }
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentChatSettingsSheet() {
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: ChatSettingsView()
      )
      let container = CatbirdModalContainerController(child: host)
      if let sheet = container.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      self.present(container, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func presentNotEligibleAlert(message: String) {
      let alert = UIAlertController(
        title: String(
          localized: "Encrypted Chat Unavailable",
          comment: "Alert title when account is not eligible for encrypted chat"
        ),
        message: message,
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    // MARK: - Header & Theme Helpers

    var resolvedTitle: String {
      if let displayName = self.viewState.recipient?.displayName, !displayName.isEmpty {
        return displayName
      }
      if let handle = self.viewState.recipient?.handle, !handle.isEmpty {
        return "@\(handle)"
      }
      return String(
        localized: "New Message",
        comment: "Navigation title when picking a contact for a new message"
      )
    }

    func updateHeaderView(on navigationItem: UINavigationItem) {
      let recipient = self.viewState.recipient
      let title = self.resolvedTitle
      let isEncrypted = self.viewState.model?.selectedKind == .encrypted
      let headerView = AnyView(
        ChatConversationHeader(
          title: title,
          isEncrypted: isEncrypted,
          onTap: { [weak self] in
            self?.openProfile()
          },
          avatar: {
            CatbirdAvatar(
              url: recipient?.avatarURL,
              displayName: recipient?.displayName,
              handle: recipient?.handle,
              size: ChatConversationHeaderMetrics.avatarSize,
              did: self.recipientDID
            )
          }
        )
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

    func applyThemeBackground(_ theme: CatbirdThemeColors) {
      self.view.backgroundColor = UIColor(theme.surface(.canvas))
    }
  }
#endif
