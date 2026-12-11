import CatbirdShared
import CryptoKit
import Foundation

/// App Group keys for per-account encrypted chat state that the app and the Notification
/// Service Extension both read.
///
/// Every key is built from the account DID hash (`MLSAppGroupStorage.accountDidHash(for:)`),
/// the same value a push wake carries, so the extension can look a value up without
/// resolving or storing the raw DID.
enum MLSAccountPreferenceKeys {
  static let appGroupSuiteName = AppGroupConstants.suiteName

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
///
/// Files live under `<AppGroup>/Library/Caches/chat-avatars/<accountDidHash>/` so each signed-in
/// account's contact graph stays isolated, excluded from backups, and removable on sign-out.
enum ChatAvatarFiles {
  static let directoryName = "chat-avatars"

  /// Legacy unscoped directory `<AppGroup>/chat-avatars/` used by earlier builds.
  static func legacyDirectory(in container: URL) -> URL {
    container.appendingPathComponent(directoryName, isDirectory: true)
  }

  /// Root directory for all account-scoped avatar caches: `<AppGroup>/Library/Caches/chat-avatars/`.
  static func directory(in container: URL) -> URL {
    container
      .appendingPathComponent("Library", isDirectory: true)
      .appendingPathComponent("Caches", isDirectory: true)
      .appendingPathComponent(directoryName, isDirectory: true)
  }

  /// Canonical 64-character lowercase SHA-256 hex digest of an account DID (device fragment dropped).
  /// Matches `MLSAppGroupStorage.accountDidHash(for:)` for all canonical ATProto DIDs.
  static func accountDidHash(for accountDID: String) -> String? {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let root = String(trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !root.isEmpty else { return nil }
    return sha256Hex(root)
  }

  /// Validates and normalizes a 64-character hex account DID hash for safe use as a path component
  /// and Siri `INInteraction.groupIdentifier`.
  static func normalizedAccountHash(_ accountHash: String) -> String? {
    let normalized = MLSAccountPreferenceKeys.normalized(accountHash)
    guard normalized.count == 64,
          normalized.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) })
    else { return nil }
    return normalized
  }

  /// The account-scoped avatar directory `<AppGroup>/Library/Caches/chat-avatars/<accountHash>/`.
  static func accountDirectory(forAccountHash accountHash: String, container: URL) -> URL? {
    guard let normalized = normalizedAccountHash(accountHash) else { return nil }
    return directory(in: container).appendingPathComponent(normalized, isDirectory: true)
  }

  /// The account-scoped avatar directory for `accountDID`.
  static func accountDirectory(forAccountDID accountDID: String, container: URL) -> URL? {
    guard let hash = accountDidHash(for: accountDID) else { return nil }
    return accountDirectory(forAccountHash: hash, container: container)
  }

  /// The picture for `did` scoped to `accountHash`. Named by a hash of the peer DID,
  /// device fragment dropped. Returns `nil` when either `did` or `accountHash` is invalid.
  static func fileURL(forDID did: String, accountHash: String, container: URL) -> URL? {
    guard let accountDir = accountDirectory(forAccountHash: accountHash, container: container) else {
      return nil
    }
    let trimmed = did.trimmingCharacters(in: .whitespacesAndNewlines)
    let root = String(trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !root.isEmpty else { return nil }
    let name = sha256Hex(root)
    return accountDir.appendingPathComponent("\(name).jpg")
  }

  /// The picture for `did` scoped to `accountDID`.
  static func fileURL(forDID did: String, accountDID: String, container: URL) -> URL? {
    guard let hash = accountDidHash(for: accountDID) else { return nil }
    return fileURL(forDID: did, accountHash: hash, container: container)
  }

  /// Records a hash of which remote picture a saved file was made from, so an unchanged picture
  /// is not downloaded again without storing peer DIDs in plaintext.
  static func sourceRecordURL(for file: URL) -> URL {
    file.appendingPathExtension("source")
  }

  /// Lowercase SHA-256 hex digest of `url.absoluteString` stored inside `.jpg.source`.
  static func sourceDigest(for url: URL) -> String {
    sha256Hex(url.absoluteString)
  }

  private static func sha256Hex(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
  }
}
