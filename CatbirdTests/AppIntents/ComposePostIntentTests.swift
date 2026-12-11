//
//  ComposePostIntentTests.swift
//  CatbirdTests
//
//  Verifies the ComposeDraftStasher ↔ IncomingSharedDraftHandler contract:
//  a draft stashed by the intent must decode as an account-scoped
//  StashedComposeDraft from the same app-group slot the import path drains,
//  and ComposePostIntent must fail closed when no account is signed in.
//

import Foundation
import Testing

@testable import Catbird

@Suite("ComposeDraftStasher app-group handoff")
struct ComposePostIntentTests {
  private let accountA = "did:plc:compose-intent-a"
  private let accountB = "did:plc:compose-intent-b"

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

  @Test func stashedDraftRoundTripsThroughSharedSlot() throws {
    let suiteName = "test.compose.stash.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let draft = makeDraft(text: "Hello from Siri https://example.com")
    try ComposeDraftStasher.stash(draft, accountDID: accountA, defaults: defaults)

    // Decode the account-scoped envelope written to "incoming_shared_draft".
    let data = try #require(defaults.data(forKey: ComposeDraftStasher.draftKey))
    let decoded = try JSONDecoder().decode(StashedComposeDraft.self, from: data)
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
    let decoded = try JSONDecoder().decode(StashedComposeDraft.self, from: data)
    #expect(decoded.accountDID == accountB)
    #expect(decoded.draft.postText == "second")
  }

  @available(iOS 18.0, *)
  @Test func performRejectsWhenSignedOutAndWritesNothing() async throws {
    let suiteName = "test.compose.signedout.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    await IntentAccountResolver.$store.withValue(defaults) {
      do {
        let intent = ComposePostIntent()
        intent.text = "Should not be stashed"
        _ = try await intent.perform()
        Issue.record("Expected ComposePostIntent.perform() to throw IntentError.notSignedIn when signed out.")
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

  @available(iOS 18.0, *)
  @Test func performStashesAccountScopedDraftWhenSignedIn() async throws {
    let suiteName = "test.compose.signedin.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(accountA, forKey: IntentAccountResolver.activeAccountDIDKey)

    try await IntentAccountResolver.$store.withValue(defaults) {
      let intent = ComposePostIntent()
      intent.text = "Draft from shortcut"
      intent.url = URL(string: "https://bsky.app")
      _ = try await intent.perform()
    }

    let data = try #require(defaults.data(forKey: ComposeDraftStasher.draftKey))
    let decoded = try JSONDecoder().decode(StashedComposeDraft.self, from: data)
    #expect(decoded.accountDID == accountA)
    #expect(decoded.draft.postText == "Draft from shortcut https://bsky.app")
  }
}


