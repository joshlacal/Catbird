#if os(iOS)
  import UIKit

  // MARK: - Alerts, Share/Draft Handoffs & Lifecycle Actions

  extension MLSConversationViewController {
    func presentDeleteForMeAlert(messageID: String) {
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

    func presentLeaveConfirmationAlert() {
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

    func presentReplaceShareAlert() {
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

    func presentSimpleAlert(title: String, message: String) {
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    // MARK: - Pending Share, Draft & Leave Helpers

    func consumePendingShareIfNeeded() {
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

    func applyPendingShare(_ pending: PendingChatShare) {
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

    func consumePendingChatDraft() {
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

    func leaveCurrentConversation() async {
      if await self.controller.leaveCurrentConversation(appState: self.appState) {
        self.dismissOrPopSelf()
      } else if self.controller.groupInfoError != nil {
        self.presentGroupInfoSheet()
      }
    }

    func cancelPendingCreation() async {
      if await self.controller.cancelPendingCreation(appState: self.appState) {
        self.dismissOrPopSelf()
      }
    }

    func dismissOrPopSelf() {
      if (self.navigationController?.viewControllers.count ?? 0) > 1 {
        self.navigationController?.popViewController(animated: true)
      } else {
        self.sceneContext.navigationManager.requestChatRoot()
      }
    }

    func syncActionStatus(_ status: ChatActionStatus?) {
      self.actionStatusState.status = status
      let newID = status?.id
      guard newID != self.lastObservedActionStatusID else { return }
      self.lastObservedActionStatusID = newID
      self.unsendDismissTask?.cancel()
      self.unsendDismissTask = nil
      guard let newID else { return }
      self.unsendDismissTask = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(3.5))
        guard let self, !Task.isCancelled, self.controller.dataSource?.actionStatus?.id == newID else { return }
        self.controller.dataSource?.dismissActionStatus()
      }
    }

    func dismissActionStatus() {
      self.unsendDismissTask?.cancel()
      self.unsendDismissTask = nil
      self.lastObservedActionStatusID = nil
      self.actionStatusState.status = nil
      self.controller.dataSource?.dismissActionStatus()
    }

    #if DEBUG
      func installDebugFixtureConversation() {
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
        for message in self.makeDebugFixtureMessages(peerDID: peerDID) {
          fixtureSource.ingestConfirmedMessageForTesting(message)
        }
        self.controller.groupTitle = "Project Labyrinth (E2EE)"
        self.controller.memberDIDs = [self.appState.userDID, peerDID]
        fixtureSource.updateMembers(self.controller.memberDIDs)
        self.controller.dataSource = fixtureSource
        self.consumePendingChatDraft()
      }

      private func makeDebugFixtureMessages(peerDID: String) -> [MLSMessageAdapter] {
        [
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
          ),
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
        ]
      }
    #endif
  }
#endif
