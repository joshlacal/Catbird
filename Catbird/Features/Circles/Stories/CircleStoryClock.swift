import Foundation
import Synchronization

/// The server's time, carried forward by a clock the user can't set.
final class CircleStoryClock: Sendable {
  private let monotonic: @Sendable () -> Duration
  private let anchor = Mutex<(server: Date, instant: Duration)?>(nil)

  /// `ContinuousClock` keeps counting while the device sleeps.
  init(monotonic: (@Sendable () -> Duration)? = nil) {
    let origin = ContinuousClock.now
    self.monotonic = monotonic ?? { ContinuousClock.now - origin }
  }

  func sync(serverTime: Date) {
    let instant = monotonic()
    anchor.withLock { $0 = (serverTime, instant) }
  }

  /// Nil until the server has said what time it is.
  func now() -> Date? {
    let instant = monotonic()
    return anchor.withLock { anchor in
      anchor.map { $0.server.addingTimeInterval((instant - $0.instant) / .seconds(1)) }
    }
  }
}
