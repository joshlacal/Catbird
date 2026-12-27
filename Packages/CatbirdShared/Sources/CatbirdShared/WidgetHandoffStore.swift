import Foundation

/// App Group–backed registry of opaque, time-limited handoff tokens issued by
/// Catbird widgets so the main app can authenticate cross-account widget taps
/// without trusting raw account DIDs in public custom URLs.
///
/// Only opaque random token strings, account DIDs, route hosts, slot keys, and
/// timestamps are stored in `UserDefaults`; no OAuth tokens or secrets are kept.
public enum WidgetHandoffStore: Sendable {
  /// Duration a registered widget handoff token remains valid (24 hours).
  public static let tokenTTL: TimeInterval = 24 * 60 * 60

  /// Recommended WidgetKit timeline refresh interval so widgets mint fresh
  /// tokens well before the 24-hour expiration elapses (12 hours).
  public static let refreshInterval: TimeInterval = 12 * 60 * 60

  /// Maximum number of active token records retained in `UserDefaults`.
  public static let maxEntries = 64

  /// Shared `UserDefaults` key storing the encoded token table.
  public static let storageKey = AppGroupConstants.UserDefaultsKeys.widgetHandoffTokens

  private static let tokenByteCount = 24
  private static let lock = NSLock()

  private struct Record: Codable, Equatable, Sendable {
    let token: String
    let accountDID: String
    let host: String
    let slotKey: String
    let createdAt: Date
    var expiresAt: Date
  }

  /// Returns the opaque handoff token bound to `accountDID`, `host`, and `slotKey`,
  /// extending an unexpired one or registering a new one, and prunes expired entries.
  ///
  /// Several widgets share a slot (two configured for one account), so a timeline
  /// refresh must not invalidate the token another widget is still showing. Tokens
  /// last until they expire or are purged on account logout.
  @discardableResult
  public static func registerToken(
    forAccountDID accountDID: String,
    host: String,
    slotKey: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    now: Date = Date()
  ) -> String? {
    let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedSlot = slotKey.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty, !normalizedHost.isEmpty, !trimmedSlot.isEmpty,
      let defaults
    else {
      return nil
    }

    return lock.withLock {
      var records = loadRecords(from: defaults).filter { $0.expiresAt > now }
      if let index = records.firstIndex(where: {
        $0.slotKey == trimmedSlot && $0.accountDID == trimmedDID && $0.host == normalizedHost
      }) {
        records[index].expiresAt = now.addingTimeInterval(tokenTTL)
        saveRecords(records, to: defaults)
        return records[index].token
      }
      let token = generateOpaqueToken()
      let record = Record(
        token: token,
        accountDID: trimmedDID,
        host: normalizedHost,
        slotKey: trimmedSlot,
        createdAt: now,
        expiresAt: now.addingTimeInterval(tokenTTL)
      )
      records.append(record)
      if records.count > maxEntries {
        records.sort { $0.expiresAt < $1.expiresAt }
        records = Array(records.suffix(maxEntries))
      }
      saveRecords(records, to: defaults)
      return token
    }
  }

  /// Verifies `token` against `expectedHost` and returns its bound account DID
  /// when the token exists, matches the host, and has not expired.
  ///
  /// Does not invalidate the token on use so repeated taps between WidgetKit
  /// timeline refreshes continue to work.
  public static func resolveAccountDID(
    forToken token: String,
    expectedHost: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    now: Date = Date()
  ) -> String? {
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedHost = expectedHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmedToken.isEmpty, !normalizedHost.isEmpty, let defaults else {
      return nil
    }

    return lock.withLock {
      let existing = loadRecords(from: defaults)
      let active = existing.filter { $0.expiresAt > now }
      if active.count != existing.count {
        saveRecords(active, to: defaults)
      }
      guard
        let match = active.first(where: {
          $0.token == trimmedToken && $0.host == normalizedHost
        })
      else {
        return nil
      }
      return match.accountDID
    }
  }

  /// Removes all handoff tokens bound to `accountDID` (e.g., on account logout
  /// or removal).
  public static func purgeTokens(
    forAccountDID accountDID: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) {
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty, let defaults else { return }

    lock.withLock {
      let remaining = loadRecords(from: defaults).filter { $0.accountDID != trimmedDID }
      saveRecords(remaining, to: defaults)
    }
  }

  /// Removes all stored widget handoff tokens.
  public static func purgeAll(defaults: UserDefaults? = AppGroupConstants.sharedDefaults) {
    guard let defaults else { return }
    lock.withLock {
      defaults.removeObject(forKey: storageKey)
    }
  }

  // MARK: - Private Helpers

  private static func loadRecords(from defaults: UserDefaults) -> [Record] {
    guard let data = defaults.data(forKey: storageKey) else { return [] }
    return SharedIPCSerialization.decode([Record].self, from: data, context: "WidgetHandoffStore") ?? []
  }

  private static func saveRecords(_ records: [Record], to defaults: UserDefaults) {
    if records.isEmpty {
      defaults.removeObject(forKey: storageKey)
      return
    }
    if let data = SharedIPCSerialization.encode(records, context: "WidgetHandoffStore") {
      defaults.set(data, forKey: storageKey)
    }
  }

  private static func generateOpaqueToken() -> String {
    var generator = SystemRandomNumberGenerator()
    var bytes = [UInt8]()
    bytes.reserveCapacity(tokenByteCount)
    for _ in 0..<tokenByteCount {
      bytes.append(UInt8.random(in: UInt8.min...UInt8.max, using: &generator))
    }
    return Data(bytes)
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
