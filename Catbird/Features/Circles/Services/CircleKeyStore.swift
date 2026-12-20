import Foundation
import Petrel
import Security

/// Minimal generic-password Keychain seam for `CircleKeyStore`.
///
/// Production uses `SystemCircleKeychain`; tests use an in-memory fake. The
/// protocol is deliberately tiny so the backend can later move into the Rust
/// core's SQLCipher database (spec §12, "Option C") behind the same
/// `CircleKeyStore` interface.
protocol CircleKeychain: Sendable {
  func read(service: String, account: String) throws -> Data?
  /// Creates or replaces the item. `accessibility` is a `kSecAttrAccessible*` value.
  func write(service: String, account: String, data: Data, accessibility: String) throws
  func delete(service: String, account: String) throws
  /// Every account name stored under `service`.
  func accounts(service: String) throws -> [String]
}

enum CircleKeychainError: Error, Equatable {
  case status(OSStatus)
}

/// `CircleKeychain` over the Security framework, through Petrel's
/// `KeychainSecItem` (the single funnel every Catbird keychain access uses).
/// Items live in the app's default access group and never sync to iCloud.
struct SystemCircleKeychain: CircleKeychain {
  /// I6: always the data-protection keychain. On macOS the default is the
  /// legacy file keychain, which ignores `kSecAttrAccessible`; on iOS the
  /// flag is a no-op, so it is set unconditionally.
  static func baseQuery(service: String, account: String?) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
      kSecUseDataProtectionKeychain as String: true
    ]
    if let account { query[kSecAttrAccount as String] = account }
    return query
  }

  func read(service: String, account: String) throws -> Data? {
    var query = Self.baseQuery(service: service, account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = KeychainSecItem.copyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess: return result as? Data
    case errSecItemNotFound: return nil
    default: throw CircleKeychainError.status(status)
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
    guard updateStatus == errSecItemNotFound else { throw CircleKeychainError.status(updateStatus) }
    let addQuery = query.merging(attributes) { _, new in new }
    let addStatus = KeychainSecItem.add(addQuery as CFDictionary, nil)
    guard addStatus == errSecSuccess else { throw CircleKeychainError.status(addStatus) }
  }

  func delete(service: String, account: String) throws {
    let status = KeychainSecItem.delete(Self.baseQuery(service: service, account: account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CircleKeychainError.status(status)
    }
  }

  func accounts(service: String) throws -> [String] {
    var query = Self.baseQuery(service: service, account: nil)
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitAll
    var result: CFTypeRef?
    let status = KeychainSecItem.copyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      let items = (result as? [[String: Any]]) ?? []
      return items.compactMap { $0[kSecAttrAccount as String] as? String }
    case errSecItemNotFound:
      return []
    default:
      throw CircleKeychainError.status(status)
    }
  }
}

enum CircleKeyLookup: Sendable, Equatable {
  case found(Data)
  case missing(earliest: UInt64?, latest: UInt64?)
}

/// Mutable view of one Space's stored state for batched updates in
/// `CircleKeyStore.update(spaceURI:_:)`. Every change applied inside the
/// closure is encoded and written to the Keychain once.
struct CircleSpaceUpdate {
  fileprivate var blob: CircleKeyStore.Blob

  var latestVersion: UInt64? {
    blob.versions.keys.compactMap(UInt64.init).max()
  }

  var pendingRewraps: [String: String] {
    blob.pending
  }

  func key(forVersion keyVersion: UInt64) -> Data? {
    blob.versions[String(keyVersion)].flatMap { Data(base64Encoded: $0.key) }
  }

  mutating func store(keyVersion: UInt64, circleKey: Data, createdAt: Date, reason: String) {
    let encodedKey = circleKey.base64EncodedString()
    let previous = blob.versions[String(keyVersion)]
    // Replacing the key invalidates the CID of the record it came from.
    let sameKey = previous?.key == encodedKey
    blob.versions[String(keyVersion)] = CircleKeyStore.Blob.Version(
      key: encodedKey,
      createdAt: CircleKeyStore.formatDate(createdAt),
      reason: reason,
      senderEpochHead: previous?.senderEpochHead,
      recordCID: sameKey ? previous?.recordCID : nil
    )
  }

  mutating func setRecordCID(keyVersion: UInt64, cid: String) {
    blob.versions[String(keyVersion)]?.recordCID = cid
  }

  mutating func setSenderEpochHead(keyVersion: UInt64, head: Data) {
    blob.versions[String(keyVersion)]?.senderEpochHead = head.base64EncodedString()
  }

  mutating func setLastRewrapAt(_ date: Date) {
    blob.lastRewrapAt = CircleKeyStore.formatDate(date)
  }

  mutating func setJoinedAtVersion(did: String, version: UInt64) {
    if version == 0 {
      blob.members.removeValue(forKey: did)
    } else {
      blob.members[did] = version
    }
  }

  mutating func setPendingRewrap(did: String, reason: String) {
    blob.pending[did] = reason
  }

  mutating func clearPendingRewrap(did: String) {
    blob.pending.removeValue(forKey: did)
  }

  mutating func clearMigrationPlan() {
    blob.migration = nil
  }

  mutating func clearAlphaRekey() {
    blob.alphaRekeyAfterVersion = nil
  }
}

/// Process-wide per-account wipe generation counter so synchronous Keychain
/// wipes immediately invalidate both registry-owned and standalone
/// `CircleKeyStore` caches without racing an async eviction task.
private final class CircleKeyWipeGenerations: @unchecked Sendable {
  private let lock = NSLock()
  private var generations: [String: UInt64] = [:]

  func current(for accountDID: String) -> UInt64 {
    let key = accountDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return lock.withLock { generations[key] ?? 0 }
  }

  func bump(for accountDID: String) {
    let key = accountDID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !key.isEmpty else { return }
    lock.withLock { generations[key, default: 0] &+= 1 }
  }
}

/// Per-account cache of opened Circle key versions and the owner's pending
/// re-wrap list (spec §6 rules 8 and 11, I8).
///
/// Backed by the Keychain: one generic-password item per Space, service
/// `blue.catbird.circles.keys`, account `<accountDID>|<spaceURI>` (the
/// `at:space/...` form; alpha-form accounts are moved, or merged, on first read), accessible
/// after first unlock on this device only, never synced. The item holds a JSON
/// blob `{ "versions": { "<n>": { key, createdAt, reason, senderEpochHead?,
/// recordCID? } }, "pending": { "<did>": "<reason>" }, "lastRewrapAt"?, "members": { "<did>": joinedAtVersion },
/// "migration"?: { eligible: [did], step } }`. The pending list is roster-sensitive,
/// so it lives in the same encrypted item, never in a cache database.
///
/// Decoded per-Space blobs are cached in memory for the active session, updated
/// write-through only after Keychain persistence succeeds, and evicted on
/// lifecycle teardown and Keychain wipe.
///
/// Reads return raw key `Data` only; nothing here logs or describes key material.
actor CircleKeyStore {
  static let keychainService = "blue.catbird.circles.keys"
  static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
  private static let wipeGenerations = CircleKeyWipeGenerations()
  private static let iso8601FractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let iso8601Style = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

  private let accountDID: String
  private let keychain: any CircleKeychain
  /// Whether alpha-form Keychain accounts were moved (`migrateLegacyAccountsIfNeeded`).
  private var legacyAccountsMigrated = false
  /// Write-through in-memory cache of decoded per-Space blobs keyed by `spaceURI`.
  private var cache: [String: Blob] = [:]
  private var observedWipeGeneration: UInt64

  init(accountDID: String, keychain: any CircleKeychain) {
    self.accountDID = accountDID
    self.keychain = keychain
    self.observedWipeGeneration = Self.wipeGenerations.current(for: accountDID)
  }

  // MARK: Key versions

  func store(spaceURI: String, keyVersion: UInt64, circleKey: Data, createdAt: Date, reason: String) async throws {
    try update(spaceURI: spaceURI) { batch in
      batch.store(keyVersion: keyVersion, circleKey: circleKey, createdAt: createdAt, reason: reason)
    }
  }

  func key(spaceURI: String, keyVersion: UInt64) async throws -> Data? {
    try load(spaceURI).versions[String(keyVersion)].flatMap { Data(base64Encoded: $0.key) }
  }

  /// Looks up `keyVersion` for `spaceURI`, returning either the stored key or
  /// the local earliest/latest version bounds in a single actor call.
  func lookupKey(spaceURI: String, keyVersion: UInt64) async throws -> CircleKeyLookup {
    let blob = try load(spaceURI)
    if let data = blob.versions[String(keyVersion)].flatMap({ Data(base64Encoded: $0.key) }) {
      return .found(data)
    }
    let versions = blob.versions.keys.compactMap(UInt64.init)
    return .missing(earliest: versions.min(), latest: versions.max())
  }

  /// Applies multiple updates to `spaceURI` in a single JSON encode and
  /// Keychain write (or delete when the resulting blob is empty).
  func update(spaceURI: String, _ change: @Sendable (inout CircleSpaceUpdate) -> Void) throws {
    try mutate(spaceURI) { blob in
      var batch = CircleSpaceUpdate(blob: blob)
      change(&batch)
      blob = batch.blob
    }
  }

  func versionMeta(spaceURI: String, keyVersion: UInt64) async throws -> (createdAt: Date, reason: String)? {
    guard let entry = try load(spaceURI).versions[String(keyVersion)],
      let date = Self.parseDate(entry.createdAt)
    else { return nil }
    return (createdAt: date, reason: entry.reason)
  }

  func latestVersion(spaceURI: String) async throws -> UInt64? {
    try await allVersions(spaceURI: spaceURI).last
  }

  func allVersions(spaceURI: String) async throws -> [UInt64] {
    try load(spaceURI).versions.keys.compactMap(UInt64.init).sorted()
  }

  /// The owner epoch head embedded in the key record this device last wrote or
  /// opened for `keyVersion` (non-secret; used by `reconcileEpochs`).
  func setSenderEpochHead(spaceURI: String, keyVersion: UInt64, head: Data) async throws {
    try mutate(spaceURI) { blob in
      blob.versions[String(keyVersion)]?.senderEpochHead = head.base64EncodedString()
    }
  }

  func senderEpochHead(spaceURI: String, keyVersion: UInt64) async throws -> Data? {
    try load(spaceURI).versions[String(keyVersion)]?.senderEpochHead.flatMap { Data(base64Encoded: $0) }
  }

  /// CID of the key record this device last wrote, read back or adopted for
  /// `keyVersion` (non-secret; `refreshKeys` re-adopts on a mismatch).
  func setRecordCID(spaceURI: String, keyVersion: UInt64, cid: String) async throws {
    try mutate(spaceURI) { blob in
      blob.versions[String(keyVersion)]?.recordCID = cid
    }
  }

  func recordCID(spaceURI: String, keyVersion: UInt64) async throws -> String? {
    try load(spaceURI).versions[String(keyVersion)]?.recordCID
  }

  /// When the current version was last wrapped to the roster (weekly re-wrap, §6 rule 6).
  func setLastRewrapAt(spaceURI: String, date: Date) async throws {
    try mutate(spaceURI) { $0.lastRewrapAt = Self.formatDate(date) }
  }

  func lastRewrapAt(spaceURI: String) async throws -> Date? {
    try load(spaceURI).lastRewrapAt.flatMap(Self.parseDate)
  }

  // MARK: Per-member history policy

  /// The first key version `did` may receive (§7 per member): the rotated
  /// version for a history-hidden add, 0 (every version) otherwise. 0 removes
  /// the entry; members without an entry count as 0.
  func setJoinedAtVersion(spaceURI: String, did: String, version: UInt64) async throws {
    try mutate(spaceURI) { blob in
      if version == 0 {
        blob.members.removeValue(forKey: did)
      } else {
        blob.members[did] = version
      }
    }
  }

  func joinedAtVersion(spaceURI: String, did: String) async throws -> UInt64 {
    try load(spaceURI).members[did] ?? 0
  }

  func joinedAtVersions(spaceURI: String) async throws -> [String: UInt64] {
    try load(spaceURI).members
  }

  // MARK: Pending re-wraps

  func setPendingRewrap(spaceURI: String, did: String, reason: String) async throws {
    try mutate(spaceURI) { $0.pending[did] = reason }
  }

  func clearPendingRewrap(spaceURI: String, did: String) async throws {
    try mutate(spaceURI) { $0.pending.removeValue(forKey: did) }
  }

  func pendingRewraps(spaceURI: String) async throws -> [(did: String, reason: String)] {
    try load(spaceURI).pending.sorted { $0.key < $1.key }.map { (did: $0.key, reason: $0.value) }
  }

  // MARK: Upgrade plan (D17)

  /// The members `v1` of an upgraded Space is (or will be) wrapped to, and the
  /// next unfinished step (2 key, 3 grants, 4 `migratedTo`). A resumed upgrade
  /// grants only these DIDs, never a freshly computed set.
  func setMigrationPlan(spaceURI: String, eligible: [String], step: Int) async throws {
    try mutate(spaceURI) { $0.migration = Blob.Migration(eligible: eligible, step: step) }
  }

  func migrationPlan(spaceURI: String) async throws -> (eligible: [String], step: Int)? {
    try load(spaceURI).migration.map { (eligible: $0.eligible, step: $0.step) }
  }

  func clearMigrationPlan(spaceURI: String) async throws {
    try mutate(spaceURI) { $0.migration = nil }
  }

  // MARK: Alpha rekey

  /// The newest key version an item saved during the Spaces alpha held, set
  /// when that item was moved to the current account form. Those versions
  /// were wrapped under the old `at://{did}/space/...` form, so no device
  /// opens their records under `at:space/...`; the owner writes one fresh
  /// version past this one (`CircleKeyManager.rekeyAlphaCircleIfNeeded`).
  /// Nil when nothing is owed.
  func alphaRekeyAfterVersion(spaceURI: String) async throws -> UInt64? {
    try load(spaceURI).alphaRekeyAfterVersion
  }

  func clearAlphaRekey(spaceURI: String) async throws {
    try mutate(spaceURI) { $0.alphaRekeyAfterVersion = nil }
  }

  // MARK: Cache & Wipe

  /// Evicts all in-memory cached blobs and resets legacy migration state.
  func clearCache() {
    cache.removeAll()
    legacyAccountsMigrated = false
    observedWipeGeneration = Self.wipeGenerations.current(for: accountDID)
  }

  /// Synchronously invalidates cached blobs for `accountDID` across all store
  /// instances and schedules active memory eviction on `CircleKeyStoreRegistry.shared`.
  nonisolated static func invalidateCachedBlobs(accountDID: String) {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    wipeGenerations.bump(for: trimmed)
    Task {
      await CircleKeyStoreRegistry.shared.invalidate(accountDID: trimmed)
    }
  }

  /// Returns `true` when at least one Circle key record is stored for `accountDID`.
  nonisolated static func hasStoredKeys(
    accountDID: String,
    keychain: any CircleKeychain = SystemCircleKeychain()
  ) -> Bool {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let lowerPrefix = trimmed.lowercased() + "|"
    guard let accounts = try? keychain.accounts(service: keychainService) else {
      return false
    }
    return accounts.contains { $0.lowercased().hasPrefix(lowerPrefix) }
  }

  /// Deletes every Circle key item belonging to `accountDID` (erasing chats, account removal).
  /// A DID never contains `|`, so the account prefix is unambiguous.
  static func wipe(accountDID: String, keychain: any CircleKeychain) throws {
    defer { invalidateCachedBlobs(accountDID: accountDID) }
    let prefix = accountDID + "|"
    for account in try keychain.accounts(service: keychainService) where account.hasPrefix(prefix) {
      try keychain.delete(service: keychainService, account: account)
    }
  }

  // MARK: Storage

  private func account(_ spaceURI: String) -> String { "\(accountDID)|\(spaceURI)" }

  private func syncWipeGeneration() {
    let current = Self.wipeGenerations.current(for: accountDID)
    if current != observedWipeGeneration {
      cache.removeAll()
      legacyAccountsMigrated = false
      observedWipeGeneration = current
    }
  }

  private func load(_ spaceURI: String) throws -> Blob {
    syncWipeGeneration()
    try migrateLegacyAccountsIfNeeded()
    if let cached = cache[spaceURI] {
      return cached
    }
    let blob: Blob
    if let data = try keychain.read(service: Self.keychainService, account: account(spaceURI)) {
      blob = try JSONDecoder().decode(Blob.self, from: data)
    } else {
      blob = Blob()
    }
    cache[spaceURI] = blob
    return blob
  }

  /// Moves items saved during the Spaces alpha, account
  /// `<accountDID>|at://{did}/space/...`, to the current account
  /// `<accountDID>|at:space/{did}/...`, once per store. When both exist they
  /// are merged (`Blob.merging`), and the alpha item is deleted only after the
  /// current one is written. A Keychain error is thrown, so no read or
  /// mutation proceeds on an unmigrated account; it is tried again on the
  /// next call. A pair that will not decode is left in place.
  /// Removed together with `LegacySpaceURI`.
  private func migrateLegacyAccountsIfNeeded() throws {
    guard !legacyAccountsMigrated else { return }
    let prefix = "\(accountDID)|"
    for legacyAccount in try keychain.accounts(service: Self.keychainService) where legacyAccount.hasPrefix(prefix) {
      guard let current = LegacySpaceURI.fromLegacySpaceUri(String(legacyAccount.dropFirst(prefix.count))) else {
        continue
      }
      if let legacyData = try keychain.read(service: Self.keychainService, account: legacyAccount) {
        let decoder = JSONDecoder()
        let legacyBlob = (try? decoder.decode(Blob.self, from: legacyData))?.markedForAlphaRekey()
        var data = try legacyBlob.map { try JSONEncoder().encode($0) } ?? legacyData
        if let currentData = try keychain.read(service: Self.keychainService, account: account(current)) {
          guard let currentBlob = try? decoder.decode(Blob.self, from: currentData), let legacyBlob
          else { continue }
          data = try JSONEncoder().encode(currentBlob.merging(legacy: legacyBlob))
        }
        try keychain.write(
          service: Self.keychainService, account: account(current), data: data, accessibility: Self.accessibility
        )
        cache.removeValue(forKey: current)
      }
      try keychain.delete(service: Self.keychainService, account: legacyAccount)
    }
    legacyAccountsMigrated = true
  }

  private func mutate(_ spaceURI: String, _ change: (inout Blob) -> Void) throws {
    var blob = try load(spaceURI)
    change(&blob)
    if blob.isEmpty {
      try keychain.delete(service: Self.keychainService, account: account(spaceURI))
      cache[spaceURI] = Blob()
      return
    }
    let data = try JSONEncoder().encode(blob)
    try keychain.write(
      service: Self.keychainService, account: account(spaceURI), data: data, accessibility: Self.accessibility
    )
    cache[spaceURI] = blob
  }

  fileprivate static func formatDate(_ date: Date) -> String {
    iso8601FractionalStyle.format(date)
  }

  private static func parseDate(_ string: String) -> Date? {
    (try? iso8601FractionalStyle.parse(string)) ?? (try? iso8601Style.parse(string))
  }
}

extension CircleKeyStore {
  fileprivate struct Blob: Codable {
    struct Version: Codable {
      var key: String
      var createdAt: String
      var reason: String
      var senderEpochHead: String?
      var recordCID: String?
    }

    struct Migration: Codable {
      var eligible: [String]
      var step: Int
    }

    var versions: [String: Version] = [:]
    var pending: [String: String] = [:]
    var lastRewrapAt: String?
    var members: [String: UInt64] = [:]
    var migration: Migration?
    /// See `alphaRekeyAfterVersion(spaceURI:)`.
    var alphaRekeyAfterVersion: UInt64?

    init() {}

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      versions = try container.decodeIfPresent([String: Version].self, forKey: .versions) ?? [:]
      pending = try container.decodeIfPresent([String: String].self, forKey: .pending) ?? [:]
      lastRewrapAt = try container.decodeIfPresent(String.self, forKey: .lastRewrapAt)
      members = try container.decodeIfPresent([String: UInt64].self, forKey: .members) ?? [:]
      migration = try container.decodeIfPresent(Migration.self, forKey: .migration)
      alphaRekeyAfterVersion = try container.decodeIfPresent(UInt64.self, forKey: .alphaRekeyAfterVersion)
    }

    /// This alpha item, marked as owing a rekey past its newest version.
    func markedForAlphaRekey() -> Blob {
      var marked = self
      if let newest = versions.keys.compactMap(UInt64.init).max() {
        marked.alphaRekeyAfterVersion = max(alphaRekeyAfterVersion ?? 0, newest)
      }
      return marked
    }

    /// This item with what only `legacy` holds (alpha-account move): every
    /// key version and pending re-wrap, and per member the later history
    /// boundary. Where both hold an entry, this item's wins.
    func merging(legacy: Blob) -> Blob {
      var merged = self
      merged.versions.merge(legacy.versions) { current, _ in current }
      merged.pending.merge(legacy.pending) { current, _ in current }
      merged.members.merge(legacy.members) { max($0, $1) }
      merged.lastRewrapAt = lastRewrapAt ?? legacy.lastRewrapAt
      merged.migration = migration ?? legacy.migration
      let owed = [alphaRekeyAfterVersion, legacy.alphaRekeyAfterVersion].compactMap { $0 }
      merged.alphaRekeyAfterVersion = owed.max()
      return merged
    }

    var isEmpty: Bool {
      versions.isEmpty && pending.isEmpty && members.isEmpty && lastRewrapAt == nil
        && migration == nil && alphaRekeyAfterVersion == nil
    }
  }
}
