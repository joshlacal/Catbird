import Foundation
import Testing

@testable import Catbird

@Suite("URLCardService & Composer URL Sanitization")
struct URLCardServiceTests {
  // MARK: - Encrypted Invite Link Rejection

  @Test("Rejects encrypted MLS invite links across all supported hosts and schemes")
  func rejectsEncryptedInviteLinks() {
    let blockedURLs = [
      "https://catbird.blue/join#o2FpUAAAAAAAAAAAAAAAAAAAAABhaxhA1234567890abcdef",
      "https://catmos.catbird.blue/join#o2FpUAAAAAAAAAAAAAAAAAAAAABhaxhA1234567890abcdef",
      "blue.catbird://join#o2FpUAAAAAAAAAAAAAAAAAAAAABhaxhA1234567890abcdef",
      "https://catbird.blue/join",
      "https://catbird.blue/join/",
      "https://CATBIRD.BLUE/JOIN#secretPayload",
      "http://catbird.blue/join#secretPayload",
      "https://catmos.catbird.blue/join?ref=share#secretPayload",
      "https://catbird.blue/join/extra#secretPayload",
      "blue.catbird://join"
    ]

    for urlString in blockedURLs {
      #expect(URLCardService.isEncryptedInviteURL(urlString), "Expected invite detection for \(urlString)")
      #expect(URLCardService.makeExtractRequestURL(for: urlString) == nil, "Expected nil request for \(urlString)")
      #expect(!PostComposerViewModel.isEligibleForURLCard(urlString), "Expected composer to block \(urlString)")
    }
  }

  @Test("fetchURLCard throws URLError.badURL for encrypted invite links without making a network request")
  func fetchURLCardRejectsEncryptedInvite() async {
    let inviteURL = "https://catbird.blue/join#secretInviteFragmentPayload12345"

    do {
      _ = try await URLCardService.fetchURLCard(for: inviteURL)
      Issue.record("Expected URLCardService.fetchURLCard to throw for encrypted invite URL")
    } catch let error as URLError {
      #expect(error.code == .badURL)
    } catch {
      Issue.record("Unexpected error type: \(error)")
    }
  }

  @Test("Rejects non-HTTP(S) schemes")
  func rejectsNonHTTPSchemes() {
    let nonHTTPURLs = [
      "javascript:alert(1)",
      "file:///etc/passwd",
      "mailto:user@example.com",
      "ftp://example.com/resource",
      "bluesky://intent/compose?text=hi"
    ]

    for urlString in nonHTTPURLs {
      #expect(URLCardService.makeExtractRequestURL(for: urlString) == nil, "Expected nil request for \(urlString)")
      #expect(!PostComposerViewModel.isEligibleForURLCard(urlString))
    }
  }

  @Test("Allows non-invite pages on catbird.blue")
  func allowsNonInviteCatbirdPages() {
    let allowedURLs = [
      "https://catbird.blue/",
      "https://catbird.blue/about",
      "https://catbird.blue/joining"
    ]

    for urlString in allowedURLs {
      #expect(!URLCardService.isEncryptedInviteURL(urlString))
      #expect(URLCardService.makeExtractRequestURL(for: urlString) != nil)
      #expect(PostComposerViewModel.isEligibleForURLCard(urlString))
    }
  }

  // MARK: - Fragment Stripping & Safe Query Encoding

  @Test("Strips URL fragments before constructing cardyb extract request")
  func stripsURLFragments() throws {
    let input = "https://example.com/articles/swift#secret-anchor"
    let requestURL = try #require(URLCardService.makeExtractRequestURL(for: input))

    #expect(requestURL.scheme == "https")
    #expect(requestURL.host == "cardyb.bsky.app")
    #expect(requestURL.path == "/v1/extract")
    #expect(!requestURL.absoluteString.contains("secret-anchor"))
    #expect(!requestURL.absoluteString.contains("%23"))

    let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
    let queryItems = try #require(components.queryItems)
    #expect(queryItems.count == 1)
    #expect(queryItems[0].name == "url")
    #expect(queryItems[0].value == "https://example.com/articles/swift")
  }

  @Test("Safely encodes &, =, and + in query parameters without injecting extra cardyb keys")
  func encodesSpecialQueryCharacters() throws {
    let input = "https://example.com/search?q=swift+concurrency&filter=a=b&tag=c%2B%2B#frag-secret"
    let requestURL = try #require(URLCardService.makeExtractRequestURL(for: input))

    let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
    let queryItems = try #require(components.queryItems)

    // Only the single "url" query key should exist on cardyb.bsky.app.
    #expect(queryItems.count == 1)
    #expect(queryItems[0].name == "url")
    #expect(queryItems[0].value == "https://example.com/search?q=swift+concurrency&filter=a=b&tag=c%2B%2B")

    // Verify raw percent-encoded query encodes &, =, and + in the value and omits the fragment.
    let encodedQuery = try #require(components.percentEncodedQuery)
    #expect(encodedQuery.hasPrefix("url="))
    let encodedValue = String(encodedQuery.dropFirst(4))
    #expect(!encodedValue.contains("+"))
    #expect(!encodedValue.contains("&"))
    #expect(!encodedValue.contains("="))
    #expect(!encodedValue.contains("frag-secret"))
    #expect(encodedValue.contains("%2B"))
    #expect(encodedValue.contains("%26"))
    #expect(encodedValue.contains("%3D"))
  }

  // MARK: - Composer Eligibility & Log Fragment Redaction

  @Test("Skips encrypted invite links so a following normal link can still produce a card")
  func skipsInviteLinkForFollowingNormalLink() {
    let invite = "https://catbird.blue/join#o2FpUAAAAAAAAAAAAAAAAAAAAABhaxhA1234567890abcdef"
    let normal = "https://example.com/post?a=1&b=2"

    #expect(PostComposerViewModel.firstEligibleEmbedURL(from: [invite]) == nil)
    #expect(PostComposerViewModel.firstEligibleEmbedURL(from: [invite, normal]) == normal)
    #expect(PostComposerViewModel.firstEligibleEmbedURL(from: [normal, invite]) == normal)
  }

  @Test("Redacts URL fragments from composer log strings")
  func redactsFragmentsInComposerLogs() {
    #expect(
      PostComposerViewModel.redactedURLForLogging("https://catbird.blue/join#topSecretKeyMaterial")
        == "https://catbird.blue/join"
    )
    #expect(
      PostComposerViewModel.redactedURLForLogging("https://example.com/path?a=1&b=2#section-3")
        == "https://example.com/path?a=1&b=2"
    )
    #expect(
      PostComposerViewModel.redactedURLForLogging("https://example.com/path#")
        == "https://example.com/path"
    )
    #expect(
      PostComposerViewModel.redactedURLForLogging("https://example.com/path?a=1")
        == "https://example.com/path?a=1"
    )
    // Foundation can parse a relative path with spaces by percent-encoding it.
    let relative = PostComposerViewModel.redactedURLForLogging("not a valid url #secret")
    #expect(relative.removingPercentEncoding == "not a valid url ")

    // An unclosed IPv6 literal forces the raw-string fallback.
    let malformed = "https://[invalid#secret"
    #expect(URLComponents(string: malformed) == nil)
    #expect(PostComposerViewModel.redactedURLForLogging(malformed) == "https://[invalid")
  }
}
