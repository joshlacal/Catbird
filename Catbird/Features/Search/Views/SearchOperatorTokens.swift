//
//  SearchOperatorTokens.swift
//  Catbird
//
//  Pure model and query-editing helpers for tappable Search operator chips:
//  from:, mentions:, since:, until:, lang:, domain:, has:media, has:links.
//

import Foundation

// MARK: - Operator Token

enum SearchOperatorToken: String, CaseIterable, Identifiable, Sendable {
  case from = "from:"
  case mentions = "mentions:"
  case since = "since:"
  case until = "until:"
  case lang = "lang:"
  case domain = "domain:"
  case hasMedia = "has:media"
  case hasLinks = "has:links"

  var id: String { rawValue }

  var displayLabel: String { rawValue }

  var systemImage: String {
    switch self {
    case .from: "person"
    case .mentions: "at"
    case .since: "calendar.badge.plus"
    case .until: "calendar.badge.minus"
    case .lang: "globe"
    case .domain: "link"
    case .hasMedia: "photo"
    case .hasLinks: "safari"
    }
  }

  var hue: CatbirdHue? {
    switch self {
    case .from, .mentions: .pond
    case .since, .until: .goldenrod
    case .lang: .thistle
    case .domain, .hasLinks: .slate
    case .hasMedia: .mulberry
    }
  }

  var isHandleOperator: Bool {
    self == .from || self == .mentions
  }

  var isDateOperator: Bool {
    self == .since || self == .until
  }

  var isLanguageOperator: Bool {
    self == .lang
  }

  var isStandaloneToggle: Bool {
    self == .hasMedia || self == .hasLinks
  }
}

// MARK: - Language Option

struct SearchOperatorLanguageOption: Identifiable, Equatable, Sendable {
  let code: String
  let displayName: String

  var id: String { code }
}

// MARK: - Recent Language Storage

enum SearchOperatorRecentLanguages {
  private static let defaultsKey = "catbird.search.recentOperatorLanguages"
  private static let maxStored = 6

  static func load(defaults: UserDefaults = .standard) -> [String] {
    defaults.stringArray(forKey: defaultsKey) ?? []
  }

  static func record(_ code: String, defaults: UserDefaults = .standard) {
    let normalized = SearchOperatorQueryEditor.normalizeLanguageCode(code)
    guard !normalized.isEmpty else { return }
    var existing = load(defaults: defaults).filter { $0 != normalized }
    existing.insert(normalized, at: 0)
    if existing.count > maxStored {
      existing = Array(existing.prefix(maxStored))
    }
    defaults.set(existing, forKey: defaultsKey)
  }
}

// MARK: - Active Handle Context

struct SearchOperatorHandleContext: Equatable, Sendable {
  let operatorToken: SearchOperatorToken
  let partialHandle: String
}

// MARK: - Active Picker State Machine

struct SearchOperatorTapTransition: Equatable, Sendable {
  let activePicker: SearchOperatorActivePicker
  let updatedQuery: String?
}

enum SearchOperatorActivePicker: Equatable, Sendable {
  case none
  case handle(SearchOperatorHandleContext)
  case date(SearchOperatorToken)
  case language

  var isActive: Bool {
    self != .none
  }

  var handleContext: SearchOperatorHandleContext? {
    if case .handle(let context) = self {
      return context
    }
    return nil
  }

  var activeToken: SearchOperatorToken? {
    switch self {
    case .none:
      return nil
    case .handle(let context):
      return context.operatorToken
    case .date(let token):
      return token
    case .language:
      return .lang
    }
  }

  static func initial(for query: String) -> SearchOperatorActivePicker {
    if let context = SearchOperatorQueryEditor.activeHandleContext(in: query) {
      return .handle(context)
    }
    return .none
  }

  func transitioningOnTap(
    of token: SearchOperatorToken,
    query: String
  ) -> SearchOperatorTapTransition {
    switch token {
    case .since, .until:
      if self == .date(token) {
        return SearchOperatorTapTransition(activePicker: .none, updatedQuery: nil)
      }
      let normalized = SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: query)
      return SearchOperatorTapTransition(
        activePicker: .date(token),
        updatedQuery: normalized == query ? nil : normalized
      )

    case .lang:
      if self == .language {
        return SearchOperatorTapTransition(activePicker: .none, updatedQuery: nil)
      }
      let normalized = SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: query)
      return SearchOperatorTapTransition(
        activePicker: .language,
        updatedQuery: normalized == query ? nil : normalized
      )

    case .from, .mentions:
      let updated = SearchOperatorQueryEditor.insertOperator(token, into: query)
      let nextPicker = Self.initial(for: updated)
      return SearchOperatorTapTransition(activePicker: nextPicker, updatedQuery: updated)

    case .domain, .hasMedia, .hasLinks:
      let updated = SearchOperatorQueryEditor.insertOperator(token, into: query)
      return SearchOperatorTapTransition(activePicker: .none, updatedQuery: updated)
    }
  }

  func syncing(withQuery query: String) -> SearchOperatorActivePicker {
    if let context = SearchOperatorQueryEditor.activeHandleContext(in: query) {
      return .handle(context)
    }
    if case .handle = self {
      return .none
    }
    return self
  }
}

// MARK: - Query Editor

enum SearchOperatorQueryEditor: Sendable {
  private static let fallbackLanguageCodes = ["en", "ja", "es", "pt", "fr", "de", "ko", "zh"]

  /// Formats `date` as ISO-style calendar date `YYYY-MM-DD` (using calendar year `yyyy`, never week-year `YYYY`).
  static func formatDate(
    _ date: Date,
    calendar: Calendar = Calendar(identifier: .gregorian),
    timeZone: TimeZone = .current
  ) -> String {
    var cal = calendar
    cal.timeZone = timeZone
    let comps = cal.dateComponents([.year, .month, .day], from: date)
    let year = comps.year ?? 1970
    let month = comps.month ?? 1
    let day = comps.day ?? 1
    return String(format: "%04d-%02d-%02d", year, month, day)
  }

  /// Normalizes a BCP-47 / ISO language identifier to a compact lowercase ISO code (e.g. "en-US" -> "en").
  static func normalizeLanguageCode(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmed.isEmpty, trimmed != "system" else { return "" }
    let primary = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? trimmed
    return primary.filter { $0.isLetter }
  }

  /// Inserts (or toggles, for standalone flags) an operator token into `query`.
  static func insertOperator(_ token: SearchOperatorToken, into query: String) -> String {
    if token.isStandaloneToggle {
      return toggleStandaloneToken(token.rawValue, in: query)
    }

    let lower = query.lowercased()
    let prefix = token.rawValue.lowercased()
    if lower.hasSuffix(prefix), isTokenBoundary(beforeSuffixOfLength: prefix.count, in: query) {
      return query
    }

    let trimmedRight = trimTrailingWhitespace(query)
    if trimmedRight.isEmpty {
      return token.rawValue
    }
    return "\(trimmedRight) \(token.rawValue)"
  }

  /// Inserts the `from:me` shortcut, replacing a trailing incomplete `from:` if present.
  static func insertFromMe(into query: String) -> String {
    applyHandle("me", for: .from, into: query)
  }

  /// Applies a selected handle (or `me`) to a `from:` or `mentions:` operator in `query`.
  static func applyHandle(
    _ handle: String,
    for operatorToken: SearchOperatorToken,
    into query: String
  ) -> String {
    guard operatorToken.isHandleOperator else { return query }
    let trimmedHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanHandle = trimmedHandle.hasPrefix("@") ? String(trimmedHandle.dropFirst()) : trimmedHandle
    guard !cleanHandle.isEmpty else { return query }

    let replacement = "\(operatorToken.rawValue)\(cleanHandle) "
    if let active = trailingTokenRange(for: operatorToken, in: query) {
      var updated = query
      updated.replaceSubrange(active, with: replacement)
      return updated
    }

    let trimmedRight = trimTrailingWhitespace(query)
    if trimmedRight.isEmpty {
      return replacement
    }
    return "\(trimmedRight) \(replacement)"
  }

  /// Formats `date` as `YYYY-MM-DD` and applies `since:YYYY-MM-DD` or `until:YYYY-MM-DD`.
  static func applyDate(
    _ date: Date,
    for operatorToken: SearchOperatorToken,
    into query: String,
    calendar: Calendar = Calendar(identifier: .gregorian),
    timeZone: TimeZone = .current
  ) -> String {
    guard operatorToken.isDateOperator else { return query }
    let formatted = formatDate(date, calendar: calendar, timeZone: timeZone)
    let tokenValue = "\(operatorToken.rawValue)\(formatted)"
    return upsertValueToken(prefix: operatorToken.rawValue, valueToken: tokenValue, into: query)
  }

  /// Formats and applies `lang:<code>` into `query`.
  static func applyLanguageCode(_ code: String, into query: String) -> String {
    let clean = normalizeLanguageCode(code)
    guard !clean.isEmpty else { return query }
    let tokenValue = "\(SearchOperatorToken.lang.rawValue)\(clean)"
    return upsertValueToken(
      prefix: SearchOperatorToken.lang.rawValue,
      valueToken: tokenValue,
      into: query
    )
  }

  /// Detects if the caret at the end of `query` is currently editing a `from:` or `mentions:` handle.
  static func activeHandleContext(in query: String) -> SearchOperatorHandleContext? {
    guard !query.isEmpty, let lastChar = query.last, !lastChar.isWhitespace else {
      return nil
    }
    let lastWhitespace = query.lastIndex(where: \.isWhitespace)
    let tokenStart = lastWhitespace.map { query.index(after: $0) } ?? query.startIndex
    let lastToken = String(query[tokenStart...])
    let lower = lastToken.lowercased()

    for operatorToken in [SearchOperatorToken.from, SearchOperatorToken.mentions] {
      let prefix = operatorToken.rawValue.lowercased()
      if lower.hasPrefix(prefix) {
        let partial = String(lastToken.dropFirst(operatorToken.rawValue.count))
        let strippedAt = partial.hasPrefix("@") ? String(partial.dropFirst()) : partial
        return SearchOperatorHandleContext(operatorToken: operatorToken, partialHandle: strippedAt)
      }
    }
    return nil
  }

  /// Strips a trailing empty `from:` or `mentions:` operator token (e.g. `"from:"` or `"atproto mentions:"`)
  /// while leaving non-empty handle tokens such as `"from:ali"` intact.
  static func strippingEmptyTrailingHandleOperator(from query: String) -> String {
    guard let context = activeHandleContext(in: query), context.partialHandle.isEmpty else {
      return query
    }
    guard let range = trailingTokenRange(for: context.operatorToken, in: query) else {
      return query
    }
    let prefix = trimTrailingWhitespace(String(query[..<range.lowerBound]))
    return prefix.isEmpty ? "" : "\(prefix) "
  }

  /// Returns `true` if `token` is the active picker's operator or is already present in `query`.
  static func isTokenSelected(
    _ token: SearchOperatorToken,
    activePicker: SearchOperatorActivePicker,
    in query: String
  ) -> Bool {
    if activePicker.activeToken == token {
      return true
    }
    return containsOperator(token, in: query)
  }

  /// Returns `true` if `token` is already present in `query`.
  static func containsOperator(_ token: SearchOperatorToken, in query: String) -> Bool {
    let parts = query.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
    let prefix = token.rawValue.lowercased()
    if token.isStandaloneToggle {
      return parts.contains(prefix)
    }
    return parts.contains { $0.hasPrefix(prefix) }
  }

  /// Builds ordered, deduplicated ISO language options from recent picks, primary setting,
  /// device preferred languages, and common fallbacks.
  static func suggestedLanguages(
    preferredLanguages: [String] = Locale.preferredLanguages,
    recentCodes: [String] = [],
    primarySetting: String? = nil,
    locale: Locale = .current,
    limit: Int = 10
  ) -> [SearchOperatorLanguageOption] {
    var orderedCodes: [String] = []
    func appendUnique(_ raw: String?) {
      guard let raw else { return }
      let normalized = normalizeLanguageCode(raw)
      guard !normalized.isEmpty, !orderedCodes.contains(normalized) else { return }
      orderedCodes.append(normalized)
    }

    for recent in recentCodes { appendUnique(recent) }
    appendUnique(primarySetting)
    for device in preferredLanguages { appendUnique(device) }
    for fallback in fallbackLanguageCodes { appendUnique(fallback) }

    return orderedCodes.prefix(limit).map { code in
      let name = locale.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code.uppercased()
      return SearchOperatorLanguageOption(code: code, displayName: name)
    }
  }

  // MARK: - Private Helpers

  private static func toggleStandaloneToken(_ token: String, in query: String) -> String {
    let lowerToken = token.lowercased()
    let parts = query.split(whereSeparator: \.isWhitespace).map(String.init)
    if parts.contains(where: { $0.lowercased() == lowerToken }) {
      let remaining = parts.filter { $0.lowercased() != lowerToken }
      return remaining.isEmpty ? "" : remaining.joined(separator: " ") + " "
    }
    let trimmedRight = trimTrailingWhitespace(query)
    if trimmedRight.isEmpty {
      return "\(token) "
    }
    return "\(trimmedRight) \(token) "
  }

  private static func upsertValueToken(
    prefix: String,
    valueToken: String,
    into query: String
  ) -> String {
    let lowerPrefix = prefix.lowercased()
    let parts = query.split(whereSeparator: \.isWhitespace).map(String.init)
    var replaced = false
    var updatedParts: [String] = []
    updatedParts.reserveCapacity(parts.count + 1)

    for part in parts {
      if !replaced, part.lowercased().hasPrefix(lowerPrefix) {
        updatedParts.append(valueToken)
        replaced = true
      } else {
        updatedParts.append(part)
      }
    }

    if !replaced {
      updatedParts.append(valueToken)
    }

    return updatedParts.joined(separator: " ") + " "
  }

  private static func trailingTokenRange(
    for operatorToken: SearchOperatorToken,
    in query: String
  ) -> Range<String.Index>? {
    guard !query.isEmpty, let last = query.last, !last.isWhitespace else { return nil }
    let lastWhitespace = query.lastIndex(where: \.isWhitespace)
    let tokenStart = lastWhitespace.map { query.index(after: $0) } ?? query.startIndex
    let candidate = query[tokenStart...]
    guard candidate.lowercased().hasPrefix(operatorToken.rawValue.lowercased()) else { return nil }
    return tokenStart..<query.endIndex
  }

  private static func isTokenBoundary(beforeSuffixOfLength length: Int, in text: String) -> Bool {
    guard text.count >= length else { return false }
    let index = text.index(text.endIndex, offsetBy: -length)
    guard index > text.startIndex else { return true }
    return text[text.index(before: index)].isWhitespace
  }

  private static func trimTrailingWhitespace(_ text: String) -> String {
    var result = text
    while let last = result.last, last.isWhitespace {
      result.removeLast()
    }
    return result
  }
}
