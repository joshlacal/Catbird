import Foundation
import Petrel
import PetrelOzone

/// Canned inbox data for previews, tests and offline UI checks. Never talks to a server.
struct FixtureModerationInboxClient: ModerationInboxClient {
  enum Behavior: Sendable, Equatable {
    case normal
    /// Every call fails as if the service did not offer the inbox.
    case notAvailable
    /// Every call fails as if the connection dropped.
    case failing
    /// No standing issues, no data.
    case empty
  }

  var behavior: Behavior = .normal
  var standing: String = "warning"
  var unreadTotal: Int = 3
  /// Server error code the appeal call should fail with, if any.
  var appealErrorCode: String?

  static let accountDID: DID = (try? DID(didString: "did:plc:fixtureaccount0000000000"))!
  static let postURI: ATProtocolURI = (try? ATProtocolURI(
    uriString: "at://did:plc:fixtureaccount0000000000/app.bsky.feed.post/3kfixture0001"))!
  static let postCID: CIDString = (try? CIDString(
    cidString: "bafyreigdyrzt5sfp7udm7hu76uh7y26nf3efuylqabf3oclgtqy55fbzdi"))!

  private static var now: ATProtocolDate { ATProtocolDate(date: Date()) }
  private static func ago(_ days: Double) -> ATProtocolDate {
    ATProtocolDate(date: Date().addingTimeInterval(-days * 86_400))
  }

  private func gate() throws {
    switch behavior {
    case .notAvailable:
      throw ATProtoXRPCError(error: "MethodNotImplemented", message: nil, statusCode: 501)
    case .failing:
      throw ATProtoXRPCError(error: "InternalServerError", message: nil, statusCode: 500)
    case .normal, .empty:
      break
    }
  }

  private var isEmpty: Bool { behavior == .empty }

  func accountStatus() async throws -> ToolsOzoneInboxGetAccountStatus.Output {
    try gate()
    return ToolsOzoneInboxGetAccountStatus.Output(
      src: Self.accountDID, standing: isEmpty ? "good" : standing,
      hasActiveStrikes: !isEmpty, updatedAt: Self.ago(2))
  }

  func unreadCount(section: String?) async throws -> ToolsOzoneInboxGetUnreadCount.Output {
    try gate()
    let total = isEmpty ? 0 : unreadTotal
    return ToolsOzoneInboxGetUnreadCount.Output(
      unreadCounts: .init(total: total, reports: isEmpty ? 0 : 1, subjects: isEmpty ? 0 : 1, accountStatus: isEmpty ? 0 : 1))
  }

  func listNotifications(section: String?, unreadOnly: Bool, limit: Int, cursor: String?)
    async throws -> ToolsOzoneInboxListNotifications.Output
  {
    try gate()
    guard !isEmpty else { return .init(cursor: nil, notifications: []) }
    let notifications: [ToolsOzoneInboxDefs.Notification] = [
      .init(
        id: 3, reason: "actionTaken",
        target: .toolsOzoneInboxDefsSubjectRef(
          .init(subject: .comAtprotoRepoStrongRef(.init(uri: Self.postURI, cid: Self.postCID)), actionType: "takedown", actionId: 11)),
        isRead: false, createdAt: Self.ago(1)),
      .init(
        id: 2, reason: "reportResolved",
        target: .toolsOzoneInboxDefsReportRef(.init(reportId: 7, status: "resolved")),
        isRead: false, createdAt: Self.ago(3)),
      .init(
        id: 1, reason: "standingChanged",
        target: .toolsOzoneInboxDefsStandingRef(.init(standing: "warning", previousStanding: "good")),
        isRead: true, createdAt: Self.ago(9)),
    ]
    return .init(cursor: nil, notifications: notifications)
  }

  func updateSeen(sections: [String]) async throws -> ToolsOzoneInboxUpdateSeen.Output {
    try gate()
    return .init(seenAt: Self.now)
  }

  func notificationPreferences() async throws -> ToolsOzoneInboxGetNotificationPreferences.Output {
    try gate()
    return .init(preferences: .init(reports: true, account: true, labels: false))
  }

  func putNotificationPreferences(reports: Bool?, account: Bool?, labels: Bool?) async throws
    -> ToolsOzoneInboxPutNotificationPreferences.Output
  {
    try gate()
    return .init(preferences: .init(reports: reports ?? true, account: account ?? true, labels: labels ?? false))
  }

  private static var sampleSubject: ToolsOzoneInboxDefs.SubjectView {
    .init(
      src: accountDID,
      subject: .comAtprotoRepoStrongRef(.init(uri: postURI, cid: postCID)),
      enforcement: .init(state: "takendown", scope: "app"),
      appeal: .init(state: "none", appealableUntil: Date().addingTimeInterval(20 * 86_400).asATDate),
      availableActions: ["appeal"],
      latestAction: .init(id: 11, type: "takedown", scope: "app", createdAt: ago(1)),
      actionCount: 1, createdAt: ago(1), updatedAt: ago(1), isRead: false)
  }

  func actionedSubject(subject: URI, cursor: String?) async throws -> ToolsOzoneInboxDefs.SubjectViewDetail {
    try gate()
    let view = Self.sampleSubject
    return .init(
      src: view.src, isRead: view.isRead,
      subject: .comAtprotoRepoStrongRef(.init(uri: Self.postURI, cid: Self.postCID)),
      enforcement: view.enforcement, appeal: view.appeal, availableActions: view.availableActions,
      actions: [view.latestAction].compactMap { $0 },
      createdAt: view.createdAt, updatedAt: view.updatedAt)
  }

  func listActionedSubjects(limit: Int, cursor: String?) async throws
    -> ToolsOzoneInboxListActionedSubjects.Output
  {
    try gate()
    return .init(cursor: nil, subjects: isEmpty ? [] : [Self.sampleSubject])
  }

  func listReports(limit: Int, cursor: String?) async throws -> ToolsOzoneInboxListReports.Output {
    try gate()
    guard !isEmpty else { return .init(cursor: nil, reports: []) }
    return .init(
      cursor: nil,
      reports: [
        .init(
          src: Self.accountDID, id: 7, isRead: false,
          reasonType: "com.atproto.moderation.defs#reasonSpam", reason: "Repeated spam replies",
          subject: .comAtprotoRepoStrongRef(.init(uri: Self.postURI, cid: Self.postCID)),
          status: "resolved", createdAt: Self.ago(5), updatedAt: Self.ago(3))
      ])
  }

  func report(id: Int) async throws -> ToolsOzoneInboxGetReport.Output {
    try gate()
    return .init(
      report: .init(
        src: Self.accountDID, id: id, reasonType: "com.atproto.moderation.defs#reasonSpam",
        reason: "Repeated spam replies",
        subject: .comAtprotoRepoStrongRef(.init(uri: Self.postURI, cid: Self.postCID)),
        status: "resolved", createdAt: Self.ago(5), updatedAt: Self.ago(3)),
      resolution: .init(outcome: "actionTaken", resolvedAt: Self.ago(3)))
  }

  func appeal(
    action: ToolsOzoneInboxAppealActionedSubject.InputActionUnion?,
    subject: ToolsOzoneInboxAppealActionedSubject.InputSubjectUnion, reason: String?
  ) async throws -> ToolsOzoneInboxDefs.SubjectView {
    try gate()
    if let appealErrorCode {
      throw ATProtoXRPCError(error: appealErrorCode, message: nil, statusCode: 400)
    }
    var view = Self.sampleSubject
    view = .init(
      src: view.src, subject: view.subject, enforcement: view.enforcement,
      appeal: .init(state: "pending", appealedAt: Self.now), availableActions: [],
      latestAction: view.latestAction, actionCount: view.actionCount,
      createdAt: view.createdAt, updatedAt: Self.now, isRead: true)
    return view
  }
}

private extension Date {
  var asATDate: ATProtocolDate { ATProtocolDate(date: self) }
}
