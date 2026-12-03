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
