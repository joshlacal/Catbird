import Foundation
import Testing
@testable import Catbird

@Suite("Inline media transport and live broadcast duration helpers")
struct InlineMediaTransportTests {
  @Test("LiveBroadcastDuration clamps and snaps to 15-minute increments between 15m and 6h")
  func liveBroadcastDurationClampingAndSnapping() {
    #expect(LiveBroadcastDuration.clamped(0) == 15)
    #expect(LiveBroadcastDuration.clamped(10) == 15)
    #expect(LiveBroadcastDuration.clamped(15) == 15)
    #expect(LiveBroadcastDuration.clamped(22) == 15)
    #expect(LiveBroadcastDuration.clamped(23) == 30)
    #expect(LiveBroadcastDuration.clamped(90) == 90)
    #expect(LiveBroadcastDuration.clamped(360) == 360)
    #expect(LiveBroadcastDuration.clamped(480) == 360)
  }

  @Test("LiveBroadcastDuration steps cleanly within bounds")
  func liveBroadcastDurationStepping() {
    #expect(LiveBroadcastDuration.stepped(from: 60, by: 2) == 90)
    #expect(LiveBroadcastDuration.stepped(from: 15, by: -1) == 15)
    #expect(LiveBroadcastDuration.stepped(from: 360, by: 1) == 360)
  }

  @Test("LiveBroadcastDuration maps clockwise dial radians from 12 o'clock to snapped minutes")
  func liveBroadcastDurationAngleMapping() {
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: 0) == 360)
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: Double.pi / 2) == 90)
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: Double.pi) == 180)
    #expect(LiveBroadcastDuration.minutes(forClockwiseRadians: 3 * Double.pi / 2) == 270)
  }

  @Test("LiveBroadcastDuration computes expected end date")
  func liveBroadcastDurationEndDate() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let end = LiveBroadcastDuration.endDate(from: start, durationMinutes: 90)
    #expect(end.timeIntervalSince(start) == 5400)
  }

  @Test("InlineVideoTransportHelpers enforces leading-edge swipe-back guard")
  func inlineScrubEdgeGuard() {
    #expect(!InlineVideoTransportHelpers.allowsHorizontalScrub(startX: 0))
    #expect(!InlineVideoTransportHelpers.allowsHorizontalScrub(startX: InlineVideoTransportHelpers.edgeSwipeGuardInset))
    #expect(
      InlineVideoTransportHelpers.allowsHorizontalScrub(startX: InlineVideoTransportHelpers.edgeSwipeGuardInset + 1)
    )
  }

  @Test("InlineVideoTransportHelpers formats minute-second and hour-minute-second timecodes")
  func inlineTimecodeFormatting() {
    let locale = Locale(identifier: "en_US_POSIX")
    #expect(InlineVideoTransportHelpers.formatTimecode(0, locale: locale) == "0:00")
    #expect(InlineVideoTransportHelpers.formatTimecode(18, locale: locale) == "0:18")
    #expect(InlineVideoTransportHelpers.formatTimecode(72, locale: locale) == "1:12")
    #expect(InlineVideoTransportHelpers.formatTimecode(3665, locale: locale) == "1:01:05")
    #expect(InlineVideoTransportHelpers.formatTimecode(.nan, locale: locale) == "0:00")
  }
}
