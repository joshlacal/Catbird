import CatbirdMLSCore
import Foundation
import Petrel

// MARK: - Workspace Selection & Visibility

/// Primary column selection in the Messages Workspace Rail.
enum WorkspaceSelection: Hashable, Sendable {
  case directMessages
  case workspace(String)

  var selectedGroupDID: String? {
    if case .workspace(let groupDID) = self {
      return groupDID
    }
    return nil
  }
}

/// Evaluates Option A auto-hide visibility for the compact iPhone Workspace Rail (`ctl #2`).
enum WorkspaceRailVisibility {
  static func shouldShowRail(
    hasOptedIn: Bool,
    chatEnabledWorkspaceCount: Int,
    isGroupSession: Bool
  ) -> Bool {
    hasOptedIn || chatEnabledWorkspaceCount > 0 || isGroupSession
  }

  static func shouldAllowWorkspaceDiscovery(
    hasOptedIn: Bool,
    chatEnabledWorkspaceCount: Int,
    isGroupSession: Bool,
    allowsMLSRuntime: Bool
  ) -> Bool {
    guard allowsMLSRuntime else { return false }
    return hasOptedIn || chatEnabledWorkspaceCount > 0 || isGroupSession
  }
}

// MARK: - Draft Inputs

struct WorkspaceCreationDraft: Sendable {
  var displayName: String
  var handle: String
  var description: String?
  var joinPolicy: String
  var historyVisibility: ChannelHistoryVisibilityDto
  var useCustomHost: Bool
  var customHostOrigin: String
}

struct WorkspaceChannelDraft: Sendable {
  var name: String
  var topic: String?
  var categoryRkey: String?
  var postPolicy: ChannelPostPolicy
  var historyPolicy: ChannelHistoryPolicy
  var rollingDays: UInt32?
  var isPrivateRoleGated: Bool
  var allowedRoles: [String]

  var historyVisibility: ChannelHistoryVisibilityDto {
    ChannelHistoryVisibilityDto.from(historyPolicy: historyPolicy, rollingDays: rollingDays)
  }
}

struct WorkspaceIdentityInput: Sendable {
  let sessionDID: String
  let sessionHandle: String?
  let sessionDisplayName: String?
  let approvingMemberDID: String?
  let approvingMemberHandle: String?
}

// MARK: - Group Session Identity Boundary (`Spec §9.2`, Review Focus #3)

enum WorkspaceMLSIdentityError: LocalizedError, Equatable, Sendable {
  case groupDidCannotEnroll(groupDid: String, memberDid: String)
  case approvingMemberNotSignedIn(groupDid: String, memberDid: String, memberLabel: String)

  var errorDescription: String? {
    switch self {
    case .groupDidCannotEnroll:
      return String(
        localized: "Group accounts cannot enroll encrypted chat devices directly. Use your personal member account.",
        comment: "Error shown when a group account attempts MLS device enrollment."
      )
    case .approvingMemberNotSignedIn(_, _, let memberLabel):
      return String(
        localized: "Sign in to \(memberLabel) on this device to open encrypted chat for this workspace.",
        comment: "Error shown when acting as a group whose approving member is not signed in on device."
      )
    }
  }
}

enum WorkspaceSessionIdentityResolution: Equatable, Sendable {
  case personal(actorDid: String)
  case routedToSignedInMember(
    groupDid: String,
    groupHandle: String?,
    groupDisplayName: String?,
    memberDid: String,
    memberHandle: String?,
    memberDisplayName: String?
  )
  case memberSignInRequired(
    groupDid: String,
    groupHandle: String?,
    groupDisplayName: String?,
    memberDid: String,
    memberHandle: String?
  )

  var isGroupSession: Bool {
    switch self {
    case .personal: return false
    case .routedToSignedInMember, .memberSignInRequired: return true
    }
  }

  var effectiveMLSActorDID: String? {
    switch self {
    case .personal(let actorDid): return actorDid
    case .routedToSignedInMember(_, _, _, let memberDid, _, _): return memberDid
    case .memberSignInRequired: return nil
    }
  }

  var actingGroupDID: String? {
    switch self {
    case .personal: return nil
    case .routedToSignedInMember(let groupDid, _, _, _, _, _): return groupDid
    case .memberSignInRequired(let groupDid, _, _, _, _): return groupDid
    }
  }

  var allowsMLSRuntime: Bool { effectiveMLSActorDID != nil }

  var actingAsBannerLabel: String? {
    switch self {
    case .personal:
      return nil
    case .routedToSignedInMember(_, let groupHandle, let groupName, let memberDid, let memberHandle, _):
      return GroupSessionPresentation.actingAsLabel(
        groupHandle: groupHandle,
        groupDisplayName: groupName,
        memberHandle: memberHandle,
        memberDID: memberDid
      )
    case .memberSignInRequired(_, let groupHandle, let groupName, let memberDid, let memberHandle):
      return GroupSessionPresentation.actingAsLabel(
        groupHandle: groupHandle,
        groupDisplayName: groupName,
        memberHandle: memberHandle,
        memberDID: memberDid
      )
    }
  }

  var memberDisplayLabel: String {
    switch self {
    case .personal:
      return ""
    case .routedToSignedInMember(_, _, _, _, let memberHandle, let memberName):
      if let cleanHandle = GroupSessionPresentation.sanitizedHandle(memberHandle) {
        return "@\(cleanHandle)"
      }
      if let cleanName = GroupSessionPresentation.sanitizedDisplayName(memberName) {
        return cleanName
      }
      return String(localized: "your personal account", comment: "Fallback approving member label.")
    case .memberSignInRequired(_, _, _, _, let memberHandle):
      if let cleanHandle = GroupSessionPresentation.sanitizedHandle(memberHandle) {
        return "@\(cleanHandle)"
      }
      return String(localized: "your approving member account", comment: "Fallback approving member label.")
    }
  }
}

enum WorkspaceSessionIdentityResolver {
  static func resolve(
    input: WorkspaceIdentityInput,
    signedInAccounts: [AuthenticationManager.AccountInfo]
  ) -> WorkspaceSessionIdentityResolution {
    let context = SessionIdentityContext(
      sessionDid: input.sessionDID,
      approvingMemberDid: input.approvingMemberDID
    )
    let routing: MlsSessionRouting
    do {
      routing = try MLSClientCoordinator.resolveMlsActorIdentity(session: context)
    } catch {
      if let memberDID = input.approvingMemberDID?.trimmingCharacters(in: .whitespacesAndNewlines),
        !memberDID.isEmpty
      {
        routing = .routeToApprovingMember(groupDid: input.sessionDID, memberDid: memberDID)
      } else {
        routing = .personalAccount(actorDid: input.sessionDID)
      }
    }

    switch routing {
    case .personalAccount(let actorDid):
      return .personal(actorDid: actorDid)

    case .routeToApprovingMember(let groupDid, let memberDid):
      let canonicalMember = MLSProfileEnricher.canonicalDID(memberDid)
      let matched = signedInAccounts.first { account in
        !account.isGroupSession && MLSProfileEnricher.canonicalDID(account.did) == canonicalMember
      }
      if let matched {
        let resolvedHandle = matched.cachedHandle ?? matched.handle
        return .routedToSignedInMember(
          groupDid: groupDid,
          groupHandle: GroupSessionPresentation.sanitizedHandle(input.sessionHandle),
          groupDisplayName: GroupSessionPresentation.sanitizedDisplayName(input.sessionDisplayName),
          memberDid: matched.did,
          memberHandle: GroupSessionPresentation.sanitizedHandle(resolvedHandle)
            ?? GroupSessionPresentation.sanitizedHandle(input.approvingMemberHandle),
          memberDisplayName: GroupSessionPresentation.sanitizedDisplayName(matched.cachedDisplayName)
        )
      }
      return .memberSignInRequired(
        groupDid: groupDid,
        groupHandle: GroupSessionPresentation.sanitizedHandle(input.sessionHandle),
        groupDisplayName: GroupSessionPresentation.sanitizedDisplayName(input.sessionDisplayName),
        memberDid: memberDid,
        memberHandle: GroupSessionPresentation.sanitizedHandle(input.approvingMemberHandle)
      )
    }
  }

  static func assertCanEnrollDevice(
    sessionDID: String,
    approvingMemberDID: String?
  ) throws -> String {
    let context = SessionIdentityContext(
      sessionDid: sessionDID,
      approvingMemberDid: approvingMemberDID
    )
    do {
      return try MLSClientCoordinator.requirePersonalMlsIdentity(session: context)
    } catch {
      if let memberDid = approvingMemberDID?.trimmingCharacters(in: .whitespacesAndNewlines),
        !memberDid.isEmpty
      {
        throw WorkspaceMLSIdentityError.groupDidCannotEnroll(
          groupDid: sessionDID,
          memberDid: memberDid
        )
      }
      throw error
    }
  }
}
