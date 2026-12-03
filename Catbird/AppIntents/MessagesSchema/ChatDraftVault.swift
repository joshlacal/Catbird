//
//  ChatDraftVault.swift
//  Catbird
//
//  Holds an encrypted-chat (MLS) draft that Siri or Shortcuts handed over
//  until its conversation claims it, so the text survives the app being
//  closed in between.
//
//  The text is only ever written to the Keychain: one generic-password item
//  per account, service `blue.catbird.chatDraftHandoff`, account = the
//  lowercased account DID, in the app's own access group (extensions cannot
//  read it), accessible after first unlock on this device only, never synced.
//  A draft nobody claims within `lifetime` is deleted.
//
//  Builds before this one wrote the same text as plain JSON to the App Group
//  defaults under `blue.catbird.chatDraftHandoff.<did>`. Nothing reads those
//  values any more; `purgeLegacyPlaintext()` removes them.
//

import CatbirdMLSCore
import Foundation
import OSLog
import Security

struct ChatDraftVault {
  static let keychainService = "blue.catbird.chatDraftHandoff"
  static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
  /// How long an unclaimed draft is kept.
  static let lifetime: TimeInterval = 24 * 60 * 60
  static let legacyDefaultsKeyPrefix = "blue.catbird.chatDraftHandoff."

  private static let logger = Logger(subsystem: "blue.catbird", category: "ChatDraftVault")

  struct Record: Codable, Equatable {
    /// `nil` lets the next conversation the account opens take the draft.
    let conversationID: String?
    let text: String
    let storedAt: Date
  }

  /// The same generic-password seam the Circle key store uses.
  var keychain: any CircleKeychain = SystemCircleKeychain()
  /// Where older builds left plaintext drafts. Only ever cleared, never read back.
  var legacyDefaults: [UserDefaults] = ChatDraftVault.systemLegacyDefaults
  var now: () -> Date = { Date() }

  /// The App Group suite older builds wrote to, and the standard suite they
  /// fell back to when the group was unavailable.
  static var systemLegacyDefaults: [UserDefaults] {
    [UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier), .standard].compactMap { $0 }
  }

  static func keychainAccount(for accountDID: String) -> String {
    accountDID.lowercased()
  }

  static func legacyDefaultsKey(for accountDID: String) -> String {
    legacyDefaultsKeyPrefix + accountDID.lowercased()
  }

  /// Replaces the account's stored draft, and clears any plaintext copy an
  /// older build left for it.
  func save(conversationID: String?, text: String, accountDID: String) throws {
    let record = Record(conversationID: conversationID, text: text, storedAt: now())
    try keychain.write(
      service: Self.keychainService,
      account: Self.keychainAccount(for: accountDID),
      data: JSONEncoder().encode(record),
      accessibility: Self.accessibility
    )
    removeLegacyPlaintext(accountDID: accountDID)
  }

  /// The account's stored draft, or `nil` when there is none. A draft that
  /// has outlived `lifetime`, or that cannot be decoded, is deleted here.
  func load(accountDID: String) throws -> Record? {
    let account = Self.keychainAccount(for: accountDID)
    guard let data = try keychain.read(service: Self.keychainService, account: account) else {
      return nil
    }
    guard let record = try? JSONDecoder().decode(Record.self, from: data), isLive(storedAt: record.storedAt) else {
      try keychain.delete(service: Self.keychainService, account: account)
      return nil
    }
    return record
  }

  func remove(accountDID: String) throws {
    try keychain.delete(
      service: Self.keychainService, account: Self.keychainAccount(for: accountDID))
  }

  /// Erases everything stored for the account: the Keychain item and any
  /// plaintext copy from an older build. Used when the account signs out or is
  /// removed, so a failure is logged and the rest of that wipe carries on.
  func purge(accountDID: String) {
    removeLegacyPlaintext(accountDID: accountDID)
    do {
      try remove(accountDID: accountDID)
    } catch {
      Self.logger.error(
        "Could not delete a stored chat draft: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Removes every plaintext draft older builds left in defaults, for all
  /// accounts. Safe to repeat: there is nothing to find after the first run.
  func purgeLegacyPlaintext() {
    for defaults in legacyDefaults {
      for key in defaults.dictionaryRepresentation().keys
      where key.hasPrefix(Self.legacyDefaultsKeyPrefix) {
        defaults.removeObject(forKey: key)
      }
    }
  }

  /// Accounts whose stored draft has expired or cannot be decoded. `load`
  /// deletes such a draft; this only finds them.
  func accountsWithDeadDrafts() -> [String] {
    let accounts = (try? keychain.accounts(service: Self.keychainService)) ?? []
    return accounts.filter { account in
      guard let data = try? keychain.read(service: Self.keychainService, account: account)
      else { return false }
      guard let record = try? JSONDecoder().decode(Record.self, from: data) else { return true }
      return !isLive(storedAt: record.storedAt)
    }
  }

  /// A clock that moved backwards must not keep a draft alive indefinitely,
  /// so a timestamp further ahead than one lifetime also counts as expired.
  func isLive(storedAt: Date) -> Bool {
    abs(now().timeIntervalSince(storedAt)) < Self.lifetime
  }

  private func removeLegacyPlaintext(accountDID: String) {
    let key = Self.legacyDefaultsKey(for: accountDID)
    for defaults in legacyDefaults {
      defaults.removeObject(forKey: key)
    }
  }
}
