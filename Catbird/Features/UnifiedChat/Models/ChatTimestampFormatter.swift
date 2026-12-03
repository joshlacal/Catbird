import Foundation

/// When the transcript shows a centred timestamp above a message: before the
/// first message, when the day changes, and after a gap of 15 minutes or more.
enum ChatTimestampSeparatorRule {
  static let minimumGap: TimeInterval = 15 * 60

  static func needsSeparator(
    previous: Date?,
    previousDayStart: Date?,
    current: Date,
    currentDayStart: Date
  ) -> Bool {
    guard let previous, let previousDayStart else { return true }
    if previousDayStart != currentDayStart { return true }
    return current.timeIntervalSince(previous) >= minimumGap
  }

  static func needsSeparator(previous: Date?, current: Date, calendar: Calendar) -> Bool {
    needsSeparator(
      previous: previous,
      previousDayStart: previous.map { calendar.startOfDay(for: $0) },
      current: current,
      currentDayStart: calendar.startOfDay(for: current)
    )
  }
}

/// Labels for transcript timestamps: "Today 4:26 PM", "Yesterday 9:10 AM", the
/// weekday within the last week, otherwise the date and time.
enum ChatTimestampFormatter {
  static func label(
    for date: Date,
    now: Date = Date(),
    calendar: Calendar = .current,
    locale: Locale = .current
  ) -> String {
    var calendar = calendar
    calendar.locale = locale
    let time = date.formatted(timeStyle(calendar: calendar, locale: locale))
    let today = calendar.startOfDay(for: now)
    let day = calendar.startOfDay(for: date)
    let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? 0

    switch daysAgo {
    case 0:
      return String(
        localized: "chat.timestamp.today",
        defaultValue: "Today \(time)",
        comment: "Chat transcript timestamp for a message sent today. %@ is the time, e.g. 4:26 PM."
      )
    case 1:
      return String(
        localized: "chat.timestamp.yesterday",
        defaultValue: "Yesterday \(time)",
        comment: "Chat transcript timestamp for a message sent yesterday. %@ is the time, e.g. 9:10 AM."
      )
    case 2...6:
      let weekday = date.formatted(
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide)
      )
      return String(
        localized: "chat.timestamp.weekday",
        defaultValue: "\(weekday) \(time)",
        comment: "Chat transcript timestamp within the last week. %1$@ is the weekday name, %2$@ the time."
      )
    default:
      let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
      var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        .month(.abbreviated).day().hour().minute()
      if !sameYear { style = style.year() }
      return date.formatted(style)
    }
  }

  private static func timeStyle(calendar: Calendar, locale: Locale) -> Date.FormatStyle {
    Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
  }
}
