//
//  MLSConversationDetailView.swift
//  Catbird
//
//  Spaces-only clean-slate iOS MLS conversation detail view backed by
//  MLSClientCoordinator and UnifiedChatView.
//

import CatbirdMLSCore
import OSLog
import Petrel
import PhotosUI
import SwiftUI

#if os(iOS)

private struct MLSModerationTarget: Identifiable {
  let id = UUID()
  let did: String
  let handle: String?
  let displayName: String?
  var messageId: String?
}

private struct MLSReactionInspectionTarget: Identifiable {
  let id: String
}

struct MLSConversationDetailView: View {
  let conversationId: String

  var body: some View {
    MLSRequestConversationGate(conversationID: conversationId) {
      MLSOrdinaryConversationDetailView(conversationId: conversationId)
    }
  }
}

struct MLSOrdinaryConversationDetailView: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
    @State private var smartReplyPreferenceRevision = 0

    /// Off unless the active account turned on reply suggestions for encrypted chats.
    private var smartReplyInEncryptedChats: Bool {
      _ = smartReplyPreferenceRevision
      return ChatSmartReplyPreference.allowsEncryptedChats(for: appState.userDID)
    }

  let conversationId: String

  @State private var controller: MLSConversationDetailController
  @State private var showingGroupInfo = false
  @State private var showingLabyrinthSettings = false
  @State private var showingChatCheckup = false
  @State private var confirmingHistoryBackup = false

  // Resurrected inline composer, attachment pickers, edit session, & draft handoff
  @State private var editSession = MLSMessageEditSession()
  @State private var imageSender: MLSImageSender?
  @State private var voiceSender = MLSVoiceSender()
  @State private var showingPhotoPicker = false
  @State private var selectedPhotoItem: PhotosPickerItem?
  @State private var embedPreviewUIImage: PlatformImage?
  @State private var imageAttachmentError: String?
  @State private var voiceSendError: String?
    @State private var showingBluemojiPicker = false
  @State private var showingGifPicker = false
  @State private var showingPostPicker = false
  @State private var pendingDraftText: String?
  @State private var shareAwaitingReplacement: PendingChatShare?
  @State private var showShareReplacement = false

  // In-conversation moderation & group admin sheets
  @State private var reportTarget: MLSModerationTarget?
  @State private var blockTarget: MLSModerationTarget?
  @State private var reactionDetailsTarget: MLSReactionInspectionTarget?
  @State private var showingLeaveConfirmation = false
  @State private var deleteForMeMessageID: String?
  @State private var showingAddMembersSheet = false

  // Invite links, join requests & 1:1-to-group spin-out (`Spec §7.1`, `§7.4`)
  @State private var showingJoinRequestsSheet = false
  @State private var startGroupPrefill: EncryptedGroupPrefill?
  @State private var soloDMShareLink: MLSInviteRoutingLink?
    @State private var showingDeviceManagementSheet = false
    @State private var peerRepinTarget: MLSPeerRepinTarget?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSConversationDetail")

  init(conversationId: String) {
    self.conversationId = conversationId
    _controller = State(initialValue: MLSConversationDetailController(conversationId: conversationId))
  }

  /// Shared Chat tab navigation path so tapping a profile or post inside UnifiedChatView
  /// pushes onto the Chat tab stack and fires onDisappear (clearing active-convo state per PR #54).
    private var chatNavigationPath: Binding<CatbirdNavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  private var isChatTabActive: Bool {
    sceneContext.navigationManager.currentTabIndex == AppNavigationManager.chatTabIndex
  }

  private var showsComposer: Bool {
    guard let dataSource = controller.dataSource,
      dataSource.hasResolvedConsent,
      !dataSource.isPendingRequest,
      !dataSource.isRemovedFromGroup
    else {
      return false
    }
    return !SendBlockedNotice.hidesComposer(
      for: dataSource.conversationRecoveryState,
      leave: dataSource.leavePresentation
    )
  }

  /// With history backup off, nothing is published for the account's other devices, so the
  /// erase reaches this device only.
  private var deleteForMeExplanation: String {
    if controller.historyBackupEnabled == false {
      String(
        localized: "This erases the message and its attachments from this device. Others in the conversation will still have it.",
        comment: "Delete for Me confirmation body for an encrypted chat when history backup is off"
      )
    } else {
      String(
        localized: "This erases the message and its attachments from all your devices. Others in the conversation will still have it.",
        comment: "Delete for Me confirmation body for an encrypted chat when history backup is on"
      )
    }
  }

  private var isCurrentScene: Bool {
    !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
  }

  private func shouldShowEmptyCompanion(for dataSource: MLSConversationDataSource) -> Bool {
    dataSource.messages.isEmpty
      && !dataSource.isLoading
      && !dataSource.isPendingRequest
      && dataSource.hasResolvedConsent
      && controller.hasLocalConversationRow
      && !MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(conversationId)
      && controller.pendingCreationStatus == nil
      && !appState.mlsSyncIncompleteConversationIDs.contains(conversationId)
      && !SendBlockedNotice.hidesComposer(
        for: dataSource.conversationRecoveryState,
        leave: dataSource.leavePresentation
      )
      && MLSSoloGroupInviteBannerStore.shared.link(for: conversationId) == nil
  }

  var body: some View {
    Group {
      if let eligibility = appState.spacesEligibility, !eligibility.eligible {
        MLSSpacesRequiredGateView(
          eligibility: eligibility,
          onReauthorizeScopes: { present in
            await appState.reauthorizeSpacesForMLS(present: present)
          },
          onRefreshCheck: {
            try? await appState.initializeMLS()
          }
        )
      } else if !MLSConversationIdentityBoundary.isCanonicalStableID(conversationId) {
        ContentUnavailableView(
          "Conversation Unavailable",
          systemImage: "lock.slash",
          description: Text("This conversation identifier is not a valid canonical MLS chat ID.")
        )
      } else if let dataSource = controller.dataSource {
        UnifiedChatView(
          dataSource: dataSource,
          navigationPath: chatNavigationPath,
          title: headerTitle,
          kind: .encrypted,
          headerAvatar: AnyView(headerAvatar),
          onHeaderTap: { showingGroupInfo = true },
          composerConfig: makeComposerConfig(for: dataSource),
          onEditMessage: { message in
            guard message.canEdit else { return }
            dataSource.replyTarget = nil
            editSession.begin(message)
          },
          onReportMessage: { message in
            let rootDID = MLSCredentialBinding.credentialRootDID(message.senderID)
            let resolvedDID = rootDID.isEmpty ? message.senderID : rootDID
            guard !MLSCredentialBinding.isSameAccount(resolvedDID, as: appState.userDID) else { return }
            let profile = dataSource.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(resolvedDID)]
            reportTarget = MLSModerationTarget(
              did: resolvedDID,
              handle: profile?.handle,
              displayName: message.senderDisplayName ?? profile?.displayName ?? resolvedDID,
              messageId: message.id
            )
          },
          onReply: { message in
            guard !message.isSystemMessage, message.canReply else { return }
            editSession.cancel()
            dataSource.replyTarget = message
          },
          onDeleteMessage: { message in
            guard message.canDeleteForMe else { return }
            deleteForMeMessageID = message.id
          },
          onRestoreFromBackup: {
            showingLabyrinthSettings = true
          }
        )
        .overlay {
          if shouldShowEmptyCompanion(for: dataSource) {
            CatbirdEmptyState(
              "Say Hello",
              message: "Messages are end-to-end encrypted.",
              mood: .curious
            )
            .fixedSize(horizontal: false, vertical: true)
          }
        }
        .chatTranscriptTopBanner {
          topBannersInset(for: dataSource)
        }
      } else {
        // The stored transcript appears as soon as the data source exists; a progress mark
        // shows only if that takes noticeably long.
        ChatDelayedProgress()
      }
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button {
            showingGroupInfo = true
          } label: {
            Label("Chat Info & Metadata", systemImage: "info.circle")
          }
          if headerParticipants.count == 1, let peer = headerParticipants.first {
            Button {
              startGroupPrefill = EncryptedGroupPrefill(participants: [peer])
            } label: {
              Label(
                "Start Group with @\(peer.handle)…",
                  systemImage: "person.2.fill"
              )
            }
          }
          Button {
            showingLabyrinthSettings = true
          } label: {
              Label("Encrypted Chat Backups", systemImage: "key.icloud")
          }
          Divider()
          moderationMenuItems
          Divider()
          Button(role: .destructive) {
            showingLeaveConfirmation = true
          } label: {
            Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
          }
        } label: {
          Label("More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("mlsConversation.menu")
      }
    }
    .sheet(isPresented: $showingGroupInfo) {
      groupInfoSheet.task { await controller.refreshMetadata(appState: appState) }
    }
    .sheet(isPresented: $showingChatCheckup) {
      NavigationStack {
        ChatCheckupView()
          .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { showingChatCheckup = false })
      }
      .applyAppStateEnvironment(appState)
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    }
    .sheet(isPresented: $showingJoinRequestsSheet) {
      NavigationStack {
        MLSJoinRequestsQueueView(
          conversationId: conversationId,
          requests: $controller.joinRequests,
          onRefresh: { await controller.refreshInviteLinksAndRequests(appState: appState) }
        )
        .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { showingJoinRequestsSheet = false })
      }
      .applyAppStateEnvironment(appState)
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    }
    .sheet(item: $startGroupPrefill) { prefill in
      NewConversationView(initialGroupPrefill: prefill)
        .platformAgeProtected(.groupMessaging)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
    }
    .sheet(item: $soloDMShareLink) { inviteLink in
      MLSSoloSendViaBlueskySheet(
        groupTitle: controller.groupTitle ?? String(localized: "New Group", comment: "Fallback title when sharing solo group invite via Bluesky DM"),
        inviteLink: inviteLink
      )
      .applyAppStateEnvironment(appState)
    }
    .sheet(isPresented: $showingLabyrinthSettings) {
      NavigationStack {
        LabyrinthSettingsAndRestoreView(
          coordinator: appState.mlsCoordinator,
          currentDeviceId: appState.resolvedMLSDeviceID()
        )
        .id(appState.mlsCoordinator?.accountDidHash)
        .catbirdSheetToolbar(onCancel: {
          showingLabyrinthSettings = false
        })
      }
      .environment(appState)
      .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
    }
      .sheet(isPresented: $showingBluemojiPicker) {
        BluemojiPicker(onImage: { data, alt in
          guard isCurrentScene, showsComposer, editSession.message == nil else { return }
          attachImage { sender in
            await sender.processImage(
              data: data, altText: alt, convoId: conversationId, coordinator: appState.mlsCoordinator
            )
          }
        })
        .applyAppStateEnvironment(appState)
      }
    .sheet(isPresented: $showingGifPicker) {
      GifPickerView { gif in
        let mp4URL = gif.media_formats.mp4?.url
          ?? gif.media_formats.loopedmp4?.url
          ?? gif.media_formats.tinymp4?.url
          ?? gif.media_formats.nanomp4?.url
        guard let mp4URL else { return }
        let thumbnailURL = gif.media_formats.tinygif?.url ?? gif.media_formats.gif?.url
        let dims = gif.media_formats.mp4?.dims
        let width = dims?.first
        let height = (dims?.count ?? 0) > 1 ? dims?[1] : nil
        controller.dataSource?.attachedEmbed = .gif(
          MLSGIFEmbed(
            tenorURL: "https://tenor.com/view/\(gif.id)",
            mp4URL: mp4URL,
            title: gif.content_description,
            thumbnailURL: thumbnailURL,
            width: width,
            height: height
          )
        )
        embedPreviewUIImage = nil
      }
    }
    .sheet(isPresented: $showingPostPicker) {
      MLSPostPickerView { post in
        controller.dataSource?.attachedEmbed = .post(PendingChatShare.makeMLSPostEmbed(from: post))
        embedPreviewUIImage = nil
      }
    }
    .sheet(isPresented: $showingAddMembersSheet) {
      MLSAddGroupMembersSheet(
        conversationId: conversationId,
        groupTitle: controller.groupTitle ?? String(localized: "Encrypted Group", comment: "Fallback title when adding members to an encrypted group"),
        existingMemberDIDs: Set(
          controller.memberDIDs.map { MLSProfileEnricher.canonicalDID($0) }
            + [MLSProfileEnricher.canonicalDID(appState.userDID)]
        ),
        onMembersUpdated: {
          await controller.refreshMetadata(appState: appState)
          await appState.loadMLSConversations()
        }
      )
      .applyAppStateEnvironment(appState)
    }
    .background {
      Color.clear
        .photosPicker(
          isPresented: $showingPhotoPicker,
          selection: $selectedPhotoItem,
          matching: .images,
          preferredItemEncoding: .compatible
        )
    }
    .onChange(of: selectedPhotoItem) { _, newItem in
      guard let newItem else { return }
      selectedPhotoItem = nil
      attachImage { sender in
        await sender.processImage(from: newItem, convoId: conversationId, coordinator: appState.mlsCoordinator)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
      smartReplyPreferenceRevision &+= 1
    }
    .sheet(item: $reportTarget) { target in
      MLSReportSpamSheet(
        conversationId: conversationId,
        reportedDid: target.did,
        reportedDisplayName: target.displayName ?? target.handle.map { "@\($0)" } ?? target.did,
        messageId: target.messageId
      )
      .environment(appState)
    }
      .sheet(isPresented: $showingDeviceManagementSheet) {
        NavigationStack {
          DeviceManagementView(showsModalDoneButton: true)
        }
        .environment(appState)
        .catbirdSheetChrome(detents: [.large], usesGroupedBackground: true)
      }
      .sheet(item: $peerRepinTarget) { target in
        MLSPeerRepinSheet(
          target: target,
          coordinator: appState.mlsCoordinator
        ) { repinnedDID in
          controller.markPeerRepinned(repinnedDID)
        }
        .environment(appState)
      }
    .sheet(item: $blockTarget) { target in
      BlockChatSenderSheet(
        senderDid: target.did,
        senderHandle: target.handle,
        senderDisplayName: target.displayName,
        conversationId: conversationId,
        onBlocked: {
          NotificationCenter.default.post(
            name: Notification.Name("MLSConversationLeft"),
            object: conversationId
          )
          dismiss()
        }
      )
      .environment(appState)
    }
    .sheet(item: $reactionDetailsTarget) { target in
      if let dataSource = controller.dataSource, let message = dataSource.message(for: target.id) {
        MLSReactionDetailsSheet(
          reactions: message.mlsReactions,
          participantProfiles: dataSource.enrichedProfilesSnapshot,
          currentUserDID: appState.userDID,
          onAddReaction: { emoji in
            dataSource.addReaction(messageID: message.id, emoji: emoji)
          },
          onRemoveReaction: { emoji in
            dataSource.toggleReaction(messageID: message.id, emoji: emoji)
          }
        )
      }
    }
    .alert(
      "Delete for Me?",
      isPresented: Binding(
        get: { deleteForMeMessageID != nil },
        set: { if !$0 { deleteForMeMessageID = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) {
        deleteForMeMessageID = nil
      }
      Button("Delete", role: .destructive) {
        guard let messageID = deleteForMeMessageID, let dataSource = controller.dataSource else { return }
        deleteForMeMessageID = nil
        Task { await dataSource.deleteMessageForMe(messageID: messageID) }
      }
    } message: {
      Text(deleteForMeExplanation)
    }
    .alert("Leave Encrypted Conversation?", isPresented: $showingLeaveConfirmation) {
      Button("Cancel", role: .cancel) {}
      Button("Leave", role: .destructive) {
        Task { await leaveCurrentConversation() }
      }
    } message: {
      Text("You will stop receiving new encrypted messages in this conversation on this account.")
    }
    .alert(
      "Couldn’t Attach Image",
      isPresented: Binding(
        get: { imageAttachmentError != nil },
        set: { if !$0 { imageAttachmentError = nil } }
      )
    ) {
      Button("OK", role: .cancel) {
        imageAttachmentError = nil
      }
    } message: {
      Text(imageAttachmentError ?? "")
    }
    .alert(
      "Couldn’t Send Voice Message",
      isPresented: Binding(
        get: { voiceSendError != nil },
        set: { if !$0 { voiceSendError = nil } }
      )
    ) {
      Button("OK", role: .cancel) {
        voiceSendError = nil
      }
    } message: {
      Text(voiceSendError ?? "")
    }
    .alert("Replace Shared Post?", isPresented: $showShareReplacement) {
      Button("Keep Current", role: .cancel) {
        if isCurrentScene, let pending = shareAwaitingReplacement {
          PendingChatShareStore.shared.consume(
            sceneID: sceneContext.sceneID,
            accountDID: sceneContext.accountDID,
            convoId: conversationId,
            expectedID: pending.id
          )
        }
        shareAwaitingReplacement = nil
      }
      Button("Replace Post") {
        if let pending = shareAwaitingReplacement {
          applyPendingShare(pending)
        }
        shareAwaitingReplacement = nil
      }
    } message: {
      Text("Your message already has an attachment. Your typed text will be kept.")
    }
    .task(id: "\(appState.userDID):\(conversationId)") {
      await initializeConversation()
    }
    .onChange(of: PendingChatShareStore.shared.revision) { _, _ in
      consumePendingShareIfNeeded()
    }
    .onChange(of: sceneContext.isInvalidated) { _, isInvalidated in
      if isInvalidated {
        shareAwaitingReplacement = nil
        showShareReplacement = false
      }
    }
    .onChange(of: showsComposer) { _, isShown in
      guard !isShown else { return }
      showingPhotoPicker = false
      showingGifPicker = false
      showingPostPicker = false
      voiceSender.cancelOrDiscard()
      editSession.cancel()
    }
    .onChange(of: scenePhase) { _, phase in
      controller.handleScenePhaseChange(
        phase,
        isChatTabActive: isChatTabActive,
        appState: appState
      )
      if phase == .active {
        consumePendingChatDraft()
      }
    }
    .onChange(of: isChatTabActive) { _, active in
      controller.handleChatTabActiveChange(active)
    }
    .onChange(of: appState.mlsCoordinator?.lastChangeEvent) { _, event in
      controller.handleCoordinatorChangeEvent(event, appState: appState)
    }
      .onChange(of: appState.mlsCoordinator?.securityEventRevision) { _, _ in
        controller.syncSecurityAlerts(
          from: appState.mlsCoordinator,
          currentUserDID: appState.userDID
        )
      }
      .onChange(of: controller.memberDIDs) { _, _ in
        controller.syncSecurityAlerts(
          from: appState.mlsCoordinator,
          currentUserDID: appState.userDID
        )
      }
    .onReceive(NotificationCenter.default.publisher(for: ChatDraftHandoff.didStoreDraft)) { _ in
      consumePendingChatDraft()
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSOpenConversationInfo"))) { note in
      if let targetID = note.object as? String, targetID == conversationId {
        showingGroupInfo = true
      }
    }
      .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
        smartReplyPreferenceRevision &+= 1
      }
    .onAppear {
      controller.handleOnAppear(isChatTabActive: isChatTabActive)
      consumePendingShareIfNeeded()
      consumePendingChatDraft()
    }
    .onDisappear {
      controller.handleOnDisappear()
      voiceSender.cancelOrDiscard()
    }
  }

  /// Renders active status/removal/invite banners via `.chatTranscriptTopBanner` so
  /// their measured height shifts `ChatCollectionViewController`'s top content inset
  /// below the banner instead of drawing messages underneath an `.overlay`. Returns empty
  /// when no banner is visible so ordinary threads add zero top inset.
  @ViewBuilder
  private func topBannersInset(for dataSource: MLSConversationDataSource) -> some View {
    let blockedNotice = dataSource.isRemovedFromGroup
      ? nil
      : SendBlockedNotice.notice(
        for: dataSource.conversationRecoveryState,
        leave: dataSource.leavePresentation
      )
    let soloLink = MLSSoloGroupInviteBannerStore.shared.link(for: conversationId)
    let hasSoloInvite = soloLink?.inviteUrl != nil
    let showsWaitingForMembers = dataSource.isWaitingForGroupMembers
      && !hasSoloInvite
      && !dataSource.isRemovedFromGroup
      && blockedNotice == nil
    let showsAwaitingWelcome = MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(conversationId)
      || (!controller.hasLocalConversationRow && !dataSource.isPendingRequest && !dataSource.hasResolvedConsent)
    let pendingJoinCount = controller.joinRequests.filter { $0.status == "pending" }.count
    let showsPendingJoinRequests = controller.isInviteLinkAdmin && pendingJoinCount > 0
    let showsUploading = imageSender?.isUploading == true
    let showsSyncIncomplete = appState.mlsSyncIncompleteConversationIDs.contains(conversationId)
      let showsSecurityBanners =
        !controller.unexpectedOwnLeafDeviceIDs.isEmpty
        || !controller.peerKeyChangeDIDs.isEmpty

    let hasAnyBanner = dataSource.isRemovedFromGroup
        || showsSecurityBanners
      || blockedNotice != nil
      || hasSoloInvite
      || showsWaitingForMembers
      || showsAwaitingWelcome
      || showsPendingJoinRequests
      || controller.pendingCreationStatus != nil
      || controller.groupInfoError != nil
      || showsUploading
      || showsSyncIncomplete

    if hasAnyBanner {
      VStack(spacing: Space.sm) {
          if showsSecurityBanners {
            MLSConversationSecurityBanners(
              unexpectedOwnLeafDeviceIDs: controller.unexpectedOwnLeafDeviceIDs,
              peerKeyChangeDIDs: controller.peerKeyChangeDIDs,
              peerDisplayName: { controller.peerDisplayName(for: $0) },
              onReviewDevices: { showingDeviceManagementSheet = true },
              onReviewPeerKey: { peerDID in
                peerRepinTarget = MLSPeerRepinTarget(
                  peerDID: peerDID,
                  displayName: controller.peerDisplayName(for: peerDID)
                )
              }
            )
          }
        if dataSource.isRemovedFromGroup {
          CatbirdNotice(
            tone: .warning,
            title: "You Were Removed From This Group",
            message: "You can still read your saved messages here, but you can no longer send messages or receive new ones."
          )
          .accessibilityIdentifier("mls-removed-from-group-banner")
        } else if let blockedNotice {
          CatbirdNotice(
              tone: blockedNotice.isError ? .error : .warning,
            title: Text(blockedNotice.title),
            message: Text(blockedNotice.detail)
          )
          .accessibilityIdentifier("mls-send-blocked-banner")
        }
        if let soloLink, let inviteURL = soloLink.inviteUrl {
          MLSSoloGroupInviteHeroBanner(
            groupTitle: controller.groupTitle ?? String(localized: "New Group", comment: "Fallback title for solo invite banner"),
            inviteURLString: inviteURL,
            mode: soloLink.mode,
            onCopyFeedback: {
              appState.toastManager.show(
                ToastItem(
                  message: String(localized: "Invite link copied", comment: "Toast shown when copying solo group invite link"),
                  icon: "checkmark.circle.fill"
                )
              )
            },
            onSendViaBlueskyDM: {
              if let inviteLink = MLSInviteRoutingLink(soloLink) {
                soloDMShareLink = inviteLink
              }
            },
            onDismiss: {
              MLSSoloGroupInviteBannerStore.shared.dismiss(for: conversationId)
            }
          )
        } else if showsWaitingForMembers {
          VStack(alignment: .leading, spacing: Space.sm) {
            CatbirdNotice(
              tone: .info,
              title: Text("Waiting for Members", comment: "Banner title in an encrypted group before any other member joins"),
              message: Text(
                "Messages can be sent once at least one other person joins this encrypted group.",
                comment: "Banner body explaining why sending is paused until another member joins an encrypted group"
              )
            )
            if controller.isInviteLinkAdmin {
              Button {
                showingAddMembersSheet = true
              } label: {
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
            groupName: controller.groupTitle
              ?? MLSAwaitingWelcomeBannerStore.shared.awaitingTitle(for: conversationId)
              ?? String(localized: "this group", comment: "Fallback group name in waiting-for-Welcome banner")
          )
        }
        if showsPendingJoinRequests {
          MLSPendingJoinRequestsPill(pendingCount: pendingJoinCount) {
            showingJoinRequestsSheet = true
          }
        }
        if let pendingCreationStatus = controller.pendingCreationStatus {
          MLSPendingGroupCreationBanner(
            status: pendingCreationStatus,
            isBusy: controller.isMutatingPendingCreation,
            onRetry: { Task { await controller.retryPendingCreation(appState: appState) } },
            onCancel: { Task { await cancelPendingCreation() } }
          )
        }
        if let groupInfoError = controller.groupInfoError {
          CatbirdNotice(
            tone: .danger,
            message: Text(verbatim: groupInfoError),
            onDismiss: { controller.groupInfoError = nil }
          )
        }
        if showsUploading {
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
        if showsSyncIncomplete {
          Button {
            showingChatCheckup = true
          } label: {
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

  /// Encrypts and uploads an image (picked or pasted) and stages it in the composer.
  private func attachImage(_ process: @escaping @MainActor (MLSImageSender) async -> MLSImageEmbed?) {
      guard let source = controller.dataSource else { return }
      let revision = source.attachmentRevision
    Task { @MainActor in
        guard isCurrentScene, showsComposer, controller.dataSource === source,
          source.attachmentRevision == revision
        else { return }
      if imageSender == nil {
        imageSender = MLSImageSender(client: appState.client, coordinator: appState.mlsCoordinator)
      }
        guard let sender = imageSender, !sender.isUploading else {
          imageAttachmentError = String(localized: "Wait for the current image to finish uploading, then try again.")
          return
        }
        let result = await process(sender)
        guard isCurrentScene, showsComposer, controller.dataSource === source,
          source.finishImageUpload(result, startedAt: revision)
        else { return }
        if result != nil {
        embedPreviewUIImage = sender.lastPreviewImage
      } else {
        imageAttachmentError = sender.uploadError
          ?? String(localized: "Could not attach image. Please try again.", comment: "Fallback alert message when encrypting or uploading an MLS chat image fails")
      }
    }
  }

    private func composerAttachment(for embed: MLSEmbedData?) -> ChatComposerAttachment? {
      switch embed {
      case .image(let image):
        return ChatComposerAttachment(kind: .photo, subtitle: image.altText, thumbnail: embedPreviewUIImage)
      case .gif: return ChatComposerAttachment(kind: .gif, thumbnail: embedPreviewUIImage)
      case .post, .link, .groupInvitation, .unknown:
        return ChatComposerAttachment(kind: .post, thumbnail: embedPreviewUIImage)
      case .audio: return ChatComposerAttachment(kind: .voice)
      case nil: return nil
      }
    }

    private func openBluemoji(for source: MLSConversationDataSource) {
      guard isCurrentScene, showsComposer, controller.dataSource === source, editSession.message == nil else { return }
      source.warmSendServiceAuthIfNeeded()
      showingBluemojiPicker = true
    }

  private func makeComposerConfig(for dataSource: MLSConversationDataSource) -> InlineComposerConfig? {
    guard dataSource.hasResolvedConsent, !dataSource.isPendingRequest else { return nil }
    guard showsComposer else {
      // Closed or left: the state bar keeps the bottom of the chat and says why.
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
        || voiceSender.isUploading
        || (imageSender?.isUploading == true),
      onSend: { text in
        if let messageToEdit = editSession.prepareSubmission(draftText: text) {
          Task { @MainActor in
            let succeeded = await dataSource.editMessage(
              messageID: messageToEdit.id,
              newText: text
            )
            editSession.finish(succeeded: succeeded)
          }
        } else {
          embedPreviewUIImage = nil
          // sendMessage plays .messageSent once it accepts the send.
          Task { @MainActor in
            await dataSource.sendMessage(text: text)
          }
        }
      },
      onAttachTapped: {
        dataSource.warmSendServiceAuthIfNeeded()
      },
      onFocus: {
        dataSource.warmSendServiceAuthIfNeeded()
      },
      onTypingChanged: { isTyping in
        if isTyping {
          dataSource.warmSendServiceAuthIfNeeded()
        }
      },
      onPhotoPicker: {
        guard showsComposer else { return }
        dataSource.warmSendServiceAuthIfNeeded()
        // Defer past UIKit UIButton.menu dismissal so PHPickerViewController is never dropped
        // as an overlapping presentation on the hosting view controller.
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(80))
          guard showsComposer else { return }
          showingPhotoPicker = true
        }
      },
        onBluemojiPicker: { openBluemoji(for: dataSource) },
      onGifPicker: {
        guard showsComposer else { return }
        dataSource.warmSendServiceAuthIfNeeded()
        showingGifPicker = true
      },
      onPostPicker: {
        guard showsComposer else { return }
        dataSource.warmSendServiceAuthIfNeeded()
        showingPostPicker = true
      },
      onPasteImage: { data in
        guard showsComposer else { return }
        dataSource.warmSendServiceAuthIfNeeded()
        attachImage { sender in
          await sender.processImage(data: data, convoId: conversationId, coordinator: appState.mlsCoordinator)
        }
      },
      attachment: composerAttachment(for: dataSource.attachedEmbed),
      onEmbedRemoved: {
        dataSource.attachedEmbed = nil
        embedPreviewUIImage = nil
      },
      reply: dataSource.replyTarget.map {
        ChatComposerReply(
          senderName: $0.senderDisplayName,
          text: dataSource.replyPreviewText(for: $0)
        )
      },
      onCancelReply: {
        dataSource.replyTarget = nil
      },
      draftKey: ChatComposerDraftKey(accountDID: appState.userDID, conversationID: conversationId),
      voiceMode: voiceSender.voiceMode,
      voicePreviewURL: voiceSender.voicePreviewURL,
      voiceRecordingDuration: voiceSender.recordingDuration,
      onVoiceRecordingStarted: {
        guard showsComposer, !dataSource.isSendBlockedByRecovery else { return }
        dataSource.warmSendServiceAuthIfNeeded()
        voiceSender.startRecording()
      },
      onVoiceRecordingLocked: {
        voiceSender.lockRecording()
      },
      onVoiceRecordingStopped: {
        Task { @MainActor in
          await voiceSender.stopRecordingToPreview()
        }
      },
      onVoiceRecordingCancelled: {
        voiceSender.cancelOrDiscard()
      },
      onVoicePreviewSend: {
        Task { @MainActor in
          if let audioEmbed = await voiceSender.sendPreview(
            convoId: conversationId,
            coordinator: appState.mlsCoordinator
          ) {
            await dataSource.sendVoiceMessage(audioEmbed)
          } else {
            voiceSendError = voiceSender.voiceError
              ?? String(localized: "Your voice message couldn’t be sent. Try again.", comment: "Fallback alert message when sending an encrypted voice message fails")
          }
        }
      },
      onVoicePreviewDiscard: {
        voiceSender.cancelOrDiscard()
      },
      isEditMode: editSession.message != nil,
      editMessageText: editSession.draftText,
      onCancelEdit: {
        editSession.cancel()
      },
      prefillText: pendingDraftText,
      onPrefillApplied: {
        pendingDraftText = nil
      },
      hintMessage: voiceSender.voiceError,
      onHintShown: {
        Task { @MainActor in voiceSender.voiceError = nil }
      },
      smartReply: smartReplyInEncryptedChats
        ? ChatSmartReplyConversation(threadID: conversationId, selfIDs: [appState.userDID])
          : nil,
        mentionSource: dataSource.makeEncryptedMentionSource(
          additionalMemberDIDs: { [weak controller] in controller?.memberDIDs ?? [] }
        )
    )
  }

  private var nonSelfParticipantDIDs: [String] {
    controller.nonSelfParticipantDIDs(currentUserDID: appState.userDID)
  }

  /// The conversation's name: the other person's current profile name in a one-on-one chat,
  /// the group's title otherwise.
  private var headerTitle: String {
    controller.displayTitle(
      currentUserDID: appState.userDID,
      fallback: String(
        localized: "Encrypted Chat",
        comment: "Fallback navigation title for an unnamed MLS encrypted chat"
      )
    )
  }

  /// Participants other than this account, with whatever profile data has loaded.
  private var headerParticipants: [MLSParticipantViewModel] {
    controller.nonSelfParticipants(currentUserDID: appState.userDID)
  }

  @ViewBuilder
  private var headerAvatar: some View {
    let participants = headerParticipants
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
        currentUserDID: appState.userDID
      )
    }
  }

  @ViewBuilder
  private var moderationMenuItems: some View {
    let participants = nonSelfParticipantDIDs
    if participants.count == 1, let peerDID = participants.first {
      let profile = controller.dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(peerDID)]
      let handleLabel = profile.map { "@\($0.handle)" }
      Button {
        reportTarget = MLSModerationTarget(
          did: peerDID,
          handle: profile?.handle,
          displayName: profile?.displayName ?? handleLabel ?? peerDID
        )
      } label: {
        Label("Report Account…", systemImage: "exclamationmark.bubble")
      }
      Button(role: .destructive) {
        blockTarget = MLSModerationTarget(
          did: peerDID,
          handle: profile?.handle,
          displayName: profile?.displayName
        )
      } label: {
        Label("Block Account…", systemImage: "hand.raised")
      }
    } else if participants.count > 1 {
      Menu {
        ForEach(participants, id: \.self) { peerDID in
          let profile = controller.dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(peerDID)]
          let handleLabel = profile.map { "@\($0.handle)" }
          let label = profile?.displayName ?? handleLabel ?? peerDID
          Button(label) {
            reportTarget = MLSModerationTarget(
              did: peerDID,
              handle: profile?.handle,
              displayName: label
            )
          }
        }
      } label: {
        Label("Report Participant…", systemImage: "exclamationmark.bubble")
      }
      Menu {
        ForEach(participants, id: \.self) { peerDID in
          let profile = controller.dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(peerDID)]
          let handleLabel = profile.map { "@\($0.handle)" }
          let label = profile?.displayName ?? handleLabel ?? peerDID
          Button(label, role: .destructive) {
            blockTarget = MLSModerationTarget(
              did: peerDID,
              handle: profile?.handle,
              displayName: profile?.displayName
            )
          }
        }
      } label: {
        Label("Block Participant…", systemImage: "hand.raised")
      }
    } else {
      Button {
        showingGroupInfo = true
      } label: {
        Label("Report or Block Participant…", systemImage: "hand.raised")
      }
    }
  }

  private var groupInfoSheet: some View {
    MLSConversationInfoSheet(
      conversationID: conversationId,
      members: headerParticipants,
      title: $controller.groupTitle,
      groupDescription: $controller.groupDescription,
      spaceURI: controller.spaceURI,
      isMuted: controller.isMuted,
      canManageGroup: controller.isInviteLinkAdmin,
      errorMessage: controller.groupInfoError,
      onToggleMute: { controller.toggleMute(appState: appState) },
      onSaveDetails: { await controller.saveGroupMetadata(appState: appState) },
      onSelectMember: { member in
        showingGroupInfo = false
        sceneContext.navigationManager.navigate(
          to: .profile(member.id),
          in: AppNavigationManager.chatTabIndex
        )
      },
      onAddMembers: controller.isInviteLinkAdmin ? {
        showingGroupInfo = false
        showingAddMembersSheet = true
      } : nil,
      onStartGroup: { peer in
        showingGroupInfo = false
        startGroupPrefill = EncryptedGroupPrefill(participants: [peer])
      },
      onReport: { member in
        showingGroupInfo = false
        reportTarget = MLSModerationTarget(
          did: member.id, handle: member.handle, displayName: MLSConversationInfoSheet<EmptyView>.name(of: member))
      },
      onBlock: { member in
        showingGroupInfo = false
        blockTarget = MLSModerationTarget(
          did: member.id, handle: member.handle, displayName: MLSConversationInfoSheet<EmptyView>.name(of: member))
      },
      onRemove: { member in await controller.removeMemberAsAdmin(member.id, appState: appState) },
      onLeave: {
        showingGroupInfo = false
        Task { await leaveCurrentConversation() }
      },
      onDone: { showingGroupInfo = false }
    ) {
      MLSGroupInviteSettingsSection(
        conversationId: conversationId,
        groupTitle: controller.groupTitle ?? "",
        groupDescription: controller.groupDescription,
        inviteLinks: $controller.inviteLinks,
        joinRequests: $controller.joinRequests,
        isAdmin: controller.isInviteLinkAdmin,
        onRefresh: { await controller.refreshInviteLinksAndRequests(appState: appState) }
      )
      historyBackupSection
    }
    .confirmationDialog("Resume Backups for This Group?", isPresented: $confirmingHistoryBackup, titleVisibility: .visible) {
      Button("Resume Group Backups") { Task { await controller.updateHistoryBackup(true, appState: appState) } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Members will see this change. Compatible clients can back up new messages again.")
    }
    .onAppear {
      controller.syncMuteState(userDID: appState.userDID)
    }
  }

  @ViewBuilder
  private var historyBackupSection: some View {
    if let historyBackupEnabled = controller.historyBackupEnabled {
      Section {
        Toggle("Back Up New Messages", isOn: Binding(
          get: { historyBackupEnabled },
          set: { enabled in
            if enabled {
              confirmingHistoryBackup = true
            } else {
              Task { await controller.updateHistoryBackup(false, appState: appState) }
            }
          }
        ))
        .disabled(controller.isUpdatingHistoryBackup)
        .accessibilityIdentifier("chatInfo.historyBackup")
        LabeledContent("This device") {
          Text("Supports this setting", comment: "Capability status for this device in group history backup settings")
        }
      } header: {
        Text("Group History Backup")
      } footer: {
        Text("This setting applies to future messages for everyone using a compatible client. Members can still save messages or media. Existing backups and uploaded media remain available.")
      }
    }
  }

  @MainActor
  private func consumePendingShareIfNeeded() {
    guard isCurrentScene,
      let dataSource = controller.dataSource,
      let pending = PendingChatShareStore.shared.peek(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: conversationId
      )
    else { return }
    if dataSource.attachedEmbed != nil {
      shareAwaitingReplacement = pending
      showShareReplacement = true
      return
    }
    applyPendingShare(pending)
  }

  @MainActor
  private func applyPendingShare(_ pending: PendingChatShare) {
    guard isCurrentScene,
      let dataSource = controller.dataSource,
      let owned = PendingChatShareStore.shared.consume(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: conversationId,
        expectedID: pending.id
      )
    else { return }
    dataSource.attachedEmbed = .post(owned.resolvedMLSPostEmbed())
    embedPreviewUIImage = nil
  }

  @MainActor
  private func consumePendingChatDraft() {
    let account = appState.userDID
    guard !account.isEmpty else { return }
    guard let draft = try? ChatDraftHandoff.shared.consumeDurably(
      for: conversationId,
      accountDID: account
    ),
    !draft.isEmpty
    else {
      return
    }
    pendingDraftText = draft
  }

  @MainActor
  private func leaveCurrentConversation() async {
    if await controller.leaveCurrentConversation(appState: appState) {
      dismiss()
    } else if controller.groupInfoError != nil {
      showingGroupInfo = true
    }
  }

  @MainActor
  private func cancelPendingCreation() async {
    if await controller.cancelPendingCreation(appState: appState) {
      dismiss()
    }
  }

  @MainActor
  private func initializeConversation() async {
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--mls-detail-ui-fixture") {
      controller.dataSource?.stopObserving()
      let noopPerformer = MLSMessageActionPerformer(
        edit: { _, _, _ in },
        unsend: { _, _ in },
        react: { _, _, _, _ in }
      )
      let fixtureSource = MLSConversationDataSource(
        conversationId: conversationId,
        currentUserDID: appState.userDID,
        appState: nil,
        actionPerformer: noopPerformer
      )
      fixtureSource.setActionConsentForTesting(resolved: true, pending: false)
      let peerDID = "did:plc:bob234567234567234567234"
      fixtureSource.ingestConfirmedMessageForTesting(
        MLSMessageAdapter(
          id: "mls-fixture-msg-1",
          convoID: conversationId,
          text: "Welcome to Project Labyrinth — Space epoch 3 end-to-end encrypted.",
          senderDID: peerDID,
          currentUserDID: appState.userDID,
          sentAt: Date().addingTimeInterval(-120),
          senderProfile: .init(displayName: "Bob", avatarURL: nil, handle: "bob.test"),
          reactions: [
            MLSMessageReaction(
              messageId: "mls-fixture-msg-1",
              reaction: "🔒",
              senderDID: appState.userDID,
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
          convoID: conversationId,
          text: "Resurrected MLS composer, voice, images, reactions, and Passkey PRF ready!",
          senderDID: appState.userDID,
          currentUserDID: appState.userDID,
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
      controller.groupTitle = "Project Labyrinth (E2EE)"
      controller.memberDIDs = [appState.userDID, peerDID]
      fixtureSource.updateMembers(controller.memberDIDs)
      controller.dataSource = fixtureSource
      consumePendingChatDraft()
      return
    }
    #endif
    await controller.initializeConversation(appState: appState) {
      consumePendingShareIfNeeded()
      consumePendingChatDraft()
    }
  }
}

#endif
