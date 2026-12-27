//
//  AppLockPreferenceStore.swift
//  Catbird
//
//  Stores the "Require App Unlock" preference in the shared Keychain access group
//  (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) so local processes cannot
//  disable App Lock by modifying UserDefaults, and App Intents can check App Lock
//  status synchronously even when the main app is not running.
//

import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import Security

enum AppLockKeychainError: Error, Equatable {
  case unexpectedStatus(OSStatus)
}

/// Configurable inactivity timeout before App Lock re-engages on return.
enum AppLockTimeout: String, CaseIterable, Identifiable, Hashable, Sendable {
  case immediately
  case oneMinute
  case fiveMinutes
  case fifteenMinutes
  case oneHour

  static let defaultTimeout: AppLockTimeout = .fiveMinutes

  var id: Self { self }

  var interval: TimeInterval {
    switch self {
    case .immediately: 0
    case .oneMinute: 60
    case .fiveMinutes: 300
    case .fifteenMinutes: 900
    case .oneHour: 3600
    }
  }

  var displayName: String {
    switch self {
    case .immediately:
      String(localized: "Immediately", comment: "App Lock auto-lock timeout option.")
    case .oneMinute:
      String(localized: "After 1 minute", comment: "App Lock auto-lock timeout option.")
    case .fiveMinutes:
      String(localized: "After 5 minutes", comment: "App Lock auto-lock timeout option.")
    case .fifteenMinutes:
      String(localized: "After 15 minutes", comment: "App Lock auto-lock timeout option.")
    case .oneHour:
      String(localized: "After 1 hour", comment: "App Lock auto-lock timeout option.")
    }
  }
}

/// Minimal generic-password Keychain seam for `AppLockPreferenceStore`.
protocol AppLockKeychainStoring: Sendable {
  func read(service: String, account: String, accessGroup: String?) throws -> Data?
  func write(
    service: String,
    account: String,
    accessGroup: String?,
    data: Data,
    accessibility: String
  ) throws
  func delete(service: String, account: String, accessGroup: String?) throws
}

/// Production Keychain backend using Petrel's `KeychainSecItem` funnel and the
/// data-protection keychain (never synced to iCloud).
struct SystemAppLockKeychain: AppLockKeychainStoring {
  static func baseQuery(service: String, account: String, accessGroup: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
      kSecUseDataProtectionKeychain as String: true
    ]
    if let accessGroup, !accessGroup.isEmpty {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    return query
  }

  func read(service: String, account: String, accessGroup: String?) throws -> Data? {
    var query = Self.baseQuery(service: service, account: account, accessGroup: accessGroup)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = KeychainSecItem.copyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      return result as? Data
    case errSecItemNotFound:
      return nil
    default:
      throw AppLockKeychainError.unexpectedStatus(status)
    }
  }

  func write(
    service: String,
    account: String,
    accessGroup: String?,
    data: Data,
    accessibility: String
  ) throws {
    let query = Self.baseQuery(service: service, account: account, accessGroup: accessGroup)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: accessibility
    ]
    let updateStatus = KeychainSecItem.update(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      return
    }
    guard updateStatus == errSecItemNotFound else {
      throw AppLockKeychainError.unexpectedStatus(updateStatus)
    }
    let addQuery = query.merging(attributes) { _, new in new }
    let addStatus = KeychainSecItem.add(addQuery as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      throw AppLockKeychainError.unexpectedStatus(addStatus)
    }
  }

  func delete(service: String, account: String, accessGroup: String?) throws {
    let query = Self.baseQuery(service: service, account: account, accessGroup: accessGroup)
    let status = KeychainSecItem.delete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw AppLockKeychainError.unexpectedStatus(status)
    }
  }
}

/// Synchronous Keychain-backed store for the App Lock enabled flag, with one-time
/// migration from legacy `UserDefaults.standard` (`biometric_auth_enabled`).
struct AppLockPreferenceStore: Sendable {
  static let shared = AppLockPreferenceStore()

  static let keychainService = "blue.catbird.appLock"
  static let keychainAccount = "biometric_auth_enabled"
  static let timeoutKeychainAccount = "app_lock_timeout"
  static let legacyDefaultsKey = "biometric_auth_enabled"
  static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

  private static let logger = Logger(subsystem: "blue.catbird", category: "AppLockPreferenceStore")

  static var defaultAccessGroup: String? {
    #if targetEnvironment(simulator)
      return nil
    #else
      return KeychainPlatformKeyStore.resolvedAccessGroup(suffix: "blue.catbird.shared")
    #endif
  }

  private let keychain: any AppLockKeychainStoring
  private let accessGroup: String?
  nonisolated(unsafe) private let legacyDefaults: UserDefaults

  init(
    keychain: any AppLockKeychainStoring = SystemAppLockKeychain(),
    accessGroup: String? = AppLockPreferenceStore.defaultAccessGroup,
    legacyDefaults: UserDefaults = .standard
  ) {
    self.keychain = keychain
    self.accessGroup = accessGroup
    self.legacyDefaults = legacyDefaults
  }

  /// Synchronously reads whether App Lock is enabled.
  /// - Reads the shared Keychain item first.
  /// - If no Keychain item exists yet (`errSecItemNotFound`), migrates any legacy
  ///   `UserDefaults` value once, writes it to Keychain, and deletes the legacy key.
  /// - Fails closed (`true`) on security, availability, decode, or unexpected Keychain
  ///   read errors so a failure after migration can never silently unlock the app.
  func isEnabled() -> Bool {
    do {
      if let data = try keychain.read(
        service: Self.keychainService,
        account: Self.keychainAccount,
        accessGroup: accessGroup
      ) {
        if legacyDefaults.object(forKey: Self.legacyDefaultsKey) != nil {
          legacyDefaults.removeObject(forKey: Self.legacyDefaultsKey)
        }
        guard let byte = data.first else {
          Self.logger.error("App Lock Keychain item was empty; failing closed")
          return true
        }
        return byte != 0
      }
    } catch let error as AppLockKeychainError {
      if case .unexpectedStatus(let status) = error {
        Self.logger.error("Failed to read App Lock preference from Keychain: OSStatus \(status)")
        #if targetEnvironment(simulator)
          if status == errSecMissingEntitlement {
            // Unentitled simulator QA/test hosts cannot access the data-protection keychain.
            return legacyDefaults.bool(forKey: Self.legacyDefaultsKey)
          }
        #endif
      }
      // Fail closed on security, availability, and unexpected Keychain read errors.
      return true
    } catch {
      let message = error.localizedDescription
      Self.logger.error(
        "Failed to read App Lock preference from Keychain: \(message, privacy: .public)"
      )
      return true
    }

    // One-time upgrade migration from plaintext UserDefaults.standard.
    guard legacyDefaults.object(forKey: Self.legacyDefaultsKey) != nil else {
      return false
    }
    let legacyEnabled = legacyDefaults.bool(forKey: Self.legacyDefaultsKey)
    if setEnabled(legacyEnabled) {
      Self.logger.info("Migrated legacy App Lock preference to Keychain")
    }
    return legacyEnabled
  }

  /// Persists the App Lock enabled preference to Keychain and removes any legacy
  /// plaintext `UserDefaults` key.
  @discardableResult
  func setEnabled(_ enabled: Bool) -> Bool {
    let data = Data([enabled ? 1 : 0])
    do {
      try keychain.write(
        service: Self.keychainService,
        account: Self.keychainAccount,
        accessGroup: accessGroup,
        data: data,
        accessibility: Self.accessibility
      )
      legacyDefaults.removeObject(forKey: Self.legacyDefaultsKey)
      return true
    } catch {
      let message = error.localizedDescription
      Self.logger.error(
        "Failed to write App Lock preference to Keychain: \(message, privacy: .public)"
      )
      return false
    }
  }

  /// Synchronously reads the persisted Auto-Lock timeout from Keychain.
  /// - Returns `.fiveMinutes` when no Keychain item exists yet so existing users keep
  ///   their current behavior.
  /// - Fails closed (`.immediately`) on corrupted payloads or unexpected Keychain read
  ///   errors so a failure can never extend the unlock window.
  func timeout() -> AppLockTimeout {
    do {
      guard
        let data = try keychain.read(
          service: Self.keychainService,
          account: Self.timeoutKeychainAccount,
          accessGroup: accessGroup
        )
      else {
        return .defaultTimeout
      }
      guard
        let rawValue = String(data: data, encoding: .utf8),
        let timeout = AppLockTimeout(rawValue: rawValue)
      else {
        Self.logger.error("App Lock timeout Keychain item was invalid; failing closed to immediately")
        return .immediately
      }
      return timeout
    } catch let error as AppLockKeychainError {
      if case .unexpectedStatus(let status) = error {
        Self.logger.error("Failed to read App Lock timeout from Keychain: OSStatus \(status)")
        #if targetEnvironment(simulator)
          if status == errSecMissingEntitlement {
            return .defaultTimeout
          }
        #endif
      }
      return .immediately
    } catch {
      let message = error.localizedDescription
      Self.logger.error(
        "Failed to read App Lock timeout from Keychain: \(message, privacy: .public)"
      )
      return .immediately
    }
  }

  /// Persists the Auto-Lock timeout preference to Keychain.
  @discardableResult
  func setTimeout(_ timeout: AppLockTimeout) -> Bool {
    let data = Data(timeout.rawValue.utf8)
    do {
      try keychain.write(
        service: Self.keychainService,
        account: Self.timeoutKeychainAccount,
        accessGroup: accessGroup,
        data: data,
        accessibility: Self.accessibility
      )
      return true
    } catch {
      let message = error.localizedDescription
      Self.logger.error(
        "Failed to write App Lock timeout to Keychain: \(message, privacy: .public)"
      )
      return false
    }
  }
}
