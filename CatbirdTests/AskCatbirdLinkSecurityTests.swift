import Foundation
import Petrel
import SwiftUI
import Testing
@testable import Catbird

@MainActor
struct AskCatbirdLinkSecurityTests {
  @Test
  func linkRegistryExportsNormalizedKeysAndCombinesVerifiedSources() async {
    let registry = AskCatbirdLinkRegistry(seedText: [
      "Check https://Example.com/story/#top and https://news.example.org:443/item/"
    ])
    await registry.ingest("Tool output mentioned http://docs.example.net:80/guide/")

    let snapshot = await registry.snapshotKeys()
    #expect(snapshot.contains("example.com/story"))
    #expect(snapshot.contains("news.example.org/item"))
    #expect(snapshot.contains("docs.example.net/guide"))

    let sources = [
      CopilotSource(label: "Article", uri: "https://verified.example/post/"),
      CopilotSource(label: "Bluesky post", uri: "at://did:plc:alice/app.bsky.feed.post/123")
    ]
    let combined = AskCatbirdLinkRegistry.effectiveAllowedKeys(
      explicitKeys: snapshot,
      sources: sources
    )
    #expect(combined.contains("example.com/story"))
    #expect(combined.contains("verified.example/post"))
    #expect(!combined.contains("at://did:plc:alice/app.bsky.feed.post/123"))
  }

  @Test
  func legacyStoredTurnWithoutAllowedLinkKeysDefaultsToVerifiedSources() throws {
    let legacyJSON = """
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "role": "assistant",
      "text": "Read [source](https://verified.example/doc) and [phish](https://evil.example).",
      "createdAt": 0,
      "sources": [
        { "label": "Verified Doc", "uri": "https://verified.example/doc" }
      ]
    }
    """
    let turn = try JSONDecoder().decode(CopilotStoredTurn.self, from: Data(legacyJSON.utf8))
    #expect(turn.allowedLinkKeys == nil)
    #expect(turn.effectiveAllowedLinkKeys == ["verified.example/doc"])

    let rendered = CopilotReferencePresentation.render(
      turn.text,
      sources: turn.sources ?? [],
      allowedLinkKeys: turn.effectiveAllowedLinkKeys
    )
    #expect(rendered.runs.compactMap { $0.link?.absoluteString } == ["https://verified.example/doc"])
  }

  @Test
  func routerResolvesVerifiedBlueskyEntitiesNatively() throws {
    let postURL = try #require(URL(string: "https://bsky.app/profile/did:plc:alice/post/3abc"))
    if case .native(.post(let uri)) = AskCatbirdLinkRouter.route(for: postURL, allowedLinkKeys: []) {
      #expect(uri.uriString() == "at://did:plc:alice/app.bsky.feed.post/3abc")
    } else {
      Issue.record("Expected native post route")
    }

    let profileURL = try #require(URL(string: "https://bsky.app/profile/alice.bsky.social"))
    #expect(AskCatbirdLinkRouter.route(for: profileURL, allowedLinkKeys: []) == .native(.profile("alice.bsky.social")))

    let feedURL = try #require(URL(string: "https://bsky.app/profile/did:plc:alice/feed/whats-hot"))
    if case .native(.feed(let uri)) = AskCatbirdLinkRouter.route(for: feedURL, allowedLinkKeys: []) {
      #expect(uri.uriString() == "at://did:plc:alice/app.bsky.feed.generator/whats-hot")
    } else {
      Issue.record("Expected native feed route")
    }

    let listURL = try #require(URL(string: "https://bsky.app/profile/did:plc:alice/lists/3list"))
    if case .native(.list(let uri)) = AskCatbirdLinkRouter.route(for: listURL, allowedLinkKeys: []) {
      #expect(uri.uriString() == "at://did:plc:alice/app.bsky.graph.list/3list")
    } else {
      Issue.record("Expected native list route")
    }

    let packURL = try #require(URL(string: "https://bsky.app/starter-pack/did:plc:alice/3pack"))
    if case .native(.starterPack(let uri)) = AskCatbirdLinkRouter.route(for: packURL, allowedLinkKeys: []) {
      #expect(uri.uriString() == "at://did:plc:alice/app.bsky.graph.starterpack/3pack")
    } else {
      Issue.record("Expected native starter pack route")
    }

    if case .post(let uri) = AskCatbirdLinkRouter.navigationDestination(
      forRawURI: "at://did:plc:alice/app.bsky.feed.post/3direct"
    ) {
      #expect(uri.uriString() == "at://did:plc:alice/app.bsky.feed.post/3direct")
    } else {
      Issue.record("Expected native raw at:// did:plc post route")
    }

    let atHandleURL = try #require(URL(string: "at://alice.bsky.social/app.bsky.feed.post/3direct"))
    if case .native(.post(let uri)) = AskCatbirdLinkRouter.route(for: atHandleURL, allowedLinkKeys: []) {
      #expect(uri.uriString() == "at://alice.bsky.social/app.bsky.feed.post/3direct")
    } else {
      Issue.record("Expected native at:// handle post route")
    }

    let didURL = try #require(URL(string: "did:plc:alice"))
    #expect(AskCatbirdLinkRouter.route(for: didURL, allowedLinkKeys: []) == .native(.profile("did:plc:alice")))
  }

  @Test(arguments: [
    "https://catbird.blue/oauth/callback?code=secret&state=xyz",
    "https://catbird.blue/join#encryptedPayload",
    "https://catmos.catbird.blue/join#encryptedPayload",
    "catbird://oauth/callback?code=secret",
    "blue.catbird://join#encryptedPayload",
    "https://bsky.app/intent/compose?text=injected",
    "https://bsky.app/intent/verify-email?code=123456",
    "https://bsky.app/chat/ABCDEFG1",
    "https://bsky.app/messages/join/ABCDEFG1",
    "bluesky://intent/compose?text=injected"
  ])
  func routerRefusesOAuthAndExternalURLIntentsEvenWhenAllowlisted(_ rawURL: String) throws {
    let url = try #require(URL(string: rawURL))
    let forcedAllowlist: Set<String> = [AskCatbirdLinkRegistry.key(for: url)]
    #expect(AskCatbirdLinkRouter.route(for: url, allowedLinkKeys: forcedAllowlist) == .rejected)
    #expect(AskCatbirdLinkRouter.route(for: url, allowedLinkKeys: nil) == .rejected)
  }

  @Test
  func routerRejectsControlCharactersAndOverlongURLs() throws {
    let overlong = "https://example.com/" + String(repeating: "a", count: AskCatbirdLinkRouter.maxURLLength)
    let overlongURL = try #require(URL(string: overlong))
    #expect(AskCatbirdLinkRouter.route(for: overlongURL, allowedLinkKeys: nil) == .rejected)

    #expect(!AskCatbirdLinkRouter.isValidRawURLString("https://example.com/a\nb"))
    #expect(!AskCatbirdLinkRouter.isValidRawURLString("https://example.com/a\u{7F}b"))
  }

  @MainActor
  private final class BrowserRecorder {
    var urls: [URL] = []
  }

  @Test
  func routerOpensAllowlistedExternalLinkInSystemBrowserBypassingURLHandler() async throws {
    let allowedURL = try #require(URL(string: "https://example.com/article"))
    let blockedURL = try #require(URL(string: "https://evil.example/phish"))
    let allowlist: Set<String> = ["example.com/article"]

    var navigated: [NavigationDestination] = []
    let recorder = BrowserRecorder()

    let allowedResult = AskCatbirdLinkRouter.open(
      allowedURL,
      allowedLinkKeys: allowlist,
      navigate: { navigated.append($0) },
      systemBrowserOpener: { url in
        recorder.urls.append(url)
        return true
      }
    )
    let blockedResult = AskCatbirdLinkRouter.open(
      blockedURL,
      allowedLinkKeys: allowlist,
      navigate: { navigated.append($0) },
      systemBrowserOpener: { url in
        recorder.urls.append(url)
        return true
      }
    )

    // Allow the MainActor Task dispatched by AskCatbirdLinkRouter.open to complete.
    await Task.yield()

    #expect(String(describing: allowedResult) == String(describing: OpenURLAction.Result.handled))
    #expect(String(describing: blockedResult) == String(describing: OpenURLAction.Result.discarded))
    #expect(AskCatbirdLinkRouter.route(for: allowedURL, allowedLinkKeys: allowlist) == .systemBrowser(allowedURL))
    #expect(AskCatbirdLinkRouter.route(for: blockedURL, allowedLinkKeys: allowlist) == .rejected)
    #expect(navigated.isEmpty)
    #expect(recorder.urls == [allowedURL])
  }

  @Test
  func threadDigestHandoffPreservesAllowedLinkKeys() {
    let turns = AskCatbirdThreadDigestPolicy.seedTurnsForHandoff(
      digestText: "- Summary with [link](https://example.com/story)",
      sources: [CopilotSource(label: "Post", uri: "at://did:plc:alice/app.bsky.feed.post/1")],
      allowedLinkKeys: ["example.com/story"],
      route: .onDevice
    )
    #expect(turns.count == 2)
    #expect(turns[1].allowedLinkKeys == ["example.com/story"])
    #expect(turns[1].effectiveAllowedLinkKeys.contains("example.com/story"))
  }
}
