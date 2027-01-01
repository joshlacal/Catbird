import Foundation

/// Spaces out the owner's Circle upkeep while the app stays open, per account.
struct CircleRefreshThrottle {
  static let interval: TimeInterval = 5 * 60

  private var lastRun: (account: String, at: Date)?

  func isDue(account: String, now: Date) -> Bool {
    guard let lastRun, lastRun.account == account else { return true }
    let elapsed = now.timeIntervalSince(lastRun.at)
    // A clock set back must not stop the upkeep.
    return elapsed < 0 || elapsed >= Self.interval
  }

  mutating func recordRun(account: String, at date: Date) {
    lastRun = (account, date)
  }
}
