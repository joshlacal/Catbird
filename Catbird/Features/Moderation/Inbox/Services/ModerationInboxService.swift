import Foundation
import Petrel
import PetrelOzone

/// One page of a list, with the cursor for the next page (nil at the end).
struct ModerationInboxPage<Item: Sendable>: Sendable {
  var items: [Item]
  var cursor: String?
}

/// Calls the inbox client and reports every failure as a `ModerationInboxError`.
actor ModerationInboxService {
  static let pageSize = 30
  static let reasonCharacterLimit = 2000

  private let client: any ModerationInboxClient

  init(client: any ModerationInboxClient) {
    self.client = client
  }

  /// Builds the live service for a signed-in account, or nil when there is no client.
  static func live(client: ATProtoClient?) -> ModerationInboxService? {
    guard let client else { return nil }
    return ModerationInboxService(client: LiveModerationInboxClient(client: client))
  }

  private func run<T: Sendable>(_ operation: () async throws -> T) async throws -> T {
    do {
      return try await operation()
    } catch {
      throw ModerationInboxError.classify(error)
    }
  }

  func standing() async throws -> ModerationStanding {
    let output = try await run { try await client.accountStatus() }
    return ModerationStanding(output)
  }

  func unreadCounts() async throws -> ModerationUnreadCounts {
    let output = try await run { try await client.unreadCount(section: nil) }
    return ModerationUnreadCounts(output.unreadCounts)
  }

  func activity(cursor: String?) async throws -> ModerationInboxPage<ToolsOzoneInboxDefs.Notification> {
    let output = try await run {
      try await client.listNotifications(
        section: nil, unreadOnly: false, limit: Self.pageSize, cursor: cursor)
    }
    return ModerationInboxPage(items: output.notifications, cursor: output.cursor)
  }

  func actionsOnYou(cursor: String?) async throws -> ModerationInboxPage<ToolsOzoneInboxDefs.SubjectView> {
    let output = try await run {
      try await client.listActionedSubjects(limit: Self.pageSize, cursor: cursor)
    }
    return ModerationInboxPage(items: output.subjects, cursor: output.cursor)
  }

  func yourReports(cursor: String?) async throws -> ModerationInboxPage<ToolsOzoneInboxListReports.ReportView> {
    let output = try await run {
      try await client.listReports(limit: Self.pageSize, cursor: cursor)
    }
    return ModerationInboxPage(items: output.reports, cursor: output.cursor)
  }

  func markSeen(sections: [String]) async throws {
    _ = try await run { try await client.updateSeen(sections: sections) }
  }

  func subjectDetail(_ subject: ModerationSubjectRef) async throws -> ToolsOzoneInboxDefs.SubjectViewDetail {
    guard let identifier = subject.identifier, let uri = try? URI(validating: identifier) else {
      throw ModerationInboxError.notFound
    }
    return try await run { try await client.actionedSubject(subject: uri, cursor: nil) }
  }

  func reportDetail(id: Int) async throws -> ToolsOzoneInboxGetReport.Output {
    try await run { try await client.report(id: id) }
  }

  func appeal(
    subject: ModerationSubjectRef, actionID: Int?, reason: String
  ) async throws -> ToolsOzoneInboxDefs.SubjectView {
    guard let appealSubject = subject.appealSubject else {
      throw ModerationInboxError.server(code: "InvalidAppealSubject", message: nil)
    }
    let action = actionID.map {
      ToolsOzoneInboxAppealActionedSubject.InputActionUnion
        .toolsOzoneInboxAppealActionedSubjectActionRef(
          ToolsOzoneInboxAppealActionedSubject.ActionRef(id: $0))
    }
    let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return try await run {
      try await client.appeal(
        action: action, subject: appealSubject, reason: trimmed.isEmpty ? nil : trimmed)
    }
  }

  func preferences() async throws -> ToolsOzoneInboxDefs.NotificationPreferences {
    let output = try await run { try await client.notificationPreferences() }
    return output.preferences
  }

  func setPreferences(reports: Bool?, account: Bool?, labels: Bool?) async throws
    -> ToolsOzoneInboxDefs.NotificationPreferences
  {
    let output = try await run {
      try await client.putNotificationPreferences(reports: reports, account: account, labels: labels)
    }
    return output.preferences
  }
}
