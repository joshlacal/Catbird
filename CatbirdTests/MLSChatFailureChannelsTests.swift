import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@MainActor
@Suite("MLSChatLoadFailureChannels")
struct MLSChatLoadFailureChannelsTests {
  private enum StubLoadError: Error {
    case transientFailure
  }

  private final class LoadSequence {
    var results: [Result<[MLSMessageRow], Error>]

    init(_ results: [Result<[MLSMessageRow], Error>]) {
      self.results = results
    }

    func next() throws -> [MLSMessageRow] {
      guard !results.isEmpty else { return [] }
      return try results.removeFirst().get()
    }
  }

  private func makeRow(id: String, seq: Int64, text: String) -> MLSMessageRow {
    MLSMessageRow(
      messageId: id,
      conversationId: "convo-1",
      groupId: Data("group-1".utf8),
      epoch: 1,
      seq: seq,
      senderDid: "did:plc:remote",
      senderDeviceId: "dev-1",
      plaintextJson: text,
      createdAtMs: 1_700_000_000_000 + seq * 1_000,
      isOwn: false
    )
  }

  private func makeDataSource(sequence: LoadSequence) -> MLSConversationDataSource {
    let performer = MLSMessageActionPerformer(
      edit: { _, _, _ in },
      unsend: { _, _ in },
      listMessages: { _, _, _ in try sequence.next() }
    )
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-1",
      currentUserDID: "did:plc:tester",
      appState: nil,
      actionPerformer: performer
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    return dataSource
  }

  @Test func failedInitialLoadPublishesSanitizedStateAndRetryClearsError() async {
    let rawEngineError = MlsError.InvalidState(message: "rust_sqlite_corrupt_page_42")
    let sequence = LoadSequence([
      .failure(rawEngineError),
      .success([makeRow(id: "msg-1", seq: 1, text: "Hello after retry")])
    ])
    let dataSource = makeDataSource(sequence: sequence)
    let controller = MLSConversationDetailController(conversationId: "convo-1")

    #expect(dataSource.transcriptLoadState == .idle)

    await dataSource.loadMessages()

    guard case .failed(let message) = dataSource.transcriptLoadState else {
      Issue.record("Expected .failed load state after initial SDK failure")
      return
    }
    #expect(!message.contains("rust_sqlite_corrupt_page_42"))
    #expect(message == ChatFailureMessage.genericText(for: .loadMessages))
    #expect(dataSource.error != nil)
    #expect(
      controller.transcriptOverlayState(for: dataSource, syncIncomplete: false)
        == .failed(message: message)
    )
    #expect(!controller.shouldShowEmptyCompanion(for: dataSource, syncIncomplete: false))

    await dataSource.loadMessages()

    #expect(dataSource.transcriptLoadState == .loaded)
    #expect(dataSource.error == nil)
    #expect(dataSource.messages.map(\.id) == ["msg-1"])
    #expect(controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) == .none)
  }

  @Test func emptyTranscriptShowsSayHelloOnlyAfterSuccessfulLoad() async {
    let sequence = LoadSequence([
      .failure(StubLoadError.transientFailure),
      .success([])
    ])
    let dataSource = makeDataSource(sequence: sequence)
    let controller = MLSConversationDetailController(conversationId: "convo-1")

    #expect(controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) == .none)

    await dataSource.loadMessages()
    guard case .failed = controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) else {
      Issue.record("Failed load must show retryable failure overlay instead of Say Hello")
      return
    }

    await dataSource.loadMessages()
    #expect(dataSource.transcriptLoadState == .loaded)
    #expect(dataSource.error == nil)
    #expect(controller.shouldShowEmptyCompanion(for: dataSource, syncIncomplete: false))
    #expect(controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) == .empty)
  }

  @Test func cancelledInitialLoadTransitionsToInterruptedAndRecoversOnRetry() async {
    let sequence = LoadSequence([
      .failure(CancellationError()),
      .success([])
    ])
    let dataSource = makeDataSource(sequence: sequence)
    let controller = MLSConversationDetailController(conversationId: "convo-1")

    await dataSource.loadMessages()

    #expect(dataSource.transcriptLoadState == .interrupted)
    #expect(dataSource.error == nil)
    #expect(controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) == .interrupted)

    await dataSource.loadMessages()

    #expect(dataSource.transcriptLoadState == .loaded)
    #expect(controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) == .empty)
  }

  @Test func closedHandleDuringInitialLoadTransitionsToInterruptedWithoutClobberingStaleOrLoaded() async {
    let sequence = LoadSequence([.success([])])
    let dataSource = makeDataSource(sequence: sequence)
    let controller = MLSConversationDetailController(conversationId: "convo-1")
    let activeObservation = dataSource.currentObservationIDForTesting()

    dataSource.setTranscriptLoadStateForTesting(.loading)

    // Stale observation ID must not clobber the active loading state.
    dataSource.finishEarlyLoadExit(
      observationID: UUID(),
      isCancelled: false,
      isHandleClosed: true
    )
    #expect(dataSource.transcriptLoadState == .loading)

    // Active observation closing its handle during initial load must exit .loading -> .interrupted.
    dataSource.finishEarlyLoadExit(
      observationID: activeObservation,
      isCancelled: false,
      isHandleClosed: true
    )
    #expect(dataSource.transcriptLoadState == .interrupted)
    #expect(controller.transcriptOverlayState(for: dataSource, syncIncomplete: false) == .interrupted)

    // Recovery load succeeds and a later handle close does not regress .loaded back to .interrupted.
    await dataSource.loadMessages()
    #expect(dataSource.transcriptLoadState == .loaded)
    dataSource.finishEarlyLoadExit(
      observationID: dataSource.currentObservationIDForTesting(),
      isCancelled: false,
      isHandleClosed: true
    )
    #expect(dataSource.transcriptLoadState == .loaded)
  }
}

@MainActor
@Suite("MLSChatActionFailureChannels")
struct MLSChatActionFailureChannelsTests {
  private func makeOwnMessage(id: String = "msg-1", text: String = "Original") -> MLSMessageAdapter {
    MLSMessageAdapter(
      id: id,
      text: text,
      senderDID: "did:plc:tester",
      currentUserDID: "did:plc:tester",
      sentAt: Date()
    )
  }

  @Test func failedReactionRollsBackAndPublishesDismissibleActionStatus() async throws {
    let rawError = MlsError.InvalidState(message: "internal_mls_epoch_mismatch_secret")
    let performer = MLSMessageActionPerformer(
      edit: { _, _, _ in },
      unsend: { _, _ in },
      react: { _, _, _, _ in throw rawError }
    )
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-1",
      currentUserDID: "did:plc:tester",
      appState: nil,
      actionPerformer: performer
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    dataSource.ingestConfirmedMessageForTesting(makeOwnMessage())

    dataSource.addReaction(messageID: "msg-1", emoji: "🔥")
    for _ in 0..<40 where dataSource.actionStatus == nil {
      try await Task.sleep(for: .milliseconds(10))
    }

    let status = try #require(dataSource.actionStatus)
    #expect(status.tone == .failure)
    #expect(status.message == ChatFailureMessage.genericText(for: .reactToMessage))
    #expect(!status.message.contains("internal_mls_epoch_mismatch_secret"))
    #expect(dataSource.error != nil)
    #expect(dataSource.message(for: "msg-1")?.mlsReactions.isEmpty == true)

    dataSource.dismissActionStatus()
    #expect(dataSource.actionStatus == nil)
  }

  @Test func rejectedUnsendPublishesFailureWithoutDispatchingOrErasing() async throws {
    var dispatches = 0
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-1",
      currentUserDID: "did:plc:tester",
      appState: nil,
      actionPerformer: MLSMessageActionPerformer(edit: { _, _, _ in }, unsend: { _, _ in dispatches += 1 })
    )
    dataSource.ingestConfirmedMessageForTesting(makeOwnMessage())
    for (resolved, pending, target) in [(false, false, "msg-1"), (true, true, "msg-1"), (true, false, "missing")] {
      dataSource.setActionConsentForTesting(resolved: resolved, pending: pending)
      let succeeded = await dataSource.unsendMessage(messageID: target)
      #expect(!succeeded)
      let status = try #require(dataSource.actionStatus)
      #expect(status.tone == .failure)
      #expect(status.message == ChatFailureMessage.genericText(for: .unsendMessage))
      dataSource.dismissActionStatus()
    }
    #expect(dispatches == 0)
    #expect(dataSource.message(for: "msg-1") != nil)
  }

  @Test func unsendAndDeleteForMePublishSanitizedActionStatus() async throws {
    let rawError = MlsError.InvalidState(message: "rust_unsend_internal_panic")
    var shouldFailUnsend = true
    let performer = MLSMessageActionPerformer(
      edit: { _, _, _ in },
      unsend: { _, _ in
        if shouldFailUnsend { throw rawError }
      },
      deleteForMe: { _, _ in throw rawError }
    )
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-1",
      currentUserDID: "did:plc:tester",
      appState: nil,
      actionPerformer: performer
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    dataSource.ingestConfirmedMessageForTesting(makeOwnMessage(id: "msg-1"))

    await dataSource.deleteMessageForMe(messageID: "msg-1")
    let deleteStatus = try #require(dataSource.actionStatus)
    #expect(deleteStatus.tone == .failure)
    #expect(deleteStatus.message == ChatFailureMessage.genericText(for: .deleteMessageForMe))
    #expect(!deleteStatus.message.contains("rust_unsend_internal_panic"))
    #expect(dataSource.message(for: "msg-1") != nil)

    await dataSource.deleteMessage(messageID: "msg-1")
    let failedUnsendStatus = try #require(dataSource.actionStatus)
    #expect(failedUnsendStatus.tone == .failure)
    #expect(failedUnsendStatus.message == ChatFailureMessage.genericText(for: .unsendMessage))
    #expect(failedUnsendStatus.id != deleteStatus.id)

    shouldFailUnsend = false
    await dataSource.deleteMessage(messageID: "msg-1")
    let succeededUnsendStatus = try #require(dataSource.actionStatus)
    #expect(succeededUnsendStatus.tone == .success)
    #expect(dataSource.message(for: "msg-1") == nil)
  }

  @Test func outgoingSendFailureUsesInlineBubbleWithoutTopActionStatusBanner() async {
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-1",
      currentUserDID: "did:plc:tester",
      appState: nil,
      // The consent seam is only for data sources with injected actions.
      actionPerformer: MLSMessageActionPerformer(
        edit: { _, _, _ in }, unsend: { _, _ in }, listMessages: { _, _, _ in [] })
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)

    await dataSource.sendMessage(text: "Will fail without coordinator")

    #expect(dataSource.actionStatus == nil)
    #expect(dataSource.pendingSends.count == 1)
    if case .failed = dataSource.pendingSends.first?.state {
      // Expected inline failed bubble state.
    } else {
      Issue.record("Expected failed pending send bubble")
    }
  }

  @Test func editSessionPreservesDraftAndClearsFailureOnEditRetryOrCancel() async throws {
    let rawError = MlsError.InvalidState(message: "raw_rust_edit_err")
    var shouldFailEdit = true
    let performer = MLSMessageActionPerformer(
      edit: { _, _, _ in
        if shouldFailEdit { throw rawError }
      },
      unsend: { _, _ in }
    )
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-1",
      currentUserDID: "did:plc:tester",
      appState: nil,
      actionPerformer: performer
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    let message = makeOwnMessage(id: "msg-edit", text: "Before")
    dataSource.ingestConfirmedMessageForTesting(message)

    var session = MLSMessageEditSession()
    session.begin(message)
    let submission = session.prepareSubmission(draftText: "After")
    let target = try #require(submission)
    let firstSucceeded = await dataSource.editMessage(messageID: target.id, newText: "After")
    let failureMessage = dataSource.error.map { ChatFailureMessage.text(for: $0, context: .editMessage) }
    session.finish(succeeded: firstSucceeded, failureMessage: failureMessage)

    #expect(!firstSucceeded)
    #expect(session.message?.id == "msg-edit")
    #expect(session.draftText == "After")
    #expect(session.failureMessage == ChatFailureMessage.genericText(for: .editMessage))
    #expect(session.failureMessage?.contains("raw_rust_edit_err") == false)
    #expect(dataSource.actionStatus?.tone == .failure)

    session.updateDraft("After tweaked")
    #expect(session.draftText == "After tweaked")
    #expect(session.failureMessage == nil)

    session.finish(succeeded: false, failureMessage: "Try again")
    #expect(session.failureMessage == "Try again")

    shouldFailEdit = false
    let retrySubmission = session.prepareSubmission(draftText: "After tweaked")
    let retryTarget = try #require(retrySubmission)
    #expect(session.failureMessage == nil)
    let secondSucceeded = await dataSource.editMessage(messageID: retryTarget.id, newText: "After tweaked")
    session.finish(succeeded: secondSucceeded)

    #expect(secondSucceeded)
    #expect(session.message == nil)
    #expect(session.draftText == nil)
    #expect(session.failureMessage == nil)
    #expect(dataSource.actionStatus == nil)

    session.begin(message)
    session.finish(succeeded: false, failureMessage: "Failed")
    session.cancel()
    #expect(session.message == nil)
    #expect(session.draftText == nil)
    #expect(session.failureMessage == nil)
  }
}
