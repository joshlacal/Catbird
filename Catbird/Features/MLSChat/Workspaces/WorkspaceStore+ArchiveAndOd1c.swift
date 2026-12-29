import CatbirdMLSCore
import CatbirdShared
import Foundation

// MARK: - Wave 3 & Wave 4 WorkspaceStore Actions

extension WorkspaceStore {
  func resetArchiveAndOd1cState() {
    channelEraStateByConversationID = [:]
    channelHistoryVisibilityByConversationID = [:]
    channelScrollbackStateByConversationID = [:]
    channelAuthOutageByConversationID = [:]
    channelOd1cEnabledByConversationID = [:]
    od1cEnforcementEnabled = false
  }

  func effectiveHistoryVisibility(for channel: ChannelRecordDto) -> ChannelHistoryVisibilityDto {
    channelHistoryVisibilityByConversationID[channel.conversationId]
      ?? channelEraStateByConversationID[channel.conversationId]?.historyVisibility
      ?? ChannelHistoryVisibilityDto.from(historyPolicy: channel.historyPolicy, rollingDays: channel.rollingDays)
  }

  func loadChannelArchiveAndOd1cState(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async {
    let conversationId = channel.conversationId
    if let indexerDid = workspace.config.archiveIndexerDid, !indexerDid.isEmpty {
      try? await operations.setChannelArchiveIndexerConfig(appState, conversationId, indexerDid, nil)
    }
    if let eraState = try? await operations.getChannelEraState(appState, conversationId) {
      channelEraStateByConversationID[conversationId] = eraState
      channelHistoryVisibilityByConversationID[conversationId] = eraState.historyVisibility
    } else if let visibility = try? await operations.getChannelHistoryVisibility(appState, conversationId) {
      channelHistoryVisibilityByConversationID[conversationId] = visibility
    }
    if let globalOd1c = try? await operations.isOd1cEnforcementEnabled(appState) {
      od1cEnforcementEnabled = globalOd1c
    }
    if let channelOd1c = try? await operations.isChannelOd1cEnabled(appState, conversationId) {
      channelOd1cEnabledByConversationID[conversationId] = channelOd1c
    }
    await refreshChannelAuthOutageState(appState: appState, conversationId: conversationId)
  }

  @discardableResult
  func updateChannelHistoryVisibility(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    visibility: ChannelHistoryVisibilityDto
  ) async -> ChannelEraStateDto? {
    statusBannerError = nil
    do {
      let updated = try await operations.setChannelHistoryVisibility(
        appState,
        channel.conversationId,
        visibility
      )
      channelEraStateByConversationID[channel.conversationId] = updated
      channelHistoryVisibilityByConversationID[channel.conversationId] = updated.historyVisibility
      updateChannelRecord(inWorkspace: workspace.groupDid, conversationId: channel.conversationId) { row in
        row.historyPolicy = updated.historyVisibility.channelHistoryPolicy
        row.rollingDays = updated.historyVisibility.rollingDaysCount
      }
      return updated
    } catch {
      statusBannerError =
        WorkspaceOd1cErrorCopy.message(for: error)
        ?? UserFacingError.message(
          for: error,
          action: String(
            localized: "update history visibility for #\(channel.name)",
            comment: "Error action when updating channel history visibility fails."
          )
        )
      return nil
    }
  }

  @discardableResult
  func fetchChannelScrollbackPage(
    appState: AppState,
    workspace: WorkspaceSummary? = nil,
    query: WorkspaceScrollbackQuery
  ) async throws -> ChannelScrollbackPage {
    let conversationId = query.conversationId
    var current = channelScrollbackStateByConversationID[conversationId] ?? WorkspaceChannelScrollbackState()
    current.isLoading = true
    channelScrollbackStateByConversationID[conversationId] = current

    if let indexerDid = workspace?.config.archiveIndexerDid, !indexerDid.isEmpty {
      try? await operations.setChannelArchiveIndexerConfig(appState, conversationId, indexerDid, nil)
    }

    do {
      let page = try await operations.fetchChannelScrollbackPage(appState, query)
      var updated = channelScrollbackStateByConversationID[conversationId] ?? WorkspaceChannelScrollbackState()
      updated.apply(page)
      channelScrollbackStateByConversationID[conversationId] = updated
      return page
    } catch {
      var failed = channelScrollbackStateByConversationID[conversationId] ?? WorkspaceChannelScrollbackState()
      failed.isLoading = false
      channelScrollbackStateByConversationID[conversationId] = failed
      throw error
    }
  }

  func refreshChannelAuthOutageState(
    appState: AppState,
    conversationId: String
  ) async {
    guard let state = try? await operations.getChannelAuthOutageState(appState, conversationId) else {
      return
    }
    if state.active || (state.retryAfterSeconds ?? 0) > 0 {
      channelAuthOutageByConversationID[conversationId] = state
    } else {
      channelAuthOutageByConversationID.removeValue(forKey: conversationId)
    }
  }

  @discardableResult
  func setOd1cEnforcement(
    appState: AppState,
    enabled: Bool
  ) async -> Bool {
    statusBannerError = nil
    do {
      try await operations.setOd1cEnforcementEnabled(appState, enabled)
      od1cEnforcementEnabled = enabled
      return true
    } catch {
      statusBannerError =
        WorkspaceOd1cErrorCopy.message(for: error)
        ?? UserFacingError.message(
          for: error,
          action: String(
            localized: "update delegation-token enforcement",
            comment: "Error action when toggling OD-1C delegation enforcement fails."
          )
        )
      return false
    }
  }

  @discardableResult
  func setChannelWorkspaceBinding(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    channelSpaceUri: String? = nil
  ) async -> SetWorkspaceBindingResult? {
    guard workspace.viewerMlsRole == .admin else { return nil }
    statusBannerError = nil
    let visibility = effectiveHistoryVisibility(for: channel)
    let binding = WorkspaceBinding(
      groupDid: workspace.groupDid,
      channelSpaceUri: channelSpaceUri ?? channel.spaceUri,
      channelRkey: channel.rkey,
      channelMode: channel.channelMode,
      historyPolicy: visibility.channelHistoryPolicy,
      postPolicy: channel.postPolicy,
      predecessorConversationId: nil
    )
    do {
      let result = try await operations.setWorkspaceBinding(appState, channel.conversationId, binding)
      channelOd1cEnabledByConversationID[channel.conversationId] = true
      updateChannelRecord(inWorkspace: workspace.groupDid, conversationId: channel.conversationId) { row in
        row.spaceUri = result.binding.channelSpaceUri
        row.bindingStatus = .verified
      }
      CatbirdFeedback.play(.follow)
      return result
    } catch {
      statusBannerError =
        WorkspaceOd1cErrorCopy.message(for: error)
        ?? UserFacingError.message(
          for: error,
          action: String(
            localized: "verify workspace binding for #\(channel.name)",
            comment: "Error action when admin setWorkspaceBinding fails."
          )
        )
      return nil
    }
  }

  @discardableResult
  func stripLegacyChannelInviteSecret(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async -> ChannelRecordDto? {
    guard workspace.viewerMlsRole == .admin || workspace.viewerMlsRole == .moderator else { return nil }
    statusBannerError = nil
    let target = WorkspaceChannelTarget(
      groupDid: workspace.groupDid,
      hostOrigin: workspace.hostOrigin,
      hostDid: workspace.hostDid,
      channelSpaceUri: channel.spaceUri,
      channelRkey: channel.rkey,
      conversationId: channel.conversationId
    )
    do {
      let updated = try await operations.stripChannelInviteSecret(appState, target)
      updateChannelRecord(inWorkspace: workspace.groupDid, conversationId: channel.conversationId) { row in
        row = updated
      }
      channelOd1cEnabledByConversationID[channel.conversationId] = true
      return updated
    } catch {
      statusBannerError =
        WorkspaceOd1cErrorCopy.message(for: error)
        ?? UserFacingError.message(
          for: error,
          action: String(
            localized: "strip static invite secret for #\(channel.name)",
            comment: "Error action when stripping static inviteSecret fails."
          )
        )
      return nil
    }
  }

  func makeChannelShareCoordinator(
    appState: AppState,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) -> WorkspaceChannelShareCoordinator {
    let ops = operations
    let refreshCoordinator = MLSDelegationRefreshCoordinator(
      operations: MLSDelegationRefreshCoordinator.Operations(
        tryAcquireSlot: { spaceUri, groupDid, holderId, ttlMs in
          try await ops.tryAcquireDelegationRefreshSlot(appState, spaceUri, groupDid, holderId, ttlMs)
        },
        releaseSlot: { spaceUri, holderId in
          try await ops.releaseDelegationRefreshSlot(appState, spaceUri, holderId)
        },
        recordLease: { spaceUri, groupDid, ttlMs in
          try await ops.recordDelegationLease(appState, spaceUri, groupDid, ttlMs)
        },
        mintDelegationToken: { spaceUri, groupDid in
          try await ops.mintChannelDelegationToken(appState, spaceUri, groupDid)
        }
      )
    )
    return WorkspaceChannelShareCoordinator(
      refreshCoordinator: refreshCoordinator,
      defaults: defaults
    )
  }

  private func updateChannelRecord(
    inWorkspace groupDid: String,
    conversationId: String,
    mutate: (inout ChannelRecordDto) -> Void
  ) {
    guard let workspaceIdx = workspaces.firstIndex(where: { $0.groupDid == groupDid }) else { return }
    var workspace = workspaces[workspaceIdx]
    guard let channelIdx = workspace.channels.firstIndex(where: { $0.conversationId == conversationId }) else { return }
    var channels = workspace.channels
    var updated = channels[channelIdx]
    mutate(&updated)
    channels[channelIdx] = updated
    workspace = WorkspaceSummary(
      groupDid: workspace.groupDid,
      handle: workspace.handle,
      displayName: workspace.displayName,
      description: workspace.description,
      hostOrigin: workspace.hostOrigin,
      hostDid: workspace.hostDid,
      memberCount: workspace.memberCount,
      viewerRoles: workspace.viewerRoles,
      viewerMlsRole: workspace.viewerMlsRole,
      config: workspace.config,
      categories: workspace.categories,
      channels: channels
    )
    workspaces[workspaceIdx] = workspace
  }
}
