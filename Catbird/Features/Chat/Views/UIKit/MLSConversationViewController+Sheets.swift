#if os(iOS)
  import CatbirdMLSCore
  import SwiftUI
  import UIKit

  // MARK: - Pickers & Hosted Sheets

  extension MLSConversationViewController {
    func presentGifPicker() {
      let sheet = GifPickerView { [weak self] gif in
        guard let self else { return }
        self.controller.attachGIF(gif)
        self.embedPreviewUIImage = nil
      }
      self.presentHostedSheet(sheet)
    }

    func presentPostPicker() {
      let sheet = MLSPostPickerView { [weak self] post in
        guard let self else { return }
        self.controller.attachPost(post)
        self.embedPreviewUIImage = nil
      }
      self.presentHostedSheet(sheet)
    }

    func presentEmojiPicker(for messageID: String) {
      let sheet = EmojiKitPickerSheet(title: "Emoji") { [weak self] emoji in
        self?.controller.dataSource?.addReaction(messageID: messageID, emoji: emoji)
      }
      self.presentHostedSheet(sheet, detents: [.medium(), .large()])
    }

    func presentGroupInfoSheet() {
      self.controller.syncMuteState(userDID: self.appState.userDID)
      let sheet = MLSConversationInfoHostSheet(
        conversationId: self.conversationId,
        appState: self.appState,
        controller: self.controller,
        onSelectMember: { [weak self] member in
          self?.dismissPresentedThen { self?.navigateToMemberProfile(member) }
        },
        onAddMembers: { [weak self] in
          self?.dismissPresentedThen { self?.presentAddMembersSheet() }
        },
        onStartGroup: { [weak self] peer in
          self?.dismissPresentedThen {
            self?.presentStartGroupSheet(prefill: EncryptedGroupPrefill(participants: [peer]))
          }
        },
        onReport: { [weak self] member in
          self?.dismissPresentedThen { self?.reportMember(member) }
        },
        onBlock: { [weak self] member in
          self?.dismissPresentedThen { self?.blockMember(member) }
        },
        onVerifyMember: { [weak self] member in
          self?.dismissPresentedThen { self?.presentPeerRepinSheet(peerDID: member.id) }
        },
        onSearchInChat: { [weak self] in
          self?.dismissPresentedThen { self?.presentInChatSearch() }
        },
        onOpenSharedGallery: { [weak self] in
          self?.dismissPresentedThen { self?.presentSharedMediaGallery() }
        },
        onLeave: { [weak self] in
          self?.dismissPresentedThen {
            Task { @MainActor in await self?.leaveCurrentConversation() }
          }
        },
        onDone: { [weak self] in
          self?.presentedViewController?.dismiss(animated: true)
        }
      )
      self.presentHostedSheet(sheet)
    }

    private func navigateToMemberProfile(_ member: MLSParticipantViewModel) {
      self.sceneContext.navigationManager.navigate(
        to: .profile(member.id),
        in: AppNavigationManager.chatTabIndex
      )
    }

    private func blockMember(_ member: MLSParticipantViewModel) {
      self.presentBlockSheet(
        did: member.id,
        handle: member.handle,
        displayName: MLSConversationInfoSheet<EmptyView>.name(of: member)
      )
    }

    private func reportMember(_ member: MLSParticipantViewModel) {
      self.presentReportSheet(
        did: member.id,
        handle: member.handle,
        displayName: MLSConversationInfoSheet<EmptyView>.name(of: member),
        messageId: nil
      )
    }

    private func dismissPresentedThen(_ action: @escaping @MainActor () -> Void) {
      self.presentedViewController?.dismiss(animated: true) {
        MainActor.assumeIsolated { action() }
      }
    }

    func presentAddMembersSheet() {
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

    func presentStartGroupSheet(prefill: EncryptedGroupPrefill) {
      let sheet = NewConversationView(initialGroupPrefill: prefill)
        .platformAgeProtected(.groupMessaging)
      self.presentHostedSheet(sheet)
    }

    func presentSoloDMShareSheet(inviteLink: MLSInviteRoutingLink) {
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

    func presentChatCheckupSheet() {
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

    func presentJoinRequestsSheet() {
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

    func presentLabyrinthSettings() {
      let effectiveState = self.appState.effectiveMLSAppState
      let sheet = NavigationStack {
        LabyrinthSettingsAndRestoreView(
          coordinator: effectiveState.mlsCoordinator,
          currentDeviceId: effectiveState.resolvedMLSDeviceID()
        )
        .id(effectiveState.mlsCoordinator?.accountDidHash)
        .catbirdSheetToolbar(
          onCancel: { [weak self] in
            self?.presentedViewController?.dismiss(animated: true)
          }
        )
      }
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      self.presentHostedSheet(sheet)
    }

    func presentDeviceManagementSheet() {
      let sheet = NavigationStack {
        DeviceManagementView(showsModalDoneButton: true)
      }
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      self.presentHostedSheet(sheet)
    }

    func presentPeerRepinSheet(peerDID rawDID: String) {
      let peerDID = MLSProfileEnricher.canonicalDID(rawDID)
      guard self.isCurrentScene, self.controller.hasPendingPeerKeyChange(peerDID) else { return }
      let effectiveState = self.appState.effectiveMLSAppState
      let coordinator = effectiveState.mlsCoordinator
      let target = MLSPeerRepinTarget(
        peerDID: peerDID,
        displayName: self.controller.peerDisplayName(for: peerDID),
        handle: self.controller.peerHandle(for: peerDID)
      )
      let sheet = MLSPeerRepinSheet(
        target: target,
        coordinator: coordinator,
        isReviewCurrent: { [weak self] in
          guard let self else { return false }
          let currentEffective = self.appState.effectiveMLSAppState
          guard self.isCurrentScene, !self.appState.isAccountSwitchSuspended,
            currentEffective.mlsCoordinator === coordinator,
            coordinator?.accountDid == currentEffective.userDID
          else { return false }
          return self.controller.hasPendingPeerKeyChange(peerDID)
        },
        onConfirmed: { [weak self] repinnedDID in self?.controller.markPeerRepinned(repinnedDID) }
      )
      self.presentHostedSheet(sheet)
    }

    func handleReportMessage(_ message: MLSMessageAdapter) {
      self.controller.requestReportMessage(message, currentUserDID: self.appState.userDID)
      guard let target = self.controller.reportTarget else { return }
      self.controller.reportTarget = nil
      self.presentReportSheet(
        did: target.did,
        handle: target.handle,
        displayName: target.reportDisplayName,
        messageId: target.messageId
      )
    }

    func presentReportSheet(
      did: String,
      handle: String?,
      displayName: String,
      messageId: String?
    ) {
      let sheet = MLSReportSpamSheet(
        conversationId: self.conversationId,
        reportedDid: did,
        reportedDisplayName: displayName,
        messageId: messageId,
        onConversationLeft: { [weak self] in
          self?.dismissOrPopSelf()
        }
      )
      self.presentHostedSheet(sheet)
    }

    func presentBlockSheet(did: String, handle: String?, displayName: String?) {
      let isChannel =
        self.controller.workspaceChannelContext != nil
        || self.appState.workspaceStore.channelContext(for: self.conversationId) != nil
        || self.appState.effectiveMLSAppState.workspaceStore.channelContext(for: self.conversationId) != nil
      let sheet = BlockChatSenderSheet(
        senderDid: did,
        senderHandle: handle,
        senderDisplayName: displayName,
        conversationId: self.conversationId,
        isWorkspaceChannel: isChannel,
        onBlocked: {},
        onCompleted: { [weak self] didLeave in
          guard let self else { return }
          if didLeave && !isChannel {
            NotificationCenter.default.post(
              name: Notification.Name("MLSConversationLeft"),
              object: self.conversationId
            )
            self.dismissOrPopSelf()
          } else {
            Task { @MainActor [weak self] in
              await self?.controller.dataSource?.loadMessages()
            }
          }
        }
      )
      self.presentHostedSheet(sheet)
    }

    func presentHostedSheet<Content: View>(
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
  }
#endif
