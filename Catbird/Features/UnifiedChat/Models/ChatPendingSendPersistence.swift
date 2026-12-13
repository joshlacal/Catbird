import CryptoKit
import Foundation
import OSLog
import Petrel
import Security

// MARK: - Keychain Seam

/// Minimal generic-password Keychain seam for per-account MLS pending-send encryption keys.
/// Production uses `SystemChatPendingSendKeychain`; tests supply an in-memory fake.
protocol ChatPendingSendKeychain: Sendable {
  func read(service: String, account: String) throws -> Data?
  func write(service: String, account: String, data: Data, accessibility: String) throws
  func delete(service: String, account: String) throws
}

enum ChatPendingSendKeychainError: Error, Equatable, Sendable {
  case status(OSStatus)
}

/// Keychain implementation over Security.framework via Petrel's `KeychainSecItem`.
/// Uses the data-protection keychain on both iOS and macOS and never syncs to iCloud.
struct SystemChatPendingSendKeychain: ChatPendingSendKeychain {
  static func baseQuery(service: String, account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
      kSecUseDataProtectionKeychain as String: true
    ]
  }

  func read(service: String, account: String) throws -> Data? {
    var query = Self.baseQuery(service: service, account: account)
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
      throw ChatPendingSendKeychainError.status(status)
    }
  }

  func write(service: String, account: String, data: Data, accessibility: String) throws {
    let query = Self.baseQuery(service: service, account: account)
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: accessibility
    ]
    let updateStatus = KeychainSecItem.update(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess { return }
    guard updateStatus == errSecItemNotFound else {
      throw ChatPendingSendKeychainError.status(updateStatus)
    }
    let addQuery = query.merging(attributes) { _, new in new }
    let addStatus = KeychainSecItem.add(addQuery as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      throw ChatPendingSendKeychainError.status(addStatus)
    }
  }

  func delete(service: String, account: String) throws {
    let status = KeychainSecItem.delete(
      Self.baseQuery(service: service, account: account) as CFDictionary
    )
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw ChatPendingSendKeychainError.status(status)
    }
  }
}

// MARK: - On-Disk Envelopes

private struct BlueskyAccountPendingFile: Codable, Sendable {
  let version: Int
  var conversations: [String: [PersistedBlueskyPendingSend]]
}

private struct MLSAccountPendingFile: Codable, Sendable {
  let version: Int
  var conversations: [String: [PersistedMLSPendingSend]]
}

struct HydratedAccountPayload: Sendable {
  let bluesky: [String: [PersistedBlueskyPendingSend]]
  let mls: [String: [PersistedMLSPendingSend]]
  let mlsKeyUnavailable: Bool
}

// MARK: - Background Persistence Actor

actor ChatPendingSendPersistenceActor {
  private let storageDirectory: URL
  private let keychain: any ChatPendingSendKeychain
  private let fileManager = FileManager()
  private let logger = Logger(subsystem: "blue.catbird", category: "ChatPendingSendStore")
  private var keyCache: [String: SymmetricKey] = [:]

  init(storageDirectory: URL, keychain: any ChatPendingSendKeychain) {
    self.storageDirectory = storageDirectory
    self.keychain = keychain
  }

  func loadAccount(accountDID: String, loadBluesky: Bool, loadMLS: Bool) -> HydratedAccountPayload {
    var bluesky: [String: [PersistedBlueskyPendingSend]] = [:]
    if loadBluesky {
      let result = loadBlueskyAccount(accountDID: accountDID)
      bluesky = result.conversations
      if result.recoveredAnyStale {
        persistBlueskyAccount(accountDID: accountDID, conversations: bluesky)
      }
    }

    var mls: [String: [PersistedMLSPendingSend]] = [:]
    var mlsKeyUnavailable = false
    if loadMLS {
      let result = loadMLSAccount(accountDID: accountDID)
      mls = result.conversations
      mlsKeyUnavailable = result.keyUnavailable
      if result.recoveredAnyStale {
        persistMLSAccount(accountDID: accountDID, conversations: mls)
      }
    }

    return HydratedAccountPayload(
      bluesky: bluesky,
      mls: mls,
      mlsKeyUnavailable: mlsKeyUnavailable
    )
  }

  func persistBlueskyAccount(
    accountDID: String,
    conversations: [String: [PersistedBlueskyPendingSend]]
  ) {
    let url = ChatPendingSendStore.blueskyFileURL(in: storageDirectory, accountDID: accountDID)
    if conversations.isEmpty {
      if fileManager.fileExists(atPath: url.path) {
        try? fileManager.removeItem(at: url)
      }
      return
    }

    do {
      try ensureStorageDirectoryExists()
      let payload = BlueskyAccountPendingFile(
        version: ChatPendingSendStore.fileFormatVersion,
        conversations: conversations
      )
      let data = try makeEncoder().encode(payload)
      try writeProtectedFile(data, to: url)
    } catch {
      logger.error(
        "Failed to persist Bluesky pending sends: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  func persistMLSAccount(
    accountDID: String,
    conversations: [String: [PersistedMLSPendingSend]]
  ) {
    let url = ChatPendingSendStore.mlsFileURL(in: storageDirectory, accountDID: accountDID)
    if conversations.isEmpty {
      if fileManager.fileExists(atPath: url.path) {
        try? fileManager.removeItem(at: url)
      }
      return
    }

    do {
      try ensureStorageDirectoryExists()
      let key = try getOrCreateSymmetricKey(for: accountDID)
      let payload = MLSAccountPendingFile(
        version: ChatPendingSendStore.fileFormatVersion,
        conversations: conversations
      )
      let plaintext = try makeEncoder().encode(payload)
      let sealed = try AES.GCM.seal(plaintext, using: key)
      guard let combined = sealed.combined else {
        logger.error("AES.GCM.seal produced empty combined representation")
        return
      }
      try writeProtectedFile(combined, to: url)
    } catch {
      logger.error(
        "Failed to encrypt and persist MLS pending sends: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  func deleteAccount(accountDID: String) {
    keyCache.removeValue(forKey: accountDID)
    let blueskyURL = ChatPendingSendStore.blueskyFileURL(
      in: storageDirectory,
      accountDID: accountDID
    )
    let mlsURL = ChatPendingSendStore.mlsFileURL(in: storageDirectory, accountDID: accountDID)
    for url in [blueskyURL, mlsURL] where fileManager.fileExists(atPath: url.path) {
      do {
        try fileManager.removeItem(at: url)
      } catch {
        logger.error(
          "Failed to delete pending send file: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    do {
      try keychain.delete(service: ChatPendingSendStore.keychainService, account: accountDID)
    } catch {
      logger.error(
        "Failed to delete pending send encryption key: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  // MARK: - Private Load Helpers

  private func loadBlueskyAccount(
    accountDID: String
  ) -> (conversations: [String: [PersistedBlueskyPendingSend]], recoveredAnyStale: Bool) {
    let url = ChatPendingSendStore.blueskyFileURL(in: storageDirectory, accountDID: accountDID)
    guard fileManager.fileExists(atPath: url.path) else { return ([:], false) }
    do {
      let data = try Data(contentsOf: url)
      let decoded = try makeDecoder().decode(BlueskyAccountPendingFile.self, from: data)
      var normalizedConversations: [String: [PersistedBlueskyPendingSend]] = [:]
      var recoveredAnyStale = false
      for (conversationID, sends) in decoded.conversations {
        var normalized = sends
        for index in normalized.indices where normalized[index].state.isStaleOnColdLaunch {
          normalized[index].state = .failed(ChatPendingSendStore.coldLaunchNotDeliveredReason)
          recoveredAnyStale = true
        }
        normalizedConversations[conversationID] = normalized
      }
      return (normalizedConversations, recoveredAnyStale)
    } catch {
      logger.error(
        "Failed to load Bluesky pending sends: \(error.localizedDescription, privacy: .public)"
      )
      return ([:], false)
    }
  }

  private struct MLSLoadResult {
    let conversations: [String: [PersistedMLSPendingSend]]
    let recoveredAnyStale: Bool
    let keyUnavailable: Bool
  }

  private func loadMLSAccount(accountDID: String) -> MLSLoadResult {
    let url = ChatPendingSendStore.mlsFileURL(in: storageDirectory, accountDID: accountDID)
    guard fileManager.fileExists(atPath: url.path) else {
      return MLSLoadResult(conversations: [:], recoveredAnyStale: false, keyUnavailable: false)
    }
    do {
      let ciphertext = try Data(contentsOf: url)
      guard let key = try readExistingSymmetricKey(for: accountDID) else {
        logger.warning(
          "Missing MLS pending send key for encrypted file; clearing unrecoverable ciphertext"
        )
        try? fileManager.removeItem(at: url)
        return MLSLoadResult(conversations: [:], recoveredAnyStale: false, keyUnavailable: false)
      }
      let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
      let plaintext = try AES.GCM.open(sealedBox, using: key)
      let decoded = try makeDecoder().decode(MLSAccountPendingFile.self, from: plaintext)
      var normalizedConversations: [String: [PersistedMLSPendingSend]] = [:]
      var recoveredAnyStale = false
      for (conversationID, sends) in decoded.conversations {
        var normalized = sends
        for index in normalized.indices where normalized[index].state.isStaleOnColdLaunch {
          normalized[index].state = .failed(ChatPendingSendStore.coldLaunchNotDeliveredReason)
          recoveredAnyStale = true
        }
        normalizedConversations[conversationID] = normalized
      }
      return MLSLoadResult(
        conversations: normalizedConversations,
        recoveredAnyStale: recoveredAnyStale,
        keyUnavailable: false
      )
    } catch is ChatPendingSendKeychainError {
      logger.warning(
        "Keychain unavailable while reading MLS pending send key; will retry on next access"
      )
      return MLSLoadResult(conversations: [:], recoveredAnyStale: false, keyUnavailable: true)
    } catch {
      logger.error(
        "Failed to decrypt or decode MLS pending sends: \(error.localizedDescription, privacy: .public)"
      )
      return MLSLoadResult(conversations: [:], recoveredAnyStale: false, keyUnavailable: false)
    }
  }

  // MARK: - Key Management

  private func readExistingSymmetricKey(for accountDID: String) throws -> SymmetricKey? {
    if let cached = keyCache[accountDID] {
      return cached
    }
    guard
      let data = try keychain.read(
        service: ChatPendingSendStore.keychainService,
        account: accountDID
      ),
      data.count == 32
    else {
      return nil
    }
    let key = SymmetricKey(data: data)
    keyCache[accountDID] = key
    return key
  }

  private func getOrCreateSymmetricKey(for accountDID: String) throws -> SymmetricKey {
    if let existing = try readExistingSymmetricKey(for: accountDID) {
      return existing
    }
    let key = SymmetricKey(size: .bits256)
    let rawData = key.withUnsafeBytes { Data($0) }
    try keychain.write(
      service: ChatPendingSendStore.keychainService,
      account: accountDID,
      data: rawData,
      accessibility: ChatPendingSendStore.keychainAccessibility
    )
    keyCache[accountDID] = key
    return key
  }

  // MARK: - File Helpers

  private func ensureStorageDirectoryExists() throws {
    if !fileManager.fileExists(atPath: storageDirectory.path) {
      try fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
      LocalCacheFileProtection.protect(storageDirectory, logger: logger)
    }
  }

  private func writeProtectedFile(_ data: Data, to url: URL) throws {
    #if os(iOS)
      try data.write(to: url, options: [.atomic, .completeFileProtection])
    #else
      try data.write(to: url, options: [.atomic])
    #endif
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? target.setResourceValues(values)
  }

  private func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  private func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
