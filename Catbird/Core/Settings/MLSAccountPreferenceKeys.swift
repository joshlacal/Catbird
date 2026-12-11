import CatbirdMLSCore
import CryptoKit
import Foundation

/// App Group keys for per-account encrypted chat state that the app and the Notification
/// Service Extension both read.
///
/// Every key is built from the account DID hash (`MLSAppGroupStorage.accountDidHash(for:)`),
/// the same value a push wake carries, so the extension can look a value up without
/// resolving or storing the raw DID.
enum MLSAccountPreferenceKeys {
  static let appGroupSuiteName = "group.blue.catbird.shared"

  /// `true` once the user has turned encrypted chat off for the account.
  /// Only an explicit user choice writes it; failures never do.
  static func userDisabled(accountHash: String) -> String {
    "mlsUserDisabled_\(normalized(accountHash))"
  }

  /// `true` once the user has continued past the encrypted chat introduction, or turned
  /// encrypted chat on or off themselves.
  static func introAcknowledged(accountHash: String) -> String {
    "mlsIntroAcknowledged_\(normalized(accountHash))"
  }

  /// Time of the first successful device enrollment for the account (seconds since 1970).
  static func enrolledAt(accountHash: String) -> String {
    "mlsEnrolledAt_\(normalized(accountHash))"
  }

  /// The user's encrypted chat notification preference.
  static func chatNotificationsEnabled(accountHash: String) -> String {
    "mlsChatNotificationsEnabled_\(normalized(accountHash))"
  }

  /// Whether notifications for the account's encrypted chats show the sender and the message
  /// text. When off, the extension shows "New encrypted message" and does not open the chat keys.
  static func chatNotificationPreviewsEnabled(accountHash: String) -> String {
    "mlsChatNotificationPreviewsEnabled_\(normalized(accountHash))"
  }

  /// The stored preview preference. On until the user turns it off.
  static func showsChatNotificationPreviews(accountHash: String, defaults: UserDefaults?) -> Bool {
    defaults?.object(forKey: chatNotificationPreviewsEnabled(accountHash: accountHash)) as? Bool ?? true
  }

  static func normalized(_ accountHash: String) -> String {
    accountHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

/// Where the app keeps small copies of encrypted-chat members' profile pictures for the
/// Notification Service Extension.
///
/// The extension shows who sent a message. Fetching the sender's picture at that moment would
/// tell the image server that this device just received a message from that person, so the
/// app saves the pictures ahead of time and the extension only ever reads these files.
enum ChatAvatarFiles {
  static let directoryName = "chat-avatars"

  /// Legacy unscoped directory used by older builds (`<AppGroup>/chat-avatars/`).
  static func legacyDirectory(in container: URL) -> URL {
    container.appendingPathComponent(directoryName, isDirectory: true)
  }

  /// Root directory for account-scoped chat avatars (`<AppGroup>/Library/Caches/chat-avatars/`).
  static func rootDirectory(in container: URL) -> URL {
    container
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Caches", isDirectory: true)
      .appendingPathComponent(directoryName, isDirectory: true)
  }

  /// Validates and normalizes a canonical 64-character hex SHA-256 account DID hash.
  static func normalizedAccountHash(_ accountDidHash: String) -> String? {
    let normalized = MLSAccountPreferenceKeys.normalized(accountDidHash)
    guard normalized.count == 64,
          normalized.unicodeScalars.allSatisfy({
            ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f")
          })
    else { return nil }
    return normalized
  }

  /// Canonical account DID hash matching `MLSAppGroupStorage.accountDidHash(for:)`.
  static func accountDidHash(for accountDID: String) -> String? {
    guard let hash = try? MLSAppGroupStorage.accountDidHash(for: accountDID) else { return nil }
    return normalizedAccountHash(hash)
  }

  /// Account-scoped avatar directory (`<AppGroup>/Library/Caches/chat-avatars/<accountDidHash>/`).
  static func directory(forAccountHash accountDidHash: String, in container: URL) -> URL? {
    guard let normalized = normalizedAccountHash(accountDidHash) else { return nil }
    return rootDirectory(in: container).appendingPathComponent(normalized, isDirectory: true)
  }

  /// Account-scoped avatar directory resolved from `accountDID`.
  static func directory(forAccountDID accountDID: String, in container: URL) -> URL? {
    guard let hash = accountDidHash(for: accountDID) else { return nil }
    return directory(forAccountHash: hash, in: container)
  }

  /// The picture for `did` under `accountDidHash`. Named by a hash of the peer DID, device
  /// fragment dropped. Returns `nil` when either the account hash or peer DID is invalid.
  static func fileURL(forDID did: String, accountHash accountDidHash: String, container: URL) -> URL? {
    guard let accountDir = directory(forAccountHash: accountDidHash, in: container) else {
      return nil
    }
    let trimmed = did.trimmingCharacters(in: .whitespacesAndNewlines)
    let root = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
    guard !root.isEmpty else { return nil }
    let name = SHA256.hash(data: Data(root.lowercased().utf8))
      .map { String(format: "%02x", $0) }
      .joined()
    return accountDir.appendingPathComponent("\(name).jpg")
  }

  /// The picture for `did` under `accountDID`.
  static func fileURL(forDID did: String, accountDID: String, container: URL) -> URL? {
    guard let hash = accountDidHash(for: accountDID) else { return nil }
    return fileURL(forDID: did, accountHash: hash, container: container)
  }

  /// Records a digest of which remote picture a saved file was made from, so an unchanged
  /// picture is not downloaded again without storing the raw URL (which embeds peer DIDs).
  static func sourceRecordURL(for file: URL) -> URL {
    file.appendingPathExtension("source")
  }

  /// Lowercase hex SHA-256 digest of `avatarURL.absoluteString` stored in `.jpg.source`.
  static func sourceDigest(for avatarURL: URL) -> String {
    SHA256.hash(data: Data(avatarURL.absoluteString.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
  }
}
