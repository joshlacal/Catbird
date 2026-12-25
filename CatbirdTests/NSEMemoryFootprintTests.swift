import Foundation
import Testing
import UserNotifications
import os

@testable import Catbird

/// Tests for the memory figures the notification extension writes to the device log.
@Suite("NSE memory footprint report")
struct NSEMemoryFootprintTests {
  @Test("The kernel reports a footprint, and a peak at least as large")
  func currentFootprintIsReadable() throws {
    let footprint = try #require(NSEMemoryFootprint.current())
    #expect(footprint.currentBytes > 0)
    #expect(footprint.peakBytes >= footprint.currentBytes)
  }

  @Test("The log line gives the footprint, the peak, what is left and the limit, in bytes")
  func summaryNamesEveryFigure() {
    let footprint = NSEMemoryFootprint(currentBytes: 9_437_184, peakBytes: 12_582_912)
    #expect(
      footprint.summary(remainingBytes: 11_534_336)
        == "footprint 9437184B, peak 12582912B, remaining 11534336B, limit 20971520B"
    )
  }

  @Test("Without a limit to read, as on the simulator, the log line says so")
  func summaryWithoutALimit() {
    let footprint = NSEMemoryFootprint(currentBytes: 9_437_184, peakBytes: 12_582_912)
    #expect(footprint.summary(remainingBytes: 0) == "footprint 9437184B, peak 12582912B, no limit reported")
  }

  @Test("A delivery reports memory once, before the content is handed over")
  func deliveryReportsBeforeHandingOver() {
    let events = OSAllocatedUnfairLock(initialState: [String]())
    let deliver = NSEMemoryFootprint.reporting(
      before: { _ in events.withLock { $0.append("delivered") } },
      report: { events.withLock { $0.append("reported") } }
    )

    deliver(UNNotificationContent())

    #expect(events.withLock { $0 } == ["reported", "delivered"])
  }
}
