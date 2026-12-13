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
  /// Off unless the person turned on reply suggestions for encrypted chats.
  @AppStorage(ChatSmartReplyPreference.encryptedChatsKey)
  private var smartReplyInEncryptedChats = ChatSmartReplyPreference.encryptedChatsDefault

  let conversationId: String

  @State private var dataSource: MLSConversationDataSource?
  @State private var groupTitle: String?
  @State private var groupDescription: String = ""
  @State private var spaceURI: String?
  @State private var memberDIDs: [String] = []
  @State private var showingGroupInfo = false
  @State private var showingLabyrinthSettings = false
  @State private var showingChatCheckup = false
  @State private var isMuted = false
  @State private var groupInfoError: String?
  @State private var historyBackupEnabled: Bool?
  @State private var isUpdatingHistoryBackup = false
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
  @State private var showingGifPicker = false
  @State private var showingPostPicker = false
  @State private var pendingDraftText: String?
  @State private var shareAwaitingReplacement: PendingChatShare?
  @State private var showShareReplacement = false
  @State private var pendingCreationStatus: PendingGroupCreationStatus?
  @State private var isMutatingPendingCreation = false

  // In-conversation moderation & group admin sheets
  @State private var reportTarget: MLSModerationTarget?
  @State private var blockTarget: MLSModerationTarget?
  @State private var reactionDetailsTarget: MLSReactionInspectionTarget?
  @State private var showingLeaveConfirmation = false
  @State private var deleteForMeMessageID: String?
  @State private var showingAddMembersSheet = false

  // Invite links, join requests & 1:1-to-group spin-out (`Spec §7.1`, `§7.4`)
  @State private var inviteLinks: [InviteLinkInfo] = []
  @State private var joinRequests: [JoinRequestInfo] = []
  @State private var isInviteLinkAdmin = false
  @State private var hasLocalConversationRow = true
  @State private var showingJoinRequestsSheet = false
  @State private var startGroupPrefill: EncryptedGroupPrefill?
  @State private var soloDMShareLink: MLSInviteRoutingLink?

  private let logger = Logger(subsystem: "blue.catbird", category: "MLSConversationDetail")

  /// Shared Chat tab navigation path so tapping a profile or post inside UnifiedChatView
  /// pushes onto the Chat tab stack and fires onDisappear (clearing active-convo state per PR #54).
  private var chatNavigationPath: Binding<NavigationPath> {
    sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
  }

  private var isChatTabActive: Bool {
    sceneContext.navigationManager.currentTabIndex == AppNavigationManager.chatTabIndex
  }

  private var showsComposer: Bool {
    guard let dataSource,
          dataSource.hasResolvedConsent,
          !dataSource.isPendingRequest,
          !dataSource.isRemovedFromGroup else {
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
    if historyBackupEnabled == false {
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
      && hasLocalConversationRow
      && !MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(conversationId)
      && pendingCreationStatus == nil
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
      } else if let dataSource {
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
                systemImage: "person.3.fill"
              )
            }
          }
          Button {
            showingLabyrinthSettings = true
          } label: {
            Label("Encrypted Chat Backups", systemImage: "key.shield")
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
      groupInfoSheet.task { await refreshMetadata() }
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
          requests: $joinRequests,
          onRefresh: { await refreshInviteLinksAndRequests() }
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
        groupTitle: groupTitle ?? String(localized: "New Group", comment: "Fallback title when sharing solo group invite via Bluesky DM"),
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
        dataSource?.attachedEmbed = .gif(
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
        dataSource?.attachedEmbed = .post(PendingChatShare.makeMLSPostEmbed(from: post))
        embedPreviewUIImage = nil
      }
    }
    .sheet(isPresented: $showingAddMembersSheet) {
      MLSAddGroupMembersSheet(
        conversationId: conversationId,
        groupTitle: groupTitle ?? String(localized: "Encrypted Group", comment: "Fallback title when adding members to an encrypted group"),
        existingMemberDIDs: Set(memberDIDs.map { MLSProfileEnricher.canonicalDID($0) } + [MLSProfileEnricher.canonicalDID(appState.userDID)]),
        onMembersUpdated: {
          await refreshMetadata()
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
    .sheet(item: $reportTarget) { target in
      MLSReportSpamSheet(
        conversationId: conversationId,
        reportedDid: target.did,
        reportedDisplayName: target.displayName ?? target.handle.map { "@\($0)" } ?? target.did,
        messageId: target.messageId
      )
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
      if let dataSource, let message = dataSource.message(for: target.id) {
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
        guard let messageID = deleteForMeMessageID, let dataSource else { return }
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
      dataSource?.setForegroundActive(phase == .active)
      if phase == .active {
        if isChatTabActive {
          MLSActiveConversationTracker.shared.setActive(conversationId)
        }
        Task { await dataSource?.loadMessages() }
        consumePendingChatDraft()
      } else {
        MLSActiveConversationTracker.shared.setInactive(conversationId)
      }
    }
    .onChange(of: isChatTabActive) { _, active in
      if active {
        MLSActiveConversationTracker.shared.setActive(conversationId)
      } else {
        MLSActiveConversationTracker.shared.setInactive(conversationId)
      }
    }
    .onChange(of: appState.mlsCoordinator?.lastChangeEvent) { _, event in
      guard let event else { return }
      switch event {
      case .inviteLinksUpdated(let cid) where cid == conversationId:
        Task { await refreshInviteLinksAndRequests() }
      case .joinRequestsUpdated(let cid, _, _) where cid == conversationId:
        Task { await refreshInviteLinksAndRequests() }
      case .conversationsUpdated:
        Task { await refreshMetadata() }
      case .messagesUpdated(let cid) where cid == conversationId:
        Task { await refreshMetadata() }
      default:
        break
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: ChatDraftHandoff.didStoreDraft)) { _ in
      consumePendingChatDraft()
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSOpenConversationInfo"))) { note in
      if let targetID = note.object as? String, targetID == conversationId {
        showingGroupInfo = true
      }
    }
    .onAppear {
      if isChatTabActive {
        MLSActiveConversationTracker.shared.setActive(conversationId)
      }
      consumePendingShareIfNeeded()
      consumePendingChatDraft()
    }
    .onDisappear {
      MLSActiveConversationTracker.shared.setInactive(conversationId)
      voiceSender.cancelOrDiscard()
      dataSource?.stopObserving()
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
      || (!hasLocalConversationRow && !dataSource.isPendingRequest && !dataSource.hasResolvedConsent)
    let pendingJoinCount = joinRequests.filter { $0.status == "pending" }.count
    let showsPendingJoinRequests = isInviteLinkAdmin && pendingJoinCount > 0
    let showsUploading = imageSender?.isUploading == true
    let showsSyncIncomplete = appState.mlsSyncIncompleteConversationIDs.contains(conversationId)

    let hasAnyBanner = dataSource.isRemovedFromGroup
      || blockedNotice != nil
      || hasSoloInvite
      || showsWaitingForMembers
      || showsAwaitingWelcome
      || showsPendingJoinRequests
      || pendingCreationStatus != nil
      || showsUploading
      || showsSyncIncomplete

    if hasAnyBanner {
      VStack(spacing: Space.sm) {
        if dataSource.isRemovedFromGroup {
          CatbirdNotice(
            tone: .warning,
            title: "You Were Removed From This Group",
            message: "You can still read your saved messages here, but you can no longer send messages or receive new ones."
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
            groupTitle: groupTitle ?? String(localized: "New Group", comment: "Fallback title for solo invite banner"),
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
            if isInviteLinkAdmin {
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
            groupName: groupTitle
              ?? MLSAwaitingWelcomeBannerStore.shared.awaitingTitle(for: conversationId)
              ?? String(localized: "this group", comment: "Fallback group name in waiting-for-Welcome banner")
          )
        }
        if showsPendingJoinRequests {
          MLSPendingJoinRequestsPill(pendingCount: pendingJoinCount) {
            showingJoinRequestsSheet = true
          }
        }
        if let pendingCreationStatus {
          MLSPendingGroupCreationBanner(
            status: pendingCreationStatus,
            isBusy: isMutatingPendingCreation,
            onRetry: { Task { await retryPendingCreation() } },
            onCancel: { Task { await cancelPendingCreation() } }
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
    Task { @MainActor in
      if imageSender == nil {
        imageSender = MLSImageSender(client: appState.client, coordinator: appState.mlsCoordinator)
      }
      guard let sender = imageSender else { return }
      if let embed = await process(sender) {
        dataSource?.attachedEmbed = .image(embed)
        embedPreviewUIImage = sender.lastPreviewImage
      } else {
        imageAttachmentError = sender.uploadError
          ?? String(localized: "Could not attach image. Please try again.", comment: "Fallback alert message when encrypting or uploading an MLS chat image fails")
      }
    }
  }

  private func composerAttachment(for embed: MLSEmbedData?) -> ChatComposerAttachment? {
    switch embed {
    case .image: return ChatComposerAttachment(kind: .photo, thumbnail: embedPreviewUIImage)
    case .gif: return ChatComposerAttachment(kind: .gif, thumbnail: embedPreviewUIImage)
    case .post: return ChatComposerAttachment(kind: .post, thumbnail: embedPreviewUIImage)
    case .audio: return ChatComposerAttachment(kind: .voice)
    case .link, .groupInvitation, .unknown: return ChatComposerAttachment(kind: .post, thumbnail: embedPreviewUIImage)
    case nil: return nil
    }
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
        : nil
    )
  }

  private var nonSelfParticipantDIDs: [String] {
    var seen = Set<String>()
    var combined: [String] = []
    for raw in memberDIDs + (dataSource?.participantDIDs ?? []) {
      let root = MLSCredentialBinding.credentialRootDID(raw)
      let candidate = root.isEmpty ? raw : root
      guard !candidate.isEmpty,
            !MLSCredentialBinding.isSameAccount(candidate, as: appState.userDID),
            seen.insert(candidate).inserted else {
        continue
      }
      combined.append(candidate)
    }
    return combined
  }

  /// The conversation's name: the other person's current profile name in a one-on-one chat,
  /// the group's title otherwise.
  private var headerTitle: String {
    MLSConversationDisplayTitle.resolve(
      storedTitle: groupTitle,
      participants: titleParticipants,
      currentUserDID: appState.userDID
    ) ?? String(localized: "Encrypted Chat", comment: "Fallback navigation title for an unnamed MLS encrypted chat")
  }

  /// The people the title counts: the current member roster once it has loaded, so someone
  /// who left is not counted, and the people seen in loaded messages before then.
  private var titleParticipants: [MLSParticipantViewModel] {
    guard !memberDIDs.isEmpty else { return headerParticipants }
    var seen = Set<String>()
    var dids: [String] = []
    for raw in memberDIDs {
      let root = MLSCredentialBinding.credentialRootDID(raw)
      let candidate = root.isEmpty ? raw : root
      guard !candidate.isEmpty,
            !MLSCredentialBinding.isSameAccount(candidate, as: appState.userDID),
            seen.insert(candidate).inserted else {
        continue
      }
      dids.append(candidate)
    }
    return participantModels(for: dids)
  }

  /// Participants other than this account, with whatever profile data has loaded.
  private var headerParticipants: [MLSParticipantViewModel] {
    participantModels(for: nonSelfParticipantDIDs)
  }

  private func participantModels(for dids: [String]) -> [MLSParticipantViewModel] {
    dids.map { did in
      let profile = dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(did)]
      return MLSParticipantViewModel(
        id: did,
        handle: profile?.handle ?? did,
        displayName: profile?.displayName,
        avatarURL: profile?.avatarURL
      )
    }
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
      let profile = dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(peerDID)]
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
          let profile = dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(peerDID)]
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
          let profile = dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(peerDID)]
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
      title: $groupTitle,
      groupDescription: $groupDescription,
      spaceURI: spaceURI,
      isMuted: isMuted,
      canManageGroup: isInviteLinkAdmin,
      errorMessage: groupInfoError,
      onToggleMute: toggleMute,
      onSaveDetails: saveGroupMetadata,
      onSelectMember: { member in
        showingGroupInfo = false
        sceneContext.navigationManager.navigate(
          to: .profile(member.id),
          in: AppNavigationManager.chatTabIndex
        )
      },
      onAddMembers: isInviteLinkAdmin ? {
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
      onRemove: { member in await removeMemberAsAdmin(member.id) },
      onLeave: {
        showingGroupInfo = false
        Task { await leaveCurrentConversation() }
      },
      onDone: { showingGroupInfo = false }
    ) {
      MLSGroupInviteSettingsSection(
        conversationId: conversationId,
        groupTitle: groupTitle ?? "",
        groupDescription: groupDescription,
        inviteLinks: $inviteLinks,
        joinRequests: $joinRequests,
        isAdmin: isInviteLinkAdmin,
        onRefresh: { await refreshInviteLinksAndRequests() }
      )
      historyBackupSection
    }
    .confirmationDialog("Resume Backups for This Group?", isPresented: $confirmingHistoryBackup, titleVisibility: .visible) {
      Button("Resume Group Backups") { Task { await updateHistoryBackup(true) } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Members will see this change. Compatible clients can back up new messages again.")
    }
    .onAppear {
      isMuted = MLSConversationMuteStore.isMuted(accountDID: appState.userDID, conversationID: conversationId)
    }
  }

  @ViewBuilder
  private var historyBackupSection: some View {
    if let historyBackupEnabled {
      Section {
        Toggle("Back Up New Messages", isOn: Binding(
          get: { historyBackupEnabled },
          set: { enabled in
            if enabled {
              confirmingHistoryBackup = true
            } else {
              Task { await updateHistoryBackup(false) }
            }
          }
        ))
        .disabled(isUpdatingHistoryBackup)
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

  /// Mutes or unmutes notifications and the tab badge for this chat.
  private func toggleMute() {
    let muted = !isMuted
    isMuted = muted
    MLSConversationMuteStore.setMuted(
      until: muted ? .distantFuture : nil,
      accountDID: appState.userDID,
      conversationID: conversationId
    )
    appState.updateMLSUnreadCount()
    Task { await appState.loadMLSConversations() }
  }

  @MainActor
  private func consumePendingShareIfNeeded() {
    guard isCurrentScene,
          let dataSource,
          let pending = PendingChatShareStore.shared.peek(
            sceneID: sceneContext.sceneID,
            accountDID: sceneContext.accountDID,
            convoId: conversationId
          ) else { return }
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
          let dataSource,
          let owned = PendingChatShareStore.shared.consume(
            sceneID: sceneContext.sceneID,
            accountDID: sceneContext.accountDID,
            convoId: conversationId,
            expectedID: pending.id
          ) else { return }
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
    !draft.isEmpty else {
      return
    }
    pendingDraftText = draft
  }

  @MainActor
  private func leaveCurrentConversation() async {
    guard let coordinator = appState.mlsCoordinator else { return }
    do {
      _ = try await coordinator.leaveConversation(conversationId: conversationId)
      await MLSImageCache.shared.purge(for: coordinator.accountDid)
      await appState.loadMLSConversations()
      NotificationCenter.default.post(
        name: Notification.Name("MLSConversationLeft"),
        object: conversationId
      )
      dismiss()
    } catch {
      groupInfoError = ChatFailureMessage.text(for: error, context: .leaveChat)
      showingGroupInfo = true
    }
  }

  @MainActor
  private func retryPendingCreation() async {
    guard let coordinator = appState.mlsCoordinator else { return }
    isMutatingPendingCreation = true
    defer { isMutatingPendingCreation = false }
    if let status = pendingCreationStatus,
       status.lastErrorCode == "DeviceNotRegistered"
       || ChatFailureMessage.serverRefusalCode(in: status.lastServerRefusal) == "DeviceNotRegistered"
    {
      _ = await appState.attemptUnregisteredMLSDeviceReenrollment(using: coordinator, force: true)
    }
    do {
      _ = try await coordinator.retryPendingGroupCreation(conversationId: conversationId)
      pendingCreationStatus = try? await coordinator.pendingGroupCreationStatus(conversationId: conversationId)
      await dataSource?.loadMessages()
      await refreshMetadata()
      await appState.loadMLSConversations()
    } catch {
      let updatedPending = try? await coordinator.pendingGroupCreationStatus(conversationId: conversationId)
      pendingCreationStatus = updatedPending
      groupInfoError = ChatFailureMessage.text(
        for: error,
        context: .retryEncryptedGroup,
        pendingStatus: updatedPending
      )
    }
  }

  @MainActor
  private func cancelPendingCreation() async {
    guard let coordinator = appState.mlsCoordinator else { return }
    isMutatingPendingCreation = true
    defer { isMutatingPendingCreation = false }
    let currentPending = pendingCreationStatus
    do {
      _ = try await coordinator.cancelPendingGroupCreation(conversationId: conversationId)
      pendingCreationStatus = nil
      await appState.loadMLSConversations()
      NotificationCenter.default.post(
        name: Notification.Name("MLSConversationLeft"),
        object: conversationId
      )
      dismiss()
    } catch {
      groupInfoError = ChatFailureMessage.text(
        for: error,
        context: .cancelEncryptedGroup,
        pendingStatus: currentPending
      )
    }
  }

  @MainActor
  private func initializeConversation() async {
    dataSource?.stopObserving()
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--mls-detail-ui-fixture") {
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
      groupTitle = "Project Labyrinth (E2EE)"
      memberDIDs = [appState.userDID, peerDID]
      fixtureSource.updateMembers(memberDIDs)
      dataSource = fixtureSource
      consumePendingChatDraft()
      return
    }
    #endif
    let source = MLSConversationDataSource(
      conversationId: conversationId,
      currentUserDID: appState.userDID,
      appState: appState,
      pendingSendStore: .shared
    )
    if let cachedTitle = appState.mlsConversations.first(where: { $0.id == conversationId })?.name,
       !cachedTitle.isEmpty {
      groupTitle = cachedTitle
    }
    dataSource = source
    consumePendingShareIfNeeded()
    consumePendingChatDraft()
    async let messagesLoad: Void = source.loadMessages()
    async let metadataLoad: Void = refreshMetadata()
    _ = await (messagesLoad, metadataLoad)
  }

  @MainActor
  private func refreshMetadata() async {
    guard let coordinator = appState.mlsCoordinator else { return }
    async let backupTask = coordinator.historyBackupEnabled(conversationId: conversationId)
    async let pendingTask = coordinator.pendingGroupCreationStatus(conversationId: conversationId)
    async let metadataTask = coordinator.getGroupMetadata(conversationId: conversationId)
    async let conversationsTask = coordinator.listConversations(limit: 200)
    async let membersTask = coordinator.listMembers(conversationId: conversationId)

    historyBackupEnabled = try? await backupTask
    pendingCreationStatus = try? await pendingTask
    if let metadata = try? await metadataTask {
      groupTitle = metadata.title
      groupDescription = metadata.description ?? ""
    }
    let conversations = (try? await conversationsTask) ?? []
    if let convo = conversations.first(where: { $0.conversationId == conversationId }) {
      hasLocalConversationRow = true
      MLSAwaitingWelcomeBannerStore.shared.clear(conversationId: conversationId)
      if groupTitle == nil {
        groupTitle = convo.title
      }
      spaceURI = convo.spaceUri
    } else {
      hasLocalConversationRow = false
    }
    if let members = try? await membersTask {
      memberDIDs = members
      dataSource?.updateMembers(members)
      if nonSelfParticipantDIDs.count > 0 {
        MLSSoloGroupInviteBannerStore.shared.dismiss(for: conversationId)
      }
      let cachedProfiles = await appState.mlsProfileEnricher.getCachedProfiles(for: members)
      if !cachedProfiles.isEmpty {
        dataSource?.preloadProfiles(cachedProfiles)
      }
      if let source = dataSource {
        Task { await source.refreshParticipantProfiles(memberDIDs: members) }
      }
    }
    await refreshInviteLinksAndRequests()
  }

  @MainActor
  private func refreshInviteLinksAndRequests() async {
    guard let coordinator = appState.mlsCoordinator, hasLocalConversationRow else {
      isInviteLinkAdmin = false
      inviteLinks = []
      joinRequests = []
      return
    }
    do {
      let links = try await coordinator.listInviteLinks(conversationId: conversationId, includeRevoked: false)
      inviteLinks = links
      isInviteLinkAdmin = true
      if nonSelfParticipantDIDs.isEmpty,
         let activeShareableLink = links.first(where: { $0.status == "active" && $0.revokedAt == nil && $0.inviteUrl != nil })
      {
        MLSSoloGroupInviteBannerStore.shared.restoreIfNotDismissed(activeShareableLink, for: conversationId)
      }
      if let requests = try? await coordinator.listJoinRequests(conversationId: conversationId) {
        joinRequests = requests
      }
    } catch {
      // Non-admin members and 1:1 direct conversations are rejected by `listInviteLinks`;
      // hide admin invite-link controls cleanly without surfacing a false error.
      isInviteLinkAdmin = false
      inviteLinks = []
      joinRequests = []
    }
  }

  @MainActor
  private func updateHistoryBackup(_ enabled: Bool) async {
    guard !isUpdatingHistoryBackup, let coordinator = appState.mlsCoordinator else { return }
    isUpdatingHistoryBackup = true
    defer { isUpdatingHistoryBackup = false }
    do {
      try await coordinator.setHistoryBackupEnabled(conversationId: conversationId, enabled: enabled)
      historyBackupEnabled = try await coordinator.historyBackupEnabled(conversationId: conversationId)
      groupInfoError = nil
      await dataSource?.loadMessages()
    } catch {
      groupInfoError = ChatFailureMessage.text(for: error, context: .updateHistoryBackup)
    }
  }

  @MainActor
  private func saveGroupMetadata() async -> Bool {
    guard let coordinator = appState.mlsCoordinator else { return false }
    do {
      let updated = try await coordinator.updateGroupMetadata(
        conversationId: conversationId,
        title: groupTitle ?? "",
        description: groupDescription
      )
      let updatedTitle = updated.title ?? ""
      groupTitle = updatedTitle.isEmpty ? nil : updatedTitle
      groupDescription = updated.description ?? ""
      groupInfoError = nil
      return true
    } catch {
      groupInfoError = ChatFailureMessage.text(for: error, context: .saveChatDetails)
      logger.error("Failed to save group metadata: \(error.localizedDescription)")
      return false
    }
  }

  @MainActor
  private func removeMemberAsAdmin(_ memberDID: String) async {
    guard let coordinator = appState.mlsCoordinator else { return }
    let targetDID = memberDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !targetDID.isEmpty else { return }
    do {
      try await coordinator.removeGroupMember(
        actorRole: .admin,
        conversationId: conversationId,
        targetDid: targetDID
      )
      groupInfoError = nil
      await refreshMetadata()
    } catch {
      groupInfoError = ChatFailureMessage.text(for: error, context: .removeMember)
    }
  }
}

#endif
