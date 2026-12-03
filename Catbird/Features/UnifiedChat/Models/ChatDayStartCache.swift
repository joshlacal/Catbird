import Foundation

/// Start-of-day for message timestamps, remembered between transcript updates
/// so date separators do not go through `Calendar` for every message on every
/// update. Forgets everything when the calendar or time zone changes, since the
/// day a moment falls on depends on both.
struct ChatDayStartCache {
  /// Bound on remembered timestamps; a larger transcript starts over.
  static let capacity = 4096

  private var starts: [Date: Date] = [:]
  private var calendar = Calendar.current
  private var calendarIdentity: String?

  /// Call once per update, before `startOfDay(for:)`.
  mutating func use(_ calendar: Calendar) {
    let identity = "\(calendar.identifier)|\(calendar.timeZone.identifier)|\(calendar.timeZone.secondsFromGMT())"
    guard identity != calendarIdentity else { return }
    starts.removeAll(keepingCapacity: true)
    calendarIdentity = identity
    self.calendar = calendar
  }

  /// The start of the day containing `date` in the calendar last passed to `use(_:)`.
  mutating func startOfDay(for date: Date) -> Date {
    if let start = starts[date] { return start }
    if starts.count >= Self.capacity { starts.removeAll(keepingCapacity: true) }
    let start = calendar.startOfDay(for: date)
    starts[date] = start
    return start
  }

  var count: Int { starts.count }
}
