import CatbirdMLSCore
import Foundation

// MARK: - Channel Permissions, Banners & Context

struct WorkspaceChannelPermissions: Equatable, Sendable {
  let postPolicy: ChannelPostPolicy
  let viewerRole: MemberRole
  let canPost: Bool
  let showsMegaphoneBadge: Bool
  let composerBlockedReason: String?

  static func evaluate(
    postPolicy: ChannelPostPolicy,
    viewerRole: MemberRole,
    isArchived: Bool = false
  ) -> WorkspaceChannelPermissions {
    let showsMegaphone = postPolicy != .allMembers
    if isArchived {
      return WorkspaceChannelPermissions(
        postPolicy: postPolicy,
        viewerRole: viewerRole,
        canPost: false,
        showsMegaphoneBadge: showsMegaphone,
        composerBlockedReason: String(
          localized: "This channel is archived and read-only.",
          comment: "Composer unavailable reason for an archived workspace channel."
        )
      )
    }
    let canPost = allowsPosting(postPolicy: postPolicy, viewerRole: viewerRole)
    let reason = canPost ? nil : blockedReason(for: postPolicy)
    return WorkspaceChannelPermissions(
      postPolicy: postPolicy,
      viewerRole: viewerRole,
      canPost: canPost,
      showsMegaphoneBadge: showsMegaphone,
      composerBlockedReason: reason
    )
  }

  private static func allowsPosting(postPolicy: ChannelPostPolicy, viewerRole: MemberRole) -> Bool {
    switch postPolicy {
    case .allMembers: return true
    case .moderatorsAndAdmins: return viewerRole == .admin || viewerRole == .moderator
    case .adminsOnly: return viewerRole == .admin
    }
  }

  private static func blockedReason(for postPolicy: ChannelPostPolicy) -> String? {
    switch postPolicy {
    case .allMembers:
      return nil
    case .moderatorsAndAdmins:
      return String(
        localized: "Only moderators and admins can post in this channel.",
        comment: "Composer unavailable reason when channel postPolicy is moderatorsAndAdmins."
      )
    case .adminsOnly:
      return String(
        localized: "Only workspace admins can post in this channel.",
        comment: "Composer unavailable reason when channel postPolicy is adminsOnly."
      )
    }
  }
}

struct WorkspaceDriftSummary: Equatable, Sendable {
  let membersToRemoveCount: Int
  let roleUpdatesCount: Int
  let inviteLinkRotationNeeded: Bool
  let affectedUnjoinedChannelsCount: Int
  let canReconcile: Bool

  var messageText: String {
    var parts: [String] = []
    if membersToRemoveCount > 0 {
      parts.append("\(membersToRemoveCount) \(membersToRemoveCount == 1 ? "member" : "members") left or were removed")
    }
    if roleUpdatesCount > 0 {
      parts.append("\(roleUpdatesCount) \(roleUpdatesCount == 1 ? "role" : "roles") changed")
    }
    if inviteLinkRotationNeeded {
      parts.append("invite link rotation required")
    }
    if affectedUnjoinedChannelsCount > 0 {
      let phrase = affectedUnjoinedChannelsCount == 1 ? "other channel needs" : "other channels need"
      parts.append("\(affectedUnjoinedChannelsCount) \(phrase) link rotation")
    }
    let summary = parts.isEmpty ? "Membership drift detected" : parts.joined(separator: ", ")
    if canReconcile {
      return String(
        localized: "\(summary). Reconcile to remove departed members and rotate channel invite links.",
        comment: "Actionable roster drift summary for workspace admins and moderators."
      )
    }
    return String(
      localized: "\(summary). A workspace admin or moderator can reconcile this channel.",
      comment: "Read-only roster drift summary for regular workspace members."
    )
  }
}

enum WorkspaceChannelStatusBanner: Equatable, Sendable, Identifiable {
  case hostUnreachable(reason: String)
  case od1cStaleAllowOutage(ChannelAuthOutageState)
  case od1cRateLimited(retryAfterSeconds: UInt64)
  case channelUnlinked
  case unverifiedWorkspaceBinding(reason: String)
  case rosterDrift(WorkspaceDriftSummary)

  var id: String {
    switch self {
    case .hostUnreachable: return "host-unreachable"
    case .od1cStaleAllowOutage: return "od1c-stale-allow"
    case .od1cRateLimited: return "od1c-rate-limited"
    case .channelUnlinked: return "channel-unlinked"
    case .unverifiedWorkspaceBinding: return "unverified-binding"
    case .rosterDrift: return "roster-drift"
    }
  }

  var tone: CatbirdTone {
    switch self {
    case .hostUnreachable, .od1cStaleAllowOutage, .od1cRateLimited, .channelUnlinked, .rosterDrift: return .warning
    case .unverifiedWorkspaceBinding: return .danger
    }
  }

  var title: String {
    switch self {
    case .hostUnreachable:
      return String(localized: "Workspace host unreachable", comment: "Workspace host outage banner title.")
    case .od1cStaleAllowOutage(let state):
      return WorkspaceOd1cOutagePresentation.evaluate(state)?.title
        ?? String(localized: "Workspace host reconnecting", comment: "Non-blocking Policy B stale-allow title.")
    case .od1cRateLimited:
      return String(
        localized: "Channel verification rate-limited",
        comment: "Banner title when channel delegation verification is rate-limited."
      )
    case .channelUnlinked:
      return String(localized: "Channel unlinked", comment: "Channel unlinked banner title.")
    case .unverifiedWorkspaceBinding:
      return String(localized: "Unverified Workspace Binding", comment: "Unverified binding banner title.")
    case .rosterDrift:
      return String(localized: "Member Roster Out of Sync", comment: "Roster drift banner title.")
    }
  }

  var message: String {
    switch self {
    case .hostUnreachable(let reason):
      let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        return String(
          localized: "You can read messages, and send for 15 minutes after the last member check.",
          comment: "Fallback body for workspace host unreachable banner."
        )
      }
      return String(
        localized: "You can read messages, and send for 15 minutes after the last member check (\(trimmed)).",
        comment: "Body for workspace host unreachable banner with reason."
      )
    case .od1cStaleAllowOutage(let state):
      return WorkspaceOd1cOutagePresentation.evaluate(state)?.message
        ?? String(
          localized:
            "Workspace host is temporarily unreachable. Messages continue sending during the 15-minute grace window; new channel joins are paused until the host recovers.",
          comment: "Fallback Policy B stale-allow banner body."
        )
    case .od1cRateLimited(let retryAfterSeconds):
      return String(
        localized:
          "Workspace verification is temporarily busy. Wait \(max(1, retryAfterSeconds))s before sending or joining again.",
        comment: "Body for OD-1C rate-limited banner."
      )
    case .channelUnlinked:
      return String(
        localized:
          "This channel is no longer listed in the workspace directory. You can read it, but new messages are held because its members can’t be checked.",
        comment: "Body for channel unlinked banner."
      )
    case .unverifiedWorkspaceBinding(let reason):
      let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        return String(
          localized: "This channel’s workspace binding could not be verified against the group host.",
          comment: "Body for unverified workspace binding banner."
        )
      }
      return String(
        localized: "This channel’s workspace binding could not be verified (\(trimmed)).",
        comment: "Body for unverified workspace binding banner with reason."
      )
    case .rosterDrift(let summary):
      return summary.messageText
    }
  }
}

struct WorkspaceChannelContext: Equatable, Sendable {
  let workspace: WorkspaceSummary
  let channel: ChannelRecordDto
  let permissions: WorkspaceChannelPermissions
  let driftReport: WorkspaceDriftReport?
  let hostOutageReason: String?
  let verificationProgress: ChannelVerificationProgress?
  let notificationMode: ChannelNotificationMode
  let eraState: ChannelEraStateDto?
  let historyVisibility: ChannelHistoryVisibilityDto
  let scrollbackState: WorkspaceChannelScrollbackState?
  let authOutageState: ChannelAuthOutageState?
  let od1cEnabled: Bool

  init(
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    permissions: WorkspaceChannelPermissions,
    driftReport: WorkspaceDriftReport?,
    hostOutageReason: String?,
    verificationProgress: ChannelVerificationProgress? = nil,
    notificationMode: ChannelNotificationMode? = nil,
    eraState: ChannelEraStateDto? = nil,
    historyVisibility: ChannelHistoryVisibilityDto? = nil,
    scrollbackState: WorkspaceChannelScrollbackState? = nil,
    authOutageState: ChannelAuthOutageState? = nil,
    od1cEnabled: Bool = false
  ) {
    self.workspace = workspace
    self.channel = channel
    self.permissions = permissions
    self.driftReport = driftReport
    self.hostOutageReason = hostOutageReason
    self.verificationProgress = verificationProgress
    self.notificationMode =
      notificationMode
      ?? ChannelNotificationMode.defaultForChannelMemberCount(UInt32(clamping: workspace.memberCount))
    self.eraState = eraState
    self.historyVisibility =
      historyVisibility
      ?? eraState?.historyVisibility
      ?? ChannelHistoryVisibilityDto.from(historyPolicy: channel.historyPolicy, rollingDays: channel.rollingDays)
    self.scrollbackState = scrollbackState
    self.authOutageState = authOutageState
    self.od1cEnabled = od1cEnabled
  }

  var isPrivateRoleGatedSpace: Bool { !channel.spaceUri.hasSuffix("/default") }

  var canViewerReconcileDrift: Bool {
    workspace.viewerMlsRole == .admin || workspace.viewerMlsRole == .moderator
  }

  /// Auto-drift checks run on `#channel` open only for admins/moderators on verified bindings.
  var shouldAutoInspectDrift: Bool {
    guard canViewerReconcileDrift else { return false }
    if case .verified = channel.bindingStatus {
      return true
    }
    return false
  }

  var statusBanners: [WorkspaceChannelStatusBanner] {
    var banners: [WorkspaceChannelStatusBanner] = []
    switch channel.bindingStatus {
    case .verified: break
    case .hostUnreachable(let reason): banners.append(.hostUnreachable(reason: reason))
    case .channelUnlinked: banners.append(.channelUnlinked)
    case .unverifiedWorkspaceBinding(let reason): banners.append(.unverifiedWorkspaceBinding(reason: reason))
    }

    if let authOutageState {
      if authOutageState.active {
        banners.append(.od1cStaleAllowOutage(authOutageState))
      } else if let retryAfter = authOutageState.retryAfterSeconds, retryAfter > 0 {
        banners.append(.od1cRateLimited(retryAfterSeconds: retryAfter))
      }
    }

    if let hostOutageReason,
      !banners.contains(where: { $0.id == "host-unreachable" || $0.id == "od1c-stale-allow" })
    {
      banners.append(.hostUnreachable(reason: hostOutageReason))
    }

    if let driftReport, driftReport.hasActionableDrift, canViewerReconcileDrift {
      banners.append(
        .rosterDrift(
          WorkspaceDriftSummary(
            membersToRemoveCount: driftReport.membersToRemove.count,
            roleUpdatesCount: driftReport.roleUpdates.count,
            inviteLinkRotationNeeded: driftReport.inviteLinkRotationNeeded,
            affectedUnjoinedChannelsCount: driftReport.affectedUnjoinedChannels.count,
            canReconcile: canViewerReconcileDrift
          )
        )
      )
    }
    return banners
  }
}

extension WorkspaceDriftReport {
  var hasActionableDrift: Bool {
    !membersToRemove.isEmpty
      || !roleUpdates.isEmpty
      || inviteLinkRotationNeeded
      || !affectedUnjoinedChannels.isEmpty
  }
}

// MARK: - Default Host Constants

enum CatbirdWorkspaceDefaults {
  static let defaultGroupHostOrigin = "https://groups.catbird.blue"
  static let defaultGroupHostDID = "did:web:groups.catbird.blue"
  static let defaultSequencerDID = "did:web:chat.catbird.blue"

  static func normalizedHostOrigin(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let withScheme =
      (trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://")) ? trimmed : "https://\(trimmed)"
    guard var components = URLComponents(string: withScheme),
      let host = components.host,
      !host.isEmpty
    else { return nil }
    components.path = ""
    components.query = nil
    components.fragment = nil
    return components.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
  }

  static func hostDID(forOrigin origin: String) -> String? {
    guard let normalized = normalizedHostOrigin(origin),
      let url = URL(string: normalized),
      let host = url.host?.lowercased(),
      !host.isEmpty
    else { return nil }
    return "did:web:\(host)"
  }

  static func isCustomHost(_ origin: String) -> Bool {
    let normalized = normalizedHostOrigin(origin)?.lowercased() ?? origin.lowercased()
    return normalized != defaultGroupHostOrigin
  }

  static func shortHostLabel(for origin: String) -> String {
    guard let url = URL(string: origin), let host = url.host, !host.isEmpty else { return origin }
    return host
  }
}

// MARK: - MLSConversationDetailController Workspace Computed Helpers

extension MLSConversationDetailController {
  var isComposerBlockedByPostPolicy: Bool {
    guard let context = workspaceChannelContext else { return false }
    return !context.permissions.canPost
  }

  var postPolicyBlockedReason: String? {
    workspaceChannelContext?.permissions.composerBlockedReason
  }

  var showsPostPolicyMegaphoneBadge: Bool {
    workspaceChannelContext?.permissions.showsMegaphoneBadge ?? false
  }

  var workspaceStatusBanners: [WorkspaceChannelStatusBanner] {
    workspaceChannelContext?.statusBanners ?? []
  }

  var unavailableComposerReasonText: String {
    if let postPolicyBlockedReason {
      return postPolicyBlockedReason
    }
    return dataSource?.composerPlaceholder
      ?? String(localized: "Messaging unavailable", comment: "Fallback unavailable composer reason.")
  }
}
