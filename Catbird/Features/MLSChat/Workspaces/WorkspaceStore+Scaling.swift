import CatbirdMLSCore
import Foundation

// MARK: - Wave 2 Scalable Channels Operations & Store Actions

extension WorkspaceOperations {
  @MainActor
  static func liveGetConversationRosterPage(
    appState: AppState,
    conversationId: String,
    cursor: String?,
    limit: UInt32?,
    rosterVersion: Int64?
  ) async throws -> PaginatedRosterPage {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.getConversationRosterPage(
      conversationId: conversationId,
      cursor: cursor,
      limit: limit,
      rosterVersion: rosterVersion
    )
  }

  @MainActor
  static func liveGetChannelVerificationProgress(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelVerificationProgress {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.getChannelVerificationProgress(conversationId: conversationId)
  }

  @MainActor
  static func liveAdvanceChannelD1VerificationBacklog(
    appState: AppState,
    conversationId: String,
    maxDids: UInt32?
  ) async throws -> ChannelVerificationProgress {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.advanceChannelD1VerificationBacklog(
      conversationId: conversationId,
      maxDids: maxDids
    )
  }

  @MainActor
  static func liveGetChannelNotificationMode(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelNotificationMode {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.getChannelNotificationMode(conversationId: conversationId)
  }

  @MainActor
  static func liveSetChannelNotificationMode(
    appState: AppState,
    conversationId: String,
    mode: ChannelNotificationMode
  ) async throws -> ChannelNotificationMode {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.setChannelNotificationMode(conversationId: conversationId, mode: mode)
  }

  @MainActor
  static func liveFetchChannelNotificationMode(
    appState: AppState,
    conversationId: String
  ) async throws -> ChannelNotificationMode {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.fetchChannelNotificationMode(conversationId: conversationId)
  }

  @MainActor
  static func liveCleanupDormantChannelLeaves(
    appState: AppState,
    conversationId: String,
    maxRemovals: UInt32
  ) async throws -> UInt32 {
    let coordinator = try await requireCoordinator(for: appState)
    return try await coordinator.cleanupDormantChannelLeaves(
      conversationId: conversationId,
      maxRemovals: maxRemovals
    )
  }
}

extension WorkspaceStore {
  func effectiveNotificationMode(
    for conversationId: String,
    memberCount: UInt32
  ) -> ChannelNotificationMode {
    if let explicit = channelNotificationModesByConversationID[conversationId] {
      return explicit
    }
    if mutedChannelIDs.contains(conversationId) {
      return .muted
    }
    return ChannelNotificationMode.defaultForChannelMemberCount(memberCount)
  }

  func loadChannelScalingState(
    appState: AppState,
    conversationId: String,
    memberCount: UInt32,
    advanceBacklogIfPending: Bool = true
  ) async {
    if let mode = try? await operations.getChannelNotificationMode(appState, conversationId) {
      applyNotificationMode(mode, for: conversationId)
    } else if channelNotificationModesByConversationID[conversationId] == nil {
      applyNotificationMode(
        ChannelNotificationMode.defaultForChannelMemberCount(memberCount),
        for: conversationId
      )
    }

    if let progress = try? await operations.getChannelVerificationProgress(appState, conversationId) {
      channelVerificationByConversationID[conversationId] = progress
      if advanceBacklogIfPending && progress.pendingLeaves > 0 {
        _ = await advanceChannelVerificationBacklog(
          appState: appState,
          conversationId: conversationId,
          maxDids: 5
        )
      }
    }
  }

  @discardableResult
  func advanceChannelVerificationBacklog(
    appState: AppState,
    conversationId: String,
    maxDids: UInt32? = 5
  ) async -> ChannelVerificationProgress? {
    guard !advancingVerificationConversationIDs.contains(conversationId) else {
      return channelVerificationByConversationID[conversationId]
    }
    advancingVerificationConversationIDs.insert(conversationId)
    defer { advancingVerificationConversationIDs.remove(conversationId) }

    do {
      let updated = try await operations.advanceChannelD1VerificationBacklog(
        appState,
        conversationId,
        maxDids
      )
      channelVerificationByConversationID[conversationId] = updated
      return updated
    } catch {
      return channelVerificationByConversationID[conversationId]
    }
  }

  @discardableResult
  func setChannelNotificationMode(
    appState: AppState,
    conversationId: String,
    mode: ChannelNotificationMode
  ) async -> ChannelNotificationMode? {
    statusBannerError = nil
    do {
      let saved = try await operations.setChannelNotificationMode(appState, conversationId, mode)
      applyNotificationMode(saved, for: conversationId)
      return saved
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(
          localized: "update channel notification settings",
          comment: "Error action when setting channel push notification mode fails."
        )
      )
      return nil
    }
  }

  func fetchConversationRosterPage(
    appState: AppState,
    conversationId: String,
    cursor: String?,
    limit: UInt32?,
    rosterVersion: Int64?
  ) async throws -> PaginatedRosterPage {
    try await operations.getConversationRosterPage(
      appState,
      conversationId,
      cursor,
      limit,
      rosterVersion
    )
  }

  func cleanupDormantLeaves(
    appState: AppState,
    conversationId: String,
    maxRemovals: UInt32 = 64
  ) async throws -> UInt32 {
    try await operations.cleanupDormantChannelLeaves(appState, conversationId, maxRemovals)
  }

  private func applyNotificationMode(_ mode: ChannelNotificationMode, for conversationId: String) {
    channelNotificationModesByConversationID[conversationId] = mode
    if mode == .muted {
      mutedChannelIDs.insert(conversationId)
    } else {
      mutedChannelIDs.remove(conversationId)
    }
  }
}

extension MLSConversationDetailController {
  func refreshWorkspaceChannelScalingAndDrift(
    appState: AppState,
    expectedUserDID: String
  ) async {
    guard let context = workspaceChannelContext else { return }
    let effectiveState = appState.effectiveMLSAppState
    let owningStore =
      appState.workspaceStore.channelContext(for: conversationId) != nil
      ? appState.workspaceStore
      : effectiveState.workspaceStore
    if context.shouldAutoInspectDrift {
      await owningStore.removeDepartedMembers(
        appState: appState,
        workspace: context.workspace,
        channel: context.channel
      )
      guard appState.userDID == expectedUserDID else { return }
    }
    await owningStore.loadChannelScalingState(
      appState: appState,
      conversationId: conversationId,
      memberCount: UInt32(clamping: context.workspace.memberCount)
    )
    await owningStore.loadChannelArchiveAndOd1cState(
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

extension NotificationManager {
  /// Secondary extension-quieted flags (sibling device echoes and channel push-mode suppression)
  /// kept in an extension to avoid growing `NotificationManager.swift`.
  static func isExtensionQuietedSecondaryReason(_ userInfo: [AnyHashable: Any]) -> Bool {
    (userInfo["suppressedForOwnSiblingDevice"] as? Bool) == true
      || (userInfo["suppressedForChannelNotificationMode"] as? Bool) == true
  }
}
