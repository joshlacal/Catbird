import CatbirdMLSCore
import Foundation
import OSLog

// MARK: - Actions & Data Loading

extension MLSConversationDetailController {
  func syncMuteState(userDID: String) {
    isMuted = MLSConversationMuteStore.isMuted(
      accountDID: userDID,
      conversationID: conversationId,
      in: userDefaults
    )
  }

  func initializeConversation(
    appState: AppState,
    onDataSourceReady: (@MainActor () -> Void)? = nil
  ) async {
    let effectiveState = appState.effectiveMLSAppState
    let expectedUserDID = effectiveState.userDID
    let initialChannelContext =
      appState.workspaceStore.channelContext(for: conversationId)
      ?? effectiveState.workspaceStore.channelContext(for: conversationId)
    workspaceChannelContext = initialChannelContext
    dataSource?.stopObserving()
    resetImageSender()
    editSession.cancel()
    deleteForMeMessageID = nil
    reportTarget = nil
    clearShareReplacementPrompt()
    syncMuteState(userDID: expectedUserDID)

    let source = MLSConversationDataSource(
      conversationId: conversationId,
      currentUserDID: expectedUserDID,
      appState: effectiveState,
      pendingSendStore: .shared,
      isWorkspaceChannel: initialChannelContext != nil
    )
    if let cachedTitle = effectiveState.mlsConversations.first(where: { $0.id == conversationId })?.name,
      !cachedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      groupTitle = cachedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    dataSource = source
    onDataSourceReady?()

    async let messagesLoad: Void = source.loadMessages()
    async let metadataLoad: Void = refreshMetadata(appState: appState)
    _ = await (messagesLoad, metadataLoad)
  }

  func refreshMetadata(appState: AppState) async {
    guard operations.hasCoordinator(appState) else { return }
    let expectedUserDID = appState.userDID

    async let backupTask = try? operations.historyBackupEnabled(appState, conversationId)
    async let pendingTask = try? operations.pendingGroupCreationStatus(appState, conversationId)
    async let metadataTask = try? operations.getGroupMetadata(appState, conversationId)
    async let conversationsTask = try? operations.listConversations(appState)
    async let membersTask = try? operations.listMembers(appState, conversationId)

    let backup = await backupTask
    let pending = await pendingTask
    let metadata = await metadataTask
    let conversations = (await conversationsTask) ?? []
    let members = await membersTask
    guard appState.userDID == expectedUserDID else { return }

    historyBackupEnabled = backup
    pendingCreationStatus = pending
    applyMetadataSnapshot(
      metadata: metadata,
      conversations: conversations,
      appState: appState
    )
    if let members {
      await applyMembersSnapshot(members, appState: appState, expectedUserDID: expectedUserDID)
    }
    guard appState.userDID == expectedUserDID else { return }
    let effectiveState = appState.effectiveMLSAppState
    workspaceChannelContext =
      appState.workspaceStore.channelContext(for: conversationId)
      ?? effectiveState.workspaceStore.channelContext(for: conversationId)
    await refreshInviteLinksAndRequests(appState: appState)
    if let context = workspaceChannelContext, context.shouldAutoInspectDrift {
      let owningStore =
        appState.workspaceStore.channelContext(for: conversationId) != nil
        ? appState.workspaceStore
        : effectiveState.workspaceStore
      _ = await owningStore.inspectDrift(
        appState: appState,
        workspace: context.workspace,
        channel: context.channel
      )
      guard appState.userDID == expectedUserDID else { return }
      workspaceChannelContext =
        appState.workspaceStore.channelContext(for: conversationId)
        ?? effectiveState.workspaceStore.channelContext(for: conversationId)
    }
  }

  func reconcileWorkspaceDrift(appState: AppState) async {
    guard let context = workspaceChannelContext,
      context.canViewerReconcileDrift,
      !isReconcilingWorkspaceDrift
    else { return }
    let expectedUserDID = appState.userDID
    let effectiveState = appState.effectiveMLSAppState
    let owningStore =
      appState.workspaceStore.channelContext(for: conversationId) != nil
      ? appState.workspaceStore
      : effectiveState.workspaceStore
    isReconcilingWorkspaceDrift = true
    defer { isReconcilingWorkspaceDrift = false }
    _ = await owningStore.reconcileDrift(
      appState: appState,
      workspace: context.workspace,
      channel: context.channel
    )
    guard appState.userDID == expectedUserDID else { return }
    workspaceChannelContext =
      appState.workspaceStore.channelContext(for: conversationId)
      ?? effectiveState.workspaceStore.channelContext(for: conversationId)
    await refreshMetadata(appState: appState)
  }

  func refreshInviteLinksAndRequests(appState: AppState) async {
    guard operations.hasCoordinator(appState), hasLocalConversationRow else {
      clearAdminInviteState()
      return
    }
    let expectedUserDID = appState.userDID
    do {
      let links = try await operations.listInviteLinks(appState, conversationId)
      guard appState.userDID == expectedUserDID else { return }
      inviteLinks = links
      isInviteLinkAdmin = true
      if nonSelfParticipantDIDs(currentUserDID: expectedUserDID).isEmpty,
        let activeLink = links.first(where: {
          $0.status == "active" && $0.revokedAt == nil && $0.inviteUrl != nil
        })
      {
        MLSSoloGroupInviteBannerStore.shared.restoreIfNotDismissed(activeLink, for: conversationId)
      }
      if let requests = try? await operations.listJoinRequests(appState, conversationId),
        appState.userDID == expectedUserDID
      {
        joinRequests = requests
      }
    } catch {
      guard appState.userDID == expectedUserDID else { return }
      clearAdminInviteState()
    }
  }

  func saveGroupMetadata(appState: AppState) async -> Bool {
    guard !isSavingDetails, operations.hasCoordinator(appState) else { return false }
    let expectedUserDID = appState.userDID
    isSavingDetails = true
    didSaveDetails = false
    defer { isSavingDetails = false }
    do {
      let updated = try await operations.updateGroupMetadata(
        appState,
        conversationId,
        groupTitle ?? "",
        groupDescription
      )
      guard appState.userDID == expectedUserDID else { return false }
      let updatedTitle = (updated.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      groupTitle = updatedTitle.isEmpty ? nil : updatedTitle
      groupDescription = updated.description ?? ""
      groupInfoError = nil
      didSaveDetails = true
      return true
    } catch {
      guard appState.userDID == expectedUserDID else { return false }
      groupInfoError = ChatFailureMessage.text(for: error, context: .saveChatDetails)
      logger.error("Failed to save group metadata: \(error.localizedDescription)")
      return false
    }
  }

  func updateHistoryBackup(_ enabled: Bool, appState: AppState) async {
    guard !isUpdatingHistoryBackup, operations.hasCoordinator(appState) else { return }
    let expectedUserDID = appState.userDID
    isUpdatingHistoryBackup = true
    defer { isUpdatingHistoryBackup = false }
    do {
      try await operations.setHistoryBackupEnabled(appState, conversationId, enabled)
      let refreshed = try await operations.historyBackupEnabled(appState, conversationId)
      guard appState.userDID == expectedUserDID else { return }
      historyBackupEnabled = refreshed
      groupInfoError = nil
      await dataSource?.loadMessages()
    } catch {
      guard appState.userDID == expectedUserDID else { return }
      groupInfoError = ChatFailureMessage.text(for: error, context: .updateHistoryBackup)
    }
  }

  func toggleMute(appState: AppState) {
    let expectedUserDID = appState.userDID
    let nextMuted = !isMuted
    isMuted = nextMuted
    MLSConversationMuteStore.setMuted(
      until: nextMuted ? .distantFuture : nil,
      accountDID: expectedUserDID,
      conversationID: conversationId,
      in: userDefaults
    )
    appState.updateMLSUnreadCount()
    appState.stateInvalidationBus.notify(.mlsConversationListChanged)
    Task { @MainActor [weak self] in
      guard let self, appState.userDID == expectedUserDID else { return }
      await self.operations.reloadMLSConversations(appState)
    }
  }

  @discardableResult
  func leaveCurrentConversation(appState: AppState) async -> Bool {
    guard operations.hasCoordinator(appState) else { return false }
    let expectedUserDID = appState.userDID
    do {
      let accountDid = try await operations.leaveConversation(appState, conversationId)
      await operations.purgeImageCache(accountDid)
      guard appState.userDID == expectedUserDID else { return false }
      await operations.reloadMLSConversations(appState)
      guard appState.userDID == expectedUserDID else { return false }
      notificationCenter.post(
        name: Notification.Name("MLSConversationLeft"),
        object: conversationId
      )
      return true
    } catch {
      guard appState.userDID == expectedUserDID else { return false }
      groupInfoError = ChatFailureMessage.text(for: error, context: .leaveChat)
      logger.error("Failed to leave MLS conversation: \(error.localizedDescription)")
      return false
    }
  }

  func removeMemberAsAdmin(_ memberDID: String, appState: AppState) async {
    guard operations.hasCoordinator(appState) else { return }
    let targetDID = memberDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !targetDID.isEmpty else { return }
    let expectedUserDID = appState.userDID
    do {
      try await operations.removeGroupMember(appState, conversationId, targetDID)
      guard appState.userDID == expectedUserDID else { return }
      groupInfoError = nil
      await refreshMetadata(appState: appState)
    } catch {
      guard appState.userDID == expectedUserDID else { return }
      groupInfoError = ChatFailureMessage.text(for: error, context: .removeMember)
    }
  }

  func retryPendingCreation(appState: AppState) async {
    guard operations.hasCoordinator(appState) else { return }
    let expectedUserDID = appState.userDID
    isMutatingPendingCreation = true
    defer { isMutatingPendingCreation = false }

    if let status = pendingCreationStatus, requiresDeviceReenrollment(status) {
      await operations.reenrollUnregisteredDevice(appState)
      guard appState.userDID == expectedUserDID else { return }
    }

    do {
      try await operations.retryPendingGroupCreation(appState, conversationId)
      guard appState.userDID == expectedUserDID else { return }
      pendingCreationStatus = try? await operations.pendingGroupCreationStatus(
        appState,
        conversationId
      )
      groupInfoError = nil
      await dataSource?.loadMessages()
      guard appState.userDID == expectedUserDID else { return }
      await refreshMetadata(appState: appState)
      guard appState.userDID == expectedUserDID else { return }
      await operations.reloadMLSConversations(appState)
    } catch {
      guard appState.userDID == expectedUserDID else { return }
      let updatedPending = try? await operations.pendingGroupCreationStatus(
        appState,
        conversationId
      )
      guard appState.userDID == expectedUserDID else { return }
      pendingCreationStatus = updatedPending
      groupInfoError = ChatFailureMessage.text(
        for: error,
        context: .retryEncryptedGroup,
        pendingStatus: updatedPending
      )
    }
  }

  @discardableResult
  func cancelPendingCreation(appState: AppState) async -> Bool {
    guard operations.hasCoordinator(appState) else { return false }
    let expectedUserDID = appState.userDID
    isMutatingPendingCreation = true
    defer { isMutatingPendingCreation = false }
    let currentPending = pendingCreationStatus
    do {
      try await operations.cancelPendingGroupCreation(appState, conversationId)
      guard appState.userDID == expectedUserDID else { return false }
      pendingCreationStatus = nil
      groupInfoError = nil
      await operations.reloadMLSConversations(appState)
      guard appState.userDID == expectedUserDID else { return false }
      notificationCenter.post(
        name: Notification.Name("MLSConversationLeft"),
        object: conversationId
      )
      return true
    } catch {
      guard appState.userDID == expectedUserDID else { return false }
      groupInfoError = ChatFailureMessage.text(
        for: error,
        context: .cancelEncryptedGroup,
        pendingStatus: currentPending
      )
      return false
    }
  }

  private func requiresDeviceReenrollment(_ status: PendingGroupCreationStatus) -> Bool {
    status.lastErrorCode == "DeviceNotRegistered"
      || ChatFailureMessage.serverRefusalCode(in: status.lastServerRefusal) == "DeviceNotRegistered"
  }

  private func clearAdminInviteState() {
    isInviteLinkAdmin = false
    inviteLinks = []
    joinRequests = []
  }

  private func applyMetadataSnapshot(
    metadata: MLSGroupMetadataSnapshot?,
    conversations: [MLSConversationRowSnapshot],
    appState: AppState
  ) {
    if let metadata {
      let trimmedTitle = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
      if let trimmedTitle, !trimmedTitle.isEmpty {
        groupTitle = trimmedTitle
      } else {
        groupTitle = metadata.title
      }
      groupDescription = metadata.description ?? ""
    }
    if let convo = conversations.first(where: { $0.conversationId == conversationId }) {
      hasLocalConversationRow = true
      MLSAwaitingWelcomeBannerStore.shared.clear(conversationId: conversationId)
      if groupTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
        if let convoTitle = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines),
          !convoTitle.isEmpty
        {
          groupTitle = convoTitle
        } else if let cached = appState.mlsConversations.first(where: { $0.id == conversationId })?.name,
          !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          groupTitle = cached.trimmingCharacters(in: .whitespacesAndNewlines)
        }
      }
      spaceURI = convo.spaceUri
    } else {
      hasLocalConversationRow = false
    }
  }

  private func applyMembersSnapshot(
    _ members: [String],
    appState: AppState,
    expectedUserDID: String
  ) async {
    memberDIDs = members
    dataSource?.updateMembers(members)
    if !nonSelfParticipantDIDs(currentUserDID: expectedUserDID).isEmpty {
      MLSSoloGroupInviteBannerStore.shared.dismiss(for: conversationId)
    }
    let cachedProfiles = await appState.mlsProfileEnricher.getCachedProfiles(for: members)
    guard appState.userDID == expectedUserDID else { return }
    if !cachedProfiles.isEmpty {
      dataSource?.preloadProfiles(cachedProfiles)
    }
    if let source = dataSource {
      Task { @MainActor in
        guard appState.userDID == expectedUserDID else { return }
        await source.refreshParticipantProfiles(memberDIDs: members)
      }
    }
  }
}
