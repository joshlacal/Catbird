import Foundation
import Petrel
import Testing
@testable import Catbird

#if os(iOS)
import UIKit
#endif

@Suite("Chat mention suggestions")
struct ChatMentionSuggestionsTests {
  // MARK: - Trigger Detection

  @Test("Triggers at start, after whitespace, and after opening punctuation")
  func triggersAtValidBoundaries() {
    let validCases: [(String, String)] = [
      ("@", ""),
      ("@al", "al"),
      ("hello @al", "al"),
      ("line1\n@bob", "bob"),
      ("tab\t@carol", "carol"),
      ("(@alice", "alice"),
      ("[@alice", "alice"),
      ("{@alice", "alice"),
      ("\"@alice", "alice"),
      ("'@alice", "alice"),
      ("\u{201C}@alice", "alice")
    ]

    for (text, expectedQuery) in validCases {
      let query = ChatMentionDetector.activeMention(in: text, cursorIndex: text.endIndex)
      #expect(query?.query == expectedQuery, "Expected query '\(expectedQuery)' for input '\(text)'")
    }
  }

  @Test("Rejects mid-word and email addresses")
  func rejectsMidWordAndEmails() {
    let invalidCases = [
      "a@b.com",
      "user@example.org",
      "foo_@bar",
      "user1@al",
      "@@alice",
      "hello.@alice",
      "hello @alice world",
      "@ ",
      "plain text without at"
    ]

    for text in invalidCases {
      let query = ChatMentionDetector.activeMention(in: text, cursorIndex: text.endIndex)
      #expect(query == nil, "Expected nil for input '\(text)'")
    }
  }

  @Test("Detects mid-sentence query at cursor and rejects non-empty selection")
  func midSentenceAndNonEmptySelection() throws {
    let text = "Hey @al, check this out"
    let cursorOffset = ("Hey @al" as NSString).length

    let query = try #require(
      ChatMentionDetector.activeMention(in: text, selectedUTF16Range: NSRange(location: cursorOffset, length: 0))
    )
    #expect(query.query == "al")
    #expect(query.utf16Range == NSRange(location: 4, length: 3))

    let nonEmptySelection = ChatMentionDetector.activeMention(
      in: text,
      selectedUTF16Range: NSRange(location: cursorOffset - 1, length: 2)
    )
    #expect(nonEmptySelection == nil)
  }

  @Test("Handles multi-scalar emoji UTF-16 offsets accurately")
  func emojiUTF16OffsetSafety() throws {
    let text = "👋🎉 @al!"
    let prefixUTF16 = ("👋🎉 @al" as NSString).length
    let query = try #require(
      ChatMentionDetector.activeMention(in: text, selectedUTF16Range: NSRange(location: prefixUTF16, length: 0))
    )
    #expect(query.query == "al")

    let result = ChatMentionDetector.applySelection(
      handle: "alice.bsky.social",
      to: text,
      query: query
    )
    #expect(result.text == "👋🎉 @alice.bsky.social !")
    let expectedOffset = ("👋🎉 @alice.bsky.social " as NSString).length
    #expect(result.cursorUTF16Offset == expectedOffset)
    #expect(result.text[result.cursorIndex] == "!")
  }

  // MARK: - Replacement & Cursor Placement

  @Test("Selection replaces active @query with @handle + space, preserves trailing text, and normalizes leading @")
  func selectionReplacementAndTrailingText() throws {
    let text = "Hi @al how are you?"
    let cursorOffset = ("Hi @al" as NSString).length
    let query = try #require(
      ChatMentionDetector.activeMention(in: text, selectedUTF16Range: NSRange(location: cursorOffset, length: 0))
    )

    let result = ChatMentionDetector.applySelection(
      handle: "@alice.example.com",
      to: text,
      query: query
    )
    #expect(result.text == "Hi @alice.example.com  how are you?")
    let expectedOffset = ("Hi @alice.example.com " as NSString).length
    #expect(result.cursorUTF16Offset == expectedOffset)
    #expect(String(result.text[result.cursorIndex...]) == " how are you?")
  }

  // MARK: - Local Filtering & Ranking

  @Test("Local filtering excludes self and invalid handles and ranks prefix before substring")
  func localFilteringAndRanking() {
    let selfDID = "did:plc:self"
    let candidates: [ChatMentionCandidate] = [
      ChatMentionCandidate(did: "did:plc:self#device1", handle: "al.self.bsky.social", displayName: "Self", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:rawdid", handle: "did:plc:rawdid", displayName: "Raw", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:empty", handle: "   ", displayName: "Empty", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:invalid", handle: "handle.invalid", displayName: "Invalid", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:subname", handle: "zoe.bsky.social", displayName: "Valerie", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:subhandle", handle: "real.alice.bsky.social", displayName: "Real", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:prefname", handle: "zebra.bsky.social", displayName: "Alex Rivera", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:prefhandle", handle: "alice.bsky.social", displayName: "Alice", isLocalMember: true)
    ]

    // Bare `@`: all valid non-self members sorted alphabetically by handle
    let bare = ChatMentionDetector.filterAndRankLocal(candidates, query: "", excludingDID: selfDID)
    #expect(bare.map(\.handle) == [
      "alice.bsky.social",
      "real.alice.bsky.social",
      "zebra.bsky.social",
      "zoe.bsky.social"
    ])

    // Query `al`: handle prefix > displayName prefix > handle substring > displayName substring
    let filtered = ChatMentionDetector.filterAndRankLocal(candidates, query: "al", excludingDID: selfDID)
    #expect(filtered.map(\.handle) == [
      "alice.bsky.social",
      "zebra.bsky.social",
      "real.alice.bsky.social",
      "zoe.bsky.social"
    ])
  }

  // MARK: - Encrypted MLS Strict Local-Only Mode

  @Test("Encrypted MLS mode stays 100% local on bare @ and typed queries with zero network hooks")
  @MainActor
  func encryptedLocalOnlySuggester() {
    let members = [
      ChatMentionCandidate(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice", isLocalMember: true),
      ChatMentionCandidate(did: "did:plc:bob", handle: "bob.custom.dev", displayName: "Bob", isLocalMember: true)
    ]
    let source = ChatMentionSource.encryptedLocalOnly(
      currentUserDID: "did:plc:self",
      members: { members }
    )
    #expect(!source.allowsRemoteSearch)

    let suggester = ChatMentionSuggester(source: source, debounceDuration: .zero)
    suggester.update(text: "@", selectedUTF16Range: NSRange(location: 1, length: 0))
    #expect(suggester.isPresented)
    #expect(!suggester.isLoadingRemote)
    #expect(!suggester.showsInChatBadge)
    #expect(suggester.suggestions.map(\.handle) == ["alice.bsky.social", "bob.custom.dev"])

    suggester.update(text: "@bo", selectedUTF16Range: NSRange(location: 3, length: 0))
    #expect(suggester.suggestions.map(\.handle) == ["bob.custom.dev"])
    #expect(!suggester.isLoadingRemote)
  }

  @Test("MLSConversationDataSource localMentionCandidates reads only active roster and cached profiles")
  @MainActor
  func mlsDataSourceLocalCandidates() {
    let dataSource = MLSConversationDataSource(
      conversationId: "convo-encrypted-1",
      currentUserDID: "did:plc:me",
      appState: nil
    )
    dataSource.updateMembers(["did:plc:me#dev1", "did:plc:alice#dev2", "did:plc:bob", "did:plc:unresolved"])
    dataSource.preloadProfiles([
      "did:plc:me": MLSProfileEnricher.ProfileData(
        did: "did:plc:me", handle: "me.bsky.social", displayName: "Me", avatarURL: nil
      ),
      "did:plc:alice": MLSProfileEnricher.ProfileData(
        did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice", avatarURL: nil
      ),
      "did:plc:bob": MLSProfileEnricher.ProfileData(
        did: "did:plc:bob", handle: "bob.custom.io", displayName: "Bob", avatarURL: nil
      ),
      "did:plc:unresolved": MLSProfileEnricher.ProfileData(
        did: "did:plc:unresolved", handle: "did:plc:unresolved", displayName: nil, avatarURL: nil
      )
    ])

    let candidates = dataSource.localMentionCandidates()
    #expect(Set(candidates.map(\.handle)) == Set(["alice.bsky.social", "bob.custom.io"]))
    let allLocal = candidates.allSatisfy { $0.isLocalMember }
    #expect(allLocal)
  }

  // MARK: - Bluesky DM Local + Debounced Remote + Dedup + Stale Cancellation

  @Test("Bluesky DM shows local on bare @ with zero network calls, then merges deduplicated remote results")
  @MainActor
  func blueskyLocalAndRemoteMergeAndDedup() async {
    let localMembers = [
      ChatMentionCandidate(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice Local", isLocalMember: true)
    ]
    var remoteCallQueries: [String] = []
    var selectedCandidates: [ChatMentionCandidate] = []

    let source = ChatMentionSource.bluesky(
      currentUserDID: "did:plc:self",
      localMembers: { localMembers },
      remoteSearch: { query in
        remoteCallQueries.append(query)
        return [
          // Duplicate of local member (must be deduplicated, keeping local first)
          ChatMentionCandidate(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice Remote", isLocalMember: false),
          // Self (must be excluded)
          ChatMentionCandidate(did: "did:plc:self", handle: "self.bsky.social", displayName: "Me", isLocalMember: false),
          // New remote custom-domain match
          ChatMentionCandidate(did: "did:plc:alison", handle: "alison.custom.dev", displayName: "Alison", isLocalMember: false)
        ]
      },
      onDidSelectCandidate: { candidate in
        selectedCandidates.append(candidate)
      }
    )

    let suggester = ChatMentionSuggester(source: source, debounceDuration: .milliseconds(25))

    // Bare `@` shows local immediately with zero remote calls
    suggester.update(text: "@", selectedUTF16Range: NSRange(location: 1, length: 0))
    #expect(suggester.suggestions.map(\.handle) == ["alice.bsky.social"])
    #expect(!suggester.showsInChatBadge)
    try? await Task.sleep(for: .milliseconds(40))
    #expect(remoteCallQueries.isEmpty)

    // Typing `@al` shows local immediately, then merges remote after debounce
    suggester.update(text: "@al", selectedUTF16Range: NSRange(location: 3, length: 0))
    #expect(suggester.suggestions.map(\.handle) == ["alice.bsky.social"])
    #expect(suggester.isLoadingRemote)

    try? await Task.sleep(for: .milliseconds(60))
    #expect(remoteCallQueries == ["al"])
    #expect(!suggester.isLoadingRemote)
    #expect(suggester.suggestions.map(\.handle) == ["alice.bsky.social", "alison.custom.dev"])
    #expect(suggester.suggestions.map(\.isLocalMember) == [true, false])
    #expect(suggester.showsInChatBadge)

    // Keyboard navigation and selection callback
    suggester.moveSelectionDown()
    #expect(suggester.selectedIndex == 1)
    let result = suggester.acceptSelected(in: "@al")
    #expect(result?.text == "@alison.custom.dev ")
    #expect(selectedCandidates.map(\.did) == ["did:plc:alison"])
    #expect(!suggester.isPresented)
  }

  @Test("Bluesky DM cancels stale remote searches when typing rapidly or switching to encrypted mode")
  @MainActor
  func blueskyStaleCancellationAndModeSwitch() async {
    var searchedQueries: [String] = []
    let blueskySource = ChatMentionSource.bluesky(
      currentUserDID: "did:plc:self",
      localMembers: { [] },
      remoteSearch: { query in
        searchedQueries.append(query)
        return [
          ChatMentionCandidate(did: "did:plc:\(query)", handle: "\(query).bsky.social", isLocalMember: false)
        ]
      }
    )

    let suggester = ChatMentionSuggester(source: blueskySource, debounceDuration: .milliseconds(35))
    suggester.update(text: "@a", selectedUTF16Range: NSRange(location: 2, length: 0))
    suggester.update(text: "@al", selectedUTF16Range: NSRange(location: 3, length: 0))
    suggester.update(text: "@ali", selectedUTF16Range: NSRange(location: 4, length: 0))

    try? await Task.sleep(for: .milliseconds(70))
    #expect(searchedQueries == ["ali"])
    #expect(suggester.suggestions.map(\.handle) == ["ali.bsky.social"])

    // Switching from Bluesky to Encrypted cancels any new pending remote task immediately
    suggester.update(text: "@bo", selectedUTF16Range: NSRange(location: 3, length: 0))
    suggester.updateSource(.encryptedLocalOnly(currentUserDID: "did:plc:self", members: { [] }))
    try? await Task.sleep(for: .milliseconds(70))
    #expect(searchedQueries == ["ali"])
    #expect(!suggester.isLoadingRemote)
  }

  @Test("Escape dismisses active query and keeps it dismissed until query changes")
  @MainActor
  func escapeDismissesUntilQueryChanges() {
    let members = [
      ChatMentionCandidate(did: "did:plc:alice", handle: "alice.bsky.social", isLocalMember: true)
    ]
    let suggester = ChatMentionSuggester(
      source: .encryptedLocalOnly(currentUserDID: "did:plc:self", members: { members }),
      debounceDuration: .zero
    )

    suggester.update(text: "@al", selectedUTF16Range: NSRange(location: 3, length: 0))
    #expect(suggester.isPresented)

    suggester.dismiss(rememberCurrentQuery: true)
    #expect(!suggester.isPresented)

    // Re-evaluating identical query keeps it dismissed
    suggester.update(text: "@al", selectedUTF16Range: NSRange(location: 3, length: 0))
    #expect(!suggester.isPresented)

    // Typing another character re-opens suggestions
    suggester.update(text: "@ali", selectedUTF16Range: NSRange(location: 4, length: 0))
    #expect(suggester.isPresented)
  }

  // MARK: - Facet Resolution (Custom Domains + UTF-8 Byte Indices)

  @Test("ChatManager caches selected handle -> DID and resolves custom-domain mention facets without overlapping links")
  @MainActor
  func facetResolutionUsesCachedCustomDomainDID() async throws {
    let manager = ChatManager(client: nil)
    manager.cacheMentionResolution(handle: "alice.com", didString: "did:plc:alicecom1234567890")

    let text = "👋 Hey @Alice.Com welcome!"
    let facets = await manager.buildChatFacets(for: text)

    // Must emit strictly 1 Mention facet and 0 overlapping NSDataDetector Link facets.
    #expect(facets.count == 1)

    let mentionFacets = facets.compactMap { facet -> (Int, Int, String)? in
      for feature in facet.features {
        if case .appBskyRichtextFacetMention(let mention) = feature {
          return (facet.index.byteStart, facet.index.byteEnd, mention.did.didString())
        }
      }
      return nil
    }
    let linkFacets = facets.filter { facet in
      facet.features.contains { feature in
        if case .appBskyRichtextFacetLink = feature { return true }
        return false
      }
    }

    #expect(linkFacets.isEmpty)
    #expect(mentionFacets.count == 1)
    let resolved = try #require(mentionFacets.first)
    let expectedStart = "👋 Hey ".utf8.count
    let expectedEnd = expectedStart + "@Alice.Com".utf8.count
    #expect(resolved.0 == expectedStart)
    #expect(resolved.1 == expectedEnd)
    #expect(resolved.2 == "did:plc:alicecom1234567890")

    // A separate real URL alongside the custom-domain mention still produces both non-overlapping facets.
    let mixedText = "👋 Hey @alice.com see https://catbird.blue"
    let mixedFacets = await manager.buildChatFacets(for: mixedText)
    #expect(mixedFacets.count == 2)
  }

  // MARK: - iOS Composer Integration

  #if os(iOS)
  @Test("iOS ChatComposerView inserts mention at cursor, preserves trailing text, and does not send on accept")
  @MainActor
  func iosComposerMentionSelectionAndCursor() {
    final class SpyDelegate: ChatComposerDelegate {
      var sentMessages: [String] = []
      var changedTexts: [String] = []
      func composerDidFocus(_ composer: ChatComposerView) {}
      func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {}
      func composerDidChangeText(_ composer: ChatComposerView, text: String) { changedTexts.append(text) }
      func composerDidTapSend(_ composer: ChatComposerView, text: String) { sentMessages.append(text) }
      func composerDidTapAttach(_ composer: ChatComposerView) {}
      func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {}
      func composerDidTapPhoto(_ composer: ChatComposerView) {}
      func composerDidTapGif(_ composer: ChatComposerView) {}
      func composerDidTapSharePost(_ composer: ChatComposerView) {}
      func composerDidPasteImage(_ composer: ChatComposerView, data: Data) {}
      func composerDidRemoveAttachment(_ composer: ChatComposerView) {}
      func composerDidTapCancelReply(_ composer: ChatComposerView) {}
      func composerDidTapCancelEdit(_ composer: ChatComposerView) {}
      func composerDidStartVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidLockVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidStopVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidCancelVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidTapSendVoice(_ composer: ChatComposerView) {}
      func composerDidTapDiscardVoice(_ composer: ChatComposerView) {}
    }

    let composer = ChatComposerView(fontManager: FontManager())
    let spy = SpyDelegate()
    composer.delegate = spy
    composer.configureMentionSource(
      .encryptedLocalOnly(
        currentUserDID: "did:plc:self",
        members: {
          [
            ChatMentionCandidate(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice", isLocalMember: true)
          ]
        }
      )
    )

    composer.textView.text = "Hello @al world"
    composer.textView.selectedRange = NSRange(location: 9, length: 0)
    composer.textDidChange(fromUser: true)

    #expect(composer.activeMentionSuggester?.isPresented == true)
    let accepted = composer.acceptSelectedMention()
    #expect(accepted)
    #expect(composer.text == "Hello @alice.bsky.social  world")
    #expect(composer.textView.selectedRange == NSRange(location: ("Hello @alice.bsky.social " as NSString).length, length: 0))
    #expect(composer.activeMentionSuggester?.isPresented == false)
    #expect(spy.sentMessages.isEmpty)
  }
  #endif
}
