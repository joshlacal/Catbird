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

  @Test("A mention links to the profile in place of the domain link")
  func linking() throws {
    let text = "hey @alice.bsky.social see bob.dev"
    let linked = ChatMentionLinking.linking(
      ChatTextRenderer.attributedString(for: text), text: text, roster: roster)
    let links = linked.runs.compactMap(\.link)
    let mention = try #require(links.first(where: ChatMentionLinking.isMentionURL))
    let encoded = String(mention.absoluteString.dropFirst("mention://".count))
    #expect(encoded.removingPercentEncoding == "did:plc:alice")
    #expect(links.count == 2)
  }

  @Test("A domain followed by a path stays a web link")
  func domainWithPath() {
    let text = "@bob.dev/notes"
    let linked = ChatMentionLinking.linking(
      ChatTextRenderer.attributedString(for: text), text: text, roster: roster)
    #expect(!linked.runs.compactMap(\.link).contains(where: ChatMentionLinking.isMentionURL))
  }
}

@Suite("Channel screen notification titles")
struct ChannelScreenPushTitleTests {
  private let channel = ChannelPushName(channel: "design", workspace: "Catbird")

  @Test("A channel is titled by name, with the sender and workspace below")
  func channelHeading() {
    let heading = ChatPushHeading.make(senderName: "Alice", groupTitle: "Group", channel: channel)
    #expect(heading.title == "#design")
    #expect(heading.subtitle == "Alice · Catbird")
    #expect(heading.groupName == "#design · Catbird")
    #expect(
      ChatPushHeading.make(senderName: nil, groupTitle: nil, channel: channel).subtitle == "Catbird")
  }

  @Test("Direct messages and groups are unchanged")
  func directAndGroup() {
    let direct = ChatPushHeading.make(senderName: "Alice", groupTitle: nil, channel: nil)
    #expect(direct == ChatPushHeading.make(senderName: "Alice", groupTitle: nil, channel: nil))
    #expect(direct.title == "Alice")
    #expect(direct.subtitle == nil)
    #expect(direct.groupName == nil)
    let group = ChatPushHeading.make(senderName: "Alice", groupTitle: "Friends", channel: nil)
    #expect(group.title == "Friends")
    #expect(group.subtitle == "Alice")
    #expect(group.groupName == "Friends")
  }

  @Test("Cached names are scoped to one account")
  func cacheScope() throws {
    let suite = "ChannelScreenPushTitleTests"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    ChannelPushNameCache.replace(["ABC": channel], accountDID: "did:plc:me", defaults: defaults)
    #expect(
      ChannelPushNameCache.name(
        conversationID: "abc", accountDID: "did:plc:me#device", defaults: defaults) == channel)
    #expect(
      ChannelPushNameCache.name(
        conversationID: "abc", accountDID: "did:plc:other", defaults: defaults) == nil)
    ChannelPushNameCache.remove(accountDID: "did:plc:me", defaults: defaults)
    #expect(
      ChannelPushNameCache.name(
        conversationID: "abc", accountDID: "did:plc:me", defaults: defaults) == nil)
  }
}

@Suite("Channel screen wording")
struct ChannelScreenWordingTests {
  @Test("The roster counts accounts, not devices, and is unknown until loaded")
  func rosterCount() {
    #expect(MLSChannelCopy.rosterCount(memberDIDs: []) == nil)
    #expect(
      MLSChannelCopy.rosterCount(
        memberDIDs: ["did:plc:a#one", "did:plc:a#two", "did:plc:b#one"]) == 2)
  }
}
