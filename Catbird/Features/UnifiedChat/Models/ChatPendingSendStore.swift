import CatbirdMLSCore
import CryptoKit
import Foundation
import Observation
import OSLog
import Petrel
import Security

// MARK: - Key

/// Identifies one conversation's pending sends inside one signed-in account.
struct ChatPendingSendKey: Hashable, Sendable {
  let accountDID: String
  let conversationID: String

  init(accountDID: String, conversationID: String) {
    self.accountDID = Self.canonicalAccountDID(accountDID)
    self.conversationID = conversationID
  }

  static func canonicalAccountDID(_ did: String) -> String {
    did.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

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
    let status = KeychainSecItem.delete(Self.baseQuery(service: service, account: account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw ChatPendingSendKeychainError.status(status)
    }
  }
}

// MARK: - Persisted Records

/// Codable representation of a pending send's delivery state.
enum PersistedPendingSendState: Codable, Equatable, Sendable {
  case sending
  case retrying(attempt: Int, nextAttemptAt: Date, reason: String)
  case waitingForPeer(reason: String)
  case failed(String)

  var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }

  var isStaleOnColdLaunch: Bool {
    switch self {
    case .sending, .retrying:
      return true
    case .waitingForPeer, .failed:
      return false
    }
  }

  init?(messageSendState: MessageSendState) {
    switch messageSendState {
    case .sending:
      self = .sending
    case .retrying(let attempt, let nextAttemptAt, let reason):
      self = .retrying(attempt: attempt, nextAttemptAt: nextAttemptAt, reason: reason)
    case .waitingForPeer(let reason):
      self = .waitingForPeer(reason: reason)
    case .failed(let reason):
      self = .failed(reason)
    case .sent, .delivered, .read:
      return nil
    }
  }

  var messageSendState: MessageSendState {
    switch self {
    case .sending:
      return .sending
    case .retrying(let attempt, let nextAttemptAt, let reason):
      return .retrying(attempt: attempt, nextAttemptAt: nextAttemptAt, reason: reason)
    case .waitingForPeer(let reason):
      return .waitingForPeer(reason: reason)
    case .failed(let reason):
      return .failed(reason)
    }
  }
}

/// Codable reply context snapshot so restored Bluesky failed messages keep their quoted reply UI.
struct PersistedReplyContext: Codable, Equatable, Sendable {
  let messageID: String
  let senderDID: String
  let senderDisplayName: String?
  let previewText: String
  let isTappable: Bool

  init(
    messageID: String,
    senderDID: String,
    senderDisplayName: String?,
    previewText: String,
    isTappable: Bool
  ) {
    self.messageID = messageID
    self.senderDID = senderDID
    self.senderDisplayName = senderDisplayName
    self.previewText = previewText
    self.isTappable = isTappable
  }

  init?(from context: UnifiedMessageReplyContext) {
    switch context.kind {
    case .message(let id, let senderDID, let senderDisplayName, let text):
      self.messageID = id
      self.senderDID = senderDID
      self.senderDisplayName = senderDisplayName ?? context.senderDisplayName
      self.previewText = text.isEmpty ? context.previewText : text
      self.isTappable = context.isTappable
    case .deleted, .beforeUserJoined, .unexpected:
      return nil
    }
  }

  func toUnifiedReplyContext() -> UnifiedMessageReplyContext {
    UnifiedMessageReplyContext(
      kind: .message(
        id: messageID,
        senderDID: senderDID,
        senderDisplayName: senderDisplayName,
        text: previewText
      ),
      referencedMessageID: messageID,
      senderDisplayName: senderDisplayName,
      previewText: previewText,
      isTappable: isTappable
    )
  }
}

/// Persisted representation of an unsent Bluesky DM.
struct PersistedBlueskyPendingSend: Codable, Equatable, Sendable, Identifiable {
  let id: String
  let text: String
  let sentAt: Date
  let embedRecordURI: String?
  let embedRecordCID: String?
  let replyToMessageID: String?
  let replyContext: PersistedReplyContext?
  var state: PersistedPendingSendState

  init(
    id: String,
    text: String,
    sentAt: Date,
    embedRecordURI: String? = nil,
    embedRecordCID: String? = nil,
    replyToMessageID: String? = nil,
    replyContext: PersistedReplyContext? = nil,
    state: PersistedPendingSendState
  ) {
    self.id = id
    self.text = text
    self.sentAt = sentAt
    self.embedRecordURI = embedRecordURI
    self.embedRecordCID = embedRecordCID
    self.replyToMessageID = replyToMessageID
    self.replyContext = replyContext
    self.state = state
  }

  init?(from pending: BlueskyConversationDataSource.PendingBlueskySend) {
    guard let persistedState = PersistedPendingSendState(messageSendState: pending.sendState) else {
      return nil
    }
    let uri: String?
    let cid: String?
    if case .appBskyEmbedRecord(let record)? = pending.embedInput {
      uri = record.record.uri.uriString()
      cid = record.record.cid.string
    } else if case .blueskyRecord(let recordData)? = pending.unifiedEmbed {
      uri = recordData.uri
      cid = recordData.cid
    } else {
      uri = nil
      cid = nil
    }
    self.id = pending.id
    self.text = pending.text
    self.sentAt = pending.sentAt
    self.embedRecordURI = uri
    self.embedRecordCID = cid
    self.replyToMessageID = pending.replyTo?.messageId
    self.replyContext = pending.replyContext.flatMap(PersistedReplyContext.init(from:))
    self.state = persistedState
  }

  func toPendingBlueskySend() -> BlueskyConversationDataSource.PendingBlueskySend {
    let embedInput: ChatBskyConvoDefs.MessageInputEmbedUnion?
    let unifiedEmbed: UnifiedEmbed?
    if let uriString = embedRecordURI, let cidString = embedRecordCID {
      if let atURI = try? ATProtocolURI(uriString: uriString),
         let parsedCID = try? CID.parse(cidString) {
        embedInput = .appBskyEmbedRecord(
          AppBskyEmbedRecord(record: ComAtprotoRepoStrongRef(uri: atURI, cid: CIDString(parsedCID)))
        )
      } else {
        embedInput = nil
      }
      unifiedEmbed = .blueskyRecord(
        recordData: BlueskyRecordEmbedData(uri: uriString, cid: cidString)
      )
    } else {
      embedInput = nil
      unifiedEmbed = nil
    }

    return BlueskyConversationDataSource.PendingBlueskySend(
      id: id,
      text: text,
      sentAt: sentAt,
      embedInput: embedInput,
      unifiedEmbed: unifiedEmbed,
      replyTo: replyToMessageID.map { ChatBskyConvoDefs.ReplyRef(messageId: $0) },
      replyContext: replyContext?.toUnifiedReplyContext(),
      sendState: state.messageSendState
    )
  }
}

/// Persisted representation of an unsent encrypted MLS message.
/// Always encrypted with AES-GCM using a Keychain-backed per-account key before touching disk.
struct PersistedMLSPendingSend: Codable, Equatable, Sendable, Identifiable {
  let id: String
  let clientMessageID: String
  let text: String
  let embed: MLSEmbedData?
  let replyToMessageID: String?
  let createdAt: Date
  var state: PersistedPendingSendState

  init(
    id: String,
    clientMessageID: String,
    text: String,
    embed: MLSEmbedData? = nil,
    replyToMessageID: String? = nil,
    createdAt: Date,
    state: PersistedPendingSendState
  ) {
    self.id = id
    self.clientMessageID = clientMessageID
    self.text = text
    self.embed = embed
    self.replyToMessageID = replyToMessageID
    self.createdAt = createdAt
    self.state = state
  }

  init?(from pending: PendingMLSSend) {
    guard pending.confirmedMessageID == nil,
          let persistedState = PersistedPendingSendState(messageSendState: pending.state) else {
      return nil
    }
    self.id = pending.id
    self.clientMessageID = pending.clientMessageID
    self.text = pending.text
    self.embed = pending.embed
    self.replyToMessageID = pending.replyToMessageID
    self.createdAt = pending.createdAt
    self.state = persistedState
  }

  func toPendingMLSSend() -> PendingMLSSend {
    PendingMLSSend(
      id: id,
      clientMessageID: clientMessageID,
      text: text,
      embed: embed,
      replyToMessageID: replyToMessageID,
      createdAt: createdAt,
      state: state.messageSendState,
      confirmedMessageID: nil
    )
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

// MARK: - ChatPendingSendStore

/// Account-scoped persistent store of unsent Bluesky DM and MLS chat messages.
///
/// Mirrors `ChatComposerDraftStore`'s per-conversation `Entry` observation model so
/// conversation list rows observe only their own delivery-alert state without waking
/// unrelated rows.
///
/// Storage security:
/// - Bluesky pending sends are written atomically to an account-scoped file protected with
///   complete file protection and excluded from backups.
/// - MLS pending sends are serialized and sealed with AES-GCM using a 256-bit symmetric key
///   stored in the local data-protection Keychain (never synced to iCloud) before touching disk.
/// - Stale `.sending` / `.retrying` records discovered on cold launch are converted into
///   `.failed` ("Not Delivered") so interrupted sends never spin indefinitely.
@MainActor
@Observable
final class ChatPendingSendStore {
  static let shared = ChatPendingSendStore()

  static let keychainService = "blue.catbird.chat.pending-sends.key"
  static let keychainAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
  static let coldLaunchNotDeliveredReason = String(
    localized: "Not Delivered",
    comment: "Failure status applied on app launch to outgoing chat messages interrupted mid-send"
  )

  private static let fileFormatVersion = 1

  /// One conversation's pending sends. A reader of `hasFailedSend` observes only this entry.
  @MainActor
  @Observable
  final class Entry {
    fileprivate(set) var blueskySends: [PersistedBlueskyPendingSend] = []
    fileprivate(set) var mlsSends: [PersistedMLSPendingSend] = []

    var hasFailedSend: Bool {
      blueskySends.contains { $0.state.isFailed } || mlsSends.contains { $0.state.isFailed }
    }

    var failedSendCount: Int {
      blueskySends.filter { $0.state.isFailed }.count + mlsSends.filter { $0.state.isFailed }.count
    }
  }

  @ObservationIgnored private var entries: [ChatPendingSendKey: Entry] = [:]
  @ObservationIgnored private var loadedAccounts: Set<String> = []
  @ObservationIgnored private let storageDirectory: URL
  @ObservationIgnored private let keychain: any ChatPendingSendKeychain
  @ObservationIgnored private let fileManager: FileManager
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "ChatPendingSendStore")

  init(
    storageDirectory: URL? = nil,
    keychain: any ChatPendingSendKeychain = SystemChatPendingSendKeychain(),
    fileManager: FileManager = .default
  ) {
    self.storageDirectory = storageDirectory ?? Self.defaultStorageDirectory(fileManager: fileManager)
    self.keychain = keychain
    self.fileManager = fileManager
  }

  // MARK: - Queries

  /// Whether this conversation currently has at least one failed outgoing message.
  func hasFailedSend(for key: ChatPendingSendKey) -> Bool {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return false }
    ensureLoaded(accountDID: key.accountDID)
    return entry(for: key).hasFailedSend
  }

  /// Number of failed outgoing messages in this conversation.
  func failedSendCount(for key: ChatPendingSendKey) -> Int {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return 0 }
    ensureLoaded(accountDID: key.accountDID)
    return entry(for: key).failedSendCount
  }

  /// Persisted Bluesky pending sends for this conversation (hydrating from disk on first access).
  func blueskyPendingSends(for key: ChatPendingSendKey) -> [PersistedBlueskyPendingSend] {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return [] }
    ensureLoaded(accountDID: key.accountDID)
    return entry(for: key).blueskySends
  }

  /// Persisted MLS pending sends for this conversation (hydrating & decrypting on first access).
  func mlsPendingSends(for key: ChatPendingSendKey) -> [PersistedMLSPendingSend] {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return [] }
    ensureLoaded(accountDID: key.accountDID)
    return entry(for: key).mlsSends
  }

  // MARK: - Mutations

  /// Replaces the Bluesky pending sends for `key` and persists the account's Bluesky file.
  func replaceBlueskyPendingSends(_ sends: [PersistedBlueskyPendingSend], for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    ensureLoaded(accountDID: key.accountDID)
    let entry = entry(for: key)
    guard entry.blueskySends != sends else { return }
    entry.blueskySends = sends
    persistBlueskyAccount(accountDID: key.accountDID)
  }

  /// Replaces the MLS pending sends for `key` and persists the account's encrypted MLS file.
  func replaceMLSPendingSends(_ sends: [PersistedMLSPendingSend], for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    ensureLoaded(accountDID: key.accountDID)
    let entry = entry(for: key)
    guard entry.mlsSends != sends else { return }
    entry.mlsSends = sends
    persistMLSAccount(accountDID: key.accountDID)
  }

  /// Removes a single Bluesky pending send by ID if present.
  func removeBlueskyPendingSend(id: String, for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    ensureLoaded(accountDID: key.accountDID)
    let entry = entry(for: key)
    let updated = entry.blueskySends.filter { $0.id != id }
    guard updated != entry.blueskySends else { return }
    entry.blueskySends = updated
    persistBlueskyAccount(accountDID: key.accountDID)
  }

  /// Removes a single MLS pending send by ID if present.
  func removeMLSPendingSend(id: String, for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    ensureLoaded(accountDID: key.accountDID)
    let entry = entry(for: key)
    let updated = entry.mlsSends.filter { $0.id != id }
    guard updated != entry.mlsSends else { return }
    entry.mlsSends = updated
    persistMLSAccount(accountDID: key.accountDID)
  }

  /// Clears all in-memory entries, on-disk pending send files, and the MLS encryption key
  /// for `accountDID` (sign-out, account switch retirement, or account removal).
  func removeAll(accountDID: String) {
    let canonical = ChatPendingSendKey.canonicalAccountDID(accountDID)
    guard !canonical.isEmpty else { return }

    for (key, entry) in entries where key.accountDID == canonical {
      if !entry.blueskySends.isEmpty {
        entry.blueskySends = []
      }
      if !entry.mlsSends.isEmpty {
        entry.mlsSends = []
      }
    }
    loadedAccounts.remove(canonical)

    let blueskyURL = blueskyFileURL(for: canonical)
    let mlsURL = mlsFileURL(for: canonical)
    for url in [blueskyURL, mlsURL] where fileManager.fileExists(atPath: url.path) {
      do {
        try fileManager.removeItem(at: url)
      } catch {
        logger.error("Failed to delete pending send file: \(error.localizedDescription, privacy: .public)")
      }
    }

    do {
      try keychain.delete(service: Self.keychainService, account: canonical)
    } catch {
      logger.error("Failed to delete pending send encryption key: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Cold-Launch Hydration

  private func ensureLoaded(accountDID: String) {
    guard !accountDID.isEmpty, !loadedAccounts.contains(accountDID) else { return }
    loadedAccounts.insert(accountDID)

    let blueskyRecovered = loadBlueskyAccount(accountDID: accountDID)
    if blueskyRecovered {
      persistBlueskyAccount(accountDID: accountDID)
    }

    let mlsRecovered = loadMLSAccount(accountDID: accountDID)
    if mlsRecovered {
      persistMLSAccount(accountDID: accountDID)
    }
  }

  private func loadBlueskyAccount(accountDID: String) -> Bool {
    let url = blueskyFileURL(for: accountDID)
    guard fileManager.fileExists(atPath: url.path) else { return false }
    do {
      let data = try Data(contentsOf: url)
      let decoded = try makeDecoder().decode(BlueskyAccountPendingFile.self, from: data)
      var recoveredAnyStale = false
      for (conversationID, sends) in decoded.conversations {
        var normalized = sends
        for index in normalized.indices where normalized[index].state.isStaleOnColdLaunch {
          normalized[index].state = .failed(Self.coldLaunchNotDeliveredReason)
          recoveredAnyStale = true
        }
        let key = ChatPendingSendKey(accountDID: accountDID, conversationID: conversationID)
        entry(for: key).blueskySends = normalized
      }
      return recoveredAnyStale
    } catch {
      logger.error("Failed to load Bluesky pending sends: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  private func loadMLSAccount(accountDID: String) -> Bool {
    let url = mlsFileURL(for: accountDID)
    guard fileManager.fileExists(atPath: url.path) else { return false }
    do {
      let ciphertext = try Data(contentsOf: url)
      guard let key = try readExistingSymmetricKey(for: accountDID) else {
        logger.warning("Missing MLS pending send key for encrypted file; skipping restore")
        return false
      }
      let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
      let plaintext = try AES.GCM.open(sealedBox, using: key)
      let decoded = try makeDecoder().decode(MLSAccountPendingFile.self, from: plaintext)
      var recoveredAnyStale = false
      for (conversationID, sends) in decoded.conversations {
        var normalized = sends
        for index in normalized.indices where normalized[index].state.isStaleOnColdLaunch {
          normalized[index].state = .failed(Self.coldLaunchNotDeliveredReason)
          recoveredAnyStale = true
        }
        let key = ChatPendingSendKey(accountDID: accountDID, conversationID: conversationID)
        entry(for: key).mlsSends = normalized
      }
      return recoveredAnyStale
    } catch {
      logger.error("Failed to decrypt or decode MLS pending sends: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  // MARK: - Persistence

  private func persistBlueskyAccount(accountDID: String) {
    var conversations: [String: [PersistedBlueskyPendingSend]] = [:]
    for (key, entry) in entries where key.accountDID == accountDID && !entry.blueskySends.isEmpty {
      conversations[key.conversationID] = entry.blueskySends
    }

    let url = blueskyFileURL(for: accountDID)
    if conversations.isEmpty {
      if fileManager.fileExists(atPath: url.path) {
        try? fileManager.removeItem(at: url)
      }
      return
    }

    do {
      try ensureStorageDirectoryExists()
      let payload = BlueskyAccountPendingFile(version: Self.fileFormatVersion, conversations: conversations)
      let data = try makeEncoder().encode(payload)
      try writeProtectedFile(data, to: url)
    } catch {
      logger.error("Failed to persist Bluesky pending sends: \(error.localizedDescription, privacy: .public)")
    }
  }

  private func persistMLSAccount(accountDID: String) {
    var conversations: [String: [PersistedMLSPendingSend]] = [:]
    for (key, entry) in entries where key.accountDID == accountDID && !entry.mlsSends.isEmpty {
      conversations[key.conversationID] = entry.mlsSends
    }

    let url = mlsFileURL(for: accountDID)
    if conversations.isEmpty {
      if fileManager.fileExists(atPath: url.path) {
        try? fileManager.removeItem(at: url)
      }
      return
    }

    do {
      try ensureStorageDirectoryExists()
      let key = try getOrCreateSymmetricKey(for: accountDID)
      let payload = MLSAccountPendingFile(version: Self.fileFormatVersion, conversations: conversations)
      let plaintext = try makeEncoder().encode(payload)
      let sealed = try AES.GCM.seal(plaintext, using: key)
      guard let combined = sealed.combined else {
        logger.error("AES.GCM.seal produced empty combined representation")
        return
      }
      try writeProtectedFile(combined, to: url)
    } catch {
      logger.error("Failed to encrypt and persist MLS pending sends: \(error.localizedDescription, privacy: .public)")
    }
  }

  // MARK: - Key Management

  private func readExistingSymmetricKey(for accountDID: String) throws -> SymmetricKey? {
    guard let data = try keychain.read(service: Self.keychainService, account: accountDID),
          data.count == 32 else {
      return nil
    }
    return SymmetricKey(data: data)
  }

  private func getOrCreateSymmetricKey(for accountDID: String) throws -> SymmetricKey {
    if let existing = try readExistingSymmetricKey(for: accountDID) {
      return existing
    }
    let key = SymmetricKey(size: .bits256)
    let rawData = key.withUnsafeBytes { Data($0) }
    try keychain.write(
      service: Self.keychainService,
      account: accountDID,
      data: rawData,
      accessibility: Self.keychainAccessibility
    )
    return key
  }

  // MARK: - File Helpers

  private func entry(for key: ChatPendingSendKey) -> Entry {
    if let existing = entries[key] { return existing }
    let created = Entry()
    entries[key] = created
    return created
  }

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

  func blueskyFileURL(for accountDID: String) -> URL {
    storageDirectory.appendingPathComponent("\(Self.accountHash(accountDID)).bluesky.json")
  }

  func mlsFileURL(for accountDID: String) -> URL {
    storageDirectory.appendingPathComponent("\(Self.accountHash(accountDID)).mls.enc")
  }

  private static func accountHash(_ accountDID: String) -> String {
    let canonical = ChatPendingSendKey.canonicalAccountDID(accountDID)
    let digest = SHA256.hash(data: Data(canonical.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private static func defaultStorageDirectory(fileManager: FileManager) -> URL {
    let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? fileManager.temporaryDirectory
    return appSupport.appendingPathComponent("Catbird/PendingSends", isDirectory: true)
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
