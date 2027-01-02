import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelGroups

/// Workspace problems the person can act on, in words they can use.
enum WorkspaceMembershipError: UserFacingLocalizedError, Equatable {
  case invalidHandle
  case awaitingApproval

  var errorDescription: String? {
    switch self {
    case .invalidHandle:
      String(
        localized: "Enter a handle with letters, numbers, or hyphens (for example, design-team).",
        comment: "Validation error for a new workspace handle."
      )
    case .awaitingApproval:
      String(
        localized: "Join request sent. Waiting for a workspace admin to approve.",
        comment: "Shown after asking to join a workspace that needs approval."
      )
    }
  }
}

extension WorkspaceOperations {
  private static let membershipLogger = Logger(subsystem: "blue.catbird", category: "WorkspaceMembership")

  /// The full handle for a new workspace. A short name such as `design-team` gets the host's domain.
  /// Checked before admission, because each admission counts against a monthly limit.
  nonisolated static func fullWorkspaceHandle(_ typed: String, hostOrigin: String) throws -> String {
    let name = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let full: String
    if name.contains(".") {
      full = name
    } else if !name.isEmpty, let host = URL(string: hostOrigin)?.host?.lowercased() {
      full = "\(name).\(host)"
    } else {
      throw WorkspaceMembershipError.invalidHandle
    }
    guard (try? Handle(handleString: full)) != nil else { throw WorkspaceMembershipError.invalidHandle }
    return full
  }

  /// The typed handle, DID or link without the capital that the keyboard adds to the first letter.
  nonisolated static func joinIdentifier(_ typed: String) -> String {
    let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.prefix(1).lowercased() + trimmed.dropFirst()
  }

  /// Whether a loaded member list shows that `accountDID` was removed. An empty list proves nothing.
  nonisolated static func isRemoved(_ accountDID: String, from members: [String]) -> Bool {
    MLSConversationDataSource.isLocalAccountRemoved(members: members, currentUserDID: accountDID)
  }

  @MainActor
  static func liveIsRemoved(appState: AppState, conversationID: String) async -> Bool {
    guard let coordinator = await appState.resolvedMLSCoordinatorForCurrentSession(),
      let members = try? await coordinator.listMembers(conversationId: conversationID)
    else { return false }
    return isRemoved(appState.effectiveMLSAppState.userDID, from: members)
  }

  nonisolated static func isAlreadyMemberJoinError(_ error: Error) -> Bool {
    if let xrpcError = error as? ATProtoXRPCError {
      if xrpcError.statusCode == 409 { return true }
      let name = xrpcError.error.lowercased()
      if name == "alreadymember" || name == "already_member" { return true }
    }
    let lowered = String(describing: error).lowercased()
    return lowered.contains("alreadymember")
      || lowered.contains("already_member")
      || lowered.contains("already a member")
  }

  /// Writes the member's side of a membership to their own server. Workspace discovery lists the
  /// groups that server knows about, so without this record the workspace disappears on refresh.
  @MainActor
  static func confirmMembership(groupDID: String, client: ATProtoClient) async throws {
    let (status, output) = try await client.com.atproto.space.putRecord(
      input: ComAtprotoSpacePutRecord.Input(
        space: try SpaceRef(spaceDID: groupDID, spaceType: "org.atgrp.members", skey: "self"),
        repo: try DID(didString: try await client.getDid()),
        collection: try NSID(nsidString: OrgAtgrpConfirmation.typeIdentifier),
        rkey: RecordKey.selfKey,
        validate: false,
        record: ATProtocolUnknown.record(OrgAtgrpConfirmation(createdAt: ATProtocolDate(date: Date())))
      )
    )
    guard output != nil else {
      throw MlsError.InvalidInput(message: "Membership confirmation failed with HTTP \(status)")
    }
  }

  /// Confirms a membership the group host already holds. The workspace works without it, so a
  /// failure is logged and must not make a workspace that was created look like it was not.
  @MainActor
  static func confirmEstablishedMembership(groupDID: String, appState: AppState) async {
    do {
      try await confirmMembership(groupDID: groupDID, client: personalATProtoClient(for: appState))
    } catch {
      membershipLogger.error(
        "Could not confirm workspace membership: \(error.localizedDescription, privacy: .public)")
    }
  }
}
