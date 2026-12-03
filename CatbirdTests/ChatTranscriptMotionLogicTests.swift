import CoreGraphics
import Foundation
import Testing
@testable import Catbird

@Suite("Transcript row motion plan")
struct ChatRowMotionPlanTests {
  @Test("Rows that kept their place do not move")
  func unchangedRowsStayPut() {
    let offsets = ChatRowMotionPlan.offsets(order: ["a", "b"], old: ["a": 10, "b": 60], new: ["a": 10, "b": 60.3])
    #expect(offsets.isEmpty)
  }

  @Test("Rows pushed up start from where they were")
  func pushedRowsStartFromOldPlace() {
    let offsets = ChatRowMotionPlan.offsets(order: ["a", "b"], old: ["a": 100, "b": 150], new: ["a": 40, "b": 90])
    #expect(offsets == ["a": 60, "b": 60])
  }

  @Test("An appended row travels with the row above it")
  func appendedRowInheritsFromAbove() {
    let offsets = ChatRowMotionPlan.offsets(
      order: ["a", "b", "new"], old: ["a": 100, "b": 150], new: ["a": 40, "b": 90, "new": 140])
    #expect(offsets["new"] == 60)
  }

  @Test("A row uncovered at the top travels with the row below it")
  func uncoveredTopRowInheritsFromBelow() {
    let offsets = ChatRowMotionPlan.offsets(
      order: ["top", "a"], old: ["a": 30], new: ["top": -10, "a": 50])
    #expect(offsets["top"] == -20)
    #expect(offsets["a"] == -20)
  }

  @Test("A jump with no shared row cannot be carried by row motion")
  func jumpWithoutSharedRow() {
    #expect(!ChatRowMotionPlan.canCarryJump(old: ["a", "b"], new: ["y", "z"]))
    #expect(ChatRowMotionPlan.canCarryJump(old: ["a", "b"], new: ["b", "c"]))
    #expect(ChatRowMotionPlan.canCarryJump(old: [String](), new: ["z"]))
  }

  @Test("Nothing known means nothing moves")
  func noHistoryNoMotion() {
    #expect(ChatRowMotionPlan.offsets(order: ["a"], old: [String: CGFloat](), new: ["a": 0]).isEmpty)
  }
}

@Suite("Confirmed send order clamp")
struct ChatSendOrderClampTests {
  @Test("A confirmed send stays below a message that was shown above it")
  func confirmedSendDoesNotJumpUp() {
    // The server clock puts the send before the received message.
    let result = ChatSendOrderClamp.apply(
      ["m1", "send", "received"], previousOrder: ["m1", "received", "send"],
      clampedIDs: ["send"], id: { $0 })
    #expect(result == ["m1", "received", "send"])
  }

  @Test("Sorted order is kept when nothing would jump")
  func sortedOrderUntouched() {
    let result = ChatSendOrderClamp.apply(
      ["m1", "send", "later"], previousOrder: ["m1", "send"], clampedIDs: ["send"], id: { $0 })
    #expect(result == ["m1", "send", "later"])
  }

  @Test("Messages new to this update sort normally around a send")
  func newMessagesSortNormally() {
    let result = ChatSendOrderClamp.apply(
      ["m1", "arrived", "send"], previousOrder: ["m1", "send"], clampedIDs: ["send"], id: { $0 })
    #expect(result == ["m1", "arrived", "send"])
  }

  @Test("Two confirmed sends keep their order below the received message")
  func twoSendsStayInOrder() {
    let result = ChatSendOrderClamp.apply(
      ["s1", "s2", "r"], previousOrder: ["r", "s1", "s2"], clampedIDs: ["s1", "s2"], id: { $0 })
    #expect(result == ["r", "s1", "s2"])
  }
}

@Suite("Chat media aspect")
struct ChatMediaAspectTests {
  @Test("Placeholder clamps extreme metadata")
  func placeholderClamps() {
    #expect(ChatMediaAspect.placeholder(width: 4000, height: 100) == 2.5)
    #expect(ChatMediaAspect.placeholder(width: 100, height: 4000) == 0.5)
    #expect(ChatMediaAspect.placeholder(width: 0, height: 10) == 1)
  }

  @Test("A loaded image keeps the placeholder ratio when the metadata agrees")
  func loadedMatchesPlaceholder() {
    let placeholder = ChatMediaAspect.placeholder(width: 1200, height: 800)
    let loaded = ChatMediaAspect.loaded(width: 1200, height: 800, decoded: CGSize(width: 800, height: 540))
    #expect(loaded == placeholder)
    // A panorama is cropped to the same clamped ratio rather than reflowing.
    #expect(ChatMediaAspect.loaded(width: 4000, height: 1000, decoded: CGSize(width: 800, height: 200)) == 2.5)
  }

  @Test("A rotated image whose metadata contradicts it uses its own ratio")
  func rotatedImageUsesDecodedRatio() {
    let loaded = ChatMediaAspect.loaded(width: 1200, height: 800, decoded: CGSize(width: 600, height: 900))
    #expect(abs(loaded - 600.0 / 900.0) < 0.0001)
  }
}

@Suite("Chat day start cache")
struct ChatDayStartCacheTests {
  @Test("Matches Calendar and resets when the time zone changes")
  func matchesCalendarAcrossTimeZones() throws {
    var cache = ChatDayStartCache()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let moment = Date(timeIntervalSince1970: 1_780_000_000)
    cache.use(calendar)
    #expect(cache.startOfDay(for: moment) == calendar.startOfDay(for: moment))
    #expect(cache.count == 1)

    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
    cache.use(calendar)
    #expect(cache.count == 0)
    #expect(cache.startOfDay(for: moment) == calendar.startOfDay(for: moment))
  }
}
