import CatbirdMLSCore
import Foundation
import OSLog
import Observation

/// Loads and changes who belongs to one workspace. Owned by the Members page.
@MainActor
@Observable
final class WorkspaceMembersModel {
  struct Operations: Sendable {
    var listJoinRequests: @MainActor @Sendable (AppState, WorkspaceSummary) async throws -> [WorkspaceJoinRequestItem] =
      WorkspaceOperations.liveListJoinRequests
    var listMembers: @MainActor @Sendable (AppState, WorkspaceSummary) async throws -> [WorkspaceMemberItem] =
      WorkspaceOperations.liveListWorkspaceMembers
    var approve: @MainActor @Sendable (AppState, WorkspaceSummary, String) async throws -> Void =
      WorkspaceOperations.liveApproveJoinRequest
    var deny: @MainActor @Sendable (AppState, WorkspaceSummary, String) async throws -> Void =
      WorkspaceOperations.liveDenyJoinRequest
    var remove: @MainActor @Sendable (AppState, WorkspaceSummary, WorkspaceMemberItem) async throws -> Void =
      WorkspaceOperations.liveRemoveWorkspaceMember
    var listRoleIDs: @MainActor @Sendable (AppState, WorkspaceSummary) async throws -> Set<String> =
      WorkspaceOperations.liveListWorkspaceRoleIDs
    var setRole:
      @MainActor @Sendable (AppState, WorkspaceSummary, String, WorkspaceAssignableRole) async throws -> Void =
        WorkspaceOperations.liveSetWorkspaceRole
  }

  enum LoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
  }

  private(set) var requests: [WorkspaceJoinRequestItem] = []
  private(set) var members: [WorkspaceMemberItem] = []
  private(set) var loadState: LoadState = .idle
  /// The approval queue is only for people whose role allows it; a refusal hides the section.
  private(set) var canSeeRequests = false
  private(set) var busyDIDs: Set<String> = []
  /// The roles the group defines. Read only for admins, who can give them out.
  private(set) var definedRoles: Set<String> = []
  var actionError: String?

  @ObservationIgnored private let operations: Operations
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "WorkspaceAdmin")

  init(operations: Operations = Operations()) {
    self.operations = operations
  }

  func filteredMembers(matching query: String) -> [WorkspaceMemberItem] {
    Self.filter(members, query: query)
  }

  nonisolated static func filter(_ members: [WorkspaceMemberItem], query: String) -> [WorkspaceMemberItem] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let sorted = members.sorted { lhs, rhs in
      if lhs.isAdmin != rhs.isAdmin { return lhs.isAdmin }
      return (lhs.handle ?? lhs.did).lowercased() < (rhs.handle ?? rhs.did).lowercased()
    }
    guard !needle.isEmpty else { return sorted }
    return sorted.filter { ($0.handle ?? "").lowercased().contains(needle) || $0.did.lowercased().contains(needle) }
  }

  func load(appState: AppState, workspace: WorkspaceSummary, includeRequests: Bool) async {
    if loadState == .idle { loadState = .loading }
    do {
      members = try await operations.listMembers(appState, workspace)
      loadState = .loaded
    } catch {
      logger.error("Member list failed: \(error.localizedDescription, privacy: .public)")
      loadState = .failed(
        UserFacingError.message(
          for: error,
          action: String(localized: "load the members", comment: "Error action when the workspace member list fails.")
        ) ?? String(localized: "Couldn't load the members.", comment: "Fallback when the member list fails.")
      )
    }
    guard includeRequests else { return }
    do {
      requests = try await operations.listJoinRequests(appState, workspace)
      canSeeRequests = true
    } catch {
      logger.info("Join requests unavailable: \(error.localizedDescription, privacy: .public)")
      requests = []
      canSeeRequests = false
    }
  }

  func loadRoles(appState: AppState, workspace: WorkspaceSummary) async {
    do {
      definedRoles = try await operations.listRoleIDs(appState, workspace)
    } catch {
      // Admin and member exist in every workspace, so those stay on offer.
      logger.info("Role list unavailable: \(error.localizedDescription, privacy: .public)")
      definedRoles = []
    }
  }

  func setRole(
    _ role: WorkspaceAssignableRole,
    for member: WorkspaceMemberItem,
    appState: AppState,
    workspace: WorkspaceSummary
  ) async {
    await act(on: member.did, action: String(localized: "change this role", comment: "Error action.")) {
      // Channel roles follow the workspace role, so the next message checks members again.
      defer { appState.workspaceStore.cleanMembershipCheckByConversationID = [:] }
      try await self.operations.setRole(appState, workspace, member.did, role)
      if let index = self.members.firstIndex(where: { $0.did == member.did }) {
        self.members[index] = WorkspaceMemberItem(
          did: member.did, handle: member.handle, roles: role.roles(replacing: member.roles))
      }
    }
  }

  func approve(_ request: WorkspaceJoinRequestItem, appState: AppState, workspace: WorkspaceSummary) async {
    await act(on: request.did, action: String(localized: "approve this request", comment: "Error action.")) {
      try await self.operations.approve(appState, workspace, request.did)
      self.requests.removeAll { $0.did == request.did }
      if !self.members.contains(where: { $0.did == request.did }) {
        self.members.append(
          WorkspaceMemberItem(did: request.did, handle: request.handle, roles: [WorkspaceAdminRoles.member])
        )
      }
      CatbirdFeedback.play(.follow)
    }
  }

  func deny(_ request: WorkspaceJoinRequestItem, appState: AppState, workspace: WorkspaceSummary) async {
    await act(on: request.did, action: String(localized: "decline this request", comment: "Error action.")) {
      try await self.operations.deny(appState, workspace, request.did)
      self.requests.removeAll { $0.did == request.did }
    }
  }

  func remove(_ member: WorkspaceMemberItem, appState: AppState, workspace: WorkspaceSummary) async {
    await act(on: member.did, action: String(localized: "remove this member", comment: "Error action.")) {
      // The next channel message must check the member list again, even if this fails partway.
      defer { appState.workspaceStore.cleanMembershipCheckByConversationID = [:] }
      do {
        try await self.operations.remove(appState, workspace, member)
      } catch WorkspaceGroupWriteError.removedButStillInChannels {
        // They are out of the workspace; only the channels are left to tidy.
        self.members.removeAll { $0.did == member.did }
        throw WorkspaceGroupWriteError.removedButStillInChannels
      }
      self.members.removeAll { $0.did == member.did }
    }
  }

  private func act(on did: String, action: String, _ work: @MainActor () async throws -> Void) async {
    guard !busyDIDs.contains(did) else { return }
    busyDIDs.insert(did)
    actionError = nil
    defer { busyDIDs.remove(did) }
    do {
      try await work()
    } catch {
      logger.error("Member action failed: \(error.localizedDescription, privacy: .public)")
      actionError = UserFacingError.message(for: error, action: action)
    }
  }
}
