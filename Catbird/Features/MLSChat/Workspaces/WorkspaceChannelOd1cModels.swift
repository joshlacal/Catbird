import CatbirdMLSCore
import CatbirdShared
import Foundation

// MARK: - Wave 4 OD-1C Policy B Outage Presentation & Error Copy (`Task W4-2`)

struct WorkspaceOd1cOutagePresentation: Equatable, Sendable {
  let title: String
  let message: String
  let tone: CatbirdTone
  let isPolicyBStaleAllow: Bool
  let blocksComposer: Bool
  let remainingGraceMinutes: Int?
  let retryAfterSeconds: UInt64?

  static func evaluate(
    _ state: ChannelAuthOutageState,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
  ) -> WorkspaceOd1cOutagePresentation? {
    if state.active {
      let remainingMinutes: Int? = state.staleGraceExpiresAt.flatMap { expiresAt in
        let deltaMs = max(0, expiresAt - nowMs)
        return max(1, Int((deltaMs + 59_999) / 60_000))
      }
      let message = staleAllowMessage(remainingMinutes: remainingMinutes)
      return WorkspaceOd1cOutagePresentation(
        title: String(
          localized: "Workspace host reconnecting",
          comment: "Non-blocking Policy B stale-allow outage banner title."
        ),
        message: message,
        tone: .warning,
        isPolicyBStaleAllow: true,
        blocksComposer: false,
        remainingGraceMinutes: remainingMinutes,
        retryAfterSeconds: nil
      )
    }

    if let retryAfter = state.retryAfterSeconds, retryAfter > 0 {
      return WorkspaceOd1cOutagePresentation(
        title: String(
          localized: "Channel verification rate-limited",
          comment: "Banner title when channel delegation token verification hits HTTP 429."
        ),
        message: String(
          localized: "Workspace verification is temporarily busy. Wait \(retryAfter)s before sending or joining again.",
          comment: "Banner body showing Retry-After backoff for channel verification."
        ),
        tone: .warning,
        isPolicyBStaleAllow: false,
        blocksComposer: false,
        remainingGraceMinutes: nil,
        retryAfterSeconds: retryAfter
      )
    }

    return nil
  }

  private static func staleAllowMessage(remainingMinutes: Int?) -> String {
    if let minutes = remainingMinutes {
      let unit = minutes == 1 ? "minute" : "minutes"
      return String(
        localized:
          "Workspace host is temporarily unreachable. You can keep sending messages for about \(minutes) more \(unit) while it reconnects; new channel joins are paused.",
        comment: "Non-blocking Policy B stale-allow grace banner body with remaining minute count."
      )
    }
    return String(
      localized:
        "Workspace host is temporarily unreachable. Messages continue sending during the 15-minute grace window; new channel joins are paused until the host recovers.",
      comment: "Non-blocking Policy B stale-allow grace banner body."
    )
  }
}

enum WorkspaceOd1cErrorCopy {
  static func message(for error: Error) -> String? {
    if let hold = error as? ChannelSendHold { return hold.message }
    guard let kind = MLSClientCoordinator.classifyChannelDelegationError(error) else {
      return nil
    }
    return message(for: kind)
  }

  static func message(for kind: ChannelDelegationErrorKind) -> String {
    switch kind {
    case .spacesUnsupportedByPds:
      return String(
        localized:
          "Your Personal Data Server doesn’t support ATProto Spaces delegation tokens yet, which are required for verified workspace channels. Sign in with a Spaces-capable server or ask your server operator to enable Spaces.",
        comment: "Clear error shown ONLY when a legacy third-party PDS lacks com.atproto.space.getDelegationToken."
      )
    case .channelAuthorizationRequired:
      return String(
        localized: "Channel access verification expired. Try again to refresh your workspace membership proof.",
        comment: "Error when channel authorization requires a fresh delegation token."
      )
    case .delegationTokenRejected:
      return String(
        localized: "Workspace verification couldn’t confirm your delegation token. Try again in a moment.",
        comment: "Error when a single-use delegation token was rejected."
      )
    case .channelAccessDenied:
      return String(
        localized: "You don’t have workspace permission to access this channel.",
        comment: "Error when the workspace group-host denies access to a channel Space."
      )
    case .publicReadSpaceForbidden:
      return String(
        localized:
          "Verified workspace channels require a private channel Space (publicRead must be off). Update Space permissions before binding this channel.",
        comment: "Error when setWorkspaceBinding rejects a publicRead channel Space."
      )
    case .rateLimitExceeded(let retryAfterSeconds):
      let seconds = max(1, retryAfterSeconds)
      return String(
        localized: "Workspace verification is temporarily rate-limited. Wait \(seconds)s and try again.",
        comment: "Error when OD-1C channel verification is rate-limited with Retry-After."
      )
    }
  }
}

// MARK: - Wave 4 iOS Share Extension Cold-Cache Coordination (`OD-1C` §4.3)

enum WorkspaceShareChannelSendOutcome: Equatable, Sendable {
  /// Warm proactive 4.5-min lease in shared App Group SQLCipher -> send immediately without OAuth refresh.
  case readyWithWarmLease(leaseExpiresAtMs: Int64)
  /// Exclusive SQLCipher refresh slot acquired in main app -> fresh single-use delegation token minted.
  case readyWithFreshDelegation(token: String, leaseExpiresAtMs: Int64)
  /// Share Extension hit cold cache or slot contention -> staged App Group handoff to main app (0 OAuth race).
  case handedOffToMainApp(handoff: SharedChannelSendHandoff)
  /// Active `429 Retry-After` backoff -> caller must wait without spinning or granting stale-allow.
  case rateLimited(retryAfterMs: Int64)
  /// Main app saw another holder own the refresh slot past brief poll window.
  case slotContended(holderID: String, slotExpiresAtMs: Int64)
}

struct WorkspaceChannelShareRequest: Equatable, Sendable {
  let accountDID: String
  let groupDID: String
  let channelSpaceUri: String
  let conversationID: String
  let text: String?
  let urls: [String]
  let imageURLs: [String]
  let videoURLs: [String]
}

/// Coordinates iOS Share Extension and main-app OD-1C `getDelegationToken` refreshes over the
/// shared App Group SQLCipher `channel_delegation_leases` table (`tryAcquireDelegationRefreshSlot`
/// / `recordDelegationLease` / `releaseDelegationRefreshSlot`) plus `SharedChannelSendHandoffStore`
/// so OAuth refresh tokens never race across processes.
struct WorkspaceChannelShareCoordinator: Sendable {
  let refreshCoordinator: MLSDelegationRefreshCoordinator
  let defaults: UserDefaults?

  init(
    refreshCoordinator: MLSDelegationRefreshCoordinator,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) {
    self.refreshCoordinator = refreshCoordinator
    self.defaults = defaults
  }

  func prepareShareExtensionSend(
    _ request: WorkspaceChannelShareRequest,
    holderId: String = MLSDelegationProcessRole.shareExtension().defaultHolderId(),
    allowExtensionOAuthRefresh: Bool = false
  ) async throws -> WorkspaceShareChannelSendOutcome {
    let outcome = try await refreshCoordinator.prepareDelegation(
      channelSpaceUri: request.channelSpaceUri,
      groupDid: request.groupDID,
      role: .shareExtension(allowExtensionOAuthRefresh: allowExtensionOAuthRefresh),
      holderId: holderId
    )
    switch outcome {
    case .warmLease(let expiresAtMs):
      return .readyWithWarmLease(leaseExpiresAtMs: expiresAtMs)
    case .refreshed(let token, let lease):
      return .readyWithFreshDelegation(token: token, leaseExpiresAtMs: lease.leaseExpiresAtMs)
    case .rateLimited(let retryAfterMs):
      return .rateLimited(retryAfterMs: retryAfterMs)
    case .handOffToMainApp(let contendingHolder, _):
      let reason: SharedChannelHandoffReason =
        contendingHolder == holderId ? .coldCacheDelegationRefresh : .refreshSlotContended
      let handoff = SharedChannelSendHandoff(
        accountDID: request.accountDID,
        groupDID: request.groupDID,
        channelSpaceUri: request.channelSpaceUri,
        conversationID: request.conversationID,
        text: request.text,
        urls: request.urls,
        imageURLs: request.imageURLs,
        videoURLs: request.videoURLs,
        reason: reason,
        holderID: holderId
      )
      SharedChannelSendHandoffStore.stage(handoff, in: defaults)
      return .handedOffToMainApp(handoff: handoff)
    case .slotContended(let holderID, let expiresAtMs):
      return .slotContended(holderID: holderID, slotExpiresAtMs: expiresAtMs)
    }
  }

  /// Called by the main app on foreground / `blue.catbird://share?channelHandoff=1` activation
  /// to complete a Share Extension handoff under the exclusive SQLCipher refresh slot.
  func consumeMainAppHandoff(
    forAccountDID accountDID: String,
    holderId: String = MLSDelegationProcessRole.mainApp.defaultHolderId()
  ) async throws -> (handoff: SharedChannelSendHandoff, outcome: WorkspaceShareChannelSendOutcome)? {
    guard let handoff = SharedChannelSendHandoffStore.load(forAccountDID: accountDID, in: defaults) else {
      return nil
    }
    let outcome = try await refreshCoordinator.prepareDelegation(
      channelSpaceUri: handoff.channelSpaceUri,
      groupDid: handoff.groupDID,
      role: .mainApp,
      holderId: holderId
    )
    switch outcome {
    case .warmLease(let expiresAtMs):
      SharedChannelSendHandoffStore.clear(in: defaults)
      return (handoff, .readyWithWarmLease(leaseExpiresAtMs: expiresAtMs))
    case .refreshed(let token, let lease):
      SharedChannelSendHandoffStore.clear(in: defaults)
      return (handoff, .readyWithFreshDelegation(token: token, leaseExpiresAtMs: lease.leaseExpiresAtMs))
    case .rateLimited(let retryAfterMs):
      return (handoff, .rateLimited(retryAfterMs: retryAfterMs))
    case .slotContended(let contendingHolder, let expiresAtMs):
      return (handoff, .slotContended(holderID: contendingHolder, slotExpiresAtMs: expiresAtMs))
    case .handOffToMainApp(let contendingHolder, let expiresAtMs):
      return (handoff, .slotContended(holderID: contendingHolder, slotExpiresAtMs: expiresAtMs))
    }
  }
}
