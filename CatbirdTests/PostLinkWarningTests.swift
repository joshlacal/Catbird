import Foundation
import Testing

@testable import Catbird

@Suite("Displayed post links")
struct PostLinkWarningTests {
  @Test("Matching hosts are case insensitive and allow shortened paths")
  func matchingHosts() throws {
    let destination = try #require(URL(string: "https://ExAmPle.org/articles/something-long?a=1"))
    for label in ["example.org", "example.org/articles/…", "https://EXAMPLE.ORG/other"] {
      #expect(PostLinkWarning(url: destination, label: label) == nil)
    }
  }

  @Test("External destinations require visible, matching hosts")
  func mismatches() throws {
    let destination = try #require(URL(string: "https://example.org/actual"))
    for label in [
      "", "read this", "example.org other", "example.or", "https://other.org", "example.org.evil.test",
      "bsky.app@example.org", "example.org\u{202E}"
    ] {
      let warning = try #require(PostLinkWarning(url: destination, label: label))
      #expect(warning.host == "example.org")
      #expect(warning.url == destination)
      #expect(warning.message.contains(destination.absoluteString))
    }
  }

  @Test("A trusted site cannot impersonate another website and lookalike hosts are external")
  func internalLinks() throws {
    let internalLink = try #require(URL(string: "https://bsky.app/profile/bob.test"))
    #expect(PostLinkWarning(url: internalLink, label: "my post") == nil)
    #expect(PostLinkWarning(url: internalLink, label: "example.org") != nil)
    #expect(PostLinkWarning(url: internalLink, label: "https://example.org") != nil)
    for raw in ["https://bsky.app.other.test/", "https://bsky.app@other.test/"] {
      let destination = try #require(URL(string: raw))
      #expect(PostLinkWarning(url: destination, label: "my post")?.host == destination.host)
      #expect(PostLinkWarning(url: destination, label: "bsky.app") != nil)
    }
    for raw in ["tag://news", "mention://bob"] {
      let destination = try #require(URL(string: raw))
      #expect(PostLinkWarning(url: destination, label: "example.org") == nil)
    }
  }

  @Test("Warnings do not announce credentials or encrypted invite fragments")
  func protectsSecrets() throws {
    let url = try #require(URL(string: "https://user:password@example.org/join#secret"))
    let warning = try #require(PostLinkWarning(url: url, label: "example.org"))
    #expect(warning.message.contains("https://example.org/join"))
    #expect(!warning.message.contains("password"))
    #expect(!warning.message.contains("secret"))
    #expect(warning.url == url)
  }

  @Test("SwiftUI checks every run for the tapped destination")
  func repeatedURL() throws {
    let destination = try #require(URL(string: "https://example.org/actual"))
    var label = AttributedString("example.org")
    label.link = destination
    #expect(PostLinkWarning.warning(for: destination, in: label) == nil)
    var misleading = AttributedString("example.com")
    misleading.link = destination
    label += AttributedString(" or ")
    label += misleading
    #expect(PostLinkWarning.warning(for: destination, in: label)?.host == "example.org")
  }
}
