import CatbirdMLSCore
import Foundation

// MARK: - Wave 4 OD-1C Policy B Outage Presentation & Error Copy (`Task W4-2`)

struct WorkspaceOd1cOutagePresentation: Equatable, Sendable {
  let title: String
  let message: String
  let tone: CatbirdTone
  let isPolicyBStaleAllow: Bool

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
        isPolicyBStaleAllow: true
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
        isPolicyBStaleAllow: false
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
