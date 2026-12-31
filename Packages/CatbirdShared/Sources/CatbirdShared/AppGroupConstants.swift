import Foundation

/// Shared App Group identifier, `UserDefaults` keys, and SQLite schema constants
/// used across the main Catbird app and all extension targets.
public enum AppGroupConstants: Sendable {
  /// The shared App Group suite and container identifier.
  public static let suiteName = "group.blue.catbird.shared"

  /// Convenience accessor for the shared App Group `UserDefaults` suite.
  public static var sharedDefaults: UserDefaults? {
    UserDefaults(suiteName: suiteName)
  }

  /// Convenience accessor for the shared App Group container URL.
  public static var containerURL: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName)
  }

  /// Shared `UserDefaults` keys used across the main app and extensions.
  public enum UserDefaultsKeys: Sendable {
    public static let activeAccountDID = "activeAccountDID"
    public static let widgetAccounts = "widgetAccounts"
    public static let knownAccountDIDs = "knownAccountDIDs"
    public static let notificationWidgetData = "notificationWidgetData"
    public static let incomingSharedDraft = "incoming_shared_draft"
    public static let incomingSharedDraftQueue = "incoming_shared_draft_queue"
    public static let feedWidgetData = "feedWidgetData"
    public static let feedWidgetTimelineConfig = "widgetData_timeline"
    public static let pinnedFeedsPrefix = "pinnedFeeds"
    public static let savedFeedsPrefix = "savedFeeds"
    public static let feedGeneratorsPrefix = "feedGenerators"
    public static let widgetHandoffTokens = "widgetHandoffTokens"
    public static let pendingChannelSendHandoff = "pending_channel_send_handoff"
  }

  /// Directory and file names inside the shared App Group container.
  public enum ContainerPaths: Sendable {
    public static let sharedDraftsDirectory = "SharedDrafts"
    public static let profileCacheDatabase = "profile_cache.db"
  }

  /// SQLite schema constants for the shared `profile_cache.db` database.
  public enum ProfileCache: Sendable {
    public static let databaseFilename = ContainerPaths.profileCacheDatabase
    public static let tableName = "cached_profiles"

    /// Canonical file URL for `<AppGroup>/profile_cache.db`, or `nil` if the App Group container is unavailable.
    public static var databaseURL: URL? {
      AppGroupConstants.containerURL?.appendingPathComponent(databaseFilename)
    }
  }
}

extension AppGroupConstants.ProfileCache {
  public typealias Columns = AppGroupProfileCacheColumns
  public typealias SQL = ProfileCacheSQL
}

/// SQLite column names for the shared `profile_cache.db` `cached_profiles` table.
public enum AppGroupProfileCacheColumns: Sendable {
  public static let accountDID = "accountDID"
  public static let did = "did"
  public static let handle = "handle"
  public static let displayName = "displayName"
  public static let avatarURL = "avatarURL"
  public static let updatedAt = "updatedAt"
}
