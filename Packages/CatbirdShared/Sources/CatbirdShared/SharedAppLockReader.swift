import Foundation

#if canImport(OSLog)
  import OSLog
#endif
#if canImport(Security)
  import Security
#endif

/// Keychain read error surfaced by `SharedAppLockKeychainReading`.
public enum SharedAppLockKeychainError: Error, Equatable, Sendable {
  case unexpectedStatus(Int32)
}

/// Minimal read-only generic-password Keychain seam for `SharedAppLockReader`.
public protocol SharedAppLockKeychainReading: Sendable {
  func read(service: String, account: String, accessGroup: String?) throws -> Data?
}

/// Production Keychain reader using the Data Protection Keychain (`kSecUseDataProtectionKeychain: true`,
/// never synced to iCloud) for extensions and shared modules.
public struct SystemSharedAppLockKeychain: SharedAppLockKeychainReading {
  public init() {}

  public func read(service: String, account: String, accessGroup: String?) throws -> Data? {
    #if canImport(Security)
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        kSecUseDataProtectionKeychain as String: true,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne
      ]
      if let accessGroup, !accessGroup.isEmpty {
        query[kSecAttrAccessGroup as String] = accessGroup
      }
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      switch status {
      case errSecSuccess:
        return result as? Data
      case errSecItemNotFound:
        return nil
      default:
        throw SharedAppLockKeychainError.unexpectedStatus(status)
      }
    #else
      return nil
    #endif
  }
}

/// Synchronous, fail-closed reader for the shared Keychain App Lock enabled flag
/// (`blue.catbird.appLock` / `biometric_auth_enabled` in `blue.catbird.shared`).
///
/// Extensions (`NotificationServiceExtension`, `CatbirdFeedWidget`, `CatbirdNotificationWidget`)
/// use this reader so they never expose sensitive data while App Lock is enabled.
public struct SharedAppLockReader: Sendable {
  public static let shared = SharedAppLockReader()

  public static let keychainService = "blue.catbird.appLock"
  public static let keychainAccount = "biometric_auth_enabled"
  public static let sharedAccessGroupSuffix = "blue.catbird.shared"
  public static let legacyDefaultsKey = "biometric_auth_enabled"

  /// `errSecMissingEntitlement` (`-34018`) for Simulator unentitled test-host fallback.
  public static let missingEntitlementStatus: Int32 = -34018

  #if canImport(OSLog)
    private static let logger = Logger(subsystem: "blue.catbird", category: "SharedAppLockReader")
  #endif

  private static let resolvedGroupLock = NSLock()
  nonisolated(unsafe) private static var cachedResolvedGroups: [String: String] = [:]

  public static var defaultAccessGroup: String? {
    resolvedAccessGroup(suffix: sharedAccessGroupSuffix)
  }

  /// Resolves `{TeamID}.{suffix}` from `Info.plist`, macOS entitlements, or an iOS Keychain probe.
  /// Returns `nil` on Simulator so unentitled simulator builds share the default simulator Keychain.
  public static func resolvedAccessGroup(suffix: String = sharedAccessGroupSuffix) -> String? {
    #if targetEnvironment(simulator) || !canImport(Security)
      return nil
    #else
      resolvedGroupLock.lock()
      if let cached = cachedResolvedGroups[suffix] {
        resolvedGroupLock.unlock()
        return cached
      }
      resolvedGroupLock.unlock()

      let resolved = resolveAccessGroupUncached(suffix: suffix)
      if let resolved {
        resolvedGroupLock.lock()
        cachedResolvedGroups[suffix] = resolved
        resolvedGroupLock.unlock()
      }
      return resolved
    #endif
  }

  #if !targetEnvironment(simulator) && canImport(Security)
    private static func resolveAccessGroupUncached(suffix: String) -> String? {
      if let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !trimmed.hasPrefix("$") {
          return trimmed.hasSuffix(".") ? "\(trimmed)\(suffix)" : "\(trimmed).\(suffix)"
        }
      }
      #if os(macOS) || targetEnvironment(macCatalyst)
        if let task = SecTaskCreateFromSelf(nil),
          let value = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil),
          let groups = value as? [String]
        {
          return groups.first(where: { $0.hasSuffix(suffix) })
        }
        return nil
      #else
        return probeIOSAccessGroup(suffix: suffix)
      #endif
    }

    #if !os(macOS) && !targetEnvironment(macCatalyst)
      private static func probeIOSAccessGroup(suffix: String) -> String? {
        let probeService = "blue.catbird.shared.accessGroupProbe"
        let probeAccount = UUID().uuidString
        let addQuery: [CFString: Any] = [
          kSecClass: kSecClassGenericPassword,
          kSecAttrService: probeService,
          kSecAttrAccount: probeAccount,
          kSecAttrSynchronizable: kCFBooleanFalse as Any,
          kSecUseDataProtectionKeychain: true,
          kSecValueData: Data([0]),
          kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        _ = SecItemAdd(addQuery as CFDictionary, nil)

        let matchQuery: [CFString: Any] = [
          kSecClass: kSecClassGenericPassword,
          kSecAttrService: probeService,
          kSecAttrAccount: probeAccount,
          kSecAttrSynchronizable: kCFBooleanFalse as Any,
          kSecUseDataProtectionKeychain: true,
          kSecReturnAttributes: kCFBooleanTrue as Any,
          kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: AnyObject?
        let status = SecItemCopyMatching(matchQuery as CFDictionary, &item)
        _ = SecItemDelete(
          [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: probeService,
            kSecAttrAccount: probeAccount,
            kSecAttrSynchronizable: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain: true
          ] as CFDictionary
        )
        guard status == errSecSuccess,
          let attrs = item as? [String: Any],
          let defaultGroup = attrs[kSecAttrAccessGroup as String] as? String,
          let teamPrefix = defaultGroup.split(separator: ".").first
        else {
          return nil
        }
        return "\(teamPrefix).\(suffix)"
      }
    #endif
  #endif

  private let keychain: any SharedAppLockKeychainReading
  private let accessGroup: String?
  nonisolated(unsafe) private let legacyDefaults: UserDefaults?

  public init(
    keychain: any SharedAppLockKeychainReading = SystemSharedAppLockKeychain(),
    accessGroup: String? = SharedAppLockReader.defaultAccessGroup,
    legacyDefaults: UserDefaults? = .standard
  ) {
    self.keychain = keychain
    self.accessGroup = accessGroup
    self.legacyDefaults = legacyDefaults
  }

  /// Synchronously reads whether App Lock is enabled.
  ///
  /// Fails closed (`true`) on empty data, security/availability errors, or unexpected
  /// Keychain read errors. Preserves the Simulator `errSecMissingEntitlement` fallback
  /// for unentitled test hosts.
  public func isEnabled() -> Bool {
    do {
      guard
        let data = try keychain.read(
          service: Self.keychainService,
          account: Self.keychainAccount,
          accessGroup: accessGroup
        )
      else {
        return false
      }
      guard let byte = data.first else {
        #if canImport(OSLog)
          Self.logger.error("Shared App Lock Keychain item was empty; failing closed")
        #endif
        return true
      }
      return byte != 0
    } catch let error as SharedAppLockKeychainError {
      if case .unexpectedStatus(let status) = error {
        #if canImport(OSLog)
          Self.logger.error("Failed to read shared App Lock preference from Keychain: OSStatus \(status)")
        #endif
        #if targetEnvironment(simulator)
          if status == Self.missingEntitlementStatus {
            return legacyDefaults?.bool(forKey: Self.legacyDefaultsKey) ?? false
          }
        #endif
      }
      return true
    } catch {
      #if canImport(OSLog)
        let message = error.localizedDescription
        Self.logger.error(
          "Failed to read shared App Lock preference from Keychain: \(message, privacy: .public)"
        )
      #endif
      return true
    }
  }
}

/// Shared App Lock-gated snapshot readers for Home Screen and Lock Screen widgets.
public enum SharedWidgetAppLockGate: Sendable {
  public struct NotificationSnapshot: Equatable, Sendable {
    public let count: Int
    public let lastUpdated: Date?
    public let isSignedIn: Bool
    public let isLocked: Bool

    public init(count: Int, lastUpdated: Date?, isSignedIn: Bool, isLocked: Bool) {
      self.count = count
      self.lastUpdated = lastUpdated
      self.isSignedIn = isSignedIn
      self.isLocked = isLocked
    }
  }

  /// Reads notification widget state, returning a locked zero-count snapshot when App Lock is enabled.
  public static func loadNotificationSnapshot(
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    appLockReader: SharedAppLockReader = .shared
  ) -> NotificationSnapshot {
    if appLockReader.isEnabled() {
      return NotificationSnapshot(count: 0, lastUpdated: nil, isSignedIn: true, isLocked: true)
    }
    guard let defaults,
      defaults.string(forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID) != nil
    else {
      return NotificationSnapshot(count: 0, lastUpdated: nil, isSignedIn: false, isLocked: false)
    }
    guard let data = defaults.data(forKey: AppGroupConstants.UserDefaultsKeys.notificationWidgetData),
      let decoded = SharedIPCSerialization.decode(
        NotificationWidgetData.self,
        from: data,
        context: "SharedWidgetAppLockGate.loadNotificationSnapshot"
      )
    else {
      return NotificationSnapshot(count: 0, lastUpdated: nil, isSignedIn: true, isLocked: false)
    }
    return NotificationSnapshot(
      count: decoded.count,
      lastUpdated: decoded.lastUpdated,
      isSignedIn: true,
      isLocked: false
    )
  }

  /// Reads feed widget posts for `accountDID` and `configKey`, returning `nil` when App Lock is enabled.
  public static func loadFeedData(
    accountDID: String,
    configKey: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    appLockReader: SharedAppLockReader = .shared
  ) -> (posts: [WidgetPost], lastUpdated: Date)? {
    guard !appLockReader.isEnabled(), !accountDID.isEmpty else { return nil }
    let scopedKey = "\(configKey).\(accountDID)"
    guard let data = defaults?.data(forKey: scopedKey) else { return nil }
    let decoder = SharedIPCSerialization.makeDecoder()
    if let enhanced = try? decoder.decode(FeedWidgetDataEnhanced.self, from: data) {
      return (enhanced.posts, enhanced.lastUpdated)
    }
    if let basic = try? decoder.decode(FeedWidgetData.self, from: data) {
      return (basic.posts, basic.lastUpdated)
    }
    return nil
  }
}

/// Privacy-redacting helpers shared by the Feed widget and tests when App Lock is active.
public enum AppLockFeedWidgetPrivacy {
  public static let lockedTitle = "Catbird"
  public static let lockedURL = URL(string: "blue.catbird://")

  public static func resolvedFeedDisplayName(
    customName: String?,
    fallbackTitle: String,
    isLocked: Bool,
    appLockReader: SharedAppLockReader = .shared
  ) -> String {
    guard !isLocked, !appLockReader.isEnabled() else {
      return lockedTitle
    }
    if let customName, !customName.isEmpty {
      return customName
    }
    return fallbackTitle
  }

  public static func resolvedWidgetURL(
    unlockedURL: URL?,
    isLocked: Bool
  ) -> URL? {
    isLocked ? lockedURL : unlockedURL
  }
}
