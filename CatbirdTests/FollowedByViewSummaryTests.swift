import Foundation
import Testing

@testable import Catbird

@MainActor
@Suite("Profile known-followers summary line breaks")
struct FollowedByViewSummaryTests {
  private let locale = Locale(identifier: "en_US")
  private let nbsp = "\u{00A0}"

  @Test("Names lead; the remaining count starts its own line and stays together")
  func twoNamesAndOthersSplitBeforeCount() {
    let summary = FollowedByView.summary(names: ["Paul Frazee", "Jay 🦋"], total: 56, locale: locale)
    #expect(summary.lead == "Followed by Paul Frazee, Jay 🦋")
    #expect(summary.tail == "and 54 others you follow".replacingOccurrences(of: " ", with: nbsp))
    #expect(summary.tail?.contains(" ") == false)
  }

  @Test("One loaded name with a larger total still breaks before the count")
  func oneNameAndOthers() {
    let summary = FollowedByView.summary(names: ["Paul Frazee"], total: 4, locale: locale)
    #expect(summary.lead == "Followed by Paul Frazee")
    #expect(summary.tail == "and 3 others you follow".replacingOccurrences(of: " ", with: nbsp))
  }

  @Test("A single remaining follower reads in the singular")
  func singularOther() {
    let summary = FollowedByView.summary(names: ["Paul Frazee", "Jay 🦋"], total: 3, locale: locale)
    #expect(summary.tail == "and 1 other you follow".replacingOccurrences(of: " ", with: nbsp))
  }

  @Test("Short summaries stay on one line with no count")
  func shortSummariesHaveNoTail() {
    #expect(FollowedByView.summary(names: ["Paul Frazee"], total: 1, locale: locale)
      == .init(lead: "Followed by Paul Frazee", tail: nil))
    #expect(FollowedByView.summary(names: ["Paul Frazee", "Jay 🦋"], total: 2, locale: locale)
      == .init(lead: "Followed by Paul Frazee and Jay 🦋", tail: nil))
    #expect(FollowedByView.summary(names: [], total: 7, locale: locale)
      == .init(lead: "Followed by 7 people you follow", tail: nil))
  }
}
