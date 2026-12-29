//
//  SearchOperatorChipTests.swift
//  CatbirdTests
//

import Foundation
import Testing

@testable import Catbird

@Suite("Search Operator Chips")
struct SearchOperatorChipTests {
  @Test("All 8 expected operator tokens are exposed in order")
  func allExpectedTokensPresent() {
    #expect(
      SearchOperatorToken.allCases.map(\.rawValue) == [
        "from:", "mentions:", "since:", "until:", "lang:", "domain:", "has:media", "has:links"
      ]
    )
  }

  @Test("Token insertion adds clean spacing and toggles standalone has: flags")
  func tokenInsertionAndToggle() {
    #expect(SearchOperatorQueryEditor.insertOperator(.from, into: "") == "from:")
    #expect(SearchOperatorQueryEditor.insertOperator(.from, into: "swift") == "swift from:")
    #expect(SearchOperatorQueryEditor.insertOperator(.from, into: "swift from:") == "swift from:")

    #expect(SearchOperatorQueryEditor.insertOperator(.mentions, into: "cats") == "cats mentions:")
    #expect(SearchOperatorQueryEditor.insertOperator(.domain, into: "") == "domain:")

    let withMedia = SearchOperatorQueryEditor.insertOperator(.hasMedia, into: "sunset")
    #expect(withMedia == "sunset has:media ")
    #expect(SearchOperatorQueryEditor.containsOperator(.hasMedia, in: withMedia))

    let toggledOff = SearchOperatorQueryEditor.insertOperator(.hasMedia, into: withMedia)
    #expect(toggledOff == "sunset ")
    #expect(!SearchOperatorQueryEditor.containsOperator(.hasMedia, in: toggledOff))

    let withLinks = SearchOperatorQueryEditor.insertOperator(.hasLinks, into: "")
    #expect(withLinks == "has:links ")
  }

  @Test("from:me shortcut inserts cleanly and replaces incomplete trailing from: token")
  func fromMeShortcut() {
    #expect(SearchOperatorQueryEditor.insertFromMe(into: "") == "from:me ")
    #expect(SearchOperatorQueryEditor.insertFromMe(into: "from:") == "from:me ")
    #expect(SearchOperatorQueryEditor.insertFromMe(into: "swift from:al") == "swift from:me ")
    #expect(SearchOperatorQueryEditor.insertFromMe(into: "swift") == "swift from:me ")
  }

  @Test("Active handle context detects from:/mentions: editing and completes handles")
  func handleTypeaheadContextAndCompletion() {
    #expect(
      SearchOperatorQueryEditor.activeHandleContext(in: "from:")
        == SearchOperatorHandleContext(operatorToken: .from, partialHandle: "")
    )
    #expect(
      SearchOperatorQueryEditor.activeHandleContext(in: "atproto mentions:@jay")
        == SearchOperatorHandleContext(operatorToken: .mentions, partialHandle: "jay")
    )
    // Once terminated by whitespace, active handle typeahead stops.
    #expect(SearchOperatorQueryEditor.activeHandleContext(in: "from:alice.bsky.social ") == nil)

    let completed = SearchOperatorQueryEditor.applyHandle(
      "@alice.bsky.social",
      for: .from,
      into: "swift from:ali"
    )
    #expect(completed == "swift from:alice.bsky.social ")
  }

  @Test("since: and until: format exact YYYY-MM-DD calendar dates including year-end boundary")
  func dateOperatorFormatting() throws {
    var gregorian = Calendar(identifier: .gregorian)
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    gregorian.timeZone = utc

    // Dec 31, 2025 is in ISO week 1 of 2026 — verifies calendar year yyyy (not week-year YYYY).
    let dec31 = try #require(
      gregorian.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 12))
    )
    #expect(
      SearchOperatorQueryEditor.formatDate(dec31, calendar: gregorian, timeZone: utc)
        == "2025-12-31"
    )

    let withSince = SearchOperatorQueryEditor.applyDate(
      dec31,
      for: .since,
      into: "catbird",
      calendar: gregorian,
      timeZone: utc
    )
    #expect(withSince == "catbird since:2025-12-31 ")

    let jan15 = try #require(
      gregorian.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12))
    )
    let withUntil = SearchOperatorQueryEditor.applyDate(
      jan15,
      for: .until,
      into: withSince,
      calendar: gregorian,
      timeZone: utc
    )
    #expect(withUntil == "catbird since:2025-12-31 until:2026-01-15 ")

    // Re-applying since: updates in place rather than duplicating.
    let updatedSince = SearchOperatorQueryEditor.applyDate(
      jan15,
      for: .since,
      into: withUntil,
      calendar: gregorian,
      timeZone: utc
    )
    #expect(updatedSince == "catbird since:2026-01-15 until:2026-01-15 ")
  }

  @Test("lang: normalizes ISO codes, updates in place, and prioritizes recent and device codes")
  func languageFormattingAndSuggestions() {
    let applied = SearchOperatorQueryEditor.applyLanguageCode("ja-JP", into: "ramen")
    #expect(applied == "ramen lang:ja ")

    let replaced = SearchOperatorQueryEditor.applyLanguageCode("EN_US", into: applied)
    #expect(replaced == "ramen lang:en ")

    let options = SearchOperatorQueryEditor.suggestedLanguages(
      preferredLanguages: ["es-MX", "en-US"],
      recentCodes: ["ja"],
      primarySetting: "fr",
      locale: Locale(identifier: "en_US"),
      limit: 6
    )
    #expect(options.prefix(4).map(\.code) == ["ja", "fr", "es", "en"])
    #expect(Set(options.map(\.code)).count == options.count)
  }
}
