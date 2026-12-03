import Foundation
import Testing
@testable import Catbird

// MARK: - Read gate

@Suite("Chat read gate")
struct ChatReadGateTests {
  private typealias Conditions = ChatReadGate.Conditions

  private static let readable = Conditions(isOnScreen: true, isAtBottom: true, isSceneActive: true)

  /// A gate that has completed its first settle.
  private func settledGate() -> ChatReadGate {
    var gate = ChatReadGate()
    _ = gate.update(Self.readable)
    _ = gate.settleElapsed()
    return gate
  }

  @Test func predicateNeedsAllThreeConditions() {
    #expect(Self.readable.allowsRead)
    #expect(!Conditions(isOnScreen: false, isAtBottom: true, isSceneActive: true).allowsRead)
    #expect(!Conditions(isOnScreen: true, isAtBottom: false, isSceneActive: true).allowsRead)
    #expect(!Conditions(isOnScreen: true, isAtBottom: true, isSceneActive: false).allowsRead)
  }

  @Test func firstSettleIsDebouncedThenMarksRead() {
    var gate = ChatReadGate()
    let effects1 = gate.update(Self.readable)
    #expect(effects1 == [.scheduleSettle])
    #expect(!gate.isEligible)
    let effects2 = gate.settleElapsed()
    #expect(effects2 == [.setEligible(true), .markRead(.firstSettle)])
    #expect(gate.isEligible)
  }

  @Test func misTapThenBackSwipeMarksNothing() {
    var gate = ChatReadGate()
    _ = gate.update(Self.readable)
    var gone = Self.readable
    gone.isOnScreen = false
    let effects3 = gate.update(gone)
    #expect(effects3 == [.cancelSettle])
    let effects4 = gate.settleElapsed()
    #expect(effects4.isEmpty)
    #expect(!gate.isEligible)
  }

  @Test func notAtBottomNeverSchedules() {
    var gate = ChatReadGate()
    let effects5 = gate.update(Conditions(isOnScreen: true, isAtBottom: false, isSceneActive: true))
    #expect(effects5.isEmpty)
    let effects6 = gate.settleElapsed()
    #expect(effects6.isEmpty)
  }

  @Test func scrollingIntoBottomMarksRead() {
    var gate = settledGate()
    var scrolledUp = Self.readable
    scrolledUp.isAtBottom = false
    let effects7 = gate.update(scrolledUp)
    #expect(effects7 == [.setEligible(false)])
    let effects8 = gate.update(Self.readable)
    #expect(effects8 == [.setEligible(true), .markRead(.scrolledToBottom)])
  }

  @Test func incomingMessageMarksReadOnlyWhileEligible() {
    let gate = settledGate()
    #expect(gate.incomingMessageArrived() == [.markRead(.incomingMessage)])

    var scrolledUp = gate
    _ = scrolledUp.update(Conditions(isOnScreen: true, isAtBottom: false, isSceneActive: true))
    #expect(scrolledUp.incomingMessageArrived().isEmpty)

    var unsettled = ChatReadGate()
    _ = unsettled.update(Self.readable)
    #expect(unsettled.incomingMessageArrived().isEmpty)
  }

  @Test func sceneBecomingActiveAtBottomMarksRead() {
    var gate = settledGate()
    var inactive = Self.readable
    inactive.isSceneActive = false
    let effects9 = gate.update(inactive)
    #expect(effects9 == [.setEligible(false)])
    #expect(gate.incomingMessageArrived().isEmpty)
    let effects10 = gate.update(Self.readable)
    #expect(effects10 == [.setEligible(true), .markRead(.sceneBecameActive)])
  }

  @Test func sceneInactiveBeforeFirstSettleCancelsAndReschedules() {
    var gate = ChatReadGate()
    _ = gate.update(Self.readable)
    var inactive = Self.readable
    inactive.isSceneActive = false
    let effects11 = gate.update(inactive)
    #expect(effects11 == [.cancelSettle])
    let effects12 = gate.update(Self.readable)
    #expect(effects12 == [.scheduleSettle])
  }

  @Test func leavingTheScreenEndsTheVisit() {
    var gate = settledGate()
    var gone = Self.readable
    gone.isOnScreen = false
    let effects13 = gate.update(gone)
    #expect(effects13 == [.setEligible(false)])
    // Coming back settles (and debounces) again rather than marking at once.
    let effects14 = gate.update(Self.readable)
    #expect(effects14 == [.scheduleSettle])
  }

  @Test func repeatedUpdatesWithoutChangeDoNothing() {
    var gate = settledGate()
    let effects15 = gate.update(Self.readable)
    #expect(effects15.isEmpty)
  }
}

// MARK: - Bluesky read call rule

@Suite("Chat read acknowledgement rule")
struct ChatReadAckRuleTests {
  @Test func sendsWhenSomethingIsUnreadLocally() {
    var rule = ChatReadAckRule()
    let sent1 = rule.shouldSend(localUnreadCount: 2, newestIncomingID: "a")
    #expect(sent1)
  }

  @Test func firstCheckWithNothingUnreadSendsNothing() {
    var rule = ChatReadAckRule()
    let sent2 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "a")
    #expect(!sent2)
    let sent3 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "a")
    #expect(!sent3)
  }

  @Test func newIncomingMessageSendsEvenWithZeroLocalUnread() {
    var rule = ChatReadAckRule()
    _ = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "a")
    let sent4 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "b")
    #expect(sent4)
    let sent5 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "b")
    #expect(!sent5)
  }

  @Test func failedSendIsSentAgainAtTheNextCheck() {
    var rule = ChatReadAckRule()
    _ = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "a")
    let sent6 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "b")
    #expect(sent6)
    rule.sendFailed()
    let sent7 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "b")
    #expect(sent7)
  }

  @Test func acceptedRetryIsNotSentAgain() {
    var rule = ChatReadAckRule()
    _ = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "a")
    _ = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "b")
    rule.sendFailed()
    rule.retrySucceeded(newestIncomingID: "b")
    let sent8 = rule.shouldSend(localUnreadCount: 0, newestIncomingID: "b")
    #expect(!sent8)
  }
}

// MARK: - Badge and mute

@Suite("Messages tab badge")
struct ChatUnreadBadgeTests {
  @Test func mutedConversationsAreLeftOut() {
    let total = ChatUnreadBadge.total([
      (unread: 3, isMuted: false),
      (unread: 5, isMuted: true),
      (unread: 1, isMuted: false)
    ])
    #expect(total == 4)
  }

  @Test func negativeCountsCountAsZero() {
    #expect(ChatUnreadBadge.total([(unread: -2, isMuted: false), (unread: 1, isMuted: false)]) == 1)
    #expect(ChatUnreadBadge.total([]) == 0)
  }

  @Test func encryptedMuteEndsAtItsDate() throws {
    let suite = "ChatUnreadBadgeTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = Date(timeIntervalSince1970: 1_000_000)

    #expect(!MLSConversationMuteStore.isMuted(accountDID: "did:plc:A", conversationID: "c", now: now, in: defaults))
    MLSConversationMuteStore.setMuted(
      until: now.addingTimeInterval(60), accountDID: "did:plc:A", conversationID: "c", in: defaults)
    // The account DID is matched case-insensitively.
    #expect(MLSConversationMuteStore.isMuted(accountDID: "did:plc:a", conversationID: "c", now: now, in: defaults))
    #expect(!MLSConversationMuteStore.isMuted(
      accountDID: "did:plc:a", conversationID: "c", now: now.addingTimeInterval(120), in: defaults))
    MLSConversationMuteStore.setMuted(until: nil, accountDID: "did:plc:a", conversationID: "c", in: defaults)
    #expect(!MLSConversationMuteStore.isMuted(accountDID: "did:plc:a", conversationID: "c", now: now, in: defaults))
  }
}

// MARK: - Row text

@Suite("Conversation list row text")
struct ChatListRowTextTests {
  private let locale = Locale(identifier: "en_US")
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
  }

  /// Thursday, December 3, 2026, 4:26 PM in New York.
  private var now: Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 16, minute: 26))!
  }

  private func label(daysAgo: Int, hour: Int = 9, minute: Int = 5) -> String {
    let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
    var parts = calendar.dateComponents([.year, .month, .day], from: day)
    parts.hour = hour
    parts.minute = minute
    let date = calendar.date(from: parts)!
    return ChatListTimestampFormatter.label(for: date, now: now, calendar: calendar, locale: locale)
  }

  @Test func todayShowsTheTime() {
    #expect(label(daysAgo: 0, hour: 16, minute: 26).replacingOccurrences(of: "\u{202F}", with: " ") == "4:26 PM")
  }

  @Test func yesterdayEvenWhenLessThanADayAgo() {
    #expect(label(daysAgo: 1, hour: 23, minute: 59) == "Yesterday")
    #expect(label(daysAgo: 1, hour: 0, minute: 1) == "Yesterday")
  }

  @Test func withinTheWeekShowsTheWeekday() {
    #expect(label(daysAgo: 2) == "Tuesday")
    #expect(label(daysAgo: 6) == "Friday")
  }

  @Test func olderShowsAShortDate() {
    #expect(label(daysAgo: 7) == "11/26/26")
    #expect(label(daysAgo: 400) == "10/29/25")
  }

  @Test func draftWinsOverTheLastMessage() {
    #expect(ChatListPreviewLine.resolve(draftText: "see you\n  soon ") == .draft("see you soon"))
    #expect(ChatListPreviewLine.resolve(draftText: " \n ") == .lastMessage)
    #expect(ChatListPreviewLine.resolve(draftText: nil) == .lastMessage)
  }

  @Test @MainActor func draftStoreFeedsTheRow() {
    let store = ChatComposerDraftStore()
    let key = ChatComposerDraftKey(accountDID: "did:plc:me", conversationID: "convo")
    store.save("Hello there", for: key)
    #expect(ChatListPreviewLine.resolve(draftText: store.text(for: key)) == .draft("Hello there"))
    store.clear(key)
    #expect(ChatListPreviewLine.resolve(draftText: store.text(for: key)) == .lastMessage)
  }
}
