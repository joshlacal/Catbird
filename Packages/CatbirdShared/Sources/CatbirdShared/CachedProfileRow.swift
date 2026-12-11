import Foundation

/// A cached Bluesky profile row stored in `<AppGroup>/profile_cache.db`.
///
/// Conforms to `Codable`, `Equatable`, and `Sendable` with Foundation-only dependencies.
/// `GRDB` `FetchableRecord` conformance is added in the main app target only so
/// `NotificationServiceExtension` links zero `GRDB` symbols.
public struct CachedProfileRow: Codable, Equatable, Sendable {
  public let did: String
  public let handle: String
  public let displayName: String?
  public let avatarURL: String?
  public let updatedAt: Date?

  public init(
    did: String,
    handle: String,
    displayName: String? = nil,
    avatarURL: String? = nil,
    updatedAt: Date? = nil
  ) {
    self.did = did
    self.handle = handle
    self.displayName = displayName
    self.avatarURL = avatarURL
    self.updatedAt = updatedAt
  }
}
