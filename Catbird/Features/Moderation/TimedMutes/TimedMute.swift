import Foundation

// MARK: - Timed Mute

/// A mute that Catbird lifts on its own once `expiresAt` passes.
///
/// Bluesky's `muteActor` and `muteThread` have no end date, so Catbird keeps the end date
/// itself (locally and in the account's private app preferences) and unmutes when it passes.
struct TimedMute: Codable, Hashable, Sendable, Identifiable {
  enum Kind: String, Codable, Hashable, Sendable {
    case account
    case thread
  }

  let kind: Kind
  /// The muted account's DID, or the root post URI of a muted thread.
  let subject: String
  var expiresAt: Date
  /// When this device last set the end date, used to order it against a removal made elsewhere.
  var updatedAt: Date
  /// Whether the account's Bluesky preferences hold this exact end date.
  var isSynced: Bool

  var id: String { TimedMuteRecordCodec.recordID(kind: kind, subject: subject) }

  func isExpired(at now: Date) -> Bool { expiresAt <= now }
}

// MARK: - Durations

/// The lengths offered wherever someone mutes an account or a thread.
enum TimedMuteDuration: String, CaseIterable, Identifiable, Hashable, Sendable {
  case oneHour
  case eightHours
  case oneDay
  case oneWeek
  case oneMonth
  case indefinite

  var id: String { rawValue }

  /// The mute's length, or `nil` for a mute that lasts until the user unmutes.
  var interval: TimeInterval? {
    switch self {
    case .oneHour: 3_600
    case .eightHours: 8 * 3_600
    case .oneDay: 86_400
    case .oneWeek: 7 * 86_400
    case .oneMonth: 30 * 86_400
    case .indefinite: nil
    }
  }

  func expirationDate(from now: Date) -> Date? {
    interval.map { now.addingTimeInterval($0) }
  }

  /// The question asked before muting the account `handle` for this long.
  func accountMuteConfirmation(handle: String) -> String {
    if self == .indefinite {
      return String(
        localized: "Mute @\(handle)? You won’t see their posts and replies in your feeds.",
        comment: "Confirmation before muting an account with no end date. The placeholder is a handle."
      )
    }
    return String(
      localized: "Mute @\(handle) \(confirmationPhrase)? You won’t see their posts and replies in your feeds until then.",
      comment: "Confirmation before a timed account mute. The placeholders are a handle and a length such as 'for 24 hours'."
    )
  }

  /// The question asked before muting a thread for this long.
  var threadMuteConfirmation: String {
    if self == .indefinite {
      return String(
        localized: "Mute this thread? You won’t be notified about new replies.",
        comment: "Confirmation before muting a thread with no end date"
      )
    }
    return String(
      localized: "Mute this thread \(confirmationPhrase)? You won’t be notified about new replies until then.",
      comment: "Confirmation before a timed thread mute. The placeholder is a length such as 'for 24 hours'."
    )
  }

  /// An SF Symbol for the duration's menu item.
  var systemImage: String {
    self == .indefinite ? "speaker.slash" : "clock"
  }

  /// A menu item title, read after the menu's own "Mute User" or "Mute Thread" title.
  var menuTitle: String {
    switch self {
    case .oneHour:
      String(localized: "For 1 Hour", comment: "Mute duration menu item: the mute ends after one hour")
    case .eightHours:
      String(localized: "For 8 Hours", comment: "Mute duration menu item: the mute ends after eight hours")
    case .oneDay:
      String(localized: "For 24 Hours", comment: "Mute duration menu item: the mute ends after one day")
    case .oneWeek:
      String(localized: "For 7 Days", comment: "Mute duration menu item: the mute ends after seven days")
    case .oneMonth:
      String(localized: "For 30 Days", comment: "Mute duration menu item: the mute ends after thirty days")
    case .indefinite:
      String(localized: "Until I Unmute", comment: "Mute duration menu item: the mute has no end date")
    }
  }

  /// A phrase for a confirmation message, such as "for 24 hours".
  var confirmationPhrase: String {
    switch self {
    case .oneHour:
      String(localized: "for 1 hour", comment: "Mute confirmation phrase for a one-hour mute")
    case .eightHours:
      String(localized: "for 8 hours", comment: "Mute confirmation phrase for an eight-hour mute")
    case .oneDay:
      String(localized: "for 24 hours", comment: "Mute confirmation phrase for a one-day mute")
    case .oneWeek:
      String(localized: "for 7 days", comment: "Mute confirmation phrase for a seven-day mute")
    case .oneMonth:
      String(localized: "for 30 days", comment: "Mute confirmation phrase for a thirty-day mute")
    case .indefinite:
      String(localized: "until you unmute", comment: "Mute confirmation phrase for a mute with no end date")
    }
  }
}

// MARK: - Natural-Language Durations

/// Reads an explicit mute length, such as "for 2 hours", "a week" or "24h", from text.
///
/// Vague lengths ("for now", "for a bit", "until later") are not read here;
/// `TimedMuteRequestResolver` decides what those mean for an Ask Catbird request.
enum TimedMuteDurationParser {
  /// Bluesky muted words and Catbird's timed mutes both end within a year.
  static let maximumInterval: TimeInterval = 366 * 86_400
  static let minimumInterval: TimeInterval = 60

  private static let quantityWords: [String: Double] = [
    "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
    "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
    "fifteen": 15, "twenty": 20, "thirty": 30, "forty-five": 45, "ninety": 90,
    // "a few hours" is read as three hours.
    "few": 3,
  ]

  private static let pattern: NSRegularExpression? = {
    let quantity = #"(\d{1,4}|a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|forty-five|ninety|few)"#
    let unit = #"(minutes?|mins?|m|hours?|hrs?|hr|h|days?|d|weeks?|wks?|wk|w|months?|mos?)"#
    return try? NSRegularExpression(
      pattern: #"(?<![\p{L}\p{N}])"# + quantity + #"[\s-]*"# + unit + #"(?![\p{L}\p{N}])"#,
      options: [.caseInsensitive]
    )
  }()

  /// Every explicit length in `text`, in seconds, in the order written.
  static func intervals(in text: String) -> [TimeInterval] {
    guard let pattern else { return [] }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return pattern.matches(in: text, range: range).compactMap { match in
      guard let quantityRange = Range(match.range(at: 1), in: text),
            let unitRange = Range(match.range(at: 2), in: text) else { return nil }
      let quantityText = text[quantityRange].lowercased()
      let unitText = text[unitRange].lowercased()
      // "a m" and "an h" read as words, not lengths.
      if quantityWords[quantityText] != nil, unitText.count == 1 { return nil }
      guard let quantity = Double(quantityText) ?? quantityWords[quantityText],
            quantity > 0,
            let unitSeconds = seconds(forUnit: unitText) else { return nil }
      let interval = quantity * unitSeconds
      guard interval >= minimumInterval, interval <= maximumInterval else { return nil }
      return interval
    }
  }

  /// The single explicit length in `text`, or `nil` when there is none or more than one.
  static func interval(in text: String) -> TimeInterval? {
    let found = Set(intervals(in: text))
    return found.count == 1 ? found.first : nil
  }

  private static func seconds(forUnit unit: String) -> TimeInterval? {
    switch unit {
    case "minute", "minutes", "min", "mins", "m": 60
    case "hour", "hours", "hr", "hrs", "h": 3_600
    case "day", "days", "d": 86_400
    case "week", "weeks", "wk", "wks", "w": 7 * 86_400
    case "month", "months", "mo", "mos": 30 * 86_400
    default: nil
    }
  }
}

// MARK: - Ask Catbird requests

/// Decides how long a mute proposed by Ask Catbird lasts, from the person's own words.
///
/// A length written in the request always wins over the model's suggestion, so the model cannot
/// shorten or lengthen what the person asked for. The model's suggested length is used only for a
/// request that asks for a temporary mute without stating a length ("until tomorrow", "for a bit").
enum TimedMuteRequestResolver {
  enum Resolution: Equatable {
    /// The request asked for no end, so the mute lasts until it is removed.
    case untilUnmuted
    /// The mute ends after this many seconds.
    case interval(TimeInterval)
    /// The request names more than one length and the model's choice is not one of them.
    case ambiguous
  }

  /// Used when the request asks for a temporary mute and neither it nor the model gives a length.
  static let defaultTemporaryInterval: TimeInterval = 86_400

  private static let temporaryCue: NSRegularExpression? = try? NSRegularExpression(
    pattern: #"\b(?:temporarily|briefly|for\s+now|for\s+a\s+(?:bit|while|few)|tonight|tomorrow|(?:this|the)\s+weekend|until\s+(?:later|morning|the\s+(?:morning|evening|weekend)|next|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d))\b"#,
    options: [.caseInsensitive]
  )

  private static let ignoredTokens: NSRegularExpression? = try? NSRegularExpression(
    pattern: #"(?:https?://|at://|@)\S+"#,
    options: [.caseInsensitive]
  )

  /// - Parameters:
  ///   - prompt: The person's request, exactly as they wrote it.
  ///   - excluding: Text that is the subject of the mute, such as a muted word, and must not be
  ///     read as a length.
  ///   - modelDuration: The length the model passed, if any.
  static func resolve(prompt: String, excluding: String?, modelDuration: String?) -> Resolution {
    let request = requestText(prompt, excluding: excluding)
    let stated = Set(TimedMuteDurationParser.intervals(in: request))
    let suggested = modelDuration.flatMap { TimedMuteDurationParser.interval(in: $0) }

    if stated.count == 1, let interval = stated.first {
      return .interval(interval)
    }
    if stated.count > 1 {
      if let suggested, stated.contains(suggested) {
        return .interval(suggested)
      }
      return .ambiguous
    }
    guard asksForTemporaryMute(request) else { return .untilUnmuted }
    return .interval(suggested ?? defaultTemporaryInterval)
  }

  private static func requestText(_ prompt: String, excluding: String?) -> String {
    var text = prompt
    if let excluding {
      let trimmed = excluding.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        text = text.replacingOccurrences(
          of: trimmed,
          with: " ",
          options: [.caseInsensitive, .diacriticInsensitive]
        )
      }
    }
    guard let ignoredTokens else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return ignoredTokens.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
  }

  private static func asksForTemporaryMute(_ text: String) -> Bool {
    guard let temporaryCue else { return false }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return temporaryCue.firstMatch(in: text, range: range) != nil
  }
}

// MARK: - Display

enum TimedMuteFormatting {
  /// "Unmutes in 3 hours", or "Unmutes in under a minute" when the end is close or past.
  static func remainingDescription(until expiresAt: Date, now: Date = Date()) -> String {
    guard expiresAt.timeIntervalSince(now) >= 60 else {
      return String(
        localized: "Unmutes in under a minute",
        comment: "Shown beside a timed mute that ends within the next minute"
      )
    }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .full
    formatter.dateTimeStyle = .numeric
    let relative = formatter.localizedString(for: expiresAt, relativeTo: now)
    return String(
      localized: "Unmutes \(relative)",
      comment: "Shown beside a timed mute. The placeholder is a relative time such as 'in 3 hours'."
    )
  }

  /// "Mute ends Dec 12 at 4:30 PM", for a confirmation card.
  static func endDescription(_ expiresAt: Date) -> String {
    let date = expiresAt.formatted(date: .abbreviated, time: .shortened)
    return String(
      localized: "Mute ends \(date)",
      comment: "Shown on a confirmation for a timed mute. The placeholder is a date and time."
    )
  }
}
