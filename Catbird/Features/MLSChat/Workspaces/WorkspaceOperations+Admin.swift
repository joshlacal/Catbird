import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelGroups

/// Someone asking to join a workspace whose join policy is approval.
struct WorkspaceJoinRequestItem: Identifiable, Sendable, Equatable {
  let did: String
  let handle: String?
  let message: String?

  var id: String { did }
}

/// A person in a workspace, as its host lists them.
struct WorkspaceMemberItem: Identifiable, Sendable, Equatable {
  let did: String
  let handle: String?
  let roles: [String]

  var id: String { did }

  var isAdmin: Bool { roles.contains { WorkspaceAdminRoles.elevated.contains($0) } }
}

enum WorkspaceAdminRoles {
  /// The role a newly approved person gets.
  static let member = "member"
  /// Roles shown with a badge in the member list.
  static let elevated: Set<String> = ["admin", "owner", "founder", "moderator"]
}

/// Workspace administration the app does itself: the approval queue, the member list, removing
/// a member and leaving. These talk to the group host the workspace lives on.
extension WorkspaceOperations {
  private static let adminLogger = Logger(subsystem: "blue.catbird", category: "WorkspaceAdmin")

  @MainActor
  static func liveListJoinRequests(
    appState: AppState,
    workspace: WorkspaceSummary
  ) async throws -> [WorkspaceJoinRequestItem] {
    let client = personalATProtoClient(for: appState)
    let response = try await client.query(
      OrgAtgrpListJoinRequests.typeIdentifier,
      parameters: [
        URLQueryItem(name: "group", value: workspace.groupDid),
        URLQueryItem(name: "limit", value: "100")
      ],
      options: XRPCCallOptions(proxy: "\(workspace.hostDid)#atgrp")
    )
    let output = try response.decode(OrgAtgrpListJoinRequests.Output.self)
    return output.requests.map { request in
      WorkspaceJoinRequestItem(
        did: request.member.didString(),
        handle: request.actor?.handle?.description,
        message: request.message
      )
    }
  }

  @MainActor
  static func liveListWorkspaceMembers(
    appState: AppState,
    workspace: WorkspaceSummary
  ) async throws -> [WorkspaceMemberItem] {
    let client = personalATProtoClient(for: appState)
    guard let origin = URL(string: workspace.hostOrigin) else { throw WorkspaceGroupWriteError.badHost }
    let host = try GroupSessionPresentation.makeGroupHostClient(
      origin: origin,
      serviceDID: workspace.hostDid,
      client: client
    )
    let group = try DID(didString: workspace.groupDid)
    var members: [WorkspaceMemberItem] = []
    var cursor: String?
    repeat {
      let page = try await host.listMembers(group: group, limit: 100, cursor: cursor)
      members += page.members.map { view in
        WorkspaceMemberItem(
          did: view.actor.did.didString(),
          handle: view.actor.handle?.description,
          roles: view.roles.map(\.role)
        )
      }
      cursor = page.cursor
    } while cursor != nil && members.count < 2000
    return members
  }

  /// Approves a request to join by writing the person's membership, as the group.
  @MainActor
  static func liveApproveJoinRequest(
    appState: AppState,
    workspace: WorkspaceSummary,
    memberDID: String
  ) async throws {
    let writer = try groupWriter(appState: appState, workspace: workspace)
    try await writer.put(
      groupDID: workspace.groupDid,
      space: WorkspaceGroupWriter.membersSpace(groupDID: workspace.groupDid),
      collection: OrgAtgrpMembership.typeIdentifier,
      rkey: memberDID,
      record: [
        "$type": OrgAtgrpMembership.typeIdentifier,
        "roles": [WorkspaceAdminRoles.member],
        "createdAt": ATProtocolDate(date: Date()).iso8601String
      ]
    )
  }

  @MainActor
  static func liveDenyJoinRequest(
    appState: AppState,
    workspace: WorkspaceSummary,
    memberDID: String
  ) async throws {
    let client = personalATProtoClient(for: appState)
    let input = OrgAtgrpDenyJoinRequest.Input(
      group: try DID(didString: workspace.groupDid),
      member: try DID(didString: memberDID)
    )
    _ = try await client.procedure(
      OrgAtgrpDenyJoinRequest.typeIdentifier,
      body: .json(encoding: input),
      options: XRPCCallOptions(proxy: "\(workspace.hostDid)#atgrp")
    )
  }

  /// Removes a person from the workspace, then from every channel this device administers.
  @MainActor
  static func liveRemoveWorkspaceMember(
    appState: AppState,
    workspace: WorkspaceSummary,
    member: WorkspaceMemberItem
  ) async throws {
    let writer = try groupWriter(appState: appState, workspace: workspace)
    try await writer.delete(
      groupDID: workspace.groupDid,
      space: WorkspaceGroupWriter.membersSpace(groupDID: workspace.groupDid),
      collection: OrgAtgrpMembership.typeIdentifier,
      rkey: member.did
    )
    do {
      let coordinator = try await requireCoordinator(for: appState)
      _ = try await coordinator.reconcileWorkspaceEjection(
        groupDid: workspace.groupDid,
        hostOrigin: workspace.hostOrigin,
        hostDid: workspace.hostDid,
        ejectedDid: member.did,
        ejectedPriorRoles: member.roles
      )
    } catch {
      // The person is out of the workspace but can still read its channels until an admin's app
      // takes them out. Say so, so the admin finishes the job.
      adminLogger.error(
        "Removed from workspace, channel removal failed: \(error.localizedDescription, privacy: .public)")
      throw WorkspaceGroupWriteError.removedButStillInChannels
    }
  }

  /// Leaves the workspace: its channels on this device, the host's member list, and the
  /// person's own record of belonging, which is what discovery lists.
  @MainActor
  static func liveLeaveWorkspace(appState: AppState, workspace: WorkspaceSummary) async throws {
    let client = personalATProtoClient(for: appState)
    // Only leave conversations this workspace is proven to own. A channel record whose link to
    // its conversation isn't verified could name some other chat.
    let ownedChannels = workspace.channels.filter { channel in
      if case .verified = channel.bindingStatus { return true }
      return false
    }
    if !ownedChannels.isEmpty {
      guard let coordinator = await appState.resolvedMLSCoordinatorForCurrentSession() else {
        throw WorkspaceGroupWriteError.couldNotLeaveChannels
      }
      var failed = false
      for channel in ownedChannels
      where (try? await coordinator.getGroupMetadata(conversationId: channel.conversationId)) != nil {
        do {
          _ = try await coordinator.leaveConversation(conversationId: channel.conversationId)
        } catch  where isAlreadyOutOfConversation(error) {
          adminLogger.info("Channel already left: \(channel.rkey, privacy: .public)")
        } catch {
          failed = true
          adminLogger.error("Could not leave channel: \(error.localizedDescription, privacy: .public)")
        }
      }
      if failed { throw WorkspaceGroupWriteError.couldNotLeaveChannels }
    }
    _ = try await client.procedure(
      OrgAtgrpLeaveGroup.typeIdentifier,
      body: .json(encoding: OrgAtgrpLeaveGroup.Input(group: try DID(didString: workspace.groupDid))),
      options: XRPCCallOptions(proxy: "\(workspace.hostDid)#atgrp")
    )
    do {
      _ = try await client.com.atproto.space.deleteRecord(
        input: ComAtprotoSpaceDeleteRecord.Input(
          space: try SpaceRef(spaceDID: workspace.groupDid, spaceType: "org.atgrp.members", skey: "self"),
          repo: try DID(didString: try await client.getDid()),
          collection: try NSID(nsidString: OrgAtgrpConfirmation.typeIdentifier),
          rkey: RecordKey.selfKey
        )
      )
    } catch {
      adminLogger.error("Could not delete confirmation: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// True when the delivery service or the local group says this device is no longer a member,
  /// so there is nothing left to leave.
  nonisolated static func isAlreadyOutOfConversation(_ error: Error) -> Bool {
    switch error {
    case MlsError.MemberNotFound, MlsError.GroupNotFound:
      return true
    default:
      let text = String(describing: error)
      return ["AccessOutsideMembershipInterval", "RemovedFromConversation", "NotMember"].contains {
        text.contains($0)
      }
    }
  }

  @MainActor
  static func groupWriter(
    appState: AppState,
    workspace: WorkspaceSummary
  ) throws -> WorkspaceGroupWriter {
    guard let origin = URL(string: workspace.hostOrigin) else { throw WorkspaceGroupWriteError.badHost }
    let client = personalATProtoClient(for: appState)
    let host = try GroupSessionPresentation.makeGroupHostClient(
      origin: origin,
      serviceDID: workspace.hostDid,
      client: client
    )
    let audience = host.host.serviceReference
    return WorkspaceGroupWriter(
      hostOrigin: origin,
      serviceToken: {
        try await client.getServiceAuthToken(
          audience: audience,
          lexiconMethod: WorkspaceGroupWriter.getGroupAuth
        ).token
      },
      readToken: { method in
        try await client.getServiceAuthToken(audience: audience, lexiconMethod: method).token
      }
    )
  }
}
