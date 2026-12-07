import Foundation
import Observation

/// User preferences for Ask Catbird's optional ambient assists and absence-based
/// catch-up prompts. All optional assists default to restrained values.
@MainActor
@Observable
final class AskCatbirdSettings {
  static let shared = AskCatbirdSettings()

  static let minimumCatchUpAbsenceInterval: TimeInterval = 8 * 3600
  static let minimumCatchUpUnreadCount = 20

  private enum Keys {
    static let showThreadSummarizePill = "askCatbird.settings.showThreadSummarizePill"
    static let showComposerWritingTools = "askCatbird.settings.showComposerWritingTools"
    static let offerCatchUpAfterTimeAway = "askCatbird.settings.offerCatchUpAfterTimeAway"
    static func lastFeedVisit(_ accountDID: String) -> String {
      "askCatbird.catchUp.\(accountDID).lastFeedVisit"
    }
    static func lastCatchUpDismissed(_ accountDID: String) -> String {
      "askCatbird.catchUp.\(accountDID).lastDismissed"
    }
  }

  private let defaults: UserDefaults

  /// Collapsed plain-text summary pill on long public threads (default OFF).
  var showThreadSummarizePill: Bool {
    didSet {
      defaults.set(showThreadSummarizePill, forKey: Keys.showThreadSummarizePill)
    }
  }

  /// Opt-in Writing Tools entry inside the Post Composer `+` menu and >300 overflow chips.
  var showComposerWritingTools: Bool {
    didSet {
      defaults.set(showComposerWritingTools, forKey: Keys.showComposerWritingTools)
    }
  }

  /// Opt-in "Catch up" pill after an extended absence from Home (default OFF).
  var offerCatchUpAfterTimeAway: Bool {
    didSet {
      defaults.set(offerCatchUpAfterTimeAway, forKey: Keys.offerCatchUpAfterTimeAway)
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.showThreadSummarizePill = Self.boolValue(
      in: defaults,
      key: Keys.showThreadSummarizePill,
      default: false
    )
    self.showComposerWritingTools = Self.boolValue(
      in: defaults,
      key: Keys.showComposerWritingTools,
      default: true
    )
    self.offerCatchUpAfterTimeAway = Self.boolValue(
      in: defaults,
      key: Keys.offerCatchUpAfterTimeAway,
      default: false
    )
  }

  func recordFeedVisit(for accountDID: String, at date: Date = Date()) {
    guard !accountDID.isEmpty else { return }
    defaults.set(date.timeIntervalSince1970, forKey: Keys.lastFeedVisit(accountDID))
  }

  func lastFeedVisitDate(for accountDID: String) -> Date? {
    guard !accountDID.isEmpty else { return nil }
    let visitKey = Keys.lastFeedVisit(accountDID)
    guard defaults.object(forKey: visitKey) != nil else { return nil }
    return Date(timeIntervalSince1970: defaults.double(forKey: visitKey))
  }

  func dismissCatchUp(for accountDID: String, at date: Date = Date()) {
    guard !accountDID.isEmpty else { return }
    defaults.set(date.timeIntervalSince1970, forKey: Keys.lastCatchUpDismissed(accountDID))
  }

  func shouldOfferCatchUp(for accountDID: String, unreadCount: Int, now: Date = Date()) -> Bool {
    guard offerCatchUpAfterTimeAway,
          !accountDID.isEmpty,
          unreadCount >= Self.minimumCatchUpUnreadCount else {
      return false
    }
    guard let lastVisit = lastFeedVisitDate(for: accountDID) else { return false }
    guard now.timeIntervalSince(lastVisit) >= Self.minimumCatchUpAbsenceInterval else {
      return false
    }
    let dismissedKey = Keys.lastCatchUpDismissed(accountDID)
    if defaults.object(forKey: dismissedKey) != nil {
      let lastDismissed = Date(timeIntervalSince1970: defaults.double(forKey: dismissedKey))
      if lastDismissed >= lastVisit {
        return false
      }
    }
    return true
  }

  private static func boolValue(in defaults: UserDefaults, key: String, default defaultValue: Bool) -> Bool {
    guard defaults.object(forKey: key) != nil else { return defaultValue }
    return defaults.bool(forKey: key)
  }
}
