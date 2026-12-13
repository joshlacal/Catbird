//
//  ChatSmartReplyContextTests.swift
//  CatbirdTests
//

import Foundation
import Testing
@testable import Catbird

struct ChatSmartReplyContextTests {
  private struct TestMessage: UnifiedChatMessage {
    var id: String
    var text: String
    var senderID: String
    var senderDisplayName: String?
    var senderAvatarURL: URL?
    var sentAt: Date
    var isFromCurrentUser: Bool
    var reactions: [UnifiedReaction] = []
    var embed: UnifiedEmbed?
    var sendState: MessageSendState = .sent
    var replyContext: UnifiedMessageReplyContext?
    var isTombstone: Bool = false
    var isSystemMessage: Bool = false
    var systemEvent: UnifiedSystemEvent?
    var systemGroupEvents: [UnifiedSystemEvent]?
    var isSystemGroup: Bool = false
    var isExpanded: Bool = false
    var hasReadableContent: Bool = true
  }

  private static let me = "did:plc:me"
  private static let alice = "did:plc:alice"
  private static let conversation = ChatSmartReplyConversation(threadID: "convo-1", selfIDs: [me])

  private static func message(
    _ id: String,
    _ text: String,
    from sender: String = alice,
    name: String? = "Alice",
    minute: Int
  ) -> TestMessage {
    TestMessage(
      id: id,
      text: text,
      senderID: sender,
      senderDisplayName: name,
      sentAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute * 60)),
      isFromCurrentUser: sender == me
    )
  }

  @Test("Entries keep transcript order and mark who sent them")
  func entriesKeepOrderAndSender() {
    let messages = [
      Self.message("1", "Are you coming tonight?", minute: 0),
      Self.message("2", "Maybe, what time?", from: Self.me, name: "Me", minute: 1),
      Self.message("3", "Around 8", minute: 2),
    ]
    let snapshot = ChatSmartReplyContextBuilder.snapshot(for: Self.conversation, messages: messages)

    #expect(snapshot.threadID == "convo-1")
    #expect(snapshot.entries.map(\.id) == ["1", "2", "3"])
    #expect(snapshot.entries.map(\.isFromSelf) == [false, true, false])
    #expect(snapshot.selfIDs == [Self.me])
    #expect(snapshot.otherParticipantIDs == [Self.alice])
    #expect(snapshot.replyRecipientIDs == [Self.alice])
    #expect(snapshot.participantNames[Self.alice] == "Alice")
    #expect(snapshot.recipientIDs(of: snapshot.entries[0]) == [Self.me])
    #expect(snapshot.recipientIDs(of: snapshot.entries[1]) == [Self.alice])
  }

  @Test("Only readable text goes to the keyboard")
  func skipsMessagesWithoutReadableText() {
    var system = Self.message("system", "Alice joined", minute: 0)
    system.isSystemMessage = true
    var group = Self.message("group", "3 chat updates", minute: 1)
    group.isSystemGroup = true
    var deleted = Self.message("deleted", "gone", minute: 2)
    deleted.isTombstone = true
    var failed = Self.message("failed", "didn't send", from: Self.me, minute: 3)
    failed.sendState = .failed("network")
    var unreadable = Self.message("unreadable", "Message could not be decrypted", minute: 4)
    unreadable.hasReadableContent = false
    let attachmentOnly = Self.message("photo", "   \n", minute: 5)
    let readable = Self.message("text", "  See you there  ", minute: 6)

    let snapshot = ChatSmartReplyContextBuilder.snapshot(
      for: Self.conversation,
      messages: [system, group, deleted, failed, unreadable, attachmentOnly, readable]
    )

    #expect(snapshot.entries.map(\.id) == ["text"])
    #expect(snapshot.entries.first?.text == "See you there")
  }

  @Test("Only the newest messages are kept, and long ones are cut")
  func capsEntryCountAndLength() {
    let total = ChatSmartReplyContextBuilder.maximumEntries + 5
    var messages = (0..<total).map { Self.message("m\($0)", "Message \($0)", minute: $0) }
    let long = String(repeating: "a", count: ChatSmartReplyContextBuilder.maximumEntryLength + 50)
    messages.append(Self.message("long", long, minute: total))

    let snapshot = ChatSmartReplyContextBuilder.snapshot(for: Self.conversation, messages: messages)

    #expect(snapshot.entries.count == ChatSmartReplyContextBuilder.maximumEntries)
    #expect(snapshot.entries.last?.id == "long")
    #expect(snapshot.entries.last?.text.count == ChatSmartReplyContextBuilder.maximumEntryLength)
    #expect(snapshot.entries.first?.id == "m\(total - ChatSmartReplyContextBuilder.maximumEntries + 1)")
  }

  @Test("A sender the transcript marks as the current user counts as self")
  func currentUserDeviceIdentityCountsAsSelf() {
    let deviceIdentity = "did:plc:me#device-2"
    var own = Self.message("1", "On my way", from: deviceIdentity, name: nil, minute: 0)
    own.isFromCurrentUser = true
    let snapshot = ChatSmartReplyContextBuilder.snapshot(
      for: Self.conversation,
      messages: [own, Self.message("2", "Great", minute: 1)]
    )

    #expect(snapshot.selfIDs == [Self.me, deviceIdentity])
    #expect(snapshot.otherParticipantIDs == [Self.alice])
    #expect(snapshot.entries.first?.isFromSelf == true)
  }

  @Test("Replies go to the last other person who wrote")
  func replyGoesToLastOtherSender() {
    let bob = "did:plc:bob"
    let messages = [
      Self.message("1", "Hi all", minute: 0),
      Self.message("2", "Hey", from: bob, name: "Bob", minute: 1),
      Self.message("3", "Hello", from: Self.me, name: nil, minute: 2),
    ]
    let snapshot = ChatSmartReplyContextBuilder.snapshot(for: Self.conversation, messages: messages)

    #expect(snapshot.otherParticipantIDs == [Self.alice, bob])
    #expect(snapshot.replyRecipientIDs == [bob])
    #expect(snapshot.recipientIDs(of: snapshot.entries[1]) == [Self.me, Self.alice])
  }

  @Test("A reply carries the message it answers")
  func replyKeepsReferencedMessage() {
    var reply = Self.message("2", "Yes", minute: 1)
    reply.replyContext = UnifiedMessageReplyContext(
      kind: .message(id: "1", senderDID: Self.me, senderDisplayName: nil, text: "Lunch?"),
      referencedMessageID: "1",
      senderDisplayName: nil,
      previewText: "Lunch?",
      isTappable: true
    )
    let snapshot = ChatSmartReplyContextBuilder.snapshot(
      for: Self.conversation,
      messages: [Self.message("1", "Lunch?", from: Self.me, minute: 0), reply]
    )

    #expect(snapshot.entries.last?.replyToID == "1")
  }

  @Test("An encrypted message that failed to decrypt has no readable content")
  func undecryptedMLSMessageIsNotReadable() {
    let failed = MLSMessageAdapter(
      id: "m1",
      text: "Unable to decrypt",
      senderDID: Self.alice,
      currentUserDID: Self.me,
      sentAt: Date(timeIntervalSince1970: 1_800_000_000),
      processingError: "decryption failed"
    )
    let decrypted = MLSMessageAdapter(
      id: "m2",
      text: "Hello",
      senderDID: Self.alice,
      currentUserDID: Self.me,
      sentAt: Date(timeIntervalSince1970: 1_800_000_060)
    )

    #expect(!failed.hasReadableContent)
    #expect(decrypted.hasReadableContent)
    #expect(ChatSmartReplyContextBuilder.suggestionText(for: failed) == nil)
    #expect(ChatSmartReplyContextBuilder.suggestionText(for: decrypted) == "Hello")
  }

  @Test("Smart Reply in encrypted chats is off until turned on per account and ignores legacy global key")
  func encryptedChatsPreferenceDefaultsOff() throws {
    let suiteName = "ChatSmartReplyContextTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let accountA = "did:plc:account-a"
    let accountB = "did:plc:account-b"

    // Legacy global key must not grant consent to any account.
    defaults.set(true, forKey: ChatSmartReplyPreference.encryptedChatsKey)
    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: defaults))
    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: accountB, in: defaults))
    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: "", in: defaults))

    // One-time legacy migration removes the unscoped global key.
    LegacySmartReplyPreferenceMigration.runIfNeeded(defaults: defaults)
    #expect(defaults.object(forKey: ChatSmartReplyPreference.encryptedChatsKey) == nil)
    #expect(defaults.bool(forKey: LegacySmartReplyPreferenceMigration.completedDefaultsKey))

    // Enabling for Account A leaves Account B off.
    ChatSmartReplyPreference.setAllowsEncryptedChats(true, for: accountA, in: defaults)
    #expect(ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: defaults))
    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: accountB, in: defaults))

    // Clearing Account A does not affect Account B.
    ChatSmartReplyPreference.setAllowsEncryptedChats(true, for: accountB, in: defaults)
    ChatSmartReplyPreference.clear(for: accountA, in: defaults)
    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: defaults))
    #expect(ChatSmartReplyPreference.allowsEncryptedChats(for: accountB, in: defaults))
  }
}
