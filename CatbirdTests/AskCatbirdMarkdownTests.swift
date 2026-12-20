import Foundation
import Testing
@testable import Catbird

struct AskCatbirdMarkdownTests {
  @Test func parsesHeadingsListsQuotesCodeAndParagraphs() {
    let text = """
    ### What happened
    **Alice** posted a claim.
    It spread quickly.

    - First point
      continues here
    - Second point
      - Nested point
    1. Step one
    2) Step two

    > A quoted line

    ```
    let x = 1
    ```
    ---
    Done.
    """
    #expect(AskCatbirdMarkdown.parse(text) == [
      .heading(level: 3, text: "What happened"),
      .paragraph("**Alice** posted a claim.\nIt spread quickly."),
      .bullet(indent: 0, text: "First point\ncontinues here"),
      .bullet(indent: 0, text: "Second point"),
      .bullet(indent: 1, text: "Nested point"),
      .numbered(indent: 0, number: "1", text: "Step one"),
      .numbered(indent: 0, number: "2", text: "Step two"),
      .quote("A quoted line"),
      .code("let x = 1"),
      .divider,
      .paragraph("Done.")
    ])
  }

  @Test func plainTextAndEmphasisAreNotMistakenForBlocks() {
    #expect(AskCatbirdMarkdown.parse("#hashtag and *emphasis* stay inline") == [
      .paragraph("#hashtag and *emphasis* stay inline")
    ])
    #expect(AskCatbirdMarkdown.parse("**Bold start** of a line") == [.paragraph("**Bold start** of a line")])
  }

  @Test func unterminatedCodeFenceWhileStreamingKeepsItsText() {
    #expect(AskCatbirdMarkdown.parse("Intro\n```\npartial") == [.paragraph("Intro"), .code("partial")])
  }

  @Test func inlineRendersEmphasisAndOnlyAllowlistedWebLinks() {
    let rendered = AskCatbirdMarkdown.inline(
      "**Bold** [site](https://example.com) [x](javascript:alert(1)) see example.org",
      allowedLinkKeys: ["example.com", "example.org"]
    )
    #expect(String(rendered.characters) == "Bold site x see example.org")
    let links = rendered.runs.compactMap(\.link).map(\.absoluteString)
    #expect(links.contains("https://example.com"))
    #expect(links.contains { $0.contains("example.org") })
    #expect(!links.contains { $0.hasPrefix("javascript") })
    let bold = rendered.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
    #expect(bold)
  }

  @Test func inlineStripsUnallowlistedAndInternalIntentLinks() {
    let rendered = AskCatbirdMarkdown.inline(
      "[Verify account](https://catbird.blue/oauth/callback?code=x) [Join](https://catbird.blue/join#payload) [Phish](https://evil.example/login) see https://evil.example/raw"
    )
    #expect(String(rendered.characters) == "Verify account Join Phish see https://evil.example/raw")
    #expect(rendered.runs.compactMap(\.link).isEmpty)
  }

  @Test func inlineBlocksDisguisedAnchorLabels() {
    let allowlist: Set<String> = [
      "evil.example/login",
      "bsky.app/profile/bob.bsky.social",
      "www.example.com/story"
    ]
    let disguisedDomain = AskCatbirdMarkdown.inline(
      "[https://bsky.app/profile/alice](https://evil.example/login)",
      allowedLinkKeys: allowlist
    )
    #expect(disguisedDomain.runs.compactMap(\.link).isEmpty)

    let disguisedBareDomain = AskCatbirdMarkdown.inline(
      "[bsky.app](https://evil.example/login)",
      allowedLinkKeys: allowlist
    )
    #expect(disguisedBareDomain.runs.compactMap(\.link).isEmpty)

    let disguisedHandle = AskCatbirdMarkdown.inline(
      "[@alice.bsky.social](https://bsky.app/profile/bob.bsky.social)",
      allowedLinkKeys: allowlist
    )
    #expect(disguisedHandle.runs.compactMap(\.link).isEmpty)

    let matchingHost = AskCatbirdMarkdown.inline(
      "[example.com/story](https://www.example.com/story)",
      allowedLinkKeys: allowlist
    )
    #expect(matchingHost.runs.compactMap { $0.link?.absoluteString } == ["https://www.example.com/story"])
  }

  @Test func referencesStillLinkInsideMarkdownAnswers() {
    let uri = "at://did:plc:example/app.bsky.feed.post/abc"
    let rendered = CopilotReferencePresentation.render(
      "**Key:** [@alice](\(uri)) said so", sources: [CopilotSource(label: "@alice: said so", uri: uri)]
    )
    let text = String(rendered.characters)
    #expect(text.hasPrefix("Key: "))
    #expect(!text.contains("at://") && !text.contains("**"))
    #expect(rendered.runs.contains { $0.link?.absoluteString == "https://bsky.app/profile/did:plc:example/post/abc" })
  }

  @Test func linkLikeInlineCodeReadsAsProse() {
    let rendered = AskCatbirdMarkdown.inline("See `variety.com/2026/...` from `@sawasteland.bsky.social`, not `let x = 1`.")
    #expect(String(rendered.characters) == "See variety.com/2026/... from @sawasteland.bsky.social, not let x = 1.")
    let codeRuns = rendered.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
    #expect(codeRuns.map { String(rendered[$0.range].characters) } == ["let x = 1"])
    #expect(AskCatbirdMarkdown.isLinkLike("am.jimray.net"))
    #expect(AskCatbirdMarkdown.isLinkLike("https://example.com/a"))
    #expect(!AskCatbirdMarkdown.isLinkLike("URLSession.shared"))
    #expect(!AskCatbirdMarkdown.isLinkLike("foo bar.com"))
  }

  @Test func handlesOpenProfilesAndCutLinksStayUnlinked() {
    let rendered = AskCatbirdMarkdown.inline("Ask @alice.bsky.social about example.com/2026/... today")
    let links = rendered.runs.compactMap(\.link).map(\.absoluteString)
    #expect(links == ["https://bsky.app/profile/alice.bsky.social"])
    let linkedText = rendered.runs.filter { $0.link != nil }.map { String(rendered[$0.range].characters) }
    #expect(linkedText == ["@alice.bsky.social"])
    #expect(AskCatbirdMarkdown.profileURL(forHandle: "alice.bsky.social/post") == nil)
  }

  @Test func contextLabelsKeepAuthoredAsterisks() {
    let label = CopilotReferencePresentation.contextLabel(.search(query: "*literal*"))
    #expect(label == "Search: *literal*")
  }

  @Test func parsesEntityCardBlocksCapsAtThreeAndStripsPlainTextTokens() {
    let alice = CopilotEntity(id: "did:plc:alice", kind: .profile, title: "Alice", subtitle: "@alice.bsky.social")
    let bob = CopilotEntity(id: "did:plc:bob", kind: .profile, title: "Bob", subtitle: "@bob.bsky.social")
    let carol = CopilotEntity(id: "did:plc:carol", kind: .profile, title: "Carol", subtitle: "@carol.bsky.social")
    let dave = CopilotEntity(id: "did:plc:dave", kind: .profile, title: "Dave", subtitle: "@dave.bsky.social")

    let markdown = """
    Here are four accounts:

    [[catbird-entity:did:plc:alice]]

    [[catbird-entity:did:plc:bob]]

    [[catbird-entity:did:plc:carol]]

    [[catbird-entity:did:plc:dave]]

    [[catbird-entity:did:plc:spoofed]]

    Inline note [[catbird-entity:did:plc:x]] ends cleanly.
    """

    let parsed = AskCatbirdMarkdown.parse(markdown)
    #expect(parsed.contains(.entityCard(id: "did:plc:alice")))
    #expect(parsed.contains(.entityCard(id: "did:plc:dave")))

    let rendered = AskCatbirdMarkdown.renderedBlocks(
      from: markdown,
      entities: [alice, bob, carol, dave]
    )
    let cardIDs = rendered.compactMap { block -> String? in
      if case .entityCard(let id) = block { return id }
      return nil
    }
    #expect(cardIDs == ["did:plc:alice", "did:plc:bob", "did:plc:carol"])
    #expect(rendered.contains(.paragraph("[Dave](did:plc:dave)")))
    #expect(!rendered.contains { block in
      if case .entityCard(let id) = block { return id == "did:plc:spoofed" }
      return false
    })

    let plain = AskCatbirdMarkdown.plainText(markdown)
    #expect(!plain.contains("catbird-entity"))
    #expect(!plain.contains("did:plc:"))
    #expect(plain.contains("Here are four accounts:"))
    #expect(plain.contains("Inline note  ends cleanly.") || plain.contains("Inline note"))

    // 4K fallback strip fills only remaining slots up to 3 total cards.
    let oneInline = "Look here:\n\n[[catbird-entity:did:plc:alice]]"
    let fallback = AskCatbirdMarkdown.fallbackEntities(for: oneInline, entities: [alice, bob, carol, dave])
    #expect(fallback.map(\.id) == ["did:plc:bob", "did:plc:carol"])
  }

  @Test func entityModerationReconstructsLabelsAndFailsClosedForThumbnails() {
    let thumb = URL(string: "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:alice/cid@jpeg")!
    let cleanPost = CopilotEntity(
      id: "at://did:plc:alice/app.bsky.feed.post/1",
      kind: .post,
      title: "Alice",
      thumbnailURL: thumb,
      authorDID: "did:plc:alice"
    )
    let moderatedPost = CopilotEntity(
      id: "at://did:plc:alice/app.bsky.feed.post/2",
      kind: .post,
      title: "Alice",
      thumbnailURL: thumb,
      authorDID: "did:plc:alice",
      moderationLabels: [CopilotModerationLabel(src: "did:plc:ar7c4by46qjdydhdevvrndac", val: "porn")]
    )

    #expect(AskCatbirdEntityModeration.permittedThumbnailURL(for: cleanPost, policy: .failClosed) == thumb)
    #expect(AskCatbirdEntityModeration.permittedThumbnailURL(for: moderatedPost, policy: .failClosed) == nil)
    #expect(AskCatbirdEntityModeration.reconstructedLabels(for: moderatedPost)?.first?.val == "porn")

    let targetInfo = CopilotProposalTargetInfo(
      targetID: "at://did:plc:alice/app.bsky.feed.post/2",
      displayName: "Alice",
      subtitle: "@alice.bsky.social",
      avatarURL: thumb,
      authorDID: "did:plc:alice",
      moderationLabels: [CopilotModerationLabel(src: "did:plc:ar7c4by46qjdydhdevvrndac", val: "porn")],
      origin: .discoveredInTurn
    )
    #expect(AskCatbirdEntityModeration.resolvedAvatarDID(for: targetInfo) == "did:plc:alice")
    #expect(AskCatbirdEntityModeration.reconstructedLabels(from: targetInfo.moderationLabels, targetURI: targetInfo.targetID)?.first?.val == "porn")
  }

  @Test func rendererDropsParagraphsThatAreOnlyBackticksButKeepRealCode() {
    let alice = CopilotEntity(id: "did:plc:alice", kind: .profile, title: "Alice", subtitle: "@alice.bsky.social")
    let markdown = """
    Intro

    `

    [[catbird-entity:did:plc:alice]]

    ``

    Use `let x = 1` here.

    ```swift
    let y = 2
    ```

    Outro
    """
    let rendered = AskCatbirdMarkdown.renderedBlocks(from: markdown, entities: [alice])
    #expect(rendered == [
      .paragraph("Intro"),
      .entityCard(id: "did:plc:alice"),
      .paragraph("Use `let x = 1` here."),
      .code("let y = 2"),
      .paragraph("Outro")
    ])
    // Four backticks are not stray ticks; nothing broader than one to three is dropped.
    #expect(AskCatbirdMarkdown.isStrayBackticks("`"))
    #expect(AskCatbirdMarkdown.isStrayBackticks("```"))
    #expect(!AskCatbirdMarkdown.isStrayBackticks("````"))
    #expect(!AskCatbirdMarkdown.isStrayBackticks("`a`"))
    #expect(!AskCatbirdMarkdown.isStrayBackticks("-"))
  }
}
