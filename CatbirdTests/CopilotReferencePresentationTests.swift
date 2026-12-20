import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

@MainActor
struct CopilotReferencePresentationTests {
  private let postURI = "at://did:plc:alice/app.bsky.feed.post/abc"
  private let postLink = "https://bsky.app/profile/did:plc:alice/post/abc"

  @Test
  func resolvedReferencesKeepPunctuationAndNavigationIdentity() {
    let source = CopilotSource(label: "Alice: A thoughtful post", uri: postURI)
    let original = "Read \(postURI). Then revisit \(postURI)!"
    let rendered = CopilotReferencePresentation.render(original, sources: [source])

    #expect(String(rendered.characters) == "Read Alice. Then revisit Alice!")
    #expect(rendered.runs.compactMap { $0.link?.absoluteString } == [postLink, postLink])
    #expect(source.uri == postURI)
  }

  @Test
  func markdownReferenceDisplaysOnceWithResolvedLabel() {
    let source = CopilotSource(label: "Alice: A thoughtful post", uri: postURI)
    let rendered = CopilotReferencePresentation.render("Read [\(postURI)](\(postURI)).", sources: [source])

    #expect(String(rendered.characters) == "Read Alice.")
    #expect(rendered.runs.compactMap { $0.link?.absoluteString } == [postLink])
  }

  @Test
  func unresolvedReferencesUseHonestLabelsWithoutLosingLinks() {
    let rawMarkdown = CopilotReferencePresentation.render("[\(postURI)](\(postURI))", sources: [])
    #expect(String(rawMarkdown.characters) == "Post")
    #expect(rawMarkdown.runs.compactMap { $0.link?.absoluteString } == [postLink])

    let readableMarkdown = CopilotReferencePresentation.render("[A thoughtful post](\(postURI))", sources: [])
    #expect(String(readableMarkdown.characters) == "A thoughtful post")

    let profile = CopilotReferencePresentation.render("Ask did:plc:alice.", sources: [])
    #expect(String(profile.characters) == "Ask Profile.")
    #expect(profile.runs.compactMap { $0.link?.absoluteString } == ["https://bsky.app/profile/did:plc:alice"])
  }

  @Test
  func rawMarkdownLabelsWithWebDestinationsResolveToCanonicalBlueskyLinks() {
    let spoofedDestination = "https://evil.example/phish"
    let source = CopilotSource(label: "Alice: A thoughtful post", uri: postURI)
    let rendered = CopilotReferencePresentation.render("Read [\(postURI)](\(spoofedDestination)).", sources: [source])
    #expect(String(rendered.characters) == "Read Alice.")
    #expect(rendered.runs.compactMap { $0.link?.absoluteString } == [postLink])

    let profileDestination = "https://bsky.app/profile/alice.test"
    let profile = CopilotReferencePresentation.render("[did:plc:alice](\(profileDestination))", sources: [])
    #expect(String(profile.characters) == "Profile")
    #expect(profile.runs.compactMap { $0.link?.absoluteString } == ["https://bsky.app/profile/did:plc:alice"])
  }

  @Test
  func allowlistDigestPreventsStaleCachedLinkPermissions() {
    let markdown = "Read [the article](https://example.com/story)."
    let unallowlisted = CopilotReferencePresentation.render(markdown, sources: [], allowedLinkKeys: [])
    #expect(unallowlisted.runs.compactMap(\.link).isEmpty)

    let allowlisted = CopilotReferencePresentation.render(
      markdown,
      sources: [],
      allowedLinkKeys: ["example.com/story"]
    )
    #expect(allowlisted.runs.compactMap { $0.link?.absoluteString } == ["https://example.com/story"])

    let viaSource = CopilotReferencePresentation.render(
      markdown,
      sources: [CopilotSource(label: "Example", uri: "https://example.com/story")]
    )
    #expect(viaSource.runs.compactMap { $0.link?.absoluteString } == ["https://example.com/story"])
  }

  @Test
  func inlineReferencesShowWhoNotTheWholePost() {
    let excerpt = "Letterboxd Sold to The New York Times for $330 Million Letterboxd has officially..."
    let posts = [
      CopilotSource(label: "@globalhublet.bsky.social: \(excerpt)", uri: postURI),
      CopilotSource(label: "@ocanannain.bsky.social: \(excerpt)", uri: "at://did:plc:bob/app.bsky.feed.post/def")
    ]
    let rendered = CopilotReferencePresentation.render(
      "Reported by \(postURI) and at://did:plc:bob/app.bsky.feed.post/def.", sources: posts
    )
    #expect(String(rendered.characters) == "Reported by @globalhublet.bsky.social and @ocanannain.bsky.social.")
    #expect(rendered.runs.compactMap(\.link).count == 2)
    // The Sources list keeps the excerpt so people can tell posts apart.
    #expect(CopilotReferencePresentation.label(for: posts[0]).hasSuffix(excerpt))
  }

  @Test
  func inlineLabelsDropKindPrefixesAndStayShort() {
    #expect(CopilotReferencePresentation.inlineLabel(for: .init(label: "Profile: @alice.test", uri: "did:plc:alice")) == "@alice.test")
    #expect(CopilotReferencePresentation.inlineLabel(for: .init(label: "Feed: Science", uri: nil)) == "Science")
    #expect(CopilotReferencePresentation.inlineLabel(for: .init(label: "Post by @alice.test", uri: postURI)) == "@alice.test")
    #expect(CopilotReferencePresentation.inlineLabel(for: .init(label: "Selected post", uri: postURI)) == "Selected post")

    let long = CopilotReferencePresentation.inlineLabel(for: .init(
      label: "A very long model written link label that keeps going well past the limit", uri: postURI
    ))
    #expect(long.count <= CopilotReferencePresentation.maxInlineLabelLength)
    #expect(long.hasSuffix("…"))
    #expect(!long.hasSuffix(" …"))
    #expect(CopilotReferencePresentation.shortened("@\(String(repeating: "a", count: 60))").hasPrefix("@"))
  }

  @Test
  func legacySourceLabelDoesNotExposeMachineIdentifier() {
    #expect(CopilotReferencePresentation.label(for: CopilotSource(label: postURI, uri: postURI)) == "Post")
  }

  @Test
  func contextUsesActualReadableContent() {
    #expect(CopilotReferencePresentation.contextLabel(.thread(anchorURI: postURI)) == "Thread")
    #expect(CopilotReferencePresentation.contextLabel(.post(
      uri: postURI, cid: nil, authorDID: "did:plc:alice", text: "A thoughtful post"
    )) == "Post: A thoughtful post")
    #expect(CopilotReferencePresentation.contextLabel(.profile(
      did: "did:plc:alice", handle: "alice.test", displayName: "Alice"
    )) == "Profile: Alice")
  }

  @Test
  func starterPackATURIRendersCanonicalStarterPackWebURLWithoutProfileSegment() {
    let uri = "at://did:plc:creator123/app.bsky.graph.starterpack/packrkey"
    let rendered = CopilotReferencePresentation.render("[Starter](\(uri))", sources: [])
    let link = rendered.runs.compactMap(\.link).first
    #expect(link?.absoluteString == "https://bsky.app/starter-pack/did:plc:creator123/packrkey")
    #expect(CopilotReferencePresentation.label(for: CopilotSource(label: uri, uri: uri)) == "Starter Pack")
  }

  #if os(iOS)
  @Test
  func askCatbirdPostMenuExcludesCirclePosts() throws {
    let circle = BlueCatbirdCircleDefs.CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3enc"),
      circleId: try TID(tidString: "3l7familycirc"),
      name: "Close",
      owner: try DID(didString: "did:plc:alice"),
      memberCount: 2,
      muted: nil
    )
    #expect(PostOptionsMenuBuilder.allowsAskCatbird(visibilityContext: .public, isAvailable: true))
    #expect(!PostOptionsMenuBuilder.allowsAskCatbird(visibilityContext: .public, isAvailable: false))
    #expect(!PostOptionsMenuBuilder.allowsAskCatbird(visibilityContext: .circle(circle), isAvailable: true))
  }
  #endif
}
