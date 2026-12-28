import Foundation
import Petrel
import PetrelGroups

/// Presentation helpers for Atmosphere Group OAuth sessions (`Session.member` claim).
///
/// Atmosphere Groups (`org.atgrp.*`) are multi-steward, role-governed group DIDs and are
/// strictly distinct from Catbird Circles (personal owner-centered E2EE). When a user signs
/// in as a group DID via an approving member account, Petrel persists the `member` claim on
/// the OAuth session so Catbird can clearly indicate `"Acting as @group via @member"` in the
/// account switcher and account menu without leaking raw DIDs as primary labels.
public struct GroupSessionPresentation: Equatable, Sendable {
  public let groupDID: String
  public let groupHandle: String?
  public let groupDisplayName: String?
  public let approvingMemberDID: String
  public let approvingMemberHandle: String?

  public init(
    groupDID: String,
    groupHandle: String? = nil,
    groupDisplayName: String? = nil,
    approvingMemberDID: String,
    approvingMemberHandle: String? = nil
  ) {
    self.groupDID = groupDID
    self.groupHandle = Self.sanitizedHandle(groupHandle)
    self.groupDisplayName = Self.sanitizedDisplayName(groupDisplayName)
    self.approvingMemberDID = approvingMemberDID
    self.approvingMemberHandle = Self.sanitizedHandle(approvingMemberHandle)
  }

  /// Sanitizes a handle candidate, trimming whitespace/leading `@` and rejecting raw `did:` strings.
  public static func sanitizedHandle(_ raw: String?) -> String? {
    guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return nil
    }
    if trimmed.hasPrefix("@") {
      trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !trimmed.isEmpty, !trimmed.lowercased().hasPrefix("did:") else {
      return nil
    }
    return trimmed
  }

  /// Sanitizes a display name candidate, rejecting empty strings and raw `did:` values.
  public static func sanitizedDisplayName(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty,
      !trimmed.lowercased().hasPrefix("did:")
    else {
      return nil
    }
    return trimmed
  }

  /// Short member attribution text (e.g. `"via @alice.bsky.social"` or `"via group member"`).
  /// Returns `nil` for personal sessions (`approvingMemberDID == nil` and `approvingMemberHandle == nil`).
  public static func viaMemberLabel(
    memberHandle: String?,
    memberDID: String?
  ) -> String? {
    let validMemberHandle = sanitizedHandle(memberHandle)
    let hasMemberDID = memberDID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    guard validMemberHandle != nil || hasMemberDID else {
      return nil
    }
    if let validMemberHandle {
      return String(
        localized: "via @\(validMemberHandle)",
        comment: "Attribution showing which member approved an Atmosphere Group session."
      )
    }
    return String(
      localized: "via group member",
      comment:
        "Fallback attribution for an Atmosphere Group session when the approving member handle is not yet cached."
    )
  }

  /// Full acting-as banner/caption (e.g. `"Acting as @team.groups.tidder.online via @alice.bsky.social"`).
  /// Never exposes raw `did:` strings. Returns `nil` when neither member handle nor member DID is present.
  public static func actingAsLabel(
    groupHandle: String?,
    groupDisplayName: String? = nil,
    memberHandle: String?,
    memberDID: String?
  ) -> String? {
    guard let via = viaMemberLabel(memberHandle: memberHandle, memberDID: memberDID) else {
      return nil
    }
    if let validGroupHandle = sanitizedHandle(groupHandle) {
      return String(
        localized: "Acting as @\(validGroupHandle) \(via)",
        comment: "Banner describing an active Atmosphere Group session and its approving member."
      )
    }
    if let validName = sanitizedDisplayName(groupDisplayName) {
      return String(
        localized: "Acting as \(validName) \(via)",
        comment: "Banner describing an active Atmosphere Group session by display name and its approving member."
      )
    }
    return String(
      localized: "Acting as group \(via)",
      comment: "Fallback banner for an Atmosphere Group session while the group handle is loading."
    )
  }

  /// Subtitle tailored for compact account menu items (`AccountMenuLabels`), preserving personal
  /// account formatting verbatim when `memberDID` and `memberHandle` are absent.
  public static func menuSubtitle(
    hasTitleFromDisplayName: Bool,
    groupHandle: String?,
    memberHandle: String?,
    memberDID: String?
  ) -> String? {
    let validHandle = sanitizedHandle(groupHandle)
    let via = viaMemberLabel(memberHandle: memberHandle, memberDID: memberDID)

    switch (hasTitleFromDisplayName, validHandle, via) {
    case (true, let handle?, let via?):
      return "@\(handle) · \(via)"
    case (true, let handle?, nil):
      return "@\(handle)"
    case (true, nil, let via?):
      return via
    case (false, _, let via?):
      return via
    default:
      return nil
    }
  }

  public var viaLabel: String {
    Self.viaMemberLabel(
      memberHandle: approvingMemberHandle,
      memberDID: approvingMemberDID
    ) ?? String(localized: "via group member")
  }

  public var actingAsDescription: String {
    Self.actingAsLabel(
      groupHandle: groupHandle,
      groupDisplayName: groupDisplayName,
      memberHandle: approvingMemberHandle,
      memberDID: approvingMemberDID
    ) ?? viaLabel
  }

  /// Creates an opt-in ``GroupHostClient`` bound to an existing `ATProtoClient` without
  /// modifying default Catbird OAuth sign-in scopes or Catbird Circles state.
  public static func makeGroupHostClient(
    origin: URL,
    serviceDID: String? = nil,
    handleDomain: String? = nil,
    client: ATProtoClient,
    proxyMode: GroupHostProxyMode = .pdsProxy
  ) throws -> GroupHostClient {
    let config = try GroupHostConfiguration(
      origin: origin,
      serviceDID: serviceDID,
      handleDomain: handleDomain
    )
    return client.groupHost(config, proxyMode: proxyMode)
  }
}

extension AuthenticationManager.AccountInfo {
  func withUpdatedHandle(_ canonicalHandle: String) -> Self {
    AuthenticationManager.AccountInfo(
      did: did,
      handle: canonicalHandle,
      isActive: isActive,
      cachedHandle: canonicalHandle,
      cachedDisplayName: cachedDisplayName,
      cachedAvatarURL: cachedAvatarURL,
      approvingMemberDID: approvingMemberDID,
      approvingMemberHandle: approvingMemberHandle
    )
  }
}
