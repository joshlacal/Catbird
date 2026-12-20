import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Poll drafts")
@MainActor
struct CatbirdPollTests {
  private func appState() async -> AppState {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    return AppState(userDID: "did:plc:pollcomposer", client: client)
  }

  @Test("Options require visible text and count extended graphemes")
  func optionValidation() {
    var poll = CatbirdPollDraft()
    #expect(!poll.isValid)
    #expect(!poll.hasContent)
    #expect(!poll.canAddOption)
    poll.options[0].text = String(repeating: "👋🏿", count: 25)
    poll.options[1].text = "\n\u{200B}\u{200D}\u{FEFF}\u{3164}\u{2060} "
    #expect(!poll.isValid)
    poll.options[1].text = poll.options[0].text
    #expect(poll.isValid)
    poll.options[1].text.append("!")
    #expect(!poll.isValid)
  }

  @Test("Two to six choices keep stable identities when reordered or removed")
  func optionCountAndIdentity() {
    var poll = CatbirdPollDraft()
    let firstID = poll.options[0].id
    poll.removeOption(id: firstID)
    #expect(poll.options.count == 2)
    poll.options[0].text = "1"
    poll.options[1].text = "2"
    for number in 3...6 {
      poll.addOption()
      poll.options[poll.options.count - 1].text = String(number)
    }
    #expect(!poll.canAddOption)
    poll.addOption()
    #expect(poll.options.count == 6)
    #expect(poll.isValid)
    poll.options.swapAt(0, 2)
    poll.removeOption(id: firstID)
    #expect(poll.options.map(\.text) == ["3", "2", "4", "5", "6"])
  }

  @Test("The default duration remains relative and a custom deadline must be in the future")
  func deadline() {
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    var poll = CatbirdPollDraft(options: [.init(text: "Yes"), .init(text: "No")])
    #expect(!poll.isReady(question: "\u{200B}", now: now))
    #expect(poll.isReady(question: "Ready?", now: now))
    poll.endsAt = now
    #expect(!poll.isReady(question: "Ready?", now: now))
    #expect(poll.isReady(question: "Ready?", now: now.addingTimeInterval(-1)))
  }

  @Test("Poll draft creation is disabled in composer until rollout")
  func pollCreationDisabledUntilRollout() async {
    #expect(!CatbirdPollDraft.isFeatureEnabled)
    let state = await appState()
    let model = PostComposerViewModel(appState: state)
    #expect(!model.canAttachPoll)
  }

  @Test("Unfinished polls survive local save, clear and restore without being synced as plain text")
  func roundTrip() async throws {
    let state = await appState()
    let model = PostComposerViewModel(appState: state)
    #expect(!model.canAttachPoll)
    model.isPollFeatureEnabled = true
    #expect(model.canAttachPoll)
    var poll = CatbirdPollDraft()
    poll.options[0].text = "First"
    poll.endsAt = Date(timeIntervalSince1970: 1_900_000_000)
    model.poll = poll
    #expect(model.hasMeaningfulDraftContent)
    #expect(!model.canAddMoreMedia)
    let draft = model.saveDraftState()
    #expect(draft.hasRecoverableContent)
    #expect(!DraftSyncTranslator.isSyncable(draft))
    let saved = try DraftPost.create(from: draft, accountDID: state.userDID)
    let row = DraftPostViewModel(draftPost: saved)
    #expect(row.hasPoll)
    #expect(row.isLocalOnly)
    #expect(!row.canSyncToBluesky)
    model.clearAll()
    #expect(model.poll == nil)
    model.restoreDraftState(try row.decodeDraft(), hydrateRemoteReferences: false)
    #expect(model.poll == poll)
    #expect(model.isEditingPollPost)
    model.resetPost()
    #expect(model.poll == nil)
  }

  @Test("Existing drafts without a poll remain syncable and replies cannot attach polls")
  func legacyDraft() async throws {
    let json = """
      {"postText":"Hello","mediaItems":[],"selectedLanguages":[],"selectedLabels":[],
      "outlineTags":[],"threadEntries":[],"isThreadMode":false,"currentThreadIndex":0}
      """
    let draft = try JSONDecoder().decode(PostComposerDraft.self, from: Data(json.utf8))
    #expect(draft.poll == nil)
    #expect(DraftSyncTranslator.isSyncable(draft))
    let state = await appState()
    let model = PostComposerViewModel(appState: state)
    let reply = PostComposerDraft(
      postText: "Hello", mediaItems: [], videoItem: nil, selectedGif: nil, selectedLanguages: [],
      selectedLabels: [], outlineTags: [], threadEntries: [], isThreadMode: false, currentThreadIndex: 0,
      parentPostURI: "at://did:plc:author/app.bsky.feed.post/example", quotedPostURI: nil
    )
    model.restoreDraftState(reply, hydrateRemoteReferences: false)
    #expect(!model.canAttachPoll)
  }

  @Test("Poll choices stay with their question and later posts can still attach media")
  func rootQuestionStaysInPlace() async {
    let state = await appState()
    let model = PostComposerViewModel(appState: state)
    let mediaLoad = model.mediaLoadContext()
    model.postText = "Ready?"
    model.poll = CatbirdPollDraft(options: [.init(text: "Yes"), .init(text: "No")])
    #expect(!model.ownsMediaLoad(mediaLoad))
    model.enterThreadMode()
    model.addNewThreadEntry()
    #expect(!model.isEditingPollPost)
    #expect(!model.canAttachPoll)
    #expect(model.canAddMoreMedia)
    model.postText = "More information"
    model.moveThreadEntry(from: 1, to: 0)
    model.removeThreadEntry(at: 0)
    let draft = model.saveDraftState()
    #expect(draft.poll == model.poll)
    #expect(draft.threadEntries.map(\.text) == ["Ready?", "More information"])
    #expect(!DraftSyncTranslator.isSyncable(draft))
  }

  @Test("Poll drafts cannot publish through the composer, thread or outbox paths")
  func noLossyPublication() async throws {
    let state = await appState()
    let model = PostComposerViewModel(appState: state)
    model.postText = "Ready?"
    model.poll = CatbirdPollDraft(options: [.init(text: "Yes"), .init(text: "No")])
    #expect(!model.submitValidationState.canSubmit)
    #expect(model.submitValidationState.reason == .pollDraftOnly)
    do {
      _ = try await model.createPost()
      Issue.record("Published a poll as plain text")
    } catch CatbirdPollDraft.PublicationError.draftOnly {}
    do {
      _ = try await model.createThread()
      Issue.record("Published a poll as a plain thread")
    } catch CatbirdPollDraft.PublicationError.draftOnly {}
    do {
      try await PostComposerViewModel.publishOutboxDraft(
        model.saveDraftState(), accountDID: state.userDID, recordKeys: [], appState: state
      )
      Issue.record("Retried a poll as plain text")
    } catch CatbirdPollDraft.PublicationError.draftOnly {}
  }
}
