import CoreGraphics
import Foundation
import Testing
@testable import Catbird

@Suite("Chat swipe-to-reply rule")
struct ChatSwipeReplyRuleTests {
  private let incoming = ChatSwipeReplyRule(isOutgoing: false, isRightToLeft: false)
  private let outgoing = ChatSwipeReplyRule(isOutgoing: true, isRightToLeft: false)

  @Test func startsOnlyOnTheBubbleNotTheEmptyRow() {
    let bubble = CGRect(x: 60, y: 0, width: 120, height: 40)
    #expect(ChatSwipeReplyRule.startsOnBubble(point: CGPoint(x: 100, y: 20), bubbleFrame: bubble))
    #expect(ChatSwipeReplyRule.startsOnBubble(point: CGPoint(x: 185, y: 20), bubbleFrame: bubble))
    #expect(!ChatSwipeReplyRule.startsOnBubble(point: CGPoint(x: 300, y: 20), bubbleFrame: bubble))
    #expect(!ChatSwipeReplyRule.startsOnBubble(point: CGPoint(x: 20, y: 20), bubbleFrame: bubble))
  }

  @Test func incomingMovesRightAndOutgoingLeft() {
    #expect(incoming.direction == 1)
    #expect(outgoing.direction == -1)
  }

  @Test func rightToLeftMirrorsDirections() {
    #expect(ChatSwipeReplyRule(isOutgoing: false, isRightToLeft: true).direction == -1)
    #expect(ChatSwipeReplyRule(isOutgoing: true, isRightToLeft: true).direction == 1)
  }

  @Test func beginsOnlyWhenClearlyHorizontal() {
    // 1.5x is the bar: exactly 1.5x does not begin, just over it does.
    #expect(!incoming.shouldBegin(velocity: CGPoint(x: 150, y: 100), startX: 200, containerWidth: 402))
    #expect(incoming.shouldBegin(velocity: CGPoint(x: 151, y: 100), startX: 200, containerWidth: 402))
    #expect(!incoming.shouldBegin(velocity: CGPoint(x: 40, y: -300), startX: 200, containerWidth: 402))
  }

  @Test func beginsOnlyInTheReplyDirection() {
    #expect(!incoming.shouldBegin(velocity: CGPoint(x: -300, y: 0), startX: 200, containerWidth: 402))
    #expect(outgoing.shouldBegin(velocity: CGPoint(x: -300, y: 0), startX: 200, containerWidth: 402))
    #expect(!outgoing.shouldBegin(velocity: CGPoint(x: 300, y: 0), startX: 200, containerWidth: 402))
  }

  @Test func leavesTheLeadingEdgeToTheBackSwipe() {
    #expect(!incoming.shouldBegin(velocity: CGPoint(x: 300, y: 0), startX: 27, containerWidth: 402))
    #expect(incoming.shouldBegin(velocity: CGPoint(x: 300, y: 0), startX: 28, containerWidth: 402))
    let rtl = ChatSwipeReplyRule(isOutgoing: false, isRightToLeft: true)
    #expect(!rtl.shouldBegin(velocity: CGPoint(x: -300, y: 0), startX: 390, containerWidth: 402))
    #expect(rtl.shouldBegin(velocity: CGPoint(x: -300, y: 0), startX: 300, containerWidth: 402))
  }

  @Test func ignoresMovementAgainstTheReplyDirection() {
    #expect(incoming.offset(forTranslation: -80) == 0)
    #expect(outgoing.offset(forTranslation: 80) == 0)
  }

  @Test func offsetResistsAndNeverPassesTheMaximum() {
    let small = incoming.offset(forTranslation: 10)
    let large = incoming.offset(forTranslation: 400)
    #expect(small > 0 && small < 10)
    #expect(large < ChatSwipeReplyRule.maximumOffset)
    #expect(large > ChatSwipeReplyRule.replyThreshold)
    #expect(outgoing.offset(forTranslation: -400) == -large)
  }

  @Test func armsAtTheThresholdAndDrivesTheGlyph() {
    #expect(!incoming.isArmed(offset: ChatSwipeReplyRule.replyThreshold - 1))
    #expect(incoming.isArmed(offset: ChatSwipeReplyRule.replyThreshold))
    #expect(outgoing.isArmed(offset: -ChatSwipeReplyRule.replyThreshold))
    #expect(!outgoing.isArmed(offset: ChatSwipeReplyRule.replyThreshold))
    #expect(incoming.glyphProgress(offset: 0) == 0)
    #expect(incoming.glyphProgress(offset: ChatSwipeReplyRule.replyThreshold / 2) == 0.5)
    #expect(incoming.glyphProgress(offset: 200) == 1)
    #expect(incoming.glyphProgress(offset: -20) == 0)
  }

  @Test func aNaturalDragArmsWithinReach() {
    // About 60pt of finger travel arms the reply; less than 40pt does not.
    #expect(incoming.isArmed(offset: incoming.offset(forTranslation: 64)))
    #expect(!incoming.isArmed(offset: incoming.offset(forTranslation: 40)))
  }
}

@Suite("Chat quick reaction")
struct ChatQuickReactionTests {
  private struct Message: UnifiedChatMessage {
    var id = "message-1"
    var text = "A local message"
    var isFromCurrentUser = false
    var isTombstone = false
    var isSystemMessage = false
    var canReact = true
    var reactions: [UnifiedReaction] = []
    var embed: UnifiedEmbed?
    var sendState: MessageSendState = .sent
    var senderID: String { "did:plc:peer" }
    var senderDisplayName: String? { "Local peer" }
    var senderAvatarURL: URL? { nil }
    var sentAt: Date { Date(timeIntervalSince1970: 1_780_000_000) }
  }

  private func reaction(_ emoji: String, mine: Bool) -> UnifiedReaction {
    UnifiedReaction(messageID: "message-1", emoji: emoji, senderDID: mine ? "did:plc:viewer" : "did:plc:peer",
                    isFromCurrentUser: mine, reactedAt: nil)
  }

  @Test func doubleTapTogglesTheHeart() {
    #expect(ChatQuickReaction.doubleTapReaction(for: Message()) == "❤️")
  }

  @Test func doubleTapIsOffWhereReactionsAreNot() {
    #expect(ChatQuickReaction.doubleTapReaction(for: Message(canReact: false)) == nil)
    #expect(ChatQuickReaction.doubleTapReaction(for: Message(isTombstone: true)) == nil)
    #expect(ChatQuickReaction.doubleTapReaction(for: Message(isSystemMessage: true)) == nil)
  }

  @Test func onlyTheViewersOwnReactionsCountAsChosen() {
    let message = Message(reactions: [reaction("❤️", mine: false), reaction("👍", mine: true)])
    #expect(ChatQuickReaction.reactedEmojis(on: message) == ["👍"])
    #expect(ChatQuickReaction.picksRemove("👍", on: message))
    #expect(!ChatQuickReaction.picksRemove("❤️", on: message))
  }
}
