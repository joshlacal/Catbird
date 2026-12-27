//
//  WidgetDataReader.swift
//  CatbirdFeedWidget
//

#if os(iOS)
import CatbirdShared
import Foundation
import os

struct WidgetDataReader {
  private static let logger = Logger(subsystem: "blue.catbird", category: "WidgetDataReader")
  private static let defaults = AppGroupConstants.sharedDefaults

    static func isAppLockEnabled(appLockReader: SharedAppLockReader = .shared) -> Bool {
      appLockReader.isEnabled()
    }

    /// Returns the posts the app saved for `configKey` under `accountDID`, or nil
    /// when App Lock is enabled or that feed hasn't been loaded in the app for this account.
    /// There is deliberately no fallback to another feed, so the widget never shows one
  /// feed's posts under another feed's name.
    static func feedData(
      accountDID: String,
      configKey: String,
      appLockReader: SharedAppLockReader = .shared
    ) -> WidgetFeedSnapshot? {
      guard !appLockReader.isEnabled(), !accountDID.isEmpty else { return nil }

    let scopedKey = "\(configKey).\(accountDID)"
    guard let data = defaults?.data(forKey: scopedKey),
        let decoded = decodeFeedData(data, key: scopedKey)
      else {
      return nil
    }
    logger.debug("Loaded from scoped key: \(scopedKey)")
    return decoded
  }

    static func activeAccountDID(appLockReader: SharedAppLockReader = .shared) -> String? {
      guard !appLockReader.isEnabled() else { return nil }
      return defaults?.string(forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
  }

    static func allAccounts(appLockReader: SharedAppLockReader = .shared) -> [WidgetAccount] {
      guard !appLockReader.isEnabled(),
        let data = defaults?.data(forKey: AppGroupConstants.UserDefaultsKeys.widgetAccounts)
      else {
      return []
    }
    return SharedIPCSerialization.decode(
      [WidgetAccount].self,
      from: data,
      context: "WidgetDataReader.allAccounts"
    ) ?? []
  }

  private static func decodeFeedData(_ data: Data, key: String) -> WidgetFeedSnapshot? {
    let decoder = SharedIPCSerialization.makeDecoder()
    do {
      let enhanced = try decoder.decode(FeedWidgetDataEnhanced.self, from: data)
      return WidgetFeedSnapshot(posts: enhanced.posts, lastUpdated: enhanced.lastUpdated)
    } catch {
      do {
        let basic = try decoder.decode(FeedWidgetData.self, from: data)
        return WidgetFeedSnapshot(posts: basic.posts, lastUpdated: basic.lastUpdated)
      } catch let basicError {
        logger.error(
          "Failed to decode widget feed data for key \(key, privacy: .public): enhanced=\(error.localizedDescription, privacy: .public), basic=\(basicError.localizedDescription, privacy: .public)"
        )
        return nil
      }
    }
  }
}
#endif
