@testable import Catbird
import Foundation
import Petrel
import PetrelOzone
import Testing

@MainActor
struct ModerationInboxModelTests {
  private var sampleSubject: ModerationSubjectRef {
    .record(
      ComAtprotoRepoStrongRef(
        uri: FixtureModerationInboxClient.postURI, cid: FixtureModerationInboxClient.postCID))
  }

  @Test func summaryMarksInboxAvailableAndCountsUnread() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    #expect(model.availability == .unknown)
    await model.refreshSummary()
    #expect(model.availability == .available)
    #expect(model.unreadTotal == 3)
  }

  @Test func methodNotImplementedMeansNotAvailable() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient(behavior: .notAvailable))
    await model.refreshSummary()
    #expect(model.availability == .notAvailable)
    #expect(model.availabilityMessage == ModerationInboxCopy.notAvailableSummary())
    #expect(model.unreadTotal == 0)
  }

  @Test func connectionFailureIsFailedNotUnavailable() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient(behavior: .failing))
    await model.refreshSummary()
    #expect(model.availability == .failed)
  }

  @Test func refreshLoadsStandingAndActivity() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    await model.refresh()
    #expect(model.availability == .available)
    #expect(model.standing?.standing == "warning")
    #expect(model.activity.hasLoaded)
    #expect(model.activity.items.count == 3)
    #expect(model.activity.errorMessage == nil)
  }

  @Test func emptyInboxLoadsWithNoItems() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient(behavior: .empty))
    await model.refresh()
    #expect(model.availability == .available)
    #expect(model.activity.hasLoaded)
    #expect(model.activity.items.isEmpty)
    #expect(model.unreadTotal == 0)
    #expect(model.standing?.needsNotice == false)
  }

  @Test func listFailureKeepsAvailabilityAndShowsMessage() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient(behavior: .failing))
    await model.refreshList(.yourReports)
    #expect(model.reports.errorMessage != nil)
    #expect(model.reports.items.isEmpty)
  }

  @Test func listNotImplementedFlipsToNotAvailable() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient(behavior: .notAvailable))
    await model.refreshList(.actionsOnYou)
    #expect(model.availability == .notAvailable)
  }

  @Test func markSeenRefreshesCountsOnlyWhenAvailable() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    await model.markSeen(.activity)
    #expect(model.unreadTotal == 0)
    await model.refreshSummary()
    await model.markSeen(.activity)
    #expect(model.availability == .available)
  }

  @Test func seenIsSentOnlyForSectionsWithUnreadItems() {
    let counts = ModerationUnreadCounts(total: 2, reports: 2)
    #expect(counts.hasUnread(in: ModerationInboxModel.Section.yourReports.seenSections))
    #expect(!counts.hasUnread(in: ModerationInboxModel.Section.actionsOnYou.seenSections))
    #expect(!ModerationUnreadCounts().hasUnread(in: ModerationInboxModel.Section.activity.seenSections))
    #expect(ModerationUnreadCounts(total: 1).hasUnread(in: ModerationInboxModel.Section.actionsOnYou.seenSections))
  }

  @Test func sectionsMapToServerSections() {
    #expect(ModerationInboxModel.Section.activity.seenSections == ["reports", "subjects", "accountStatus"])
    #expect(ModerationInboxModel.Section.actionsOnYou.seenSections == ["subjects", "accountStatus"])
    #expect(ModerationInboxModel.Section.yourReports.seenSections == ["reports"])
  }

  // MARK: Appeals

  @Test func appealSucceeds() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    await model.refreshSummary()
    let result = await model.appeal(subject: sampleSubject, action: nil, reason: "This was a mistake.")
    #expect(result == .submitted)
  }

  @Test(arguments: ["AlreadyAppealed", "NotAppealable", "AppealWindowExpired", "InvalidAppealSubject"])
  func appealErrorsMapToPlainCopy(code: String) async {
    var fixture = FixtureModerationInboxClient()
    fixture.appealErrorCode = code
    let model = ModerationInboxModel(client: fixture)
    let result = await model.appeal(subject: sampleSubject, action: nil, reason: "Please review.")
    #expect(result == .failed(message: ModerationInboxCopy.appealErrorMessage(errorName: code)))
  }

  @Test func unknownAppealErrorUsesFallback() async {
    var fixture = FixtureModerationInboxClient()
    fixture.appealErrorCode = "SomethingElse"
    let model = ModerationInboxModel(client: fixture)
    let result = await model.appeal(subject: sampleSubject, action: nil, reason: "Please review.")
    #expect(result == .failed(message: ModerationInboxCopy.appealErrorMessage(errorName: nil)))
  }

  @Test func appealWithoutAUsableSubjectFails() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    let result = await model.appeal(subject: .unknown, action: nil, reason: "Please review.")
    #expect(result == .failed(message: ModerationInboxCopy.appealErrorMessage(errorName: "InvalidAppealSubject")))
  }

  @Test func overlongAppealIsRefusedBeforeSending() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    let reason = String(repeating: "a", count: ModerationInboxService.reasonCharacterLimit + 1)
    let result = await model.appeal(subject: sampleSubject, action: nil, reason: reason)
    guard case .failed = result else {
      Issue.record("Expected an over-long appeal to fail")
      return
    }
  }

  // MARK: Preferences

  @Test func preferencesRoundTrip() async throws {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient())
    let loaded = try await model.loadPreferences()
    #expect(loaded.reports && loaded.account && !loaded.labels)
    let saved = try await model.savePreferences(reports: false, account: true, labels: true)
    #expect(!saved.reports && saved.account && saved.labels)
  }

  @Test func preferenceSaveFailureThrows() async {
    let model = ModerationInboxModel(client: FixtureModerationInboxClient(behavior: .failing))
    await #expect(throws: (any Error).self) {
      _ = try await model.savePreferences(reports: false, account: true, labels: false)
    }
  }

  // MARK: AppState scoping and lifecycle

  @Test func appStateLazilySharesOneModelPerAccountAndIsolatesAccounts() async {
    let clientA = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let clientB = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let stateA = AppState(userDID: "did:plc:inboxaccounta000000000", client: clientA)
    let stateB = AppState(userDID: "did:plc:inboxaccountb000000000", client: clientB)
    defer {
      stateA.cleanup()
      stateB.cleanup()
    }

    let firstA = stateA.moderationInboxModel
    let secondA = stateA.moderationInboxModel
    let modelB = stateB.moderationInboxModel

    #expect(firstA != nil)
    #expect(firstA === secondA)
    #expect(modelB != nil)
    #expect(firstA !== modelB)
  }

  @Test func markSeenUpdatesUnreadCountsOnSharedAppStateModel() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:inboxshared00000000000", client: client)
    defer { appState.cleanup() }

    let mockClient = StatefulModerationInboxClient()
    appState.moderationInboxModel = ModerationInboxModel(client: mockClient)

    guard let badgeModel = appState.moderationInboxModel,
      let inboxModel = appState.moderationInboxModel
    else {
      Issue.record("Expected shared ModerationInboxModel on AppState")
      return
    }
    #expect(badgeModel === inboxModel)

    await badgeModel.refreshSummary()
    #expect(badgeModel.availability == .available)
    #expect(badgeModel.unreadTotal == 3)
    #expect(inboxModel.unreadTotal == 3)

    await inboxModel.markSeen(.yourReports)
    #expect(badgeModel.unreadTotal == 2)
    #expect(inboxModel.unreadTotal == 2)

    await inboxModel.markSeen(.activity)
    #expect(badgeModel.unreadTotal == 0)
    #expect(inboxModel.unreadTotal == 0)
  }

  @Test func updateClientResetsModerationInboxModelAndBumpsGeneration() async {
    let initialClient = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let replacementClient = await ATProtoClient(baseURL: URL(string: "https://replacement.example")!)
    let appState = AppState(userDID: "did:plc:inboxreset000000000000", client: initialClient)
    defer { appState.cleanup() }

    let initialModel = appState.moderationInboxModel
    let initialGeneration = appState.moderationInboxModelGeneration
    let initialKey = ModerationInboxLoadKey(appState: appState, model: initialModel)

    appState.updateClient(replacementClient)

    #expect(appState.moderationInboxModelGeneration != initialGeneration)
    let refreshedModel = appState.moderationInboxModel
    let refreshedKey = ModerationInboxLoadKey(appState: appState, model: refreshedModel)

    #expect(initialModel != nil)
    #expect(refreshedModel != nil)
    #expect(initialModel !== refreshedModel)
    #expect(refreshedKey != initialKey)
  }

  @Test func cleanupResetsModerationInboxModelAndBumpsGeneration() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:inboxcleanup0000000000", client: client)

    let initialModel = appState.moderationInboxModel
    let initialGeneration = appState.moderationInboxModelGeneration

    appState.cleanup()

    #expect(appState.moderationInboxModelGeneration != initialGeneration)
    let recreatedModel = appState.moderationInboxModel
    #expect(initialModel != nil)
    #expect(recreatedModel != nil)
    #expect(initialModel !== recreatedModel)
    appState.cleanup()
  }
}

private actor StatefulModerationInboxClient: ModerationInboxClient {
  private let fallback = FixtureModerationInboxClient()
  private var reportsUnread = 1
  private var subjectsUnread = 1
  private var accountStatusUnread = 1

  func accountStatus() async throws -> ToolsOzoneInboxGetAccountStatus.Output {
    try await fallback.accountStatus()
  }

  func unreadCount(section: String?) async throws -> ToolsOzoneInboxGetUnreadCount.Output {
    let total = reportsUnread + subjectsUnread + accountStatusUnread
    return ToolsOzoneInboxGetUnreadCount.Output(
      unreadCounts: .init(
        total: total,
        reports: reportsUnread,
        subjects: subjectsUnread,
        accountStatus: accountStatusUnread))
  }

  func listNotifications(section: String?, unreadOnly: Bool, limit: Int, cursor: String?)
    async throws -> ToolsOzoneInboxListNotifications.Output
  {
    try await fallback.listNotifications(
      section: section, unreadOnly: unreadOnly, limit: limit, cursor: cursor)
  }

  func updateSeen(sections: [String]) async throws -> ToolsOzoneInboxUpdateSeen.Output {
    if sections.contains("reports") { reportsUnread = 0 }
    if sections.contains("subjects") { subjectsUnread = 0 }
    if sections.contains("accountStatus") { accountStatusUnread = 0 }
    return try await fallback.updateSeen(sections: sections)
  }

  func notificationPreferences() async throws -> ToolsOzoneInboxGetNotificationPreferences.Output {
    try await fallback.notificationPreferences()
  }

  func putNotificationPreferences(reports: Bool?, account: Bool?, labels: Bool?) async throws
    -> ToolsOzoneInboxPutNotificationPreferences.Output
  {
    try await fallback.putNotificationPreferences(
      reports: reports, account: account, labels: labels)
  }

  func actionedSubject(subject: URI, cursor: String?) async throws
    -> ToolsOzoneInboxDefs.SubjectViewDetail
  {
    try await fallback.actionedSubject(subject: subject, cursor: cursor)
  }

  func listActionedSubjects(limit: Int, cursor: String?) async throws
    -> ToolsOzoneInboxListActionedSubjects.Output
  {
    try await fallback.listActionedSubjects(limit: limit, cursor: cursor)
  }

  func listReports(limit: Int, cursor: String?) async throws -> ToolsOzoneInboxListReports.Output {
    try await fallback.listReports(limit: limit, cursor: cursor)
  }

  func report(id: Int) async throws -> ToolsOzoneInboxGetReport.Output {
    try await fallback.report(id: id)
  }

  func appeal(
    action: ToolsOzoneInboxAppealActionedSubject.InputActionUnion?,
    subject: ToolsOzoneInboxAppealActionedSubject.InputSubjectUnion,
    reason: String?
  ) async throws -> ToolsOzoneInboxDefs.SubjectView {
    try await fallback.appeal(action: action, subject: subject, reason: reason)
  }
}

struct ModerationInboxErrorClassificationTests {
  @Test(arguments: [
    ("AuthRequired", 401), ("MissingJwt", 401), ("Forbidden", 403), ("InvalidToken", 400), ("ScopeMissing", 400)
  ])
  func refusalsAreNotConnectionProblems(code: String, status: Int) {
    let failure = ModerationInboxError.classify(ATProtoXRPCError(error: code, message: nil, statusCode: status))
    #expect(failure == .refused(code: code))
    #expect(failure.loadFailureMessage != ModerationInboxError.unreachable("x").loadFailureMessage)
  }

  @Test func serverFailureIsNotAConnectionProblem() {
    let failure = ModerationInboxError.classify(
      ATProtoXRPCError(error: "UpstreamFailure", message: nil, statusCode: 502))
    #expect(failure == .server(code: "UpstreamFailure", message: nil))
    #expect(failure.loadFailureMessage != ModerationInboxError.unreachable("x").loadFailureMessage)
  }

  @Test func missingMethodStillMeansNotAvailable() {
    #expect(
      ModerationInboxError.classify(ATProtoXRPCError(error: "MethodNotImplemented", message: nil, statusCode: 501))
        == .notAvailable)
  }
}

struct ModerationInboxCopyTests {
  @Test func unknownStandingFallsBackToNeutralTitle() {
    #expect(ModerationInboxCopy.standingTitle("surprise") == ModerationInboxCopy.standingTitle("another"))
    #expect(!ModerationInboxCopy.standingTitle("surprise").isEmpty)
  }

  @Test func knownStandingsHaveDistinctTitles() {
    let titles = Set(["good", "warning", "atRisk"].map(ModerationInboxCopy.standingTitle))
    #expect(titles.count == 3)
  }

  @Test func unknownActionTypeStillHasATitle() {
    #expect(!ModerationInboxCopy.actionTitle(type: "somethingNew").isEmpty)
    #expect(!ModerationInboxCopy.actionTitle(type: nil).isEmpty)
  }

  @Test func unknownNotificationReasonHasText() {
    let text = ModerationInboxCopy.notificationText(reason: "brandNewReason")
    #expect(!text.title.isEmpty)
  }

  @Test func unknownReportReasonAndStatusHaveText() {
    #expect(!ModerationInboxCopy.reportReason("com.example#weird").isEmpty)
    #expect(!ModerationInboxCopy.reportStatus("weird").isEmpty)
  }

  @Test func appealErrorFallbackIsTheSameForNilAndUnknown() {
    #expect(
      ModerationInboxCopy.appealErrorMessage(errorName: nil)
        == ModerationInboxCopy.appealErrorMessage(errorName: "Nope"))
  }

  @Test func errorClassificationMapsNotImplementedAndNotFound() {
    let notImplemented = ATProtoXRPCError(error: "MethodNotImplemented", message: nil, statusCode: 501)
    #expect(ModerationInboxError.classify(notImplemented) == .notAvailable)
    let missing = ATProtoXRPCError(error: "Whatever", message: nil, statusCode: 404)
    #expect(ModerationInboxError.classify(missing) == .notAvailable)
    let named = ATProtoXRPCError(error: "NotFound", message: nil, statusCode: 400)
    #expect(ModerationInboxError.classify(named) == .notFound)
    let other = ATProtoXRPCError(error: "AlreadyAppealed", message: nil, statusCode: 400)
    #expect(ModerationInboxError.classify(other).serverCode == "AlreadyAppealed")
  }

  @Test func accountSubjectCannotBeMistakenForARecord() {
    let ref = ModerationSubjectRef.account(did: FixtureModerationInboxClient.accountDID)
    #expect(ref.identifier == FixtureModerationInboxClient.accountDID.description)
    #expect(ModerationSubjectRef.unknown.identifier == nil)
    #expect(ModerationSubjectRef.unknown.appealSubject == nil)
  }
}
