import CatbirdMLSCore
import Foundation
import OSLog
import Observation
import SwiftUI

/// Shared `@MainActor @Observable` controller that owns MLS conversation detail state,
/// metadata, mute persistence, history backup, admin member removal, pending-creation
/// retry/cancel error handling, live coordinator event reactions, and active-conversation
/// tracking across iOS and macOS.
@MainActor
@Observable
final class MLSConversationDetailController {
  enum TranscriptOverlayState: Equatable, Sendable {
    case none
    case empty
    case interrupted
    case failed(message: String)
  }

  let conversationId: String

  var dataSource: MLSConversationDataSource?
  var groupTitle: String?
  var groupDescription: String = ""
  var spaceURI: String?
  var memberDIDs: [String] = []
  var isMuted: Bool = false
  var groupInfoError: String?
  var historyBackupEnabled: Bool?
  var isUpdatingHistoryBackup: Bool = false
  var pendingCreationStatus: PendingGroupCreationStatus?
  var isMutatingPendingCreation: Bool = false
  var inviteLinks: [InviteLinkInfo] = []
  var joinRequests: [JoinRequestInfo] = []
  var isInviteLinkAdmin: Bool = false
  var hasLocalConversationRow: Bool = true
  var isSavingDetails: Bool = false
  var didSaveDetails: Bool = false
  /// Unrecognized own-account device IDs observed joining this conversation (`P0 S4`).
  var unexpectedOwnLeafDeviceIDs: [String] = []
  /// Peer DIDs in this conversation whose identity/safety key changed (`P0 S4`).
  var peerKeyChangeDIDs: [String] = []
  var editSession = MLSMessageEditSession()
  var deleteForMeMessageID: String?
  var reportTarget: MLSConversationModerationTarget?
  var shareAwaitingReplacement: PendingChatShare?
  var showingShareReplacementAlert: Bool = false
  var imageSender: MLSImageSender?
  var imageSenderAccountDID: String?
  @ObservationIgnored weak var imageSenderCoordinator: MLSClientCoordinator?

  /// Workspace `#channel` metadata, permissions, and drift report when this MLS conversation
  /// belongs to an Atmosphere Group workspace.
  var workspaceChannelContext: WorkspaceChannelContext?
  var isReconcilingWorkspaceDrift: Bool = false

  let operations: MLSConversationDetailOperations
  let userDefaults: UserDefaults
  let notificationCenter: NotificationCenter
  let activeTracker: MLSActiveConversationTracker
  let logger = Logger(subsystem: "blue.catbird", category: "MLSConversationDetail")

  init(
    conversationId: String,
    operations: MLSConversationDetailOperations = .live,
    userDefaults: UserDefaults = MLSConversationMuteStore.defaults,
    notificationCenter: NotificationCenter = .default,
    activeTracker: MLSActiveConversationTracker = .shared
  ) {
    self.conversationId = conversationId
    self.operations = operations
    self.userDefaults = userDefaults
    self.notificationCenter = notificationCenter
    self.activeTracker = activeTracker
  }

  // MARK: - Participants & Display Title

  func nonSelfParticipantDIDs(currentUserDID: String) -> [String] {
    deduplicatedNonSelfDIDs(
      from: memberDIDs + (dataSource?.participantDIDs ?? []),
      currentUserDID: currentUserDID
    )
  }

  func nonSelfParticipants(currentUserDID: String) -> [MLSParticipantViewModel] {
    participantModels(for: nonSelfParticipantDIDs(currentUserDID: currentUserDID))
  }

  func titleParticipants(currentUserDID: String) -> [MLSParticipantViewModel] {
    let sourceDIDs = memberDIDs.isEmpty
      ? nonSelfParticipantDIDs(currentUserDID: currentUserDID)
      : deduplicatedNonSelfDIDs(from: memberDIDs, currentUserDID: currentUserDID)
    return participantModels(for: sourceDIDs)
  }

  func isGroup(currentUserDID: String) -> Bool {
    nonSelfParticipantDIDs(currentUserDID: currentUserDID).count > 1 || isInviteLinkAdmin
  }

  func displayTitle(currentUserDID: String, fallback: String) -> String {
    let storedTitle = groupTitle == fallback ? nil : groupTitle
    return MLSConversationDisplayTitle.resolve(
      storedTitle: storedTitle,
      participants: titleParticipants(currentUserDID: currentUserDID),
      currentUserDID: currentUserDID
    ) ?? fallback
  }

  private func deduplicatedNonSelfDIDs(from rawDIDs: [String], currentUserDID: String) -> [String] {
    var seen = Set<String>()
    var combined: [String] = []
    for raw in rawDIDs {
      let root = MLSCredentialBinding.credentialRootDID(raw)
      let candidate = root.isEmpty ? raw : root
      guard !candidate.isEmpty,
        !MLSCredentialBinding.isSameAccount(candidate, as: currentUserDID),
        seen.insert(candidate).inserted
      else {
        continue
      }
      combined.append(candidate)
    }
    return combined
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

  // MARK: - Lifecycle & Live Events

  func handleOnAppear(isChatTabActive: Bool) {
    if isChatTabActive {
      activeTracker.setActive(conversationId)
    }
  }

  func handleOnDisappear() {
    activeTracker.setInactive(conversationId)
    dataSource?.stopObserving()
    editSession.cancel()
    resetImageSender()
  }

  func handleChatTabActiveChange(_ isActive: Bool) {
    if isActive {
      activeTracker.setActive(conversationId)
    } else {
      activeTracker.setInactive(conversationId)
    }
  }

  func handleScenePhaseChange(_ phase: ScenePhase, isChatTabActive: Bool, appState: AppState) {
    dataSource?.setForegroundActive(phase == .active)
    if phase == .active {
      if isChatTabActive {
        activeTracker.setActive(conversationId)
      }
      let expectedUserDID = appState.userDID
      Task { @MainActor [weak self] in
        guard let self, appState.userDID == expectedUserDID else { return }
        await self.dataSource?.loadMessages()
      }
    } else {
      activeTracker.setInactive(conversationId)
    }
  }

  func syncSecurityAlerts(from coordinator: MLSClientCoordinator?, currentUserDID: String) {
    guard let coordinator else { return }
    let nonSelfDIDs = Set(
      nonSelfParticipantDIDs(currentUserDID: currentUserDID)
        .map { MLSProfileEnricher.canonicalDID($0) }
    )
    for entry in coordinator.recentSecurityEvents {
      switch entry.event {
      case .unexpectedOwnLeafAdded(let cid, let deviceId) where cid == conversationId:
        if !unexpectedOwnLeafDeviceIDs.contains(deviceId) {
          unexpectedOwnLeafDeviceIDs.append(deviceId)
        }
      case .peerIdentityKeyChanged(let peerDid):
        let canonical = MLSProfileEnricher.canonicalDID(peerDid)
        if !canonical.isEmpty,
          nonSelfDIDs.contains(canonical),
          !peerKeyChangeDIDs.contains(where: { MLSProfileEnricher.canonicalDID($0) == canonical })
        {
          peerKeyChangeDIDs.append(canonical)
        }
      default:
        break
      }
    }
  }

  func hasPendingPeerKeyChange(_ peerDID: String) -> Bool {
    let canonical = MLSProfileEnricher.canonicalDID(peerDID)
    return !canonical.isEmpty && peerKeyChangeDIDs.contains { MLSProfileEnricher.canonicalDID($0) == canonical }
  }

  func markPeerRepinned(_ peerDID: String) {
    let canonical = MLSProfileEnricher.canonicalDID(peerDID)
    peerKeyChangeDIDs.removeAll { MLSProfileEnricher.canonicalDID($0) == canonical }
  }

  func peerHandle(for peerDID: String) -> String? {
    let canonical = MLSProfileEnricher.canonicalDID(peerDID)
    guard let handle = dataSource?.enrichedProfilesSnapshot[canonical]?.handle,
      !handle.isEmpty,
      !handle.hasPrefix("did:")
    else {
      return nil
    }
    return handle
  }

  func peerDisplayName(for peerDID: String) -> String {
    let canonical = MLSProfileEnricher.canonicalDID(peerDID)
    if let profile = dataSource?.enrichedProfilesSnapshot[canonical] {
      if let displayName = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
        !displayName.isEmpty
      {
        return displayName
      }
      if !profile.handle.isEmpty {
        return profile.handle.hasPrefix("@") ? profile.handle : "@\(profile.handle)"
      }
    }
    return canonical
  }

  func handleCoordinatorChangeEvent(_ event: PlatformChangeEvent?, appState: AppState) {
    let effective = appState.effectiveMLSAppState
    syncSecurityAlerts(from: effective.mlsCoordinator, currentUserDID: effective.userDID)
    guard let event else { return }
    let expectedUserDID = appState.userDID
    switch event {
    case .inviteLinksUpdated(let cid) where cid == conversationId,
      .joinRequestsUpdated(let cid, _, _) where cid == conversationId:
      scheduleRefresh(expectedUserDID: expectedUserDID, appState: appState) { controller in
        await controller.refreshInviteLinksAndRequests(appState: appState)
      }
    case .conversationsUpdated:
      scheduleRefresh(expectedUserDID: expectedUserDID, appState: appState) { controller in
        await controller.refreshMetadata(appState: appState)
      }
    case .messagesUpdated(let cid) where cid == conversationId:
      scheduleRefresh(expectedUserDID: expectedUserDID, appState: appState) { controller in
        await controller.refreshMetadata(appState: appState)
      }
    case .unexpectedOwnLeafAdded(let cid, let deviceId) where cid == conversationId:
      recordUnexpectedOwnLeaf(deviceID: deviceId)
    case .peerIdentityKeyChanged(let peerDid):
      recordPeerIdentityKeyChange(peerDID: peerDid, currentUserDID: effective.userDID)
    default:
      break
    }
  }
}

extension MLSConversationDetailController {
  fileprivate func scheduleRefresh(
    expectedUserDID: String,
    appState: AppState,
    operation: @escaping @MainActor (MLSConversationDetailController) async -> Void
  ) {
    Task { @MainActor [weak self] in
      guard let self, appState.userDID == expectedUserDID else { return }
      await operation(self)
    }
  }

  fileprivate func recordUnexpectedOwnLeaf(deviceID: String) {
    if !unexpectedOwnLeafDeviceIDs.contains(deviceID) {
      unexpectedOwnLeafDeviceIDs.append(deviceID)
    }
  }

  fileprivate func recordPeerIdentityKeyChange(peerDID: String, currentUserDID: String) {
    let canonical = MLSProfileEnricher.canonicalDID(peerDID)
    let nonSelfDIDs = Set(
      nonSelfParticipantDIDs(currentUserDID: currentUserDID)
        .map { MLSProfileEnricher.canonicalDID($0) }
    )
    if !canonical.isEmpty,
      nonSelfDIDs.contains(canonical),
      !peerKeyChangeDIDs.contains(where: { MLSProfileEnricher.canonicalDID($0) == canonical })
    {
      peerKeyChangeDIDs.append(canonical)
    }
  }
}
