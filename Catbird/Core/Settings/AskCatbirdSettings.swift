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
    static let showThreadSummarizePillPrefix = "askCatbird.settings.showThreadSummarizePill."
    static let showComposerWritingToolsPrefix = "askCatbird.settings.showComposerWritingTools."
    static let offerCatchUpAfterTimeAwayPrefix = "askCatbird.settings.offerCatchUpAfterTimeAway."

    static func showThreadSummarizePill(_ accountDID: String) -> String {
      showThreadSummarizePillPrefix + accountDID
    }
    static func showComposerWritingTools(_ accountDID: String) -> String {
      showComposerWritingToolsPrefix + accountDID
    }
    static func offerCatchUpAfterTimeAway(_ accountDID: String) -> String {
      offerCatchUpAfterTimeAwayPrefix + accountDID
    }
    static func lastFeedVisit(_ accountDID: String) -> String {
      "askCatbird.catchUp.\(accountDID).lastFeedVisit"
    }
    static func lastCatchUpDismissed(_ accountDID: String) -> String {
      "askCatbird.catchUp.\(accountDID).lastDismissed"
    }
  }

  private let defaults: UserDefaults
  private(set) var revision: Int = 0

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// Collapsed plain-text summary pill on long public threads (default OFF).
  func showThreadSummarizePill(for accountDID: String) -> Bool {
    _ = revision
    guard !accountDID.isEmpty else { return false }
    return Self.boolValue(
      in: defaults,
      key: Keys.showThreadSummarizePill(accountDID),
      default: false
    )
  }

  func setShowThreadSummarizePill(_ enabled: Bool, for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    defaults.set(enabled, forKey: Keys.showThreadSummarizePill(accountDID))
    revision &+= 1
  }

  /// Opt-in Writing Tools entry inside the Post Composer `+` menu and >300 overflow chips (default ON).
  func showComposerWritingTools(for accountDID: String) -> Bool {
    _ = revision
    guard !accountDID.isEmpty else { return true }
    return Self.boolValue(
      in: defaults,
      key: Keys.showComposerWritingTools(accountDID),
      default: true
    )
  }

  func setShowComposerWritingTools(_ enabled: Bool, for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    defaults.set(enabled, forKey: Keys.showComposerWritingTools(accountDID))
    revision &+= 1
  }

  /// Opt-in "Catch up" pill after an extended absence from Home (default OFF).
  func offerCatchUpAfterTimeAway(for accountDID: String) -> Bool {
    _ = revision
    guard !accountDID.isEmpty else { return false }
    return Self.boolValue(
      in: defaults,
      key: Keys.offerCatchUpAfterTimeAway(accountDID),
      default: false
    )
  }

  func setOfferCatchUpAfterTimeAway(_ enabled: Bool, for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    defaults.set(enabled, forKey: Keys.offerCatchUpAfterTimeAway(accountDID))
    revision &+= 1
  }

  func clear(for accountDID: String) {
    Self.clear(for: accountDID, in: defaults)
    revision &+= 1
  }

  func notifyPreferencesChanged() {
    revision &+= 1
  }

  nonisolated static func clear(for accountDID: String, in defaults: UserDefaults = .standard) {
    guard !accountDID.isEmpty else { return }
    defaults.removeObject(forKey: Keys.showThreadSummarizePill(accountDID))
    defaults.removeObject(forKey: Keys.showComposerWritingTools(accountDID))
    defaults.removeObject(forKey: Keys.offerCatchUpAfterTimeAway(accountDID))
    defaults.removeObject(forKey: Keys.lastFeedVisit(accountDID))
    defaults.removeObject(forKey: Keys.lastCatchUpDismissed(accountDID))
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
    guard offerCatchUpAfterTimeAway(for: accountDID),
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
