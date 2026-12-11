#if canImport(AppIntents)
import AppIntents
import CatbirdShared
import Foundation

@available(iOS 17.0, macOS 14.0, *)
public struct CatbirdSharedIntentsPackage: AppIntentsPackage {}

/// An account entity shared by the main app's App Intents and the feed widget extension.
@available(iOS 17.0, macOS 14.0, *)
public struct AccountEntity: AppEntity, Sendable {
  public static let typeDisplayRepresentation = TypeDisplayRepresentation(
    name: LocalizedStringResource(
      "Account",
      comment: "Entity type name for a signed-in Bluesky account."
    ),
    numericFormat: LocalizedStringResource(
      "\(placeholder: .int) accounts",
      comment: "Pluralized count of signed-in Bluesky accounts."
    )
  )
  public static let defaultQuery = AccountEntityQuery()

  public let id: String  // DID
  public let handle: String
  public let displayName: String
  public let avatarURL: URL?

  public init(id: String, handle: String, displayName: String, avatarURL: URL? = nil) {
    self.id = id
    self.handle = handle
    self.displayName = displayName
    self.avatarURL = avatarURL
  }

  public var displayRepresentation: DisplayRepresentation {
    let formattedHandle = "@\(handle)"
    return DisplayRepresentation(
      title: "\(displayName)",
      subtitle: "\(formattedHandle)"
    )
  }
}

@available(iOS 17.0, macOS 14.0, *)
public struct AccountEntityQuery: EntityQuery, Sendable {
  public init() {}

  public func entities(for identifiers: [String]) async throws -> [AccountEntity] {
    Self.allAccounts().filter { identifiers.contains($0.id) }
  }

  public func suggestedEntities() async throws -> [AccountEntity] {
    Self.allAccounts()
  }

  public func defaultResult() async -> AccountEntity? {
    let defaults = AppGroupConstants.sharedDefaults
    let activeDID = defaults?.string(forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
    let accounts = Self.allAccounts()
    if let activeDID, let active = accounts.first(where: { $0.id == activeDID }) {
      return active
    }
    return accounts.first
  }

  public static func allAccounts(
    in defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) -> [AccountEntity] {
    guard let data = defaults?.data(forKey: AppGroupConstants.UserDefaultsKeys.widgetAccounts) else {
      return []
    }
    guard let accounts = SharedIPCSerialization.decode(
      [WidgetAccount].self,
      from: data,
      context: "AccountEntityQuery.allAccounts"
    ) else {
      return []
    }
    return accounts.map {
      AccountEntity(
        id: $0.did,
        handle: $0.handle,
        displayName: $0.displayName,
        avatarURL: $0.avatarURL.flatMap(URL.init)
      )
    }
  }
}
#endif
