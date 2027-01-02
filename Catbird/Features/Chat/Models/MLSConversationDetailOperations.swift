import CatbirdMLSCore
import Foundation

/// Lightweight snapshot of MLS group metadata returned by the coordinator.
struct MLSGroupMetadataSnapshot: Equatable, Sendable {
  let title: String?
  let description: String?
}

/// Lightweight snapshot of a local MLS conversation row returned by `listConversations`.
struct MLSConversationRowSnapshot: Equatable, Sendable {
  let conversationId: String
  let title: String?
  let spaceUri: String?
}

/// Injectable operation hooks for `MLSConversationDetailController` so unit tests
/// can exercise retry/cancel error handling, mute sync, metadata refreshes, and
/// account-switch guards without SwiftUI view hosting or live Rust FFI.
struct MLSConversationDetailOperations: Sendable {
  var hasCoordinator: @MainActor @Sendable (AppState) -> Bool
  var historyBackupEnabled: @MainActor @Sendable (AppState, String) async throws -> Bool
  var setHistoryBackupEnabled: @MainActor @Sendable (AppState, String, Bool) async throws -> Void
  var pendingGroupCreationStatus:
    @MainActor @Sendable (AppState, String) async throws -> PendingGroupCreationStatus?
  var retryPendingGroupCreation: @MainActor @Sendable (AppState, String) async throws -> Void
  var cancelPendingGroupCreation: @MainActor @Sendable (AppState, String) async throws -> Void
  var reenrollUnregisteredDevice: @MainActor @Sendable (AppState) async -> Void
  var getGroupMetadata:
    @MainActor @Sendable (AppState, String) async throws -> MLSGroupMetadataSnapshot
  var updateGroupMetadata:
    @MainActor @Sendable (AppState, String, String, String) async throws -> MLSGroupMetadataSnapshot
  var listConversations:
    @MainActor @Sendable (AppState) async throws -> [MLSConversationRowSnapshot]
  var listMembers: @MainActor @Sendable (AppState, String) async throws -> [String]
  var listInviteLinks: @MainActor @Sendable (AppState, String) async throws -> [InviteLinkInfo]
  var listJoinRequests: @MainActor @Sendable (AppState, String) async throws -> [JoinRequestInfo]
  var leaveConversation: @MainActor @Sendable (AppState, String) async throws -> String
  var removeGroupMember: @MainActor @Sendable (AppState, String, String) async throws -> Void
  var reloadMLSConversations: @MainActor @Sendable (AppState) async -> Void
  var purgeImageCache: @MainActor @Sendable (String) async -> Void

  static let live = MLSConversationDetailOperations(
    hasCoordinator: { $0.effectiveMLSAppState.mlsCoordinator != nil },
    historyBackupEnabled: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      return try await coordinator.historyBackupEnabled(conversationId: convoId)
    },
    setHistoryBackupEnabled: { appState, convoId, enabled in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      try await coordinator.setHistoryBackupEnabled(conversationId: convoId, enabled: enabled)
    },
    pendingGroupCreationStatus: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      return try await coordinator.pendingGroupCreationStatus(conversationId: convoId)
    },
    retryPendingGroupCreation: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      _ = try await coordinator.retryPendingGroupCreation(conversationId: convoId)
    },
    cancelPendingGroupCreation: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      _ = try await coordinator.cancelPendingGroupCreation(conversationId: convoId)
    },
    reenrollUnregisteredDevice: { appState in
      let target = appState.effectiveMLSAppState
      guard let coordinator = target.mlsCoordinator else { return }
      _ = await target.attemptUnregisteredMLSDeviceReenrollment(using: coordinator, force: true)
    },
    getGroupMetadata: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      let meta = try await coordinator.getGroupMetadata(conversationId: convoId)
      return MLSGroupMetadataSnapshot(title: meta?.title, description: meta?.description)
    },
    updateGroupMetadata: { appState, convoId, title, description in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      let updated = try await coordinator.updateGroupMetadata(
        conversationId: convoId,
        title: title,
        description: description
      )
      return MLSGroupMetadataSnapshot(title: updated.title, description: updated.description)
    },
    listConversations: { appState in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      let rows = try await coordinator.listConversations(limit: 200)
      return rows.map {
        MLSConversationRowSnapshot(
          conversationId: $0.conversationId,
          title: $0.title,
          spaceUri: $0.spaceUri
        )
      }
    },
    listMembers: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      return try await coordinator.listMembers(conversationId: convoId)
    },
    listInviteLinks: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      return try await coordinator.listInviteLinks(conversationId: convoId, includeRevoked: false)
    },
    listJoinRequests: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      return try await coordinator.listJoinRequests(conversationId: convoId)
    },
    leaveConversation: { appState, convoId in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      _ = try await coordinator.leaveConversation(conversationId: convoId)
      return coordinator.accountDid
    },
    removeGroupMember: { appState, convoId, targetDID in
      guard let coordinator = appState.effectiveMLSAppState.mlsCoordinator else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      try await coordinator.removeGroupMember(
        actorRole: .admin,
        conversationId: convoId,
        targetDid: targetDID
      )
    },
    reloadMLSConversations: { appState in
      await appState.effectiveMLSAppState.loadMLSConversations()
    },
    purgeImageCache: { accountDid in
      await MLSImageCache.shared.purge(for: accountDid)
    }
  )
}
