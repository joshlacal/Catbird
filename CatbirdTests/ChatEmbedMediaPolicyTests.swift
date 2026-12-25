import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

/// Which addresses inside a chat message load by themselves, wait for a tap, or are never requested.
@Suite("Chat embed media policy")
struct ChatEmbedMediaPolicyTests {
  private typealias Policy = ChatEmbedMediaPolicy

  private static let picture = "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:example/cid@jpeg"
  private static let clip = "https://static.klipy.com/ii/example/clip.mp4"

  private func url(_ string: String) throws -> URL {
    try #require(URL(string: string), "\(string) should parse")
  }

  private func decision(
    _ string: String, kind: ChatEmbedMediaPolicy.Kind, own: Bool = false,
    consent: ExternalMediaConsent = .allow
  ) throws -> ChatEmbedMediaPolicy.Decision {
    Policy.decision(for: try url(string), kind: kind, isOwnMessage: own, consent: { _ in consent })
  }

  // MARK: - Hosts that load by themselves

  @Test(
    "Bluesky pictures and allowed GIFs load by themselves",
    arguments: [
      picture, "https://CDN.BSKY.APP/img/a@jpeg", "HTTPS://cdn.bsky.app/img/a@jpeg",
      "https://cdn.bsky.app:443/img/a@jpeg", "https://static.klipy.com/ii/example/still.gif"
    ])
  func allowedPictures(string: String) throws {
    #expect(try decision(string, kind: .image) == .automatic)
  }

  @Test("The GIF provider's clips load by themselves once allowed")
  func allowedClip() throws {
    #expect(try decision(Self.clip, kind: .video) == .automatic)
    #expect(try decision("https://STATIC.klipy.com/ii/example/clip.mp4", kind: .video) == .automatic)
  }

  // MARK: - Everything else

  @Test(
    "Any other host waits for a tap",
    arguments: [
      "https://example.com/a.jpg",
      "https://cdn.bsky.app.example.com/a.jpg",
      "https://other-cdn.bsky.app/a.jpg",
      "https://x.cdn.bsky.app/a.jpg",
      "https://cdnxbsky.app/a.jpg",
      "https://bsky.app/a.jpg",
      "https://cdn.bsky.app./a.jpg",
      "https://static.klipy.com.example.com/a.mp4",
      "https://notstatic.klipy.com/a.mp4",
      "https://klipy.com/a.mp4",
      "https://example.com/cdn.bsky.app/a.jpg",
      "https://example.com/?u=https://cdn.bsky.app/a.jpg",
      "https://example.com/#cdn.bsky.app"
    ])
  func otherHostsWait(string: String) throws {
    #expect(try decision(string, kind: .image) == .askFirst)
    #expect(try decision(string, kind: .video) == .askFirst)
  }

  @Test("The picture service is not a source of GIF clips")
  func pictureHostIsNotAVideoHost() throws {
    #expect(try decision(Self.picture, kind: .video) == .askFirst)
  }

  @Test(
    "Addresses that are not plain public HTTPS are never requested",
    arguments: [
      "http://cdn.bsky.app/a.jpg",
      "http://static.klipy.com/a.mp4",
      "https://user@cdn.bsky.app/a.jpg",
      "https://cdn.bsky.app@example.com/a.jpg",
      "https://cdn.bsky.app:pw@example.com/a.jpg",
      "https://cdn.bsky.app:8443/a.jpg",
      "https://static.klipy.com:80/a.mp4",
      "https://localhost/a.jpg",
      "https://127.0.0.1/a.jpg",
      "https://192.168.1.1/a.jpg",
      "https://[::1]/a.jpg",
      "file:///etc/hosts",
      "data:image/png;base64,AAAA",
      "ftp://cdn.bsky.app/a.jpg"
    ])
  func neverRequested(string: String) throws {
    let url = try url(string)
    for kind in [ChatEmbedMediaPolicy.Kind.image, .video] {
      #expect(try decision(string, kind: kind) == .blocked(.address))
      #expect(!Policy.mayLoad(url, kind: kind, isOwnMessage: false, approvedURL: url, consent: { _ in .allow }))
    }
    #expect(Policy.loadableURL(from: string) == nil)
  }

  // MARK: - The External Media setting

  @Test("Until the provider is allowed, a received GIF loads only when tapped")
  func undecidedWaitsForTap() throws {
    let clip = try url(Self.clip)
    #expect(try decision(Self.clip, kind: .video, consent: .undecided) == .askFirst)
    #expect(!Policy.mayLoad(clip, kind: .video, isOwnMessage: false, approvedURL: nil, consent: { _ in .undecided }))
    #expect(Policy.mayLoad(clip, kind: .video, isOwnMessage: false, approvedURL: clip, consent: { _ in .undecided }))
  }

  @Test("A blocked provider never loads, even in the viewer's own message or after a tap")
  func blockedProviderNeverLoads() throws {
    let clip = try url(Self.clip)
    #expect(try decision(Self.clip, kind: .video, consent: .hide) == .blocked(.setting))
    #expect(try decision(Self.clip, kind: .video, own: true, consent: .hide) == .blocked(.setting))
    #expect(!Policy.mayLoad(clip, kind: .video, isOwnMessage: true, approvedURL: clip, consent: { _ in .hide }))
    #expect(try decision("https://media.tenor.com/a.mp4", kind: .video, consent: .hide) == .blocked(.setting))
  }

  @Test("Each provider follows its own setting, matched on whole domain labels")
  func providersAreIndependent() throws {
    let blocksTenor: Policy.Consent = { $0 == .tenor ? .hide : .allow }
    #expect(
      Policy.decision(
        for: try url("https://media.tenor.com/a.mp4"), kind: .video,
        isOwnMessage: false, consent: blocksTenor) == .blocked(.setting))
    #expect(
      Policy.decision(
        for: try url("https://nottenor.com/a.mp4"), kind: .video,
        isOwnMessage: false, consent: blocksTenor) == .askFirst)
    #expect(
      Policy.decision(
        for: try url(Self.clip), kind: .video,
        isOwnMessage: false, consent: blocksTenor) == .automatic)
  }

  @Test("The setting does not affect Bluesky pictures")
  func settingLeavesBlueskyPictures() throws {
    #expect(try decision(Self.picture, kind: .image, consent: .hide) == .automatic)
  }

  @Test("The viewer's own GIF loads from the provider, but not from other hosts")
  func ownMessages() throws {
    #expect(try decision(Self.clip, kind: .video, own: true, consent: .undecided) == .automatic)
    #expect(try decision("https://example.com/a.mp4", kind: .video, own: true) == .askFirst)
  }

  // MARK: - Taps

  @Test("A tap loads that address and no other")
  func tapCoversOneAddress() throws {
    let tapped = try url("https://example.com/a.jpg")
    let other = try url("https://example.com/b.jpg")
    #expect(!Policy.mayLoad(tapped, kind: .image, isOwnMessage: false, approvedURL: nil, consent: { _ in .allow }))
    #expect(Policy.mayLoad(tapped, kind: .image, isOwnMessage: false, approvedURL: tapped, consent: { _ in .allow }))
    #expect(!Policy.mayLoad(other, kind: .image, isOwnMessage: false, approvedURL: tapped, consent: { _ in .allow }))
  }

  @Test("A GIF's still follows the same rule and adds no host of its own")
  func gifStill() throws {
    func still(_ preview: String, clip: String, tapped: Bool) throws -> URL? {
      let clip = try url(clip)
      return Policy.gifPreviewURL(
        for: GIFEmbedData(url: clip, previewURL: try url(preview), width: 1, height: 1),
        isOwnMessage: false, approvedURL: tapped ? clip : nil, consent: { _ in .undecided })
    }
    #expect(try still("https://static.klipy.com/a.gif", clip: Self.clip, tapped: false) == nil)
    #expect(try still("https://static.klipy.com/a.gif", clip: Self.clip, tapped: true) != nil)
    #expect(try still("https://example.com/a.gif", clip: Self.clip, tapped: true) == nil)
    #expect(try still(Self.picture, clip: Self.clip, tapped: false) != nil)
  }

  // MARK: - Decoding and redirects

  @Test("Decoding a message drops picture addresses that could never be requested")
  func decodingDropsUnusablePictures() throws {
    let link = MLSMessageAdapter.convertEmbedStatic(
      .link(
        MLSLinkEmbed(
          url: "https://example.com/story", title: "Story", thumbnailURL: "http://example.com/a.jpg")))
    guard case .link(let linkData)? = link else {
      Issue.record("expected a link")
      return
    }
    #expect(linkData.thumbnailURL == nil)
    #expect(linkData.title == "Story")

    let gif = MLSMessageAdapter.convertEmbedStatic(
      .gif(
        MLSGIFEmbed(
          tenorURL: "https://tenor.com/view/1", mp4URL: Self.clip, thumbnailURL: "https://u@example.com/a.gif")))
    guard case .gif(let gifData)? = gif else {
      Issue.record("expected a GIF")
      return
    }
    #expect(gifData.url.absoluteString == Self.clip)
    #expect(gifData.previewURL == nil)
  }

  @Test("A picture that loads by itself is never redirected; a tapped one stays on HTTPS")
  func redirects() {
    let automatic = Policy.fetchPolicy(allowsRedirects: false)
    let tapped = Policy.fetchPolicy(allowsRedirects: true)
    #expect(automatic.maximumRedirects == 0)
    #expect(tapped.maximumRedirects > 0)
    #expect(automatic.allowedSchemes == ["https"])
    #expect(tapped.allowedSchemes == ["https"])
  }
}
