import Foundation
import SwiftUI
import Testing
@testable import Catbird

/// Run grouping, timestamp separators, the status-line owner, grouped corners,
/// the bubble width rule and the row signature. Pure logic; no views are hosted.
struct ChatBubbleGroupingTests {
  private struct Message: UnifiedChatMessage {
    var id: String
    var diffableID: String
    var text: String = "Hello"
    var senderID: String
    var senderDisplayName: String?
    var senderAvatarURL: URL?
    var sentAt: Date
    var isFromCurrentUser: Bool
    var reactions: [UnifiedReaction] = []
    var embed: UnifiedEmbed?
    var sendState: MessageSendState = .sent
    var isTombstone: Bool = false
    var isSystemMessage: Bool = false
    var isSystemGroup: Bool = false
    var replyContext: UnifiedMessageReplyContext?

    init(_ id: String, me: Bool = false, sender: String? = nil, at minute: Double,
         diffableID: String? = nil) {
      self.id = id
      self.diffableID = diffableID ?? id
      self.senderID = sender ?? (me ? "did:plc:me" : "did:plc:peer")
      self.isFromCurrentUser = me
      self.sentAt = ChatBubbleGroupingTests.base.addingTimeInterval(minute * 60)
    }
  }

  /// 10:00 UTC on a Friday, so a day boundary is hours away either side.
  static let base = Date(timeIntervalSince1970: 1_780_048_800)

  private static var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }

  private func plan(_ messages: [Message]) -> ChatTranscriptPlan {
    let calendar = Self.utc
    return ChatTranscriptPlan.build(messages: messages) { calendar.startOfDay(for: $0) }
  }

  // MARK: Runs

  @Test("Runs of one, two and three messages get single, first/last and first/middle/last")
  func runPositions() {
    let messages = [
      Message("a1", at: 0),
      Message("b1", me: true, at: 1), Message("b2", me: true, at: 1),
      Message("c1", at: 2), Message("c2", at: 2), Message("c3", at: 3)
    ]
    let plan = plan(messages)
    #expect(plan.position(for: "a1") == .single)
    #expect(plan.position(for: "b1") == .first)
    #expect(plan.position(for: "b2") == .last)
    #expect(plan.position(for: "c1") == .first)
    #expect(plan.position(for: "c2") == .middle)
    #expect(plan.position(for: "c3") == .last)
  }

  @Test("A different sender on the same side starts a new run")
  func senderChangeBreaksRun() {
    let plan = plan([
      Message("a", sender: "did:plc:ava", at: 0),
      Message("b", sender: "did:plc:ben", at: 0)
    ])
    #expect(plan.position(for: "a") == .single)
    #expect(plan.position(for: "b") == .single)
  }

  @Test("System events, history boundaries and tombstones stand alone and break runs on both sides")
  func runBreakers() {
    var system = Message("s", at: 1)
    system.isSystemMessage = true
    var group = Message("g", at: 3)
    group.isSystemGroup = true
    var tombstone = Message("t", at: 5)
    tombstone.isTombstone = true
    let plan = plan([
      Message("a", at: 0), system, Message("b", at: 2), group,
      Message("c", at: 4), tombstone, Message("d", at: 6),
      Message("hb-1", at: 7), Message("e", at: 8)
    ])
    for id in ["a", "s", "b", "g", "c", "t", "d", "hb-1", "e"] {
      #expect(plan.position(for: id) == .single, "\(id) must stand alone")
    }
    #expect(plan.entries.contains(.historyBoundary(id: "hb-1", text: "Hello")))
    #expect(!plan.entries.contains(.message(id: "hb-1")))
  }

  @Test("A timestamp separator ends a run even between messages from one sender")
  func separatorBreaksRun() {
    let plan = plan([Message("a", at: 0), Message("b", at: 15), Message("c", at: 16)])
    #expect(plan.position(for: "a") == .single)
    #expect(plan.position(for: "b") == .first)
    #expect(plan.position(for: "c") == .last)
    #expect(plan.entries == [
      .timeSeparator(messageID: "a", date: Self.base),
      .message(id: "a"),
      .timeSeparator(messageID: "b", date: Self.base.addingTimeInterval(15 * 60)),
      .message(id: "b"),
      .message(id: "c")
    ])
  }

  @Test("Positions are keyed by diffable ID and by real ID")
  func aliasedIDs() {
    let plan = plan([
      Message("server-1", me: true, at: 0, diffableID: "pending-1"),
      Message("server-2", me: true, at: 0, diffableID: "pending-2")
    ])
    #expect(plan.position(for: "pending-1") == .first)
    #expect(plan.position(for: "server-1") == .first)
    #expect(plan.position(for: "pending-2") == .last)
    #expect(plan.statusOwnerID == "pending-2")
  }

  @Test("Per-message grouping agrees with the transcript plan")
  func perMessageGroupingMatchesPlan() {
    var system = Message("s", at: 3)
    system.isSystemMessage = true
    let messages = [
      Message("a", at: 0), Message("b", at: 1), system, Message("c", at: 4),
      Message("d", me: true, at: 30), Message("e", me: true, at: 31)
    ]
    let plan = plan(messages)
    for index in messages.indices {
      let single = UnifiedMessageGrouping.groupPosition(for: index, in: messages, calendar: Self.utc)
      #expect(single == plan.position(for: messages[index].id))
    }
  }

  // MARK: Status line

  @Test("The newest outgoing message owns the status line, skipping tombstones and system rows")
  func statusOwner() {
    var tombstone = Message("t", me: true, at: 3)
    tombstone.isTombstone = true
    let plan = plan([
      Message("a", me: true, at: 0), Message("b", me: true, at: 1), Message("c", at: 2), tombstone
    ])
    #expect(plan.statusOwnerID == "b")
    #expect(plan.ownsStatusLine("b"))
    #expect(!plan.ownsStatusLine("a"))
    #expect(ChatTranscriptPlan.build(messages: [Message("x", at: 0)]) { $0 }.statusOwnerID == nil)
  }

  @Test("Progress shows only on the status owner; problems show on any outgoing message")
  func statusResolution() {
    #expect(ChatMessageStatus.resolve(.sending, ownsStatusLine: true) == .sending)
    #expect(ChatMessageStatus.resolve(.sent, ownsStatusLine: true) == .sent)
    #expect(ChatMessageStatus.resolve(.delivered, ownsStatusLine: true) == .delivered)
    #expect(ChatMessageStatus.resolve(.read, ownsStatusLine: true) == .read)
    #expect(ChatMessageStatus.resolve(.sent, ownsStatusLine: false) == nil)
    #expect(ChatMessageStatus.resolve(.read, ownsStatusLine: false) == nil)
    #expect(ChatMessageStatus.resolve(.failed("x"), ownsStatusLine: false) == .failed(reason: "x"))
    #expect(ChatMessageStatus.resolve(.retrying(attempt: 2, nextAttemptAt: .now, reason: "r"), ownsStatusLine: false)
      == .retrying(attempt: 2, reason: "r"))
  }

  // MARK: Separators

  @Test("A separator appears for the first message, a 15-minute gap and a new day")
  func separatorRule() {
    let calendar = Self.utc
    let base = Self.base
    #expect(ChatTimestampSeparatorRule.needsSeparator(previous: nil, current: base, calendar: calendar))
    #expect(!ChatTimestampSeparatorRule.needsSeparator(
      previous: base, current: base.addingTimeInterval(14 * 60 + 59), calendar: calendar))
    #expect(ChatTimestampSeparatorRule.needsSeparator(
      previous: base, current: base.addingTimeInterval(15 * 60), calendar: calendar))
    let lateNight = calendar.date(bySettingHour: 23, minute: 58, second: 0, of: base)!
    #expect(ChatTimestampSeparatorRule.needsSeparator(
      previous: lateNight, current: lateNight.addingTimeInterval(4 * 60), calendar: calendar))
    #expect(!ChatTimestampSeparatorRule.needsSeparator(
      previous: base, current: base.addingTimeInterval(-60), calendar: calendar))
  }

  @Test("Separator labels say Today, Yesterday, the weekday, or the date")
  func separatorLabels() {
    let calendar = Self.utc
    let locale = Locale(identifier: "en_US")
    let now = Self.base
    func label(daysAgo: Int, hour: Int, minute: Int) -> String {
      let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
      let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
      return ChatTimestampFormatter.label(for: date, now: now, calendar: calendar, locale: locale)
    }
    let today = label(daysAgo: 0, hour: 9, minute: 26)
    #expect(today.hasPrefix("Today "))
    #expect(today.contains("9:26"))
    let yesterday = label(daysAgo: 1, hour: 21, minute: 10)
    #expect(yesterday.hasPrefix("Yesterday "))
    #expect(yesterday.contains("9:10"))
    #expect(label(daysAgo: 3, hour: 8, minute: 0).hasPrefix("Tuesday "))
    let older = label(daysAgo: 9, hour: 8, minute: 5)
    #expect(older.contains("May"))
    #expect(older.contains("8:05"))
    #expect(!older.contains("2026"))
    let lastYear = label(daysAgo: 400, hour: 8, minute: 5)
    #expect(lastYear.contains("2025"))
  }

  // MARK: Emoji-only

  @Test("Emoji-only means one to three emoji clusters and nothing else", arguments: [
    ("👍", true), ("👍🏽", true), ("👨‍👩‍👧", true), ("🇺🇸🇨🇦", true), ("1️⃣", true), ("❤️", true),
    ("😀😀😀", true), (" 🔥 ", true), ("🏴󠁧󠁢󠁳󠁣󠁴󠁿", true),
    ("123", false), ("#", false), ("*", false), ("1", false), ("hi 👍", false),
    ("😀😀😀😀", false), ("👍 👍", false), ("", false), ("©", false), ("☺", false)
  ])
  func emojiOnly(text: String, expected: Bool) {
    #expect(ChatEmojiOnlyText.isEmojiOnly(text) == expected)
  }

  // MARK: Corners and width

  @Test("Inner corners shrink only on the sender's side of a run")
  func groupedCorners() {
    let outer = ChatBubbleCorners.outer
    let inner = ChatBubbleCorners.inner
    #expect(ChatBubbleCorners.grouped(position: .single, isOutgoing: true) == .uniform(outer))
    #expect(ChatBubbleCorners.grouped(position: .single, isOutgoing: false) == .uniform(outer))
    #expect(ChatBubbleCorners.grouped(position: .first, isOutgoing: true)
      == ChatBubbleCorners(topLeft: outer, bottomLeft: outer, bottomRight: inner, topRight: outer))
    #expect(ChatBubbleCorners.grouped(position: .middle, isOutgoing: true)
      == ChatBubbleCorners(topLeft: outer, bottomLeft: outer, bottomRight: inner, topRight: inner))
    #expect(ChatBubbleCorners.grouped(position: .last, isOutgoing: false)
      == ChatBubbleCorners(topLeft: inner, bottomLeft: outer, bottomRight: outer, topRight: outer))
    #expect(ChatBubbleCorners.grouped(position: .first, isOutgoing: false).mirrored
      == ChatBubbleCorners.grouped(position: .first, isOutgoing: true))
  }

  @Test("Corner radii clamp to half the bubble's shorter side")
  func radiiClamp() {
    let radii = Radius.chatBubbleRadii(.uniform(ChatBubbleCorners.outer), in: CGSize(width: 80, height: 30))
    #expect(radii.topLeading == 15)
    #expect(radii.bottomTrailing == 15)
    let roomy = Radius.chatBubbleRadii(.grouped(position: .middle, isOutgoing: true), in: CGSize(width: 200, height: 100))
    #expect(roomy.topLeading == Radius.xl.value)
    #expect(roomy.topTrailing == Radius.xs.value)
  }

  @Test("Bubbles cap at 75% of the transcript width, never past 420 points")
  func widthCap() {
    #expect(ChatBubbleWidth.cap(transcriptWidth: 402) == 301.5)
    #expect(ChatBubbleWidth.cap(transcriptWidth: 560) == 420)
    #expect(ChatBubbleWidth.cap(transcriptWidth: 1_024) == 420)
    let incoming = ChatMessageRowLayout(isOutgoing: false, avatarColumnWidth: AvatarSize.sm)
    #expect(incoming.contentWidth(forRowWidth: 402) == 301.5)
    #expect(incoming.contentWidth(forRowWidth: 200) == 200 - Space.md * 2 - AvatarSize.sm - Space.sm)
    let outgoing = ChatMessageRowLayout(isOutgoing: true, avatarColumnWidth: AvatarSize.sm)
    #expect(outgoing.contentWidth(forRowWidth: 200) == 150)
  }

  // MARK: Row signature

  @Test("Every row input outside the message changes the row signature")
  func rowSignatureInputs() {
    func signature(
      position: UnifiedMessageGroupPosition = .single, status: Bool = false,
      group: Bool = false, time: Bool = false
    ) -> String {
      UnifiedChatRenderSignature.rowSignature(
        messageSignature: "m", position: position, ownsStatusLine: status,
        isGroupConversation: group, isTimeExpanded: time
      )
    }
    let variants = [
      signature(), signature(position: .first), signature(position: .middle), signature(position: .last),
      signature(status: true), signature(group: true), signature(time: true)
    ]
    #expect(Set(variants).count == variants.count)
  }
}
