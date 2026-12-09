import Foundation
import Testing
import WebKit
@testable import Catbird

@Suite("External media embed security")
struct ExternalMediaWebViewSecurityTests {
  // MARK: - YouTube detection and script hardening (Stitch 3499ab8b / 1ed3565d)

  @Test("Valid YouTube watch, shorts, and short-link formats resolve cleanly")
  func validYouTubeURLs() throws {
    let watchURL = try #require(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s"))
    #expect(ExternalMediaType.detect(from: watchURL) == .youtube(videoId: "dQw4w9WgXcQ"))

    let mobileWatchURL = try #require(URL(string: "https://m.youtube.com/watch?list=PL123&v=abc_123-XYZ"))
    #expect(ExternalMediaType.detect(from: mobileWatchURL) == .youtube(videoId: "abc_123-XYZ"))

    let shortsURL = try #require(URL(string: "https://www.youtube.com/shorts/dQw4w9WgXcQ?feature=share"))
    #expect(ExternalMediaType.detect(from: shortsURL) == .youtubeShorts(videoId: "dQw4w9WgXcQ"))

    let shortLinkURL = try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ?si=token"))
    #expect(ExternalMediaType.detect(from: shortLinkURL) == .youtube(videoId: "dQw4w9WgXcQ"))
  }

  @Test("Spoofed host substrings and non-HTTP schemes are rejected", arguments: [
    "https://evil-youtube.com/watch?v=dQw4w9WgXcQ",
    "https://youtube.com.attacker.example/watch?v=dQw4w9WgXcQ",
    "https://notyoutu.be/dQw4w9WgXcQ",
    "https://vimeo.com.evil.example/12345678",
    "https://fake-spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
    "https://evil-soundcloud.com/artist/track",
    "https://notbandcamp.com/track/demo",
    "javascript://youtube.com/watch?v=dQw4w9WgXcQ",
    "file://youtube.com/watch?v=dQw4w9WgXcQ",
    "catbird://youtube.com/watch?v=dQw4w9WgXcQ",
    "data:text/html,https://youtube.com/watch?v=dQw4w9WgXcQ"
  ])
  func rejectsSpoofedHostsAndSchemes(_ raw: String) throws {
    let url = try #require(URL(string: raw))
    #expect(ExternalMediaType.detect(from: url) == nil)
  }

  @Test("Script injection and malformed YouTube IDs fail validation", arguments: [
    "https://www.youtube.com/watch?v=dQw4w9WgXcQ');alert(1)//",
    "https://www.youtube.com/watch?v=dQw4w9WgXcQ%27%29%3Balert%281%29",
    "https://www.youtube.com/shorts/short",
    "https://www.youtube.com/shorts/tooLongVideoId12345",
    "https://youtu.be/abc%27def%3Cscript%3E",
    "https://youtu.be/dQw4w9WgXcQ/extra",
    "https://www.youtube.com/watch?v=dQw4w9WgXc!"
  ])
  func rejectsMalformedYouTubeIDs(_ raw: String) throws {
    let url = try #require(URL(string: raw))
    #expect(ExternalMediaType.detect(from: url) == nil)
  }

  @Test("YouTube player HTML validates videoId, adds CSP, and avoids inline script interpolation")
  func youtubePlayerHTMLHardening() throws {
    let html = try #require(EmbeddedMediaWebView.youtubePlayerHTML(videoId: "dQw4w9WgXcQ"))
    #expect(html.contains("Content-Security-Policy"))
    #expect(html.contains("data-video-id=\"dQw4w9WgXcQ\""))
    #expect(html.contains("playerEl.dataset.videoId"))
    #expect(!html.contains("videoId:'dQw4w9WgXcQ'"))

    #expect(EmbeddedMediaWebView.youtubePlayerHTML(videoId: "bad'payload") == nil)
    #expect(EmbeddedMediaWebView.youtubePlayerHTML(videoId: "short") == nil)
    #expect(EmbeddedMediaWebView.youtubePlayerHTML(videoId: "<script>alert(1)</script>") == nil)
  }

  @Test("Malformed provider identifiers are rejected by detect and buildEmbedURL")
  func rejectsMalformedProviderIDs() throws {
    let badTwitch = try #require(URL(string: "https://twitch.tv/channel%22%3E%3Cscript%3E"))
    #expect(ExternalMediaType.detect(from: badTwitch) == nil)

    let badSpotify = try #require(URL(string: "https://open.spotify.com/track/abc..def"))
    #expect(ExternalMediaType.detect(from: badSpotify) == nil)

    let badAppleMusic = try #require(URL(string: "https://music.apple.com/us/song/name/..%2Fadmin"))
    #expect(ExternalMediaType.detect(from: badAppleMusic) == nil)

    // Directly constructed invalid enum values must return nil instead of force-unwrapping.
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .youtube(videoId: "not valid id'")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .vimeo(videoId: "../evil")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .twitch(channelOrVideo: "videos/abc")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .spotify(contentType: .track, contentId: "a/b")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .appleMusic(contentType: .song, contentId: "../123")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .soundcloud(trackUrl: "javascript:alert(1)")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .bandcamp(url: "file:///etc/passwd")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .giphy(gifId: "bad id!")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .tenor(gifId: "bad/id")) == nil)
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: .flickr(photoId: "bad?id")) == nil)
  }

  @Test("Valid non-YouTube providers produce expected safe embed URLs")
  func validOtherProviderEmbedURLs() throws {
    let vimeoURL = try #require(URL(string: "https://vimeo.com/12345678"))
    let vimeo = try #require(ExternalMediaType.detect(from: vimeoURL))
    #expect(vimeo == .vimeo(videoId: "12345678"))
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: vimeo)?.absoluteString == "https://player.vimeo.com/video/12345678")

    let twitchURL = try #require(URL(string: "https://www.twitch.tv/videos/987654321"))
    let twitchVideo = try #require(ExternalMediaType.detect(from: twitchURL))
    #expect(twitchVideo == .twitch(channelOrVideo: "videos/987654321"))
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: twitchVideo)?.absoluteString == "https://player.twitch.tv/?video=987654321&parent=catbird.app")

    let spotifyURL = try #require(URL(string: "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT"))
    let spotify = try #require(ExternalMediaType.detect(from: spotifyURL))
    #expect(spotify == .spotify(contentType: .track, contentId: "4cOdK2wGLETKBW3PvgPWqT"))
    #expect(EmbeddedMediaWebView.buildEmbedURL(for: spotify)?.absoluteString == "https://open.spotify.com/embed/track/4cOdK2wGLETKBW3PvgPWqT")

    let bandcampURL = try #require(URL(string: "https://artist.bandcamp.com/track/my-track"))
    let bandcamp = try #require(ExternalMediaType.detect(from: bandcampURL))
    let bandcampEmbed = try #require(EmbeddedMediaWebView.buildEmbedURL(for: bandcamp))
    #expect(bandcampEmbed.host == "bandcamp.com")
    #expect(bandcampEmbed.absoluteString.contains("EmbeddedPlayer/url="))
  }

  // MARK: - URLSchemePolicy & WebView/ProfileHeader scheme enforcement (Stitch a3983055 / f229c1ba)

  @Test("URLSchemePolicy.isValidatedWebURL accepts http/https with host and rejects unsafe or oversized URLs")
  func urlSchemePolicyValidatedWebURL() throws {
    #expect(URLSchemePolicy.isValidatedWebURL(try #require(URL(string: "https://example.com/path?a=1"))))
    #expect(URLSchemePolicy.isValidatedWebURL(try #require(URL(string: "HTTP://example.com:8080/ok"))))

    let disallowed = [
      "https:///missing-host",
      "catbird://oauth/callback?code=123",
      "blue.catbird://e2e/reset",
      "bluesky://profile/alice.bsky.social",
      "tel:+15551234567",
      "mailto:user@example.com",
      "sms:+15551234567",
      "file:///etc/passwd",
      "smb://fileserver/share",
      "javascript:alert(1)",
      "data:text/html,<h1>x</h1>",
      "about:blank"
    ]
    for raw in disallowed {
      let url = try #require(URL(string: raw))
      #expect(!URLSchemePolicy.isValidatedWebURL(url), "Expected \(raw) to be rejected")
    }

    let oversized = "https://example.com/" + String(repeating: "a", count: URLSchemePolicy.maxWebURLLength)
    #expect(URLSchemePolicy.validatedWebURL(from: oversized) == nil)
  }

  @Test("ExternalMediaWebView navigation policy cancels all disallowed schemes across frame, link, popup, and error taps", arguments: [
    "catbird://oauth/callback?code=1",
    "blue.catbird://e2e/cmd",
    "bluesky://profile/alice.bsky.social",
    "tel:+15551234567",
    "mailto:test@example.com",
    "sms:+15551234567",
    "file:///tmp/secret",
    "smb://nas/share",
    "javascript:alert(1)",
    "data:text/html,hi"
  ])
  func webViewNavigationCancelsDisallowedSchemes(_ raw: String) throws {
    let url = try #require(URL(string: raw))
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: url, isMainFrame: true, navigationType: .other) == .cancel)
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: url, isMainFrame: false, navigationType: .other) == .cancel)
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: url, isMainFrame: true, navigationType: .linkActivated) == .cancel)
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: url, isMainFrame: false, navigationType: .linkActivated) == .cancel)
    #expect(ExternalMediaWebViewNavigationPolicy.decidePopup(url: url) == .cancel)
    #expect(!ExternalMediaWebViewNavigationPolicy.shouldOpenErrorFallbackURL(url))
  }

  @Test("ExternalMediaWebView navigation policy allows web/about frames and opens validated links/popups externally")
  func webViewNavigationAllowsValidWebAndAboutFrames() throws {
    let httpsURL = try #require(URL(string: "https://www.youtube.com/embed/dQw4w9WgXcQ"))
    let httpURL = try #require(URL(string: "http://example.com/article"))
    let aboutBlank = try #require(URL(string: "about:blank"))
    let aboutSrcdoc = try #require(URL(string: "about:srcdoc"))

    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: httpsURL, isMainFrame: true, navigationType: .other) == .allowInWebView)
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: httpURL, isMainFrame: false, navigationType: .other) == .allowInWebView)
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: aboutBlank, isMainFrame: true, navigationType: .other) == .allowInWebView)
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: aboutSrcdoc, isMainFrame: false, navigationType: .other) == .allowInWebView)

    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: httpsURL, isMainFrame: true, navigationType: .linkActivated) == .openInSystemBrowser(httpsURL))
    #expect(ExternalMediaWebViewNavigationPolicy.decideNavigation(url: aboutBlank, isMainFrame: true, navigationType: .linkActivated) == .cancel)
    #expect(ExternalMediaWebViewNavigationPolicy.decidePopup(url: httpsURL) == .openInSystemBrowser(httpsURL))
    #expect(ExternalMediaWebViewNavigationPolicy.decidePopup(url: aboutBlank) == .cancel)
    #expect(ExternalMediaWebViewNavigationPolicy.shouldOpenErrorFallbackURL(httpsURL))
    #expect(!ExternalMediaWebViewNavigationPolicy.shouldOpenErrorFallbackURL(aboutBlank))
  }

  @Test("ProfileHeader rejects non-web website schemes and accepts valid web URLs")
  func profileHeaderWebsiteValidation() {
    #expect(ProfileHeader.validatedWebsiteURL(from: "https://catbird.blue")?.absoluteString == "https://catbird.blue")
    #expect(ProfileHeader.validatedWebsiteURL(from: "http://example.com/about")?.absoluteString == "http://example.com/about")
    #expect(ProfileHeader.validatedWebsiteURL(from: "catbird://oauth/callback") == nil)
    #expect(ProfileHeader.validatedWebsiteURL(from: "bluesky://profile/alice.bsky.social") == nil)
    #expect(ProfileHeader.validatedWebsiteURL(from: "tel:+15551234567") == nil)
    #expect(ProfileHeader.validatedWebsiteURL(from: "javascript:alert(1)") == nil)
    #expect(ProfileHeader.validatedWebsiteURL(from: "file:///etc/passwd") == nil)
    #expect(ProfileHeader.validatedWebsiteURL(from: "") == nil)
    #expect(ProfileHeader.validatedWebsiteURL(from: nil) == nil)
  }
}
