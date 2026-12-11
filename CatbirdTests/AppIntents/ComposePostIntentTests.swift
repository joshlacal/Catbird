//
//  ComposePostIntentTests.swift
//  CatbirdTests
//
//  Verifies the ComposeDraftStasher ↔ IncomingSharedDraftHandler contract:
//  a draft stashed by the intent must decode as a PostComposerDraft from the
//  same app-group slot the import path drains.
//

import Foundation
import Testing

@testable import Catbird

@Suite("ComposeDraftStasher app-group handoff")
struct ComposePostIntentTests {
  private let accountA = "did:plc:compose-intent-account-a"
  private let accountB = "did:plc:compose-intent-account-b"

  private func makeDraft(text: String) -> PostComposerDraft {
    PostComposerDraft(
      postText: text,
      mediaItems: [],
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [],
      isThreadMode: false,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    )
  }

  @Test func stashedDraftRoundTripsThroughSharedSlotWithAccountDID() throws {
    let suiteName = "test.compose.stash.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let draft = makeDraft(text: "Hello from Siri https://example.com")
    try ComposeDraftStasher.stash(draft, accountDID: accountA, defaults: defaults)

    let data = try #require(defaults.data(forKey: ComposeDraftStasher.draftKey))
    let decoded = try JSONDecoder().decode(ComposeDraftStasher.Envelope.self, from: data)
    #expect(decoded.accountDID == accountA)
    #expect(decoded.draft == draft)
    #expect(decoded.draft.postText == "Hello from Siri https://example.com")
  }

  @Test func stashOverwritesPreviousDraft() throws {
    let suiteName = "test.compose.stash.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    try ComposeDraftStasher.stash(makeDraft(text: "first"), accountDID: accountA, defaults: defaults)
    try ComposeDraftStasher.stash(makeDraft(text: "second"), accountDID: accountB, defaults: defaults)

    let data = try #require(defaults.data(forKey: ComposeDraftStasher.draftKey))
    let decoded = try JSONDecoder().decode(ComposeDraftStasher.Envelope.self, from: data)
    #expect(decoded.accountDID == accountB)
    #expect(decoded.draft.postText == "second")
  }

  @Test func stashRejectsEmptyAccountDID() throws {
    let suiteName = "test.compose.stash.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(throws: IntentError.self) {
      try ComposeDraftStasher.stash(makeDraft(text: "should not stash"), accountDID: "  ", defaults: defaults)
    }
    #expect(defaults.data(forKey: ComposeDraftStasher.draftKey) == nil)
  }

  @Test func composePostIntentFailsClosedWhenSignedOut() async throws {
    let suiteName = "test.compose.intent.signedout.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    await IntentAccountResolver.$store.withValue(defaults) {
      var intent = ComposePostIntent()
      intent.text = "Draft while signed out"
      do {
        _ = try await intent.perform()
        Issue.record("ComposePostIntent must throw IntentError.notSignedIn when no account is active.")
      } catch let error as IntentError {
        guard case .notSignedIn = error else {
          Issue.record("Expected IntentError.notSignedIn, got \(error)")
          return
        }
      } catch {
        Issue.record("Unexpected error: \(error)")
      }
    }
    #expect(defaults.data(forKey: ComposeDraftStasher.draftKey) == nil)
  }

  @Test func composePostIntentRecordsActiveAccountDID() async throws {
    let suiteName = "test.compose.intent.signedin.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(accountA, forKey: IntentAccountResolver.activeAccountDIDKey)

    try await IntentAccountResolver.$store.withValue(defaults) {
      var intent = ComposePostIntent()
      intent.text = "Draft from Shortcuts"
      intent.url = URL(string: "https://catbird.blue")
      _ = try await intent.perform()
    }

    let data = try #require(defaults.data(forKey: ComposeDraftStasher.draftKey))
    let envelope = try JSONDecoder().decode(ComposeDraftStasher.Envelope.self, from: data)
    #expect(envelope.accountDID == accountA)
    #expect(envelope.draft.postText == "Draft from Shortcuts https://catbird.blue")
  }
}


