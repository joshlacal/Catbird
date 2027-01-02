import CatbirdShared
import Foundation
import Testing

@testable import Catbird

@Suite("Channel screen mentions")
struct ChannelScreenMentionTests {
  private let roster: ChatMentionLinking.Roster = [
    "alice.bsky.social": "did:plc:alice",
    "bob.dev": "did:plc:bob"
  ]

  private func mentioned(_ text: String) -> [String] {
    ChatMentionLinking.mentions(in: text, roster: roster).map { String(text[$0.range]) }
  }

  @Test("Known handles are found at boundaries, whatever their case")
  func knownHandles() {
    #expect(mentioned("@alice.bsky.social hi") == ["@alice.bsky.social"])
    #expect(mentioned("hi (@Bob.dev) and\n@alice.bsky.social") == ["@Bob.dev", "@alice.bsky.social"])
    #expect(mentioned("hi @carol.dev").isEmpty)
  }

  @Test("Trailing punctuation is not part of the handle")
  func trailingPunctuation() {
    #expect(mentioned("ask @bob.dev.") == ["@bob.dev"])
    #expect(mentioned("@bob.dev, @bob.dev! @bob.dev? @bob.dev: @bob.dev...").count == 5)
    #expect(mentioned("@bob.dev's turn") == ["@bob.dev"])
  }

  @Test("Email addresses, URLs and longer words are not mentions")
  func notMentions() {
    #expect(mentioned("mail alice@bob.dev").isEmpty)
    #expect(mentioned("https://example.com/@bob.dev").isEmpty)
    #expect(mentioned("https://example.com/?to=@bob.dev").isEmpty)
    #expect(mentioned("@bob.developer").isEmpty)
    #expect(mentioned("@bob.dev_2").isEmpty)
    #expect(mentioned("@ bob.dev @").isEmpty)
  }

  @Test("A mention links to the profile and leaves other links alone")
  func linking() throws {
    let text = "hey @alice.bsky.social see https://example.com/page"
    let linked = ChatMentionLinking.linking(
      ChatTextRenderer.attributedString(for: text), text: text, roster: roster)
    let links = Set(linked.runs.compactMap(\.link))
    let mention = try #require(links.first(where: ChatMentionLinking.isMentionURL))
    let encoded = String(mention.absoluteString.dropFirst("mention://".count))
    #expect(encoded.removingPercentEncoding == "did:plc:alice")
    #expect(links.count == 2)
  }

  @Test("A handle inside a longer link stays part of that link")
  func handleInsideLongerLink() throws {
    let text = "@bob.dev/notes"
    var attributed = AttributedString(text)
    let web = try #require(URL(string: "https://bob.dev/notes"))
    let start = attributed.index(afterCharacter: attributed.startIndex)
    attributed[start..<attributed.endIndex].link = web
    let linked = ChatMentionLinking.linking(attributed, text: text, roster: roster)
    #expect(!linked.runs.compactMap(\.link).contains(where: ChatMentionLinking.isMentionURL))
  }
}
