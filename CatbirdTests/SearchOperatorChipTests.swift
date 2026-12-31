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

  @Test("strippingEmptyTrailingHandleOperator removes dangling from:/mentions: but preserves partial handles")
  func strippingEmptyTrailingHandleOperator() {
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "") == "")
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "atproto") == "atproto")
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "from:") == "")
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "FROM:") == "")
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "mentions:") == "")
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "from:@") == "")
    #expect(SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "atproto from:") == "atproto ")
    #expect(
      SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "from:alice.bsky.social mentions:")
        == "from:alice.bsky.social "
    )
    // Non-empty partial handles and whitespace-terminated tokens remain intact.
    #expect(
      SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "atproto from:ali")
        == "atproto from:ali"
    )
    #expect(
      SearchOperatorQueryEditor.strippingEmptyTrailingHandleOperator(from: "atproto from: ")
        == "atproto from: "
    )
  }

  @Test("Tapping since:, until:, or lang: with incomplete handle switches picker and clears dangling token")
  func switchFromIncompleteHandleToDateOrLanguagePicker() {
    let fromQuery = SearchOperatorQueryEditor.insertOperator(.from, into: "atproto")
    var picker = SearchOperatorActivePicker.initial(for: fromQuery)
    #expect(picker == .handle(SearchOperatorHandleContext(operatorToken: .from, partialHandle: "")))
    #expect(SearchOperatorQueryEditor.isTokenSelected(.from, activePicker: picker, in: fromQuery))

    // Tap since: while from: is incomplete.
    let toSince = picker.transitioningOnTap(of: .since, query: fromQuery)
    #expect(toSince.activePicker == .date(.since))
    #expect(toSince.updatedQuery == "atproto ")

    let queryAfterSince = toSince.updatedQuery ?? fromQuery
    picker = toSince.activePicker.syncing(withQuery: queryAfterSince)
    #expect(picker == .date(.since))
    #expect(picker.isActive)
    #expect(SearchOperatorQueryEditor.isTokenSelected(.since, activePicker: picker, in: queryAfterSince))
    #expect(!SearchOperatorQueryEditor.isTokenSelected(.from, activePicker: picker, in: queryAfterSince))

    // Switch directly from since: to until:, then to lang:.
    let toUntil = picker.transitioningOnTap(of: .until, query: queryAfterSince)
    #expect(toUntil.activePicker == .date(.until))
    #expect(toUntil.updatedQuery == nil)

    let toLang = toUntil.activePicker.transitioningOnTap(of: .lang, query: queryAfterSince)
    #expect(toLang.activePicker == .language)
    #expect(toLang.updatedQuery == nil)
    #expect(SearchOperatorQueryEditor.isTokenSelected(.lang, activePicker: toLang.activePicker, in: queryAfterSince))
    #expect(!SearchOperatorQueryEditor.isTokenSelected(.until, activePicker: toLang.activePicker, in: queryAfterSince))

    // Tapping lang: again toggles it off.
    let toggledOff = toLang.activePicker.transitioningOnTap(of: .lang, query: queryAfterSince)
    #expect(toggledOff.activePicker == .none)
    #expect(!toggledOff.activePicker.isActive)
    #expect(toggledOff.updatedQuery == nil)
  }

  @Test("Tapping lang: while mentions: is empty strips dangling mentions: and highlights only lang:")
  func switchFromEmptyMentionsToLanguagePicker() {
    let mentionsQuery = "mentions:"
    let picker = SearchOperatorActivePicker.initial(for: mentionsQuery)
    #expect(picker == .handle(SearchOperatorHandleContext(operatorToken: .mentions, partialHandle: "")))

    let toLang = picker.transitioningOnTap(of: .lang, query: mentionsQuery)
    #expect(toLang.activePicker == .language)
    #expect(toLang.updatedQuery == "")

    let synced = toLang.activePicker.syncing(withQuery: "")
    #expect(synced == .language)
    #expect(SearchOperatorQueryEditor.isTokenSelected(.lang, activePicker: synced, in: ""))
    #expect(!SearchOperatorQueryEditor.isTokenSelected(.mentions, activePicker: synced, in: ""))
  }

  @Test("Tapping non-date/non-language operators or editing into a handle clears active date or language picker")
  func clearingDateAndLanguagePickersWithoutStaleReopen() {
    // Tapping from:, mentions:, domain:, has:media, has:links clears .date / .language.
    let fromTransition = SearchOperatorActivePicker.date(.since).transitioningOnTap(of: .from, query: "swift")
    #expect(fromTransition.updatedQuery == "swift from:")
    #expect(
      fromTransition.activePicker
        == .handle(SearchOperatorHandleContext(operatorToken: .from, partialHandle: ""))
    )

    let mentionsTransition = SearchOperatorActivePicker.language.transitioningOnTap(of: .mentions, query: "swift")
    #expect(mentionsTransition.updatedQuery == "swift mentions:")
    #expect(
      mentionsTransition.activePicker
        == .handle(SearchOperatorHandleContext(operatorToken: .mentions, partialHandle: ""))
    )

    let domainTransition = SearchOperatorActivePicker.date(.until).transitioningOnTap(of: .domain, query: "swift")
    #expect(domainTransition.updatedQuery == "swift domain:")
    #expect(domainTransition.activePicker == .none)

    let mediaTransition = SearchOperatorActivePicker.language.transitioningOnTap(of: .hasMedia, query: "swift")
    #expect(mediaTransition.updatedQuery == "swift has:media ")
    #expect(mediaTransition.activePicker == .none)

    let linksTransition = SearchOperatorActivePicker.date(.since).transitioningOnTap(of: .hasLinks, query: "swift")
    #expect(linksTransition.updatedQuery == "swift has:links ")
    #expect(linksTransition.activePicker == .none)

    // Typing a handle token while date picker is open transitions to handle suggestions and clears date state.
    let resumedHandle = SearchOperatorActivePicker.date(.since).syncing(withQuery: "swift from:ali")
    #expect(
      resumedHandle
        == .handle(SearchOperatorHandleContext(operatorToken: .from, partialHandle: "ali"))
    )

    // Completing or spacing past the handle token returns to .none — never reopening the prior date picker.
    let afterCompletingHandle = resumedHandle.syncing(withQuery: "swift from:alice.bsky.social ")
    #expect(afterCompletingHandle == .none)
    #expect(!afterCompletingHandle.isActive)
  }

  @Test("Switching from non-empty partial handle to date picker preserves text and never reopens after dismiss")
  func nonEmptyPartialHandleToDatePickerAndDismiss() {
    let partialQuery = "swift from:ali"
    var picker = SearchOperatorActivePicker.initial(for: partialQuery)
    #expect(picker == .handle(SearchOperatorHandleContext(operatorToken: .from, partialHandle: "ali")))

    let toDate = picker.transitioningOnTap(of: .since, query: partialQuery)
    #expect(toDate.activePicker == .date(.since))
    #expect(toDate.updatedQuery == nil)

    // Dismissing date picker transitions to .none; spacing past the handle token keeps picker .none.
    picker = .none
    let afterSpace = picker.syncing(withQuery: "swift from:ali ")
    #expect(afterSpace == .none)
  }
}
