import CatbirdMLSCore
import Foundation
import PetrelGroups

/// The roles an admin can give someone from the member list.
enum WorkspaceAssignableRole: String, CaseIterable, Sendable, Identifiable {
  case admin
  case moderator
  case member

  var id: String { rawValue }

  /// The highest of these roles the person holds.
  static func level(of roles: [String]) -> WorkspaceAssignableRole {
    if roles.contains(admin.rawValue) { return .admin }
    if roles.contains(moderator.rawValue) { return .moderator }
    return .member
  }

  /// The person's roles once they have this one. Every member keeps `member`, which is what
  /// lets them read the workspace, and any role the group made itself stays.
  func roles(replacing current: [String]) -> [String] {
    let own = Set(Self.allCases.map(\.rawValue))
    let custom = current.filter { !own.contains($0) }
    return [Self.member.rawValue] + (self == .member ? [] : [rawValue]) + custom
  }
}

enum WorkspaceRoleRules {
  private static let protected: Set<String> = ["owner", "founder"]

  /// The roles the viewer may give `member`. Empty when there is nothing they may change:
  /// the viewer isn't an admin, the person owns the workspace, or the person is the viewer and
  /// the only admin left.
  static func choices(
    for member: WorkspaceMemberItem,
    members: [WorkspaceMemberItem],
    viewerDID: String,
    viewerIsAdmin: Bool,
    definedRoles: Set<String>
  ) -> [WorkspaceAssignableRole] {
    guard viewerIsAdmin, protected.isDisjoint(with: member.roles) else { return [] }
    let level = WorkspaceAssignableRole.level(of: member.roles)
    if member.did == viewerDID, level == .admin {
      let hasAnotherAdmin = members.contains { other in
        other.did != viewerDID
          && (WorkspaceAssignableRole.level(of: other.roles) == .admin || !protected.isDisjoint(with: other.roles))
      }
      guard hasAnotherAdmin else { return [] }
    }
    return WorkspaceAssignableRole.allCases.filter { role in
      // `moderator` is only offered where the group defines it; giving an undefined role
      // would grant nothing.
      role != level && (role != .moderator || definedRoles.contains(role.rawValue))
    }
  }
}

extension WorkspaceGroupWriter {
  /// The role IDs the group defines.
  func definedRoleIDs(groupDID: String) async throws -> Set<String> {
    let records = try await records(
      groupDID: groupDID,
      space: Self.membersSpace(groupDID: groupDID),
      collection: OrgAtgrpRole.typeIdentifier
    )
    return Set(records.map(\.rkey))
  }

  /// Rewrites the person's membership with their new role, as the group.
  func setRole(groupDID: String, memberDID: String, role: WorkspaceAssignableRole) async throws {
    let space = Self.membersSpace(groupDID: groupDID)
    let collection = OrgAtgrpMembership.typeIdentifier
    let records = try await records(groupDID: groupDID, space: space, collection: collection)
    guard let existing = records.first(where: { $0.rkey == memberDID }) else {
      throw WorkspaceRecordError.memberNotFound
    }
    var record = try existing.fields()
    record["roles"] = role.roles(replacing: record["roles"] as? [String] ?? [])
    try await put(groupDID: groupDID, space: space, collection: collection, rkey: memberDID, record: record)
  }
}

extension WorkspaceOperations {
  @MainActor
  static func liveListWorkspaceRoleIDs(appState: AppState, workspace: WorkspaceSummary) async throws -> Set<String> {
    let writer = try groupWriter(appState: appState, workspace: workspace)
    return try await writer.definedRoleIDs(groupDID: workspace.groupDid)
  }

  @MainActor
  static func liveSetWorkspaceRole(
    appState: AppState,
    workspace: WorkspaceSummary,
    memberDID: String,
    role: WorkspaceAssignableRole
  ) async throws {
    let writer = try groupWriter(appState: appState, workspace: workspace)
    try await writer.setRole(groupDID: workspace.groupDid, memberDID: memberDID, role: role)
  }
}
