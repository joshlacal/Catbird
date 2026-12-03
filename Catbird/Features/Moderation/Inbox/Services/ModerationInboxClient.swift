import OSLog
import Foundation
import Petrel
import PetrelOzone

/// The Moderation Inbox endpoints (`tools.ozone.inbox.*`), returning the generated types.
///
/// Implementations throw `ATProtoXRPCError` for any failed request; typed lexicon errors are
/// normalized to it at this boundary so callers handle one shape.
protocol ModerationInboxClient: Sendable {
  func accountStatus() async throws -> ToolsOzoneInboxGetAccountStatus.Output
  func unreadCount(section: String?) async throws -> ToolsOzoneInboxGetUnreadCount.Output
  func listNotifications(section: String?, unreadOnly: Bool, limit: Int, cursor: String?)
    async throws -> ToolsOzoneInboxListNotifications.Output
  func updateSeen(sections: [String]) async throws -> ToolsOzoneInboxUpdateSeen.Output
  func notificationPreferences() async throws -> ToolsOzoneInboxGetNotificationPreferences.Output
  func putNotificationPreferences(reports: Bool?, account: Bool?, labels: Bool?) async throws
    -> ToolsOzoneInboxPutNotificationPreferences.Output
  func actionedSubject(subject: URI, cursor: String?) async throws
    -> ToolsOzoneInboxDefs.SubjectViewDetail
  func listActionedSubjects(limit: Int, cursor: String?) async throws
    -> ToolsOzoneInboxListActionedSubjects.Output
  func listReports(limit: Int, cursor: String?) async throws -> ToolsOzoneInboxListReports.Output
  func report(id: Int) async throws -> ToolsOzoneInboxGetReport.Output
  func appeal(
    action: ToolsOzoneInboxAppealActionedSubject.InputActionUnion?,
    subject: ToolsOzoneInboxAppealActionedSubject.InputSubjectUnion,
    reason: String?
  ) async throws -> ToolsOzoneInboxDefs.SubjectView
}

/// Talks to Bluesky moderation. Requests go to the account's server (the Catbird gateway or the
/// account's own PDS), which forwards them to the moderation service named in `atproto-proxy`.
struct LiveModerationInboxClient: ModerationInboxClient {
  /// Bluesky's moderation service.
  static let officialModerationDID = "did:plc:ar7c4by46qjdydhdevvrndac"

  private let client: ATProtoClient
  private let options: XRPCCallOptions

  init(client: ATProtoClient, moderationServiceDID: String = officialModerationDID) {
    self.client = client
    let proxy =
      moderationServiceDID.hasSuffix("#atproto_labeler")
      ? moderationServiceDID : moderationServiceDID + "#atproto_labeler"
    self.options = XRPCCallOptions(proxy: proxy)
  }

  private var inbox: ATProtoClient.Tools.Ozone.Inbox {
    get async { await client.tools.ozone.inbox }
  }

  /// Runs `operation` with the moderation proxy header applied to every request inside it.
  private func proxied<T: Sendable>(
    _ operation: @Sendable () async throws -> T, function: String = #function
  ) async throws -> T {
    do {
      return try await NetworkService.withCallOptions(options, operation: operation)
    } catch {
      Self.logFailure(error, function: function)
      throw error
    }
  }

  /// Records why a call failed: the call name, the server's error name and the status. Never
  /// the request, the response body or any token.
  private static func logFailure(_ error: Error, function: String) {
    if let xrpc = error as? ATProtoXRPCError {
      logger.error(
        "Inbox call \(function, privacy: .public) failed: \(xrpc.error, privacy: .public) (\(xrpc.statusCode, privacy: .public))"
      )
    } else if !(error is CancellationError) {
      logger.error(
        "Inbox call \(function, privacy: .public) failed: \(String(describing: type(of: error)), privacy: .public)")
    }
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "ModerationInbox")

  private static func unwrap<T>(_ response: (responseCode: Int, data: T?)) throws -> T {
    guard (200..<300).contains(response.responseCode), let data = response.data else {
      throw ATProtoXRPCError(
        error: "UnexpectedResponse", message: nil, statusCode: response.responseCode)
    }
    return data
  }

  /// Rewrites a typed lexicon error as the untyped shape the rest of the inbox handles.
  private static func normalized<E: ATProtoErrorType>(_ error: Error, as _: E.Type) -> Error {
    guard let typed = error as? ATProtoError<E> else { return error }
    return ATProtoXRPCError(
      error: typed.error.errorName, message: typed.message, statusCode: typed.statusCode,
      headers: typed.headers)
  }

  func accountStatus() async throws -> ToolsOzoneInboxGetAccountStatus.Output {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(try await inbox.getAccountStatus(input: .init()))
    }
  }

  func unreadCount(section: String?) async throws -> ToolsOzoneInboxGetUnreadCount.Output {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(try await inbox.getUnreadCount(input: .init(section: section)))
    }
  }

  func listNotifications(section: String?, unreadOnly: Bool, limit: Int, cursor: String?)
    async throws -> ToolsOzoneInboxListNotifications.Output
  {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(
        try await inbox.listNotifications(
          input: .init(section: section, unreadOnly: unreadOnly, limit: limit, cursor: cursor)))
    }
  }

  func updateSeen(sections: [String]) async throws -> ToolsOzoneInboxUpdateSeen.Output {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(try await inbox.updateSeen(input: .init(sections: sections)))
    }
  }

  func notificationPreferences() async throws -> ToolsOzoneInboxGetNotificationPreferences.Output {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(try await inbox.getNotificationPreferences(input: .init()))
    }
  }

  func putNotificationPreferences(reports: Bool?, account: Bool?, labels: Bool?) async throws
    -> ToolsOzoneInboxPutNotificationPreferences.Output
  {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(
        try await inbox.putNotificationPreferences(
          input: .init(reports: reports, account: account, labels: labels)))
    }
  }

  func actionedSubject(subject: URI, cursor: String?) async throws
    -> ToolsOzoneInboxDefs.SubjectViewDetail
  {
    let inbox = await inbox
    do {
      return try await proxied {
        try Self.unwrap(
          try await inbox.getActionedSubject(input: .init(subject: subject, cursor: cursor)))
      }
    } catch {
      throw Self.normalized(error, as: ToolsOzoneInboxGetActionedSubject.Error.self)
    }
  }

  func listActionedSubjects(limit: Int, cursor: String?) async throws
    -> ToolsOzoneInboxListActionedSubjects.Output
  {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(
        try await inbox.listActionedSubjects(input: .init(limit: limit, cursor: cursor)))
    }
  }

  func listReports(limit: Int, cursor: String?) async throws -> ToolsOzoneInboxListReports.Output {
    let inbox = await inbox
    return try await proxied {
      try Self.unwrap(try await inbox.listReports(input: .init(limit: limit, cursor: cursor)))
    }
  }

  func report(id: Int) async throws -> ToolsOzoneInboxGetReport.Output {
    let inbox = await inbox
    do {
      return try await proxied {
        try Self.unwrap(try await inbox.getReport(input: .init(id: id)))
      }
    } catch {
      throw Self.normalized(error, as: ToolsOzoneInboxGetReport.Error.self)
    }
  }

  func appeal(
    action: ToolsOzoneInboxAppealActionedSubject.InputActionUnion?,
    subject: ToolsOzoneInboxAppealActionedSubject.InputSubjectUnion,
    reason: String?
  ) async throws -> ToolsOzoneInboxDefs.SubjectView {
    let inbox = await inbox
    do {
      return try await proxied {
        try Self.unwrap(
          try await inbox.appealActionedSubject(
            input: .init(action: action, subject: subject, reason: reason)))
      }
    } catch {
      throw Self.normalized(error, as: ToolsOzoneInboxAppealActionedSubject.Error.self)
    }
  }
}
