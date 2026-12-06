import Foundation
import Petrel
import PetrelOzone

/// What a moderation row is about, independent of which generated union carried it.
enum ModerationSubjectRef: Sendable, Equatable {
  enum Context: Sendable, Equatable {
    /// Moderation action taken on the viewer's own account or content.
    case actionOnViewer
    /// Report filed by the viewer (typically against another account, post, or chat).
    case sentReport
  }

  case account(did: DID)
  case record(ComAtprotoRepoStrongRef)
  case chatMessage(ChatBskyConvoDefs.MessageRef)
  case chatConversation(ChatBskyConvoDefs.ConvoRef)
  case unknown

  init(_ union: ToolsOzoneInboxDefs.SubjectViewSubjectUnion) {
    switch union {
    case .comAtprotoAdminDefsRepoRef(let ref): self = .account(did: ref.did)
    case .comAtprotoRepoStrongRef(let ref): self = .record(ref)
    case .unexpected: self = .unknown
    }
  }

  init(_ union: ToolsOzoneInboxDefs.SubjectViewDetailSubjectUnion) {
    switch union {
    case .comAtprotoAdminDefsRepoRef(let ref): self = .account(did: ref.did)
    case .comAtprotoRepoStrongRef(let ref): self = .record(ref)
    case .unexpected: self = .unknown
    }
  }

  init(_ union: ToolsOzoneInboxDefs.SubjectRefSubjectUnion) {
    switch union {
    case .comAtprotoAdminDefsRepoRef(let ref): self = .account(did: ref.did)
    case .comAtprotoRepoStrongRef(let ref): self = .record(ref)
    case .unexpected: self = .unknown
    }
  }

  init(_ union: ToolsOzoneInboxListReports.ReportViewSubjectUnion) {
    switch union {
    case .comAtprotoAdminDefsRepoRef(let ref): self = .account(did: ref.did)
    case .comAtprotoRepoStrongRef(let ref): self = .record(ref)
    case .chatBskyConvoDefsMessageRef(let ref): self = .chatMessage(ref)
    case .chatBskyConvoDefsConvoRef(let ref): self = .chatConversation(ref)
    case .unexpected: self = .unknown
    }
  }

  init(_ union: ToolsOzoneInboxGetReport.ReportViewSubjectUnion) {
    switch union {
    case .comAtprotoAdminDefsRepoRef(let ref): self = .account(did: ref.did)
    case .comAtprotoRepoStrongRef(let ref): self = .record(ref)
    case .chatBskyConvoDefsMessageRef(let ref): self = .chatMessage(ref)
    case .chatBskyConvoDefsConvoRef(let ref): self = .chatConversation(ref)
    case .unexpected: self = .unknown
    }
  }

  /// The identifier the inbox endpoints take as `subject`.
  var identifier: String? {
    switch self {
    case .account(let did): return did.description
    case .record(let ref): return ref.uri.description
    case .chatMessage, .chatConversation, .unknown: return nil
    }
  }

  var appealSubject: ToolsOzoneInboxAppealActionedSubject.InputSubjectUnion? {
    switch self {
    case .account(let did): return .comAtprotoAdminDefsRepoRef(ComAtprotoAdminDefs.RepoRef(did: did))
    case .record(let ref): return .comAtprotoRepoStrongRef(ref)
    case .chatMessage, .chatConversation, .unknown: return nil
    }
  }

  /// Plain description of the subject for actions on the signed-in user.
  var plainTitle: String {
    plainTitle(for: .actionOnViewer)
  }

  /// Context-aware plain description of the subject so reports filed against others
  /// never say "Your account" or "One of your posts".
  func plainTitle(for context: Context) -> String {
    switch context {
    case .actionOnViewer:
      switch self {
      case .account:
        return String(localized: "Your account", comment: "Moderation inbox: action subject")
      case .record(let ref):
        let uri = ref.uri.description
        if uri.contains("/app.bsky.feed.post/") {
          return String(localized: "One of your posts", comment: "Moderation inbox: action subject")
        } else if uri.contains("/app.bsky.graph.list/") {
          return String(localized: "One of your lists", comment: "Moderation inbox: action subject")
        } else if uri.contains("/app.bsky.feed.generator/") {
          return String(localized: "One of your feeds", comment: "Moderation inbox: action subject")
        } else if uri.contains("/app.bsky.graph.starterpack/") {
          return String(localized: "One of your starter packs", comment: "Moderation inbox: action subject")
        }
        return String(localized: "One of your items", comment: "Moderation inbox: action subject fallback")
      case .chatMessage:
        return String(localized: "One of your messages", comment: "Moderation inbox: action subject")
      case .chatConversation:
        return String(localized: "One of your conversations", comment: "Moderation inbox: action subject")
      case .unknown:
        return String(localized: "Something on your account", comment: "Moderation inbox: action subject fallback")
      }
    case .sentReport:
      switch self {
      case .account:
        return String(localized: "Reported account", comment: "Moderation inbox: sent report subject")
      case .record(let ref):
        let uri = ref.uri.description
        if uri.contains("/app.bsky.feed.post/") {
          return String(localized: "Reported post", comment: "Moderation inbox: sent report subject")
        } else if uri.contains("/app.bsky.graph.list/") {
          return String(localized: "Reported list", comment: "Moderation inbox: sent report subject")
        } else if uri.contains("/app.bsky.feed.generator/") {
          return String(localized: "Reported feed", comment: "Moderation inbox: sent report subject")
        } else if uri.contains("/app.bsky.graph.starterpack/") {
          return String(localized: "Reported starter pack", comment: "Moderation inbox: sent report subject")
        }
        return String(localized: "Reported content", comment: "Moderation inbox: sent report subject fallback")
      case .chatMessage:
        return String(localized: "Reported chat message", comment: "Moderation inbox: sent report subject")
      case .chatConversation:
        return String(localized: "Reported chat conversation", comment: "Moderation inbox: sent report subject")
      case .unknown:
        return String(localized: "Reported item", comment: "Moderation inbox: sent report subject fallback")
      }
    }
  }
}

/// Why an inbox request failed, in terms the views can act on.
enum ModerationInboxError: Error, Equatable, Sendable {
  /// The service does not offer the inbox to this account (yet).
  case notAvailable
  /// The thing asked for does not exist or is not the signed-in account's.
  case notFound
  /// The moderation service or the account's server turned the request down (401 or 403),
  /// for example because the sign-in lacks permission for it.
  case refused(code: String)
  /// The server named a specific error, for example `AlreadyAppealed`.
  case server(code: String, message: String?)
  /// No usable connection or an unexpected failure.
  case unreachable(String)
  /// There is no signed-in client.
  case noClient

  /// Turns anything thrown by the client into a `ModerationInboxError`.
  static func classify(_ error: Error) -> ModerationInboxError {
    if let known = error as? ModerationInboxError { return known }
    if error is CancellationError { return .unreachable("cancelled") }
    if let xrpc = error as? ATProtoXRPCError {
      switch xrpc.error {
      case "MethodNotImplemented", "XRPCNotSupported", "NotImplemented":
        return .notAvailable
      case "NotFound":
        return .notFound
      default:
        break
      }
      if xrpc.statusCode == 404 || xrpc.statusCode == 405 || xrpc.statusCode == 501 {
        return .notAvailable
      }
      if xrpc.statusCode == 401 || xrpc.statusCode == 403 || refusalCodes.contains(xrpc.error) {
        return .refused(code: xrpc.error)
      }
      return .server(code: xrpc.error, message: xrpc.message)
    }
    return .unreachable(String(describing: error))
  }

  /// Error names that mean the request was not allowed, whatever status carried them.
  private static let refusalCodes: Set<String> = [
    "AuthRequired", "MissingJwt", "InvalidToken", "ExpiredToken", "BadJwt", "Forbidden",
    "ScopeMissing", "InsufficientScope",
  ]

  var serverCode: String? {
    if case .server(let code, _) = self { return code }
    return nil
  }

  /// Sentence for a failed load. Never includes server jargon.
  var loadFailureMessage: String {
    switch self {
    case .notAvailable:
      return ModerationInboxCopy.notAvailableSummary()
    case .notFound:
      return String(localized: "We could not find that. It may have been removed.", comment: "Moderation inbox error")
    case .refused:
      return String(
        localized: "Bluesky’s moderation service didn’t accept the request from this account. Sign out and back in, then try again.",
        comment: "Moderation inbox error when the service refuses the signed-in account")
    case .server:
      return String(
        localized: "Bluesky’s moderation service had a problem. Try again in a little while.",
        comment: "Moderation inbox error when the service fails")
    case .unreachable, .noClient:
      return String(
        localized: "The Moderation Inbox could not be loaded. Check your connection and try again.",
        comment: "Moderation inbox error")
    }
  }
}

/// The account's standing as the inbox shows it.
struct ModerationStanding: Sendable, Equatable {
  var standing: String
  var hasActiveStrikes: Bool
  var enforcementState: String?
  var enforcementScope: String?
  var expiresAt: Date?

  init(_ output: ToolsOzoneInboxGetAccountStatus.Output) {
    standing = output.standing
    hasActiveStrikes = output.hasActiveStrikes ?? false
    enforcementState = output.enforcement?.state
    enforcementScope = output.enforcement?.scope
    expiresAt = output.expiresAt?.toDate ?? output.enforcement?.expiresAt?.toDate
  }

  init(
    standing: String, hasActiveStrikes: Bool = false, enforcementState: String? = nil,
    enforcementScope: String? = nil, expiresAt: Date? = nil
  ) {
    self.standing = standing
    self.hasActiveStrikes = hasActiveStrikes
    self.enforcementState = enforcementState
    self.enforcementScope = enforcementScope
    self.expiresAt = expiresAt
  }

  var isGood: Bool { standing == "good" }
  var hasActiveSuspension: Bool {
    enforcementState.map { ModerationInboxCopy.isActive($0) } ?? false
  }
  /// The notice at the top of the inbox appears only when something needs attention.
  var needsNotice: Bool { !isGood || hasActiveSuspension }
}

struct ModerationUnreadCounts: Sendable, Equatable {
  var total: Int = 0
  var reports: Int = 0
  var subjects: Int = 0
  var accountStatus: Int = 0

  init() {}
  init(total: Int, reports: Int = 0, subjects: Int = 0, accountStatus: Int = 0) {
    self.total = total
    self.reports = reports
    self.subjects = subjects
    self.accountStatus = accountStatus
  }
  /// Whether any of the named server sections may have unread items. When the server sends
  /// only a total, every section counts as possibly unread.
  func hasUnread(in sections: [String]) -> Bool {
    let perSection = reports + subjects + accountStatus
    if perSection == 0 { return total > 0 }
    return sections.contains { section in
      switch section {
      case "reports": return reports > 0
      case "subjects": return subjects > 0
      case "accountStatus": return accountStatus > 0
      default: return true
      }
    }
  }

  init(_ counts: ToolsOzoneInboxGetUnreadCount.UnreadCounts) {
    total = max(0, counts.total)
    reports = max(0, counts.reports ?? 0)
    subjects = max(0, counts.subjects ?? 0)
    accountStatus = max(0, counts.accountStatus ?? 0)
  }
}
