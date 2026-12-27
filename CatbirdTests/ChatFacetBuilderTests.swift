import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Chat facet builder")
@MainActor
struct ChatFacetBuilderTests {
  private static let convoID = "convo-facets-1"

  @Test("Plain text takes the fast path with zero remote mention lookups")
  func plainTextFastPathSkipsLookups() async {
    let recorder = MentionLookupRecorder()
    let manager = await makeManager { _, handle in
      await recorder.record(handle)
      return nil
    }

    let plainFacets = await manager.buildChatFacets(
      for: "Hello there. Just checking in on the weekend plan.",
      convoId: Self.convoID
    )
    #expect(plainFacets.isEmpty)
    #expect(await recorder.recordedHandles().isEmpty)
  }

  @Test("Conversation members and related profiles resolve locally without network calls")
  func localMemberAndRelatedProfileResolutionSkipsNetwork() async throws {
    let recorder = MentionLookupRecorder()
    let aliceDID = try DID(didString: "did:plc:alice12345678901234567")
    let carolDID = try DID(didString: "did:plc:carol12345678901234567")
    let carolProfile = try makeProfile(did: carolDID.didString(), handle: "carol.test", displayName: "Carol")

    let manager = await makeManager(
      messagePageLoader: { _, _ in
        (200, ChatBskyConvoGetMessages.Output(cursor: nil, messages: [], relatedProfiles: [carolProfile]))
      },
      mentionHandleResolver: { _, handle in
        await recorder.record(handle)
        return nil
      }
    )

    manager.conversations = [
      try makeConversation(
        id: Self.convoID,
        members: [
          try makeProfile(did: "did:plc:viewer1234567890123456", handle: "viewer.test", displayName: "Viewer"),
          try makeProfile(did: aliceDID.didString(), handle: "alice.test", displayName: "Alice")
        ]
      )
    ]
    await manager.loadMessages(convoId: Self.convoID, refresh: true)

    let text = "Hey @Alice.Test and @CAROL.TEST!"
    let facets = await manager.buildChatFacets(for: text, convoId: Self.convoID)

    #expect(await recorder.recordedHandles().isEmpty)

    let mentions = extractMentions(from: facets)
    #expect(mentions.count == 2)
    #expect(mentions[0].did == aliceDID.didString())
    #expect(mentions[0].byteStart == "Hey ".utf8.count)
    #expect(mentions[0].byteEnd == "Hey @Alice.Test".utf8.count)
    #expect(mentions[1].did == carolDID.didString())
    #expect(mentions[1].byteStart == "Hey @Alice.Test and ".utf8.count)
    #expect(mentions[1].byteEnd == "Hey @Alice.Test and @CAROL.TEST".utf8.count)
  }

  @Test("Duplicate mentions deduplicate remote lookups while emitting facets for every match")
  func duplicateHandlesDeduplicateRemoteLookups() async throws {
    let recorder = MentionLookupRecorder()
    let bobDID = try DID(didString: "did:plc:bob1234567890123456789")
    let manager = await makeManager { _, handle in
      await recorder.record(handle)
      if handle.lowercased() == "bob.bsky.social" {
        return bobDID
      }
      return nil
    }

    let text = "👋 @Bob.Bsky.Social cc @bob.bsky.social"
    let facets = await manager.buildChatFacets(for: text, convoId: Self.convoID)

    let recorded = await recorder.recordedHandles()
    #expect(recorded.count == 1)
    #expect(recorded.first?.lowercased() == "bob.bsky.social")

    let mentions = extractMentions(from: facets)
    #expect(mentions.count == 2)
    #expect(mentions[0].did == bobDID.didString())
    #expect(mentions[0].byteStart == "👋 ".utf8.count)
    #expect(mentions[0].byteEnd == "👋 @Bob.Bsky.Social".utf8.count)
    #expect(mentions[1].did == bobDID.didString())
    #expect(mentions[1].byteStart == "👋 @Bob.Bsky.Social cc ".utf8.count)
    #expect(mentions[1].byteEnd == text.utf8.count)
  }

  @Test("Distinct unresolved handles are resolved concurrently")
  func distinctUnresolvedHandlesResolveInParallel() async throws {
    let gate = ParallelLookupGate(expectedConcurrentCount: 2)
    let aliceDID = try DID(didString: "did:plc:aliceparallel123456789")
    let bobDID = try DID(didString: "did:plc:bobparallel12345678901")

    let manager = await makeManager { _, handle in
      await gate.enterAndWaitForPeers()
      switch handle.lowercased() {
      case "alice.example":
        return aliceDID
      case "bob.example":
        return bobDID
      default:
        return nil
      }
    }

    let text = "Looping in @alice.example and @bob.example"
    let facets = await manager.buildChatFacets(for: text, convoId: Self.convoID)

    #expect(await gate.peakConcurrentCount() == 2)

    let mentions = extractMentions(from: facets)
    #expect(mentions.map(\.did) == [aliceDID.didString(), bobDID.didString()])
  }

  @Test("A failed remote mention lookup skips only that mention")
  func failedMentionLookupSkipsOnlyThatMention() async throws {
    let goodDID = try DID(didString: "did:plc:goodhandle123456789012")
    let manager = await makeManager { _, handle in
      if handle.lowercased() == "good.bsky.social" {
        return goodDID
      }
      return nil
    }

    let text = "Hello @missing.bsky.social and @good.bsky.social #catbird"
    let facets = await manager.buildChatFacets(for: text, convoId: Self.convoID)

    let mentions = extractMentions(from: facets)
    let tags = extractTags(from: facets)
    #expect(mentions.count == 1)
    #expect(mentions.first?.did == goodDID.didString())
    #expect(tags.map(\.tag) == ["catbird"])
  }

  @Test("Link, mention, and hashtag facets exclude overlapping ranges")
  func linkAndHashtagOverlapExclusion() async throws {
    let aliceDID = try DID(didString: "did:plc:alicecustom12345678901")
    let manager = await makeManager { _, handle in
      handle.lowercased() == "alice.com" ? aliceDID : nil
    }

    let text = "Hi @alice.com read https://example.com/docs#section #swift"
    let facets = await manager.buildChatFacets(for: text, convoId: Self.convoID)

    let mentions = extractMentions(from: facets)
    let links = extractLinks(from: facets)
    let tags = extractTags(from: facets)

    #expect(mentions.count == 1)
    #expect(mentions.first?.did == aliceDID.didString())

    #expect(links.count == 1)
    #expect(links.first?.uri == "https://example.com/docs#section")

    #expect(tags.count == 1)
    #expect(tags.first?.tag == "swift")
    #expect(tags.first?.byteStart == "Hi @alice.com read https://example.com/docs#section ".utf8.count)
    #expect(tags.first?.byteEnd == text.utf8.count)
  }

  @Test("Invite link facets preserve #fragment byte-for-byte without overlapping hashtags")
  func inviteLinkFragmentPreservation() async throws {
    let inviteURL = "https://catbird.blue/join#pGFpUBEREREiIkMzhERVVVVVVVVha1gg"
    let text = "Join us: \(inviteURL) #welcome"

    let directFacets = MLSInviteLinkDefaults.linkFacets(in: text)
    #expect(directFacets.count == 1)
    let directLinks = extractLinks(from: directFacets)
    #expect(directLinks.first?.uri == inviteURL)
    #expect(directLinks.first?.byteStart == "Join us: ".utf8.count)
    #expect(directLinks.first?.byteEnd == ("Join us: " + inviteURL).utf8.count)

    #expect(MLSInviteLinkDefaults.linkFacets(in: "No invite links here.").isEmpty)

    let manager = await makeManager { _, _ in nil }
    let facets = await manager.buildChatFacets(for: text, convoId: Self.convoID)
    let links = extractLinks(from: facets)
    let tags = extractTags(from: facets)

    #expect(links.count == 1)
    #expect(links.first?.uri == inviteURL)
    #expect(tags.map(\.tag) == ["welcome"])
  }

  @Test("sendMessage enforces requireMessagingAccess before remote mention lookup")
  func sendMessageVerifiesAccessBeforeMentionResolution() async {
    let recorder = MentionLookupRecorder()
    let client = await ATProtoClient(baseURL: URL(string: "https://chat-facets.invalid")!)
    let appState = AppState(userDID: "did:plc:viewer1234567890123456", client: client)
    defer { appState.cleanup() }
    let manager = ChatManager(
      client: client,
      appState: appState,
      mentionHandleResolver: { _, handle in
        await recorder.record(handle)
        return nil
      }
    )

    let sent = await manager.sendMessage(convoId: Self.convoID, text: "Hello @someone.bsky.social")
    #expect(!sent)
    #expect(await recorder.recordedHandles().isEmpty)
  }
}

// MARK: - Helpers

extension ChatFacetBuilderTests {
  private struct MentionFacetInfo {
    let byteStart: Int
    let byteEnd: Int
    let did: String
  }

  private struct LinkFacetInfo {
    let byteStart: Int
    let byteEnd: Int
    let uri: String
  }

  private struct TagFacetInfo {
    let byteStart: Int
    let byteEnd: Int
    let tag: String
  }

  private func extractMentions(from facets: [AppBskyRichtextFacet]) -> [MentionFacetInfo] {
    facets.compactMap { facet in
      for feature in facet.features {
        if case .appBskyRichtextFacetMention(let mention) = feature {
          return MentionFacetInfo(
            byteStart: facet.index.byteStart,
            byteEnd: facet.index.byteEnd,
            did: mention.did.didString()
          )
        }
      }
      return nil
    }
  }

  private func extractLinks(from facets: [AppBskyRichtextFacet]) -> [LinkFacetInfo] {
    facets.compactMap { facet in
      for feature in facet.features {
        if case .appBskyRichtextFacetLink(let link) = feature {
          return LinkFacetInfo(
            byteStart: facet.index.byteStart,
            byteEnd: facet.index.byteEnd,
            uri: link.uri.uriString()
          )
        }
      }
      return nil
    }
  }

  private func extractTags(from facets: [AppBskyRichtextFacet]) -> [TagFacetInfo] {
    facets.compactMap { facet in
      for feature in facet.features {
        if case .appBskyRichtextFacetTag(let tag) = feature {
          return TagFacetInfo(
            byteStart: facet.index.byteStart,
            byteEnd: facet.index.byteEnd,
            tag: tag.tag
          )
        }
      }
      return nil
    }
  }

  private func makeManager(
    messagePageLoader: @escaping ChatManager.MessagePageLoader = { _, _ in
      Issue.record("Unexpected message fetch")
      throw URLError(.badServerResponse)
    },
    mentionHandleResolver: @escaping ChatManager.MentionHandleResolver
  ) async -> ChatManager {
    let client = await ATProtoClient(baseURL: URL(string: "https://chat-facets.invalid")!)
    return ChatManager(
      client: client,
      messagePageLoader: messagePageLoader,
      mentionHandleResolver: mentionHandleResolver
    )
  }

  private func makeConversation(
    id: String,
    members: [ChatBskyActorDefs.ProfileViewBasic]
  ) -> ChatBskyConvoDefs.ConvoView {
    ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-1",
      members: members,
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: 0,
      kind: nil
    )
  }

  private func makeProfile(
    did: String,
    handle: String,
    displayName: String?
  ) throws -> ChatBskyActorDefs.ProfileViewBasic {
    try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: displayName,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: nil,
      verification: nil,
      kind: nil
    )
  }
}

private actor MentionLookupRecorder {
  private var handles: [String] = []

  func record(_ handle: String) {
    handles.append(handle)
  }

  func recordedHandles() -> [String] {
    handles
  }
}

private actor ParallelLookupGate {
  private let expectedConcurrentCount: Int
  private var activeCount = 0
  private var maxObservedCount = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(expectedConcurrentCount: Int) {
    self.expectedConcurrentCount = expectedConcurrentCount
  }

  func enterAndWaitForPeers() async {
    activeCount += 1
    if activeCount > maxObservedCount {
      maxObservedCount = activeCount
    }

    if activeCount >= expectedConcurrentCount {
      let pending = waiters
      waiters.removeAll()
      for continuation in pending {
        continuation.resume()
      }
    } else {
      await withCheckedContinuation { continuation in
        waiters.append(continuation)
        Task {
          try? await Task.sleep(for: .milliseconds(500))
          await self.releaseAll()
        }
      }
    }

    activeCount -= 1
  }

  func peakConcurrentCount() -> Int {
    maxObservedCount
  }

  private func releaseAll() {
    let pending = waiters
    waiters.removeAll()
    for continuation in pending {
      continuation.resume()
    }
  }
}
