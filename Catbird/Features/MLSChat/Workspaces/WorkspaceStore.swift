import CatbirdMLSCore
import Foundation
import OSLog
import Observation

/// Per-account observable store managing Atmosphere Group Workspaces, `#channels`, Option A
/// rail auto-hide/reveal (`ctl #2`), external group discovery, `"Acting as @group via @member"`
/// routing (`Spec §9.2`), local Bluesky block reveal state, and `GroupRosterReconciler` drift.
@MainActor
@Observable
final class WorkspaceStore {
  var workspaces: [WorkspaceSummary] = []
  var groupsWithoutChannels: [JoinedGroupWithoutChannels] = []
  var selection: WorkspaceSelection = .directMessages
  var sessionResolution: WorkspaceSessionIdentityResolution = .personal(actorDid: "")
  var hasOptedIntoWorkspaces: Bool = false

  var collapsedCategoryKeys: Set<String> = []
  var driftReportsByConversationID: [String: WorkspaceDriftReport] = [:]
  /// When each channel was last confirmed to hold no one who has left its workspace.
  var cleanMembershipCheckByConversationID: [String: Date] = [:]
  var hostOutageByGroupDID: [String: String] = [:]
  var channelUnreadCounts: [String: Int] = [:]
  var channelMentionCounts: [String: Int] = [:]
  var mutedChannelIDs: Set<String> = []
  var revealedBlockedMessageIDs: Set<String> = []
  var channelVerificationByConversationID: [String: ChannelVerificationProgress] = [:]
  var channelNotificationModesByConversationID: [String: ChannelNotificationMode] = [:]
  var advancingVerificationConversationIDs: Set<String> = []
  var channelEraStateByConversationID: [String: ChannelEraStateDto] = [:]
  var channelHistoryVisibilityByConversationID: [String: ChannelHistoryVisibilityDto] = [:]
  var channelScrollbackStateByConversationID: [String: WorkspaceChannelScrollbackState] = [:]
  var channelAuthOutageByConversationID: [String: ChannelAuthOutageState] = [:]
  var od1cEnforcementEnabled: Bool = false
  var channelOd1cEnabledByConversationID: [String: Bool] = [:]

  var isLoading: Bool = false
  var isSubmitting: Bool = false
  var reconcilingConversationID: String?
  var statusBannerError: String?
  /// Workspaces this account asked to join and is waiting to be let into, by what was typed.
  var pendingJoinIdentifiers: [String] = []
  @ObservationIgnored var lastPendingJoinCheck: Date?
  /// The account has not granted workspace permissions yet, so nothing was loaded.
  var needsPermissions: Bool = false
  var lastDiscoveredAt: Date?
  var actingGroupPlaceholder: JoinedGroupWithoutChannels?

  @ObservationIgnored let operations: WorkspaceOperations
  @ObservationIgnored let settings: ExperimentalSettings
  @ObservationIgnored let logger = Logger(subsystem: "blue.catbird", category: "WorkspaceStore")
  @ObservationIgnored private(set) var boundAccountDID: String?

  init(
    operations: WorkspaceOperations = .live,
    settings: ExperimentalSettings = .shared
  ) {
    self.operations = operations
    self.settings = settings
  }

  // MARK: - Derived Rail & Selection State

  var shouldShowRail: Bool {
    WorkspaceRailVisibility.shouldShowRail(
      hasOptedIn: hasOptedIntoWorkspaces,
      chatEnabledWorkspaceCount: workspaces.count,
      isGroupSession: sessionResolution.isGroupSession
    )
  }

  var activeWorkspace: WorkspaceSummary? {
    guard let groupDID = selection.selectedGroupDID else { return nil }
    return workspaces.first { $0.groupDid == groupDID }
  }

  /// All MLS conversation IDs owned by discovered workspace `#channels`, used to keep
  /// channels out of the DMs & Private Groups inbox (`Spec §4.1`).
  var allChannelConversationIDs: Set<String> {
    var ids = Set<String>()
    for workspace in workspaces {
      for channel in workspace.channels {
        ids.insert(channel.conversationId)
      }
    }
    return ids
  }

  func unreadCount(forWorkspace groupDID: String) -> Int {
    guard let workspace = workspaces.first(where: { $0.groupDid == groupDID }) else { return 0 }
    return workspace.channels.reduce(into: 0) { total, channel in
      if !mutedChannelIDs.contains(channel.conversationId) {
        total += channelUnreadCounts[channel.conversationId] ?? 0
      }
    }
  }

  func mentionCount(forWorkspace groupDID: String) -> Int {
    guard let workspace = workspaces.first(where: { $0.groupDid == groupDID }) else { return 0 }
    return workspace.channels.reduce(into: 0) { total, channel in
      if !mutedChannelIDs.contains(channel.conversationId) {
        total += channelMentionCounts[channel.conversationId] ?? 0
      }
    }
  }

  func isCategoryCollapsed(workspaceDID: String, category: CategoryRecordDto) -> Bool {
    collapsedCategoryKeys.contains(Self.categoryKey(workspaceDID: workspaceDID, categoryRkey: category.rkey))
  }

  func toggleCategory(workspaceDID: String, categoryRkey: String) {
    let key = Self.categoryKey(workspaceDID: workspaceDID, categoryRkey: categoryRkey)
    if collapsedCategoryKeys.contains(key) {
      collapsedCategoryKeys.remove(key)
    } else {
      collapsedCategoryKeys.insert(key)
    }
  }

  func isBlockedMessageRevealed(_ messageID: String) -> Bool {
    revealedBlockedMessageIDs.contains(messageID)
  }

  func toggleBlockedMessageReveal(_ messageID: String) {
    if revealedBlockedMessageIDs.contains(messageID) {
      revealedBlockedMessageIDs.remove(messageID)
    } else {
      revealedBlockedMessageIDs.insert(messageID)
    }
  }

  func syncLocalBlockedDids(appState: AppState) async {
    guard sessionResolution.allowsMLSRuntime else { return }
    let targetState = appState.effectiveMLSAppState
    // A list that failed to load is not an empty list: syncing it would unhide everyone blocked.
    guard let blocked = await targetState.graphManager.loadedBlockList() else { return }
    try? await operations.syncLocalBlockedDids(appState, Array(blocked))
  }

  func channelContext(for conversationId: String) -> WorkspaceChannelContext? {
    for workspace in workspaces {
      if let channel = workspace.channels.first(where: { $0.conversationId == conversationId }) {
        let permissions = WorkspaceChannelPermissions.evaluate(
          postPolicy: channel.postPolicy,
          viewerRole: workspace.viewerMlsRole,
          isArchived: channel.archived
        )
        return WorkspaceChannelContext(
          workspace: workspace,
          channel: channel,
          permissions: permissions,
          driftReport: driftReportsByConversationID[conversationId],
          hostOutageReason: hostOutageByGroupDID[workspace.groupDid],
          verificationProgress: channelVerificationByConversationID[conversationId],
          notificationMode: effectiveNotificationMode(
            for: conversationId,
            memberCount: UInt32(clamping: workspace.memberCount)
          ),
          eraState: channelEraStateByConversationID[conversationId],
          historyVisibility: channelHistoryVisibilityByConversationID[conversationId]
            ?? channelEraStateByConversationID[conversationId]?.historyVisibility
            ?? ChannelHistoryVisibilityDto.from(historyPolicy: channel.historyPolicy, rollingDays: channel.rollingDays),
          scrollbackState: channelScrollbackStateByConversationID[conversationId],
          authOutageState: channelAuthOutageByConversationID[conversationId],
          od1cEnabled: od1cEnforcementEnabled
            || (channelOd1cEnabledByConversationID[conversationId] ?? false)
            || channel.inviteSecret == nil
        )
      }
    }
    return nil
  }

  // MARK: - Account Binding & Zero-Network Guard (`ctl #2`)

  func syncAccountContext(
    accountDID: String,
    resolution: WorkspaceSessionIdentityResolution
  ) {
    if boundAccountDID != accountDID {
      resetAccountState(for: accountDID)
    }
    sessionResolution = resolution
    let optInAccountDID = resolution.effectiveMLSActorDID ?? accountDID
    hasOptedIntoWorkspaces = settings.hasOptedIntoWorkspaces(for: optInAccountDID)
    applyActingGroupSelection(for: resolution)
  }

  func optInToWorkspaces(for accountDID: String) {
    let targetDID = sessionResolution.effectiveMLSActorDID ?? accountDID
    settings.setOptedIntoWorkspaces(true, for: targetDID)
    hasOptedIntoWorkspaces = true
  }

  @discardableResult
  func refreshIfPermitted(
    appState: AppState,
    forceUserInitiated: Bool = false
  ) async -> Bool {
    let resolution = appState.workspaceSessionIdentityResolution()
    syncAccountContext(accountDID: appState.userDID, resolution: resolution)
    if forceUserInitiated {
      optInToWorkspaces(for: appState.userDID)
    }

    let effectiveActorDID = resolution.effectiveMLSActorDID ?? appState.userDID
    let mlsRuntimeAvailable =
      resolution.allowsMLSRuntime
      && (forceUserInitiated
        || settings.isMLSRuntimeAllowed(for: effectiveActorDID)
        || appState.effectiveMLSAppState.isMLSRuntimeAllowed)
    let allowed = WorkspaceRailVisibility.shouldAllowWorkspaceDiscovery(
      hasOptedIn: hasOptedIntoWorkspaces,
      chatEnabledWorkspaceCount: workspaces.count,
      isGroupSession: resolution.isGroupSession,
      allowsMLSRuntime: mlsRuntimeAvailable
    )
    guard allowed else { return false }

    isLoading = true
    statusBannerError = nil
    defer { isLoading = false }

    guard await operations.hasPermissions(appState) else {
      needsPermissions = true
      return false
    }
    needsPermissions = false

    do {
      let result = try await operations.discoverJoinedGroupsPartitioned(appState)
      applyDiscoveryResult(result)
      settings.rememberWorkspaceChannels(
        result.workspaces.flatMap { $0.channels.map(\.conversationId) }, for: appState.userDID)
      Task { await self.retryPendingJoins(appState: appState) }
      await syncLocalBlockedDids(appState: appState)
      lastDiscoveredAt = Date()
      Task { await self.removeDepartedMembersFromAllChannels(appState: appState) }
      return true
    } catch {
      logger.warning("Workspaces discovery failed: \(error.localizedDescription, privacy: .public)")
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "load your workspaces", comment: "Error action when workspace discovery fails.")
      )
      return false
    }
  }

  func applyDiscoveryResult(_ result: WorkspaceDiscoveryResult) {
    workspaces = result.workspaces
    groupsWithoutChannels = result.withoutChannels
    for workspace in result.workspaces {
      for category in workspace.categories where category.collapsedByDefault {
        collapsedCategoryKeys.insert(
          Self.categoryKey(workspaceDID: workspace.groupDid, categoryRkey: category.rkey)
        )
      }
      if actingGroupPlaceholder?.groupDid == workspace.groupDid {
        actingGroupPlaceholder = nil
      }
    }
    if let groupDID = sessionResolution.actingGroupDID,
      let matchingUnenabled = result.withoutChannels.first(where: { $0.groupDid == groupDID })
    {
      actingGroupPlaceholder = matchingUnenabled
    }
  }

  // MARK: - Internal Helpers

  private static func categoryKey(workspaceDID: String, categoryRkey: String) -> String {
    "\(workspaceDID)::\(categoryRkey)"
  }
}

extension WorkspaceStore {
  private func resetAccountState(for accountDID: String) {
    boundAccountDID = accountDID
    workspaces = []
    groupsWithoutChannels = []
    driftReportsByConversationID = [:]
    cleanMembershipCheckByConversationID = [:]
    hostOutageByGroupDID = [:]
    channelUnreadCounts = [:]
    channelMentionCounts = [:]
    mutedChannelIDs = []
    revealedBlockedMessageIDs = []
    channelVerificationByConversationID = [:]
    channelNotificationModesByConversationID = [:]
    advancingVerificationConversationIDs = []
    resetArchiveAndOd1cState()
    actingGroupPlaceholder = nil
    statusBannerError = nil
    needsPermissions = false
    lastDiscoveredAt = nil
    lastPendingJoinCheck = nil
    loadPendingJoins(accountDID: accountDID)
    selection = .directMessages
  }

  private func applyActingGroupSelection(for resolution: WorkspaceSessionIdentityResolution) {
    guard
      case .routedToSignedInMember(
        let groupDid,
        let groupHandle,
        let groupDisplayName,
        _,
        _,
        _
      ) = resolution
    else {
      actingGroupPlaceholder = nil
      return
    }
    if !workspaces.contains(where: { $0.groupDid == groupDid }) {
      actingGroupPlaceholder = JoinedGroupWithoutChannels(
        groupDid: groupDid,
        handle: groupHandle ?? "",
        displayName: groupDisplayName ?? groupHandle ?? String(localized: "Workspace"),
        description: nil,
        hostOrigin: "",
        hostDid: "",
        memberCount: 0,
        viewerRoles: [],
        viewerIsAdmin: false
      )
    }
    selection = .workspace(groupDid)
  }
}

extension WorkspaceStore {
  func upsertWorkspace(_ workspace: WorkspaceSummary) {
    if let idx = workspaces.firstIndex(where: { $0.groupDid == workspace.groupDid }) {
      workspaces[idx] = workspace
    } else {
      workspaces.append(workspace)
    }
  }

  func appendCategory(_ category: CategoryRecordDto, toWorkspace groupDID: String) {
    guard let idx = workspaces.firstIndex(where: { $0.groupDid == groupDID }) else { return }
    var updated = workspaces[idx]
    updated.categories.append(category)
    updated.categories.sort { $0.order < $1.order }
    workspaces[idx] = updated
  }

  func appendChannel(_ channel: ChannelRecordDto, toWorkspace groupDID: String) {
    guard let idx = workspaces.firstIndex(where: { $0.groupDid == groupDID }) else { return }
    var updated = workspaces[idx]
    updated.channels.append(channel)
    updated.channels.sort { $0.order < $1.order }
    workspaces[idx] = updated
  }
}
