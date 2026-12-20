import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

@Suite("Composer topics")
@MainActor
struct PostComposerTopicTests {
  private func makeEditor() async -> PostComposerViewModel {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: "did:plc:topiccomposer", client: client)
    return PostComposerViewModel(appState: state)
  }

  @Test("Topic entry rejects invisible and oversized values without truncating them")
  func validation() {
    #expect(ComposerTopic.normalized("  Art & Design  ") == "Art & Design")
    #expect(ComposerTopic.normalized("\u{200B} \n") == nil)
    #expect(ComposerTopic.normalized(String(repeating: "🙂", count: 100)) != nil)
    #expect(ComposerTopic.normalized(String(repeating: "🙂", count: 101)) == nil)
    #expect(ComposerTopic.normalized(String(repeating: "👨‍👨‍👦‍👦", count: 100)) == nil)
  }

  @Test("Opening and saving a remote single post preserves the complete topic until removed")
  func remoteSinglePost() async throws {
    let source = Data(#"{"posts":[{"text":"A short post","topic":{"value":"Art","futureField":"extension"}}]}"#.utf8)
    let remote = try JSONDecoder().decode(AppBskyDraftDefs.Draft.self, from: source)
    let draft = DraftSyncTranslator.localDraft(from: remote, includeLocalMedia: false)
    let editor = await makeEditor()
    editor.restoreDraftState(draft, hydrateRemoteReferences: false)
    #expect(editor.selectedTopic?.value == "Art")
    #expect(!editor.canChangeDestination)
    editor.postText = "A longer post"
    let updated = DraftSyncTranslator.remoteDraft(from: editor.saveDraftState(), deviceId: nil, deviceName: nil)
    let topic = try #require(updated.posts.first?.topic)
    #expect(topic.extraFields["futureField"] != nil)
    #expect(updated.posts.first?.text == "A longer post")
    editor.setTopic(nil, entryID: editor.currentThreadEntry.id)
    let withoutTopic = DraftSyncTranslator.remoteDraft(from: editor.saveDraftState(), deviceId: nil, deviceName: nil)
    #expect(withoutTopic.posts.first?.topic == nil)
    #expect(editor.canChangeDestination)
    let patched = try DraftWireEnvelope.applyingChanges(
      original: source, before: DraftWireEnvelope.encode(remote), after: DraftWireEnvelope.encode(withoutTopic)
    )
    let decoded = try JSONDecoder().decode(AppBskyDraftDefs.Draft.self, from: patched)
    #expect(decoded.posts.first?.topic == nil)
  }

  @Test("Each topic follows its thread entry through reordering, outbox coding and draft sync")
  func threadRoundTrip() async throws {
    let remote = AppBskyDraftDefs.Draft(posts: [
      .init(text: "First", topic: .init(value: "Art")),
      .init(text: "Second"),
      .init(text: "Third", topic: .init(value: "Science"))
    ])
    let draft = DraftSyncTranslator.localDraft(from: remote, includeLocalMedia: false)
    let editor = await makeEditor()
    editor.restoreDraftState(draft, hydrateRemoteReferences: false)
    let originalID = editor.currentThreadEntry.id
    editor.moveThreadEntry(from: 2, to: 0)
    #expect(editor.selectedTopic?.value == "Science")
    editor.setTopic("Stale selection", entryID: originalID)
    #expect(editor.selectedTopic?.value == "Science")
    editor.setTopic("Astronomy", entryID: editor.currentThreadEntry.id)
    let queued = ComposerOutboxItem(
      accountDID: editor.appState.userDID, draft: editor.saveDraftState(), recordKeys: ["one", "two", "three"]
    )
    let data = try JSONEncoder().encode(queued)
    let recovered = try JSONDecoder().decode(ComposerOutboxItem.self, from: data)
    #expect(DraftSyncTranslator.isSyncable(recovered.draft))
    let restored = DraftSyncTranslator.remoteDraft(from: recovered.draft, deviceId: nil, deviceName: nil)
    #expect(restored.posts.map(\.text) == ["Third", "First", "Second"])
    #expect(restored.posts.map { $0.topic?.value } == ["Astronomy", "Art", nil])
  }

  @Test("A topic alone saves as a draft without publishing or silently skipping an entry")
  func topicOnly() async {
    let editor = await makeEditor()
    editor.setTopic("Books", entryID: editor.currentThreadEntry.id)
    #expect(editor.hasMeaningfulDraftContent)
    #expect(editor.saveDraftState().hasRecoverableContent)
    #expect(editor.topicIssue == .missingContent(1))
    editor.enterThreadMode()
    editor.addNewThreadEntry()
    editor.postText = "A second post"
    #expect(editor.topicIssue == .missingContent(1))
    #expect(!editor.submitValidationState.canSubmit)
  }

  @Test("Circle drafts cannot select or search public topics")
  func circles() async {
    let editor = await makeEditor()
    editor.selectDestination(.circle(CircleTestFixtures.family))
    #expect(!editor.allowsTopicSelection)
    editor.setTopic("Private text", entryID: editor.currentThreadEntry.id)
    #expect(editor.selectedTopic == nil)
  }
}
