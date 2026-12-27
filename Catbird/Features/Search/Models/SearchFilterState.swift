//
//  SearchFilterState.swift
//  Catbird
//
//  The single source of truth for applied post-search filters.
//  Maps directly onto the app.bsky.feed.searchPostsV2 API schema.
//

import Foundation
import Petrel

/// Reply filtering options for post search.
public enum SearchReplyMode: String, Codable, CaseIterable, Identifiable, Sendable {
  case any
  case excludeReplies
  case repliesOnly

  public var id: String { rawValue }

  public var localizedDisplayName: LocalizedStringResource {
    switch self {
    case .any:
      return LocalizedStringResource(
        "Any replies",
        comment: "Search filter option to include both posts and replies"
      )
    case .excludeReplies:
      return LocalizedStringResource(
        "Exclude replies",
        comment: "Search filter option to exclude replies from post results"
      )
    case .repliesOnly:
      return LocalizedStringResource(
        "Replies only",
        comment: "Search filter option to show only replies in post results"
      )
    }
  }

  public var displayName: String {
    String(localized: localizedDisplayName)
  }
}

/// Date-range options for post search, mapped to `since`/`until`.
public enum SearchDateRange: String, Codable, CaseIterable, Identifiable, Sendable {
  case anytime
  case today
  case week
  case month
  case year
  case custom

  public var id: String { rawValue }

  public var localizedDisplayName: LocalizedStringResource {
    switch self {
    case .anytime:
      return LocalizedStringResource(
        "Anytime",
        comment: "Search date filter option for all dates"
      )
    case .today:
      return LocalizedStringResource(
        "Today",
        comment: "Search date filter option for posts from today"
      )
    case .week:
      return LocalizedStringResource(
        "This week",
        comment: "Search date filter option for posts from the past week"
      )
    case .month:
      return LocalizedStringResource(
        "This month",
        comment: "Search date filter option for posts from the past month"
      )
    case .year:
      return LocalizedStringResource(
        "This year",
        comment: "Search date filter option for posts from the past year"
      )
    case .custom:
      return LocalizedStringResource(
        "Custom range",
        comment: "Search date filter option for a custom start and end date"
      )
    }
  }

  public var displayName: String {
    String(localized: localizedDisplayName)
  }
}

/// One human-readable line describing an active filter, for saved-search summaries.
public struct SearchFilterSummaryItem: Hashable, Identifiable, Sendable {
  public let icon: String
  public let text: String

  public var id: String { "\(icon)|\(text)" }
}

/// Identifies a single typed or exclusion filter field that can be dismissed individually.
public enum SearchTypedFilterKind: String, CaseIterable, Hashable, Identifiable, Sendable {
  case author
  case excludeAuthor
  case mentions
  case excludeMentions
  case domain
  case excludeDomain
  case url
  case excludeURL
  case topic
  case hashtag
  case excludeHashtag

  fileprivate var field: WritableKeyPath<SearchFilterState, String?> {
    switch self {
    case .author: \.author
    case .mentions: \.mentions
    case .domain: \.domain
    case .url: \.url
    case .hashtag: \.hashtag
    case .topic: \.topic
    case .excludeAuthor: \.excludeAuthor
    case .excludeMentions: \.excludeMentions
    case .excludeDomain: \.excludeDomain
    case .excludeURL: \.excludeURL
    case .excludeHashtag: \.excludeHashtag
    }
  }

  public var id: String { rawValue }
}

/// One active typed/exclusion filter chip with its kind for individual one-tap dismissal.
public struct SearchActiveTypedFilter: Hashable, Identifiable, Sendable {
  public let kind: SearchTypedFilterKind
  public let icon: String
  public let text: String

  public var id: SearchTypedFilterKind { kind }
}

/// Applied search filters that map directly onto real searchPostsV2 parameters.
public struct SearchFilterState: Codable, Equatable, Sendable {
  public var sort: SearchSort = .top
  public var author: String?
  public var mentions: String?
  public var domain: String?
  public var url: String?
  public var hashtag: String?
  public var topic: String?

  public var excludeAuthor: String?
  public var excludeMentions: String?
  public var excludeDomain: String?
  public var excludeURL: String?
  public var excludeHashtag: String?

  public var dateRange: SearchDateRange = .anytime
  public var customStartDate: Date?
  public var customEndDate: Date?

  /// BCP-47 language code (single). `nil` == any language.
  public var language: String?

  public var replyMode: SearchReplyMode = .any
  public var hasMedia: Bool = false
  public var hasVideo: Bool = false
  public var following: Bool = false

  public init(
    sort: SearchSort = .top,
    author: String? = nil,
    mentions: String? = nil,
    domain: String? = nil,
    url: String? = nil,
    hashtag: String? = nil,
    topic: String? = nil,
    excludeAuthor: String? = nil,
    excludeMentions: String? = nil,
    excludeDomain: String? = nil,
    excludeURL: String? = nil,
    excludeHashtag: String? = nil,
    dateRange: SearchDateRange = .anytime,
    customStartDate: Date? = nil,
    customEndDate: Date? = nil,
    language: String? = nil,
    replyMode: SearchReplyMode = .any,
    hasMedia: Bool = false,
    hasVideo: Bool = false,
    following: Bool = false
  ) {
    self.sort = sort
    self.author = author
    self.mentions = mentions
    self.domain = domain
    self.url = url
    self.hashtag = hashtag
    self.topic = topic
    self.excludeAuthor = excludeAuthor
    self.excludeMentions = excludeMentions
    self.excludeDomain = excludeDomain
    self.excludeURL = excludeURL
    self.excludeHashtag = excludeHashtag
    self.dateRange = dateRange
    self.customStartDate = customStartDate
    self.customEndDate = customEndDate
    self.language = language
    self.replyMode = replyMode
    self.hasMedia = hasMedia
    self.hasVideo = hasVideo
    self.following = following
  }

  // MARK: - Active Filter Counting & Categories

  /// Number of active filter categories (sort is a mode/tab, not a filter category).
  public var activeFilterCount: Int {
    var count = 0
    if hasAuthorFilter { count += 1 }
    if hasMentionsFilter { count += 1 }
    if hasDomainFilter { count += 1 }
    if hasURLFilter { count += 1 }
    if hasHashtagFilter { count += 1 }
    if isNonEmpty(topic) { count += 1 }
    if hasDateFilter { count += 1 }
    if hasLanguageFilter { count += 1 }
    if replyMode != .any { count += 1 }
    if hasMedia { count += 1 }
    if hasVideo { count += 1 }
    if following { count += 1 }
    return count
  }

  /// One entry per active filter (sort excluded), matching what `activeFilterCount` counts.
  public var summaryItems: [SearchFilterSummaryItem] {
    summaryItems(locale: .current)
  }

  /// Locale-aware active typed/exclusion filter chips for individual one-tap dismissal.
  public func activeTypedFilters(locale: Locale = .current) -> [SearchActiveTypedFilter] {
    activeAccountTypedFilters(locale: locale)
      + activeLinkTypedFilters(locale: locale)
      + activeTopicTypedFilters(locale: locale)
  }

  private static func localizedFilterText(
    _ resource: LocalizedStringResource,
    locale: Locale
  ) -> String {
    var localizedResource = resource
    localizedResource.locale = locale
    return String(localized: localizedResource)
  }

  private func activeAccountTypedFilters(locale: Locale) -> [SearchActiveTypedFilter] {
    var items: [SearchActiveTypedFilter] = []
    if let value = Self.trimmedValue(author) {
      let handle = Self.handleText(value)
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "From \(handle)",
          comment: "Active search filter chip for posts by a specific author — variable is an @handle or DID"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .author, icon: "person", text: text))
    }
    if let value = Self.trimmedValue(excludeAuthor) {
      let handle = Self.handleText(value)
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Not from \(handle)",
          comment: "Active search filter chip excluding posts by an author — variable is an @handle or DID"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .excludeAuthor, icon: "person.slash", text: text))
    }
    if let value = Self.trimmedValue(mentions) {
      let handle = Self.handleText(value)
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Mentions \(handle)",
          comment: "Active search filter chip for posts mentioning an account — variable is an @handle or DID"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .mentions, icon: "at", text: text))
    }
    if let value = Self.trimmedValue(excludeMentions) {
      let handle = Self.handleText(value)
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Doesn’t mention \(handle)",
          comment: "Active search filter chip excluding posts mentioning an account — variable is an @handle or DID"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .excludeMentions, icon: "at", text: text))
    }
    return items
  }

  private func activeLinkTypedFilters(locale: Locale) -> [SearchActiveTypedFilter] {
    var items: [SearchActiveTypedFilter] = []
    if let value = Self.trimmedValue(domain) {
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Links to \(value)",
          comment: "Active search filter chip for posts linking to a domain or URL — variable is a domain or URL"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .domain, icon: "globe", text: text))
    }
    if let value = Self.trimmedValue(excludeDomain) {
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "No links to \(value)",
          comment: "Active search filter chip excluding posts linking to a domain — variable is a domain"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .excludeDomain, icon: "globe", text: text))
    }
    if let value = Self.trimmedValue(url) {
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Links to \(value)",
          comment: "Active search filter chip for posts linking to a domain or URL — variable is a domain or URL"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .url, icon: "link", text: text))
    }
    if let value = Self.trimmedValue(excludeURL) {
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Doesn’t link to \(value)",
          comment: "Active search filter chip excluding posts linking to a URL — variable is a URL"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .excludeURL, icon: "link", text: text))
    }
    return items
  }

  private func activeTopicTypedFilters(locale: Locale) -> [SearchActiveTypedFilter] {
    var items: [SearchActiveTypedFilter] = []
    if let value = Self.trimmedValue(topic) {
      let text = Self.localizedFilterText(
        LocalizedStringResource("Topic · \(value)", comment: "Filter on a topic selected by the author"),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .topic, icon: "tag", text: text))
    }
    if let value = Self.trimmedValue(hashtag) {
      items.append(SearchActiveTypedFilter(kind: .hashtag, icon: "number", text: Self.hashtagText(value)))
    }
    if let value = Self.trimmedValue(excludeHashtag) {
      let tag = Self.hashtagText(value)
      let text = Self.localizedFilterText(
        LocalizedStringResource(
          "Without \(tag)",
          comment: "Active search filter chip excluding a hashtag — variable is a #hashtag"
        ),
        locale: locale
      )
      items.append(SearchActiveTypedFilter(kind: .excludeHashtag, icon: "number", text: text))
    }
    return items
  }

  /// Locale-aware active filter summary items so SwiftUI views can pass `@Environment(\.locale)`.
  public func summaryItems(locale: Locale) -> [SearchFilterSummaryItem] {
    var items = activeTypedFilters(locale: locale).map {
      SearchFilterSummaryItem(icon: $0.icon, text: $0.text)
    }
    func add(_ icon: String, _ text: String) {
      items.append(SearchFilterSummaryItem(icon: icon, text: text))
    }
    func localized(_ resource: LocalizedStringResource) -> String {
      var localizedResource = resource
      localizedResource.locale = locale
      return String(localized: localizedResource)
    }
    if hasDateFilter { add("calendar", localized(dateRange.localizedDisplayName)) }
    if let value = Self.trimmedValue(language) {
      add("character.bubble", locale.localizedString(forLanguageCode: value) ?? value.uppercased())
    }
    if replyMode != .any { add("arrowshape.turn.up.left", localized(replyMode.localizedDisplayName)) }
    if hasMedia {
      add("photo", localized(LocalizedStringResource(
        "Has media",
        comment: "Active search filter chip for posts containing media"
      )))
    }
    if hasVideo {
      add("video", localized(LocalizedStringResource(
        "Has video",
        comment: "Active search filter chip for posts containing video"
      )))
    }
    if following {
      add("person.2", localized(LocalizedStringResource(
        "People you follow",
        comment: "Active search filter chip for posts from followed accounts"
      )))
    }
    return items
  }

  public var hasAuthorFilter: Bool {
    isNonEmpty(author) || isNonEmpty(excludeAuthor)
  }

  public var hasMentionsFilter: Bool {
    isNonEmpty(mentions) || isNonEmpty(excludeMentions)
  }

  public var hasDomainFilter: Bool {
    isNonEmpty(domain) || isNonEmpty(excludeDomain)
  }

  public var hasURLFilter: Bool {
    isNonEmpty(url) || isNonEmpty(excludeURL)
  }

  public var hasHashtagFilter: Bool {
    isNonEmpty(hashtag) || isNonEmpty(excludeHashtag)
  }

  public var hasDateFilter: Bool {
    switch dateRange {
    case .anytime:
      return false
    case .today, .week, .month, .year:
      return true
    case .custom:
      return customStartDate != nil || customEndDate != nil
    }
  }

  public var hasLanguageFilter: Bool {
    isNonEmpty(language)
  }

  /// Returns true when post-specific filters are active.
  /// Note: Language is general and does not restrict result scopes, matching social-app's POST_ONLY_FILTER_KEYS.
  public var hasPostOnlyFilters: Bool {
    hasAuthorFilter || hasMentionsFilter || hasDomainFilter || hasURLFilter || hasHashtagFilter || isNonEmpty(topic)
      || hasDateFilter || replyMode != .any || hasMedia || hasVideo || following
  }

  /// True when nothing deviates from the neutral default (top + no filters).
  public var isDefault: Bool {
    activeFilterCount == 0 && sort == .top
  }

  /// API `sort` string ("top" | "latest").
  public var sortValue: String { sort.rawValue }

  /// API `lang` container, or nil for any language.
  public var languageContainer: LanguageCodeContainer? {
    language.flatMap { l in
      let trimmed = l.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : LanguageCodeContainer(languageCode: trimmed)
    }
  }

  // MARK: - Validation

  public var isValid: Bool {
    isValidTopic && authorValidationError == nil && mentionsValidationError == nil && domainValidationError == nil
      && urlValidationError == nil && excludeAuthorValidationError == nil && excludeMentionsValidationError == nil
      && excludeDomainValidationError == nil && excludeURLValidationError == nil
  }

  public var isValidTopic: Bool {
    guard let topic = Self.trimmedValue(topic) else { return true }
    return topic.count <= 100 && topic.utf8.count <= 1000
  }

  public var authorValidationError: String? {
    Self.validateIdentifier(
      author,
      fieldName: String(localized: "Author", comment: "Search filter field name for post author")
    )
  }

  public var mentionsValidationError: String? {
    Self.validateIdentifier(
      mentions,
      fieldName: String(localized: "Mentions", comment: "Search filter field name for mentioned account")
    )
  }

  public var excludeAuthorValidationError: String? {
    Self.validateIdentifier(
      excludeAuthor,
      fieldName: String(localized: "Exclude Author", comment: "Search filter field name for excluded author")
    )
  }

  public var excludeMentionsValidationError: String? {
    Self.validateIdentifier(
      excludeMentions,
      fieldName: String(localized: "Exclude Mentions", comment: "Search filter field name for excluded mention")
    )
  }

  public var domainValidationError: String? {
    Self.validateDomain(
      domain,
      fieldName: String(localized: "Domain", comment: "Search filter field name for linked domain")
    )
  }

  public var excludeDomainValidationError: String? {
    Self.validateDomain(
      excludeDomain,
      fieldName: String(localized: "Exclude Domain", comment: "Search filter field name for excluded domain")
    )
  }

  public var urlValidationError: String? {
    Self.validateURL(
      url,
      fieldName: String(localized: "URL", comment: "Search filter field name for exact link URL")
    )
  }

  public var excludeURLValidationError: String? {
    Self.validateURL(
      excludeURL,
      fieldName: String(localized: "Exclude URL", comment: "Search filter field name for excluded link URL")
    )
  }

  private static func validateIdentifier(_ value: String?, fieldName: String) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
      return nil
    }
    let sanitized = value.hasPrefix("@") ? String(value.dropFirst()) : value
    if sanitized.isEmpty {
      return String(
        localized: "\(fieldName) cannot be empty",
        comment: "Validation error when a handle filter field is empty — variable is the localized field name"
      )
    }
    do {
      _ = try ATIdentifier(string: sanitized)
      return nil
    } catch {
      return String(
        localized: "Enter a handle like alice.bsky.social",
        comment: "Validation error when a search filter handle or DID is malformed"
      )
    }
  }

  private static func validateDomain(_ value: String?, fieldName: String) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
      return nil
    }
    if value.contains(" ") || value.contains("/") || value.contains(":") {
      return String(
        localized: "\(fieldName) must be a valid domain (e.g. nytimes.com)",
        comment: "Validation error when a domain filter is invalid — variable is the localized field name"
      )
    }
    return nil
  }

  private static func validateURL(_ value: String?, fieldName: String) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
      return nil
    }
    guard let url = URL(string: value), url.scheme != nil, (try? URI(uriString: value)) != nil else {
      return String(
        localized: "\(fieldName) must be a full link, like https://example.com/page",
        comment: "Validation error when a URL filter is invalid — variable is the localized field name"
      )
    }
    return nil
  }

  // MARK: - Mutating Helpers

  public mutating func reset() {
    self = SearchFilterState()
  }

  /// Clears a single typed or exclusion filter without disturbing any other active filters.
  public mutating func clearTypedFilter(_ kind: SearchTypedFilterKind) {
    self[keyPath: kind.field] = nil
  }

  /// The sheet edits a copy so cancelling never changes the current search.
  var customDateDraft: SearchFilterState {
    var draft = self
    draft.selectDateRange(.custom)
    return draft
  }

  /// Selects a range and ensures a custom range owns concrete editable dates.
  public mutating func selectDateRange(
    _ range: SearchDateRange,
    now: Date = Date(),
    calendar: Calendar = .current
  ) {
    dateRange = range
    if range == .custom {
      if customStartDate == nil && customEndDate == nil {
        customStartDate = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        customEndDate = now
      }
    } else {
      customStartDate = nil
      customEndDate = nil
    }
  }

  /// Maps `dateRange` (+ custom dates) to API `since`/`until` ISO8601 strings.
  /// The API's `until` bound is exclusive, while the UI's end date is inclusive.
  public func dateBounds(
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> (since: String?, until: String?) {
    switch dateRange {
    case .anytime:
      return (nil, nil)
    case .today:
      return (Self.iso(Self.daysAgo(1, from: now, calendar: calendar)), nil)
    case .week:
      return (Self.iso(Self.daysAgo(7, from: now, calendar: calendar)), nil)
    case .month:
      return (Self.iso(Self.daysAgo(30, from: now, calendar: calendar)), nil)
    case .year:
      return (Self.iso(Self.daysAgo(365, from: now, calendar: calendar)), nil)
    case .custom:
      guard let start = customStartDate, let end = customEndDate else {
        return (nil, nil)
      }
      let (earlier, later) = start <= end ? (start, end) : (end, start)
      let inclusiveEnd = calendar.date(byAdding: .day, value: 1, to: later) ?? later
      return (Self.iso(earlier), Self.iso(inclusiveEnd))
    }
  }

  // MARK: - SearchPostsV2 Parameters Mapping

  public func toSearchPostsV2Parameters(
    query: String,
    cursor: String? = nil,
    limit: Int = 25
  ) -> AppBskyFeedSearchPostsV2.Parameters {
    let bounds = dateBounds()

    let languagesList: [LanguageCodeContainer]? = language.flatMap { l in
      let clean = l.trimmingCharacters(in: .whitespacesAndNewlines)
      return clean.isEmpty ? nil : [LanguageCodeContainer(languageCode: clean)]
    }

    let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    return AppBskyFeedSearchPostsV2.Parameters(
      cursor: cursor,
      limit: limit,
      query: cleanQuery.isEmpty ? nil : cleanQuery,
      sort: sort.searchPostsV2Value,
      authors: Self.identifierList(author),
      mentions: Self.identifierList(mentions),
      domains: Self.trimmedList(domain),
      urls: Self.uriList(url),
      hashtags: Self.hashtagList(hashtag),
      topics: Self.trimmedList(topic),
      excludeAuthors: Self.identifierList(excludeAuthor),
      excludeMentions: Self.identifierList(excludeMentions),
      excludeDomains: Self.trimmedList(excludeDomain),
      excludeUrls: Self.uriList(excludeURL),
      excludeHashtags: Self.hashtagList(excludeHashtag),
      since: bounds.since,
      until: bounds.until,
      languages: languagesList,
      hasMedia: hasMedia ? true : nil,
      hasVideo: hasVideo ? true : nil,
      excludeReplies: replyMode == .excludeReplies ? true : nil,
      repliesOnly: replyMode == .repliesOnly ? true : nil,
      following: following ? true : nil
    )
  }

  // MARK: - Private Helpers

  private func isNonEmpty(_ string: String?) -> Bool {
    guard let string = string?.trimmingCharacters(in: .whitespacesAndNewlines) else {
      return false
    }
    return !string.isEmpty
  }
  private static func trimmedValue(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func handleText(_ value: String) -> String {
    value.hasPrefix("@") || value.hasPrefix("did:") ? value : "@\(value)"
  }

  private static func hashtagText(_ value: String) -> String {
    value.hasPrefix("#") ? value : "#\(value)"
  }

  private static func identifierList(_ value: String?) -> [ATIdentifier]? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    let sanitized = value.hasPrefix("@") ? String(value.dropFirst()) : value
    guard !sanitized.isEmpty, let id = try? ATIdentifier(string: sanitized) else { return nil }
    return [id]
  }

  private static func trimmedList(_ value: String?) -> [String]? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return [value]
  }

  private static func uriList(_ value: String?) -> [URI]? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
          let uri = try? URI(uriString: value) else { return nil }
    return [uri]
  }

  private static func hashtagList(_ value: String?) -> [String]? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    let sanitized = value.hasPrefix("#") ? String(value.dropFirst()) : value
    return sanitized.isEmpty ? nil : [sanitized]
  }

  private static func daysAgo(_ days: Int, from date: Date, calendar: Calendar) -> Date {
    calendar.date(byAdding: .day, value: -days, to: date) ?? date
  }

  private static func iso(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  // MARK: - Codable Decoding with Fallbacks

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    sort = try container.decodeIfPresent(SearchSort.self, forKey: .sort) ?? .top
    author = try container.decodeIfPresent(String.self, forKey: .author)
    mentions = try container.decodeIfPresent(String.self, forKey: .mentions)
    domain = try container.decodeIfPresent(String.self, forKey: .domain)
    url = try container.decodeIfPresent(String.self, forKey: .url)
    hashtag = try container.decodeIfPresent(String.self, forKey: .hashtag)
    topic = try container.decodeIfPresent(String.self, forKey: .topic)
    excludeAuthor = try container.decodeIfPresent(String.self, forKey: .excludeAuthor)
    excludeMentions = try container.decodeIfPresent(String.self, forKey: .excludeMentions)
    excludeDomain = try container.decodeIfPresent(String.self, forKey: .excludeDomain)
    excludeURL = try container.decodeIfPresent(String.self, forKey: .excludeURL)
    excludeHashtag = try container.decodeIfPresent(String.self, forKey: .excludeHashtag)
    dateRange = try container.decodeIfPresent(SearchDateRange.self, forKey: .dateRange) ?? .anytime
    customStartDate = try container.decodeIfPresent(Date.self, forKey: .customStartDate)
    customEndDate = try container.decodeIfPresent(Date.self, forKey: .customEndDate)
    language = try container.decodeIfPresent(String.self, forKey: .language)
    replyMode = try container.decodeIfPresent(SearchReplyMode.self, forKey: .replyMode) ?? .any
    hasMedia = try container.decodeIfPresent(Bool.self, forKey: .hasMedia) ?? false
    hasVideo = try container.decodeIfPresent(Bool.self, forKey: .hasVideo) ?? false
    following = try container.decodeIfPresent(Bool.self, forKey: .following) ?? false
  }
}
