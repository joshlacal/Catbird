import CatbirdMLSCore
import Foundation

// MARK: - Workspace Mutations & Drift Reconciliation

extension WorkspaceStore {
  @discardableResult
  func createWorkspace(appState: AppState, draft: WorkspaceCreationDraft) async -> WorkspaceSummary? {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }

    guard let host = resolvedHost(useCustom: draft.useCustomHost, customOrigin: draft.customHostOrigin) else {
      statusBannerError = String(
        localized: "Enter a valid group host URL (for example, https://groups.example.com).",
        comment: "Validation error for invalid custom group-host URL."
      )
      return nil
    }
    optInToWorkspaces(for: appState.userDID)

    do {
      try await requireMembershipCheck(appState: appState)
      let handle = try WorkspaceOperations.fullWorkspaceHandle(draft.handle, hostOrigin: host.origin)
      let admissionToken =
        draft.useCustomHost ? nil : try await operations.requestWorkspaceAdmission(appState, host.did)
      let actorDID = sessionResolution.effectiveMLSActorDID ?? appState.userDID
      let sequencerDID =
        CatbirdGatewayConfiguration.current.mlsServiceDID(for: actorDID)
        ?? CatbirdWorkspaceDefaults.defaultSequencerDID
      let cleanDescription = draft.description?.trimmingCharacters(in: .whitespacesAndNewlines)
      let input = CreateWorkspaceInput(
        hostOrigin: host.origin,
        hostDid: host.did,
        handle: handle,
        displayName: draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
        description: (cleanDescription?.isEmpty ?? true) ? nil : cleanDescription,
        joinPolicy: draft.joinPolicy,
        metaPublicRead: draft.joinPolicy == "open",
        stewards: [actorDID],
        admissionToken: admissionToken,
        defaultSequencerDid: sequencerDID,
        archiveIndexerDid: nil,
        defaultHistoryVisibility: draft.historyVisibility.channelHistoryPolicy,
        defaultHistoryRollingDays: draft.historyVisibility.rollingDaysCount
      )
      let created = try await operations.createWorkspace(appState, input)
      upsertWorkspace(created)
      selection = .workspace(created.groupDid)
      CatbirdFeedback.play(.follow)
      return created
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "create this workspace", comment: "Error action when creating a workspace fails.")
      )
      return nil
    }
  }

  @discardableResult
  func enableChannels(
    appState: AppState,
    for group: JoinedGroupWithoutChannels,
    defaultHistoryPolicy: ChannelHistoryPolicy = .shared
  ) async -> WorkspaceSummary? {
    guard group.viewerIsAdmin else { return nil }
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }
    optInToWorkspaces(for: appState.userDID)

    do {
      try await requireMembershipCheck(appState: appState)
      let actorDID = sessionResolution.effectiveMLSActorDID ?? appState.userDID
      let sequencerDID =
        CatbirdGatewayConfiguration.current.mlsServiceDID(for: actorDID)
        ?? CatbirdWorkspaceDefaults.defaultSequencerDID
      let input = EnableChannelsInput(
        groupDid: group.groupDid,
        hostOrigin: group.hostOrigin,
        hostDid: group.hostDid,
        defaultSequencerDid: sequencerDID,
        archiveIndexerDid: nil,
        defaultHistoryVisibility: defaultHistoryPolicy
      )
      let enabled = try await operations.enableChannelsForGroup(appState, input)
      groupsWithoutChannels.removeAll { $0.groupDid == group.groupDid }
      if actingGroupPlaceholder?.groupDid == group.groupDid {
        actingGroupPlaceholder = nil
      }
      upsertWorkspace(enabled)
      selection = .workspace(enabled.groupDid)
      CatbirdFeedback.play(.follow)
      return enabled
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(
          localized: "enable channels for this group", comment: "Error action when enabling channels fails.")
      )
      return nil
    }
  }

  @discardableResult
  func joinWorkspace(
    appState: AppState,
    identifier: String,
    inviteCode: String? = nil
  ) async -> WorkspaceSummary? {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }
    optInToWorkspaces(for: appState.userDID)

    do {
      let outcome = try await operations.joinWorkspace(appState, identifier, inviteCode)
      applyDiscoveryResult(outcome.discovery)
      if let joined = outcome.joinedWorkspace {
        upsertWorkspace(joined)
        selection = .workspace(joined.groupDid)
        CatbirdFeedback.play(.follow)
      }
      forgetPendingJoin(identifier, accountDID: appState.userDID)
      return outcome.joinedWorkspace
    } catch WorkspaceMembershipError.awaitingApproval {
      rememberPendingJoin(identifier, accountDID: appState.userDID)
      return nil
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "join this workspace", comment: "Error action when joining a workspace fails.")
      )
      return nil
    }
  }

  @discardableResult
  func createCategory(
    appState: AppState,
    workspace: WorkspaceSummary,
    name: String,
    collapsedByDefault: Bool = false
  ) async -> CategoryRecordDto? {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }

    do {
      let nextOrder = Int64((workspace.categories.map(\.order).max() ?? 0) + 100)
      let params = WorkspaceCategoryCreateParams(
        groupDid: workspace.groupDid,
        hostOrigin: workspace.hostOrigin,
        hostDid: workspace.hostDid,
        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
        order: nextOrder,
        collapsedByDefault: collapsedByDefault
      )
      let category = try await operations.createCategory(appState, params)
      appendCategory(category, toWorkspace: workspace.groupDid)
      return category
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "create this category", comment: "Error action when creating a category fails.")
      )
      return nil
    }
  }

  @discardableResult
  func createChannel(
    appState: AppState,
    workspace: WorkspaceSummary,
    draft: WorkspaceChannelDraft
  ) async -> ChannelRecordDto? {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }

    do {
      try await requireMembershipCheck(appState: appState)
      let nextOrder = Int64((workspace.channels.map(\.order).max() ?? 0) + 10)
      let cleanTopic = draft.topic?.trimmingCharacters(in: .whitespacesAndNewlines)
      let input = CreateChannelInput(
        groupDid: workspace.groupDid,
        hostOrigin: workspace.hostOrigin,
        hostDid: workspace.hostDid,
        channelSpaceUri: nil,
        categoryRkey: draft.categoryRkey,
        name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
        topic: (cleanTopic?.isEmpty ?? true) ? nil : cleanTopic,
        order: nextOrder,
        historyPolicy: draft.historyPolicy,
        rollingDays: draft.rollingDays,
        postPolicy: draft.postPolicy,
        unlisted: draft.isPrivateRoleGated,
        allowedRoles: draft.isPrivateRoleGated ? draft.allowedRoles : [],
        approvalRequired: draft.isPrivateRoleGated,
        sequencerDid: workspace.config.defaultSequencerDid
      )
      let channel = try await operations.createChannel(appState, input)
      appendChannel(channel, toWorkspace: workspace.groupDid)
      channelHistoryVisibilityByConversationID[channel.conversationId] = draft.historyVisibility
      CatbirdFeedback.play(.messageSent)
      return channel
    } catch {
      statusBannerError =
        WorkspaceOd1cErrorCopy.message(for: error)
        ?? UserFacingError.message(
          for: error,
          action: String(localized: "create this channel", comment: "Error action when creating a channel fails.")
        )
      return nil
    }
  }

  @discardableResult
  func joinChannelIfNeeded(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async -> Bool {
    // Someone removed keeps the saved chat. Try to rejoin, in case an admin let them back in, and otherwise
    // open what they have, where a notice says they were removed.
    if await operations.isLocallyJoinedConversation(appState, channel.conversationId) {
      if await operations.isRemovedFromConversation(appState, channel.conversationId) {
        _ = await joinChannel(appState: appState, workspace: workspace, channel: channel)
        statusBannerError = nil
      }
      return true
    }
    return await joinChannel(appState: appState, workspace: workspace, channel: channel)
  }

  private func joinChannel(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async -> Bool {
    let hasLegacyInviteSecret = !(channel.inviteLinkId ?? "").isEmpty && !(channel.inviteSecret ?? "").isEmpty
    // A channel that still has an invite link may have no group registered with the delivery service, and the
    // service refuses a join without a link there. Joining by link works either way, because the library adds the
    // membership token when the service asks for one.
    if hasLegacyInviteSecret {
      return await joinChannelViaLegacyInvite(appState: appState, workspace: workspace, channel: channel)
    }
    return await joinChannelViaOd1c(appState: appState, workspace: workspace, channel: channel)
  }

  private func joinChannelViaOd1c(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async -> Bool {
    let approvalRequired =
      channel.inviteMode == "approval"
      || channel.inviteMode == "approval_required"
      || channel.inviteMode == "approvalRequired"
    let od1cInput = JoinChannelOd1cInput(
      groupDid: workspace.groupDid,
      hostOrigin: workspace.hostOrigin,
      hostDid: workspace.hostDid,
      channelSpaceUri: channel.spaceUri,
      channelRkey: channel.rkey,
      conversationId: channel.conversationId,
      sequencerDid: channel.sequencerDid,
      approvalRequired: approvalRequired
    )
    do {
      _ = try await operations.joinChannelWithDelegation(appState, od1cInput)
      return true
    } catch {
      recordJoinChannelFailure(error, channelName: channel.name)
      return false
    }
  }

  private func joinChannelViaLegacyInvite(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async -> Bool {
    guard let inviteLinkId = channel.inviteLinkId,
      let inviteSecret = channel.inviteSecret,
      !inviteLinkId.isEmpty,
      !inviteSecret.isEmpty
    else { return true }
    do {
      let input = JoinChannelInput(
        groupDid: workspace.groupDid,
        hostOrigin: workspace.hostOrigin,
        hostDid: workspace.hostDid,
        channelSpaceUri: channel.spaceUri,
        channelRkey: channel.rkey,
        conversationId: channel.conversationId,
        sequencerDid: channel.sequencerDid,
        inviteLinkId: inviteLinkId,
        inviteSecret: inviteSecret
      )
      _ = try await operations.joinChannel(appState, input)
      return true
    } catch {
      recordJoinChannelFailure(error, channelName: channel.name)
      return false
    }
  }

  private func recordJoinChannelFailure(_ error: Error, channelName: String) {
    logger.warning("Joining a channel failed: \(String(describing: error), privacy: .private)")
    statusBannerError =
      WorkspaceOd1cErrorCopy.message(for: error)
      ?? UserFacingError.message(
        for: error,
        action: String(localized: "join #\(channelName)", comment: "Error action when joining a channel fails.")
      )
  }

  func inspectDrift(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async -> WorkspaceDriftReport? {
    let target = WorkspaceChannelTarget(
      groupDid: workspace.groupDid,
      hostOrigin: workspace.hostOrigin,
      hostDid: workspace.hostDid,
      channelSpaceUri: channel.spaceUri,
      channelRkey: channel.rkey,
      conversationId: channel.conversationId
    )
    do {
      let report = try await operations.inspectWorkspaceChannelDrift(appState, target)
      driftReportsByConversationID[channel.conversationId] = report
      hostOutageByGroupDID.removeValue(forKey: workspace.groupDid)
      return report
    } catch {
      hostOutageByGroupDID[workspace.groupDid] = String(
        localized: "Temporary host outage",
        comment: "Short reason shown when workspace host cannot be reached."
      )
      return nil
    }
  }

  @discardableResult
  func reconcileDrift(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    isAutomatic: Bool = false
  ) async -> ChannelReconciliationOutcome? {
    guard workspace.viewerMlsRole == .admin || workspace.viewerMlsRole == .moderator else {
      return nil
    }
    reconcilingConversationID = channel.conversationId
    statusBannerError = nil
    defer { reconcilingConversationID = nil }

    let target = WorkspaceChannelTarget(
      groupDid: workspace.groupDid,
      hostOrigin: workspace.hostOrigin,
      hostDid: workspace.hostDid,
      channelSpaceUri: channel.spaceUri,
      channelRkey: channel.rkey,
      conversationId: channel.conversationId
    )
    do {
      let outcome = try await operations.reconcileWorkspaceChannel(appState, target)
      driftReportsByConversationID.removeValue(forKey: channel.conversationId)
      if !isAutomatic { CatbirdFeedback.play(.follow) }
      return outcome
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(
          localized: "reconcile member access for #\(channel.name)",
          comment: "Error action when reconciling channel membership drift fails."
        )
      )
      return nil
    }
  }

  private func resolvedHost(useCustom: Bool, customOrigin: String) -> (origin: String, did: String)? {
    guard useCustom else {
      return (CatbirdWorkspaceDefaults.defaultGroupHostOrigin, CatbirdWorkspaceDefaults.defaultGroupHostDID)
    }
    guard let normalized = CatbirdWorkspaceDefaults.normalizedHostOrigin(customOrigin),
      let hostDID = CatbirdWorkspaceDefaults.hostDID(forOrigin: normalized)
    else { return nil }
    return (normalized, hostDID)
  }
}
