import Foundation

/// The one timestamp label for conversation list rows, both chat kinds:
/// "4:26 PM" today, "Yesterday", the weekday within the last week, else a short
/// date with a two-digit year ("9/29/26").
enum ChatListTimestampFormatter {
  static func label(
    for date: Date,
    now: Date = Date(),
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    var calendar = calendar
    calendar.locale = locale
    let startOfDate = calendar.startOfDay(for: date)
    let startOfToday = calendar.startOfDay(for: now)
    let dayDifference = calendar.dateComponents([.day], from: startOfDate, to: startOfToday).day ?? 0

    switch dayDifference {
    case 0:
      return date.formatted(
        Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                         timeZone: calendar.timeZone)
      )
    case 1:
      return String(localized: "Yesterday", comment: "Conversation list timestamp for a message sent yesterday")
    case 2...6:
      return date.formatted(
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide)
      )
    default:
      return date.formatted(
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
          .month(.defaultDigits).day().year(.twoDigits)
      )
    }
  }
}

/// The preview line under a conversation's name.
enum ChatListPreviewLine: Equatable, Sendable {
  /// At least one outgoing message failed to send and awaits retry or deletion.
  case notDelivered
  /// Unsent composer text for this conversation, shown as "Draft: …".
  case draft(String)
  /// The last message (or any other preview the row already had).
  case lastMessage

  /// Failed delivery alerts win over drafts and the last message so the user
  /// sees unsent messages in the inbox until retried or discarded. Otherwise a
  /// stored draft wins over the last message; whitespace is collapsed so a
  /// multi-line draft reads as one line.
  static func resolve(draftText: String?, hasFailedSend: Bool = false) -> ChatListPreviewLine {
    if hasFailedSend { return .notDelivered }
    guard let draftText else { return .lastMessage }
    let collapsed = draftText
      .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
      .joined(separator: " ")
    return collapsed.isEmpty ? .lastMessage : .draft(collapsed)
  }
}
