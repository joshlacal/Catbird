import Foundation
import Observation
import Petrel
import PetrelOzone

/// Anything that can sit in a paged inbox list and be de-duplicated by a stable key.
protocol ModerationInboxKeyed: Sendable {
  var inboxKey: String { get }
}

extension ToolsOzoneInboxDefs.Notification: ModerationInboxKeyed {
  var inboxKey: String { "n-\(id)" }
}

extension ToolsOzoneInboxListReports.ReportView: ModerationInboxKeyed {
  var inboxKey: String { "r-\(id)" }
}

extension ToolsOzoneInboxDefs.SubjectView: ModerationInboxKeyed {
  var inboxKey: String {
    ModerationSubjectRef(subject).identifier ?? "s-\(createdAt.date.timeIntervalSince1970)"
  }
}

/// A paged list with its own loading and error state.
struct ModerationInboxList<Item: ModerationInboxKeyed>: Sendable {
  var items: [Item] = []
  var cursor: String?
  var hasLoaded = false
  var isRefreshing = false
  var isLoadingMore = false
  var errorMessage: String?

  var canLoadMore: Bool { cursor != nil && !isLoadingMore && !isRefreshing }

  mutating func append(_ more: [Item]) {
    let known = Set(items.map(\.inboxKey))
    items.append(contentsOf: more.filter { !known.contains($0.inboxKey) })
  }
}

/// State for the Moderation Inbox screens.
@MainActor
@Observable
final class ModerationInboxModel {
  enum Availability: Equatable, Sendable {
    case unknown, available, notAvailable, failed
  }

  enum Section: String, CaseIterable, Identifiable, Sendable {
    case activity, actionsOnYou, yourReports
    var id: String { rawValue }

    var title: String {
      switch self {
      case .activity: return String(localized: "Activity", comment: "Moderation inbox tab")
      case .actionsOnYou: return String(localized: "Actions on You", comment: "Moderation inbox tab")
      case .yourReports: return String(localized: "Your Reports", comment: "Moderation inbox tab")
      }
    }

    /// The server-side sections that count as seen when this tab is opened.
    /// Activity lists everything, so opening it clears every unread count.
    var seenSections: [String] {
      switch self {
      case .activity: return ["reports", "subjects", "accountStatus"]
      case .actionsOnYou: return ["subjects", "accountStatus"]
      case .yourReports: return ["reports"]
      }
    }
  }

  enum AppealResult: Equatable, Sendable {
    case submitted
    case failed(message: String)
  }

  private(set) var availability: Availability = .unknown
  private(set) var availabilityMessage: String?
  private(set) var standing: ModerationStanding?
  private(set) var unreadCounts = ModerationUnreadCounts()
  private(set) var activity = ModerationInboxList<ToolsOzoneInboxDefs.Notification>()
  private(set) var actions = ModerationInboxList<ToolsOzoneInboxDefs.SubjectView>()
  private(set) var reports = ModerationInboxList<ToolsOzoneInboxListReports.ReportView>()
  var selectedSection: Section = .activity
  private(set) var isSubmittingAppeal = false

  @ObservationIgnored private let service: ModerationInboxService

  init(service: ModerationInboxService) {
    self.service = service
  }

  convenience init(client: any ModerationInboxClient) {
    self.init(service: ModerationInboxService(client: client))
  }

  /// A model for the signed-in account, or nil when there is no client yet.
  static func live(client: ATProtoClient?) -> ModerationInboxModel? {
    #if DEBUG
    if let fixture = launchFixtureClient() { return ModerationInboxModel(client: fixture) }
    #endif
    return ModerationInboxService.live(client: client).map { ModerationInboxModel(service: $0) }
  }

  #if DEBUG
  /// Debug builds can show each inbox state offline with
  /// `--moderation-inbox-fixture=normal|empty|notAvailable|failing`.
  private static func launchFixtureClient() -> FixtureModerationInboxClient? {
    let prefix = "--moderation-inbox-fixture="
    guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) else { return nil }
    let behavior: FixtureModerationInboxClient.Behavior
    switch argument.dropFirst(prefix.count) {
    case "empty": behavior = .empty
    case "notAvailable": behavior = .notAvailable
    case "failing": behavior = .failing
    default: behavior = .normal
    }
    var client = FixtureModerationInboxClient()
    client.behavior = behavior
    return client
  }
  #endif

  var unreadTotal: Int { unreadCounts.total }

  // MARK: Summary (entry row and badge)

  /// Loads only what the Settings row needs: whether the inbox exists and the unread count.
  func refreshSummary() async {
    do {
      unreadCounts = try await service.unreadCounts()
      availability = .available
      availabilityMessage = nil
    } catch {
      guard !Task.isCancelled else { return }
      applyAvailabilityFailure(error)
    }
  }

  // MARK: Full refresh

  /// Reloads standing, unread counts and the list on screen.
  func refresh() async {
    await refreshSummary()
    guard availability == .available else { return }
    await loadStanding()
    await refreshList(selectedSection)
  }

  private func loadStanding() async {
    // Standing is a banner; a failure here should not hide the lists.
    standing = try? await service.standing()
  }

  func refreshList(_ section: Section) async {
    await load(section, reset: true)
  }

  func loadMore(_ section: Section) async {
    await load(section, reset: false)
  }

  /// Loads a tab the first time it is shown.
  func loadIfNeeded(_ section: Section) async {
    guard availability != .notAvailable else { return }
    switch section {
    case .activity: if !activity.hasLoaded { await load(section, reset: true) }
    case .actionsOnYou: if !actions.hasLoaded { await load(section, reset: true) }
    case .yourReports: if !reports.hasLoaded { await load(section, reset: true) }
    }
  }

  private func load(_ section: Section, reset: Bool) async {
    switch section {
    case .activity:
      await loadPage(\.activity, reset: reset) { [service] cursor in
        let page = try await service.activity(cursor: cursor)
        return (page.items, page.cursor)
      }
    case .actionsOnYou:
      await loadPage(\.actions, reset: reset) { [service] cursor in
        let page = try await service.actionsOnYou(cursor: cursor)
        return (page.items, page.cursor)
      }
    case .yourReports:
      await loadPage(\.reports, reset: reset) { [service] cursor in
        let page = try await service.yourReports(cursor: cursor)
        return (page.items, page.cursor)
      }
    }
  }

  private func loadPage<Item: ModerationInboxKeyed>(
    _ keyPath: ReferenceWritableKeyPath<ModerationInboxModel, ModerationInboxList<Item>>,
    reset: Bool,
    fetch: @Sendable (String?) async throws -> ([Item], String?)
  ) async {
    if reset {
      guard !self[keyPath: keyPath].isRefreshing else { return }
    } else {
      guard self[keyPath: keyPath].canLoadMore else { return }
    }
    let cursor = reset ? nil : self[keyPath: keyPath].cursor
    if reset { self[keyPath: keyPath].isRefreshing = true } else { self[keyPath: keyPath].isLoadingMore = true }
    defer {
      self[keyPath: keyPath].isRefreshing = false
      self[keyPath: keyPath].isLoadingMore = false
    }
    do {
      let (items, next) = try await fetch(cursor)
      if reset { self[keyPath: keyPath].items = [] }
      self[keyPath: keyPath].append(items)
      self[keyPath: keyPath].cursor = next
      self[keyPath: keyPath].hasLoaded = true
      self[keyPath: keyPath].errorMessage = nil
    } catch {
      guard !Task.isCancelled else { return }
      let failure = ModerationInboxError.classify(error)
      if failure == .notAvailable {
        availability = .notAvailable
        availabilityMessage = failure.loadFailureMessage
        return
      }
      self[keyPath: keyPath].errorMessage = failure.loadFailureMessage
      if reset { self[keyPath: keyPath].hasLoaded = true }
    }
  }

  private func applyAvailabilityFailure(_ error: Error) {
    let failure = ModerationInboxError.classify(error)
    availabilityMessage = failure.loadFailureMessage
    availability = failure == .notAvailable ? .notAvailable : .failed
  }

  // MARK: Seen

  /// Tells the service the person has looked at a tab, then refreshes the counts.
  func markSeen(_ section: Section) async {
    guard availability == .available, unreadCounts.hasUnread(in: section.seenSections) else { return }
    do {
      try await service.markSeen(sections: section.seenSections)
      if let counts = try? await service.unreadCounts() { unreadCounts = counts }
    } catch {
      // Leave the counts as they were; the next refresh will correct them.
    }
  }

  // MARK: Appeals

  /// Sends an appeal. The sheet trims the reason and enforces the limit; this refuses an over-long one too.
  func appeal(
    subject: ModerationSubjectRef, action: ToolsOzoneInboxDefs.ActionView?, reason: String
  ) async -> AppealResult {
    guard !isSubmittingAppeal else {
      return .failed(
        message: String(
          localized: "Your appeal is already being sent.", comment: "Moderation inbox appeal error"))
    }
    guard reason.count <= ModerationInboxService.reasonCharacterLimit else {
      return .failed(
        message: String(
          localized: "Your message is too long. Shorten it and try again.",
          comment: "Moderation inbox appeal error"))
    }
    isSubmittingAppeal = true
    defer { isSubmittingAppeal = false }
    do {
      let updated = try await service.appeal(subject: subject, actionID: action?.id, reason: reason)
      if let index = actions.items.firstIndex(where: { $0.inboxKey == updated.inboxKey }) {
        actions.items[index] = updated
      }
      await markSeen(.actionsOnYou)
      return .submitted
    } catch {
      let failure = ModerationInboxError.classify(error)
      return .failed(message: ModerationInboxCopy.appealErrorMessage(errorName: failure.serverCode))
    }
  }

  // MARK: Notification preferences

  func loadPreferences() async throws -> ToolsOzoneInboxDefs.NotificationPreferences {
    try await service.preferences()
  }

  /// Saves the three switches. Throws when the service refuses, so the caller can put the switch back.
  func savePreferences(reports: Bool, account: Bool, labels: Bool) async throws
    -> ToolsOzoneInboxDefs.NotificationPreferences {
    try await service.setPreferences(reports: reports, account: account, labels: labels)
  }

  // MARK: Detail loads

  func detail(for subject: ModerationSubjectRef) async throws -> ToolsOzoneInboxDefs.SubjectViewDetail {
    try await service.subjectDetail(subject)
  }

  func reportDetail(id: Int) async throws -> ToolsOzoneInboxGetReport.Output {
    try await service.reportDetail(id: id)
  }
}
