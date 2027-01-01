import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

/// Owner- and member-side lifecycle of an encrypted Circle's content keys
/// (design spec `docs/superpowers/specs/2026-11-07-e2ee-circles-design.md` §6,
/// decisions D8, D14, D15).
///
/// - Versions: `CircleKey_vN`, N from 1, one `blue.catbird.circle.key` record per
///   version at rkey `<N zero-padded to 6>` in the owner's repo inside the Space.
/// - The local `CircleKeyStore` is the source of truth for "current version":
///   a new version is stored only after its record was written and read back
///   unchanged, so a client never posts under a key nobody else has, and never
///   under the old version once a rotation's record landed (D14).
/// - Wrapping, owner self-wrap and all owner-epoch trust live in the Rust FFI
///   (`CircleCrypto`); this type never sees mailbox keys. Members the FFI could
///   not wrap come back in `excluded`; an exclusion can be transient (directory
///   or network fault), so they go to the pending re-wrap list and are retried
///   (D15), never treated as permanently removed.
/// - Who receives a key is decided by the owner's approved member list, which
///   the Rust layer keeps, verifies and wraps to. The server's member list is
///   passed along unchanged: it can leave accounts out of a wrap, never bring
///   one in. Nothing here builds a recipient list. The owner's flows are in
///   `CircleKeyManager+Members.swift`.
/// - Canonical post URI form (used in post AADs by later tasks):
///   `at://<author-did>/blue.catbird.circle.post/<rkey>` — not the space form.
///
/// Operations are serialized per Circle Space URI, including the roster
/// reads of the member flows, so interleaved adds/removes on the same Circle
/// cannot wrap a stale roster or pick the same version while independent
/// Circles execute concurrently. Key material is never logged.
actor CircleKeyManager {
  /// Prefix of a pending reason meaning "older versions still need this member".
  static let historyPendingPrefix = "historyRewrapPending: "
  /// The exclusion reason of an account that has no encryption keys at all, as
  /// opposed to one whose keys could not be looked up or verified now.
  static let noPublishedEpoch = "no published Labyrinth epoch"
  /// §6 rule 6 cadence: the current version is re-wrapped at least this often,
  /// on top of the re-wrap that follows a member's published key change.
  static let weeklyRewrapInterval: TimeInterval = 7 * 24 * 3600
  /// Pending entry on a NEW Space whose D17 upgrade has not finished (its key,
  /// ACL or the old Space's `migratedTo` is still missing).
  static let migrationMarker = "__migration__"
  static let migrationIncompleteReason = "migrationIncomplete"
  /// Pending entry on the OLD (plaintext) Space whose reason is the new Space's
  /// URI, so an interrupted upgrade can be found and resumed after a relaunch.
  static let migrationTargetMarker = "__migrationTarget__"

  let logger = Logger(subsystem: "blue.catbird", category: "CircleKeys")
  let crypto: any CircleOwnerCrypto
  let store: CircleKeyStore
  let transport: any CircleTransport
  /// The signed-in account.
  nonisolated let ownerDID: DID
  /// The epoch head a member publishes now, nil when they publish none. Only a
  /// hint that a member's keys changed; the Rust layer looks up and verifies the
  /// keys it wraps to.
  typealias MemberHeadReader = @Sendable (DID) async throws -> Data?
  let memberHead: MemberHeadReader?
  private var tails: [String: (id: UInt64, task: Task<Void, Never>)] = [:]
  private var nextTailID: UInt64 = 0

  init(
    crypto: any CircleOwnerCrypto,
    store: CircleKeyStore,
    transport: any CircleTransport,
    ownerDID: DID,
    memberHead: MemberHeadReader? = nil
  ) {
    self.crypto = crypto
    self.store = store
    self.transport = transport
    self.ownerDID = ownerDID
    self.memberHead = memberHead
  }

  // MARK: - Public API

  /// Fetches every key record, stores each newly openable version, and
  /// re-adopts the remote key for a version whose record CID differs from the
  /// one this device wrote or adopted. Returns the latest version stored
  /// locally afterwards (nil if none can be opened).
  func refreshKeys(circle: CircleSummary) async throws -> UInt64? {
    try await serialized(circle: circle) {
      _ = try await self.syncRemote(circle: circle, full: true)
      return try await self.store.latestVersion(spaceURI: circle.uri.uriString())
    }
  }

  /// D13 / spec §4.4 ("refreshes it before every post"), for sealing a post:
  /// before EVERY encrypted publish, versions newer than the held latest are
  /// fetched (`getKeys(sinceVersion: held)`, paged; usually one small request
  /// with no rows) and stored, and the server's `getKeys.latestKeyVersion` is
  /// the bar. The summary's `latestKeyVersion` is never trusted as "nothing
  /// newer". Returns the newest held version. A newer version this device
  /// cannot open, or no key at all, is `encryptionUnavailable`: a post is
  /// never sealed under an older version than the latest known.
  ///
  /// In a Circle this account owns, a post also waits for the member list to be
  /// confirmed and for a key version the list owes (`prepareOwnerPosting`).
  func keyForPosting(circle: CircleSummary) async throws -> (version: UInt64, key: Data) {
    try await serialized(circle: circle) {
      let owner = try Self.trustedOwner(circle)
      var serverLatest = try await self.syncRemote(circle: circle, full: false)
      if owner == self.ownerDID {
        serverLatest = max(serverLatest, try await self.prepareOwnerPosting(circle: circle, serverLatest: serverLatest))
      }
      guard let current = try await self.currentKey(circle: circle) else {
        throw CircleError.encryptionUnavailable
      }
      guard serverLatest <= 0 || UInt64(serverLatest) <= current.version else {
        throw CircleError.encryptionUnavailable
      }
      return current
    }
  }

  func currentKey(circle: CircleSummary) async throws -> (version: UInt64, key: Data)? {
    let space = circle.uri.uriString()
    guard let version = try await store.latestVersion(spaceURI: space),
      let key = try await store.key(spaceURI: space, keyVersion: version)
    else { return nil }
    return (version: version, key: key)
  }

  /// The stored key for `version`, or nil when this device does not hold it.
  /// A read: not serialized behind key writes (like `currentKey`).
  func key(circle: CircleSummary, version: UInt64) async throws -> Data? {
    try await store.key(spaceURI: circle.uri.uriString(), keyVersion: version)
  }

  /// Looks up `version` for `circle`, returning either the stored key or the
  /// local earliest/latest version bounds in a single store call.
  func lookupKey(circle: CircleSummary, version: UInt64) async throws -> CircleKeyLookup {
    try await store.lookupKey(spaceURI: circle.uri.uriString(), keyVersion: version)
  }

  /// The newest version stored on this device, or nil when none.
  func latestLocalVersion(circle: CircleSummary) async throws -> UInt64? {
    try await store.latestVersion(spaceURI: circle.uri.uriString())
  }

  /// The oldest key version this device holds for `circle` (I12: a post
  /// sealed under an older one predates this member's access).
  func earliestLocalVersion(circle: CircleSummary) async throws -> UInt64? {
    try await store.allVersions(spaceURI: circle.uri.uriString()).first
  }

  /// The persisted pending list for `circle`, raw (upgrade markers
  /// included). A read: not serialized behind key writes.
  func pendingRewraps(circle: CircleSummary) async throws -> [(did: String, reason: String)] {
    try await store.pendingRewraps(spaceURI: circle.uri.uriString())
  }

  /// Records an upgrade from `old` to `new` as incomplete: the new Space gets
  /// `__migration__` (`migrationIncomplete`) and the old Space a pointer to it.
  /// Every `__`-prefixed entry is skipped by the re-wrap passes.
  func markMigrationIncomplete(from old: CircleSummary, to new: CircleSummary) async throws {
    try await store.setPendingRewrap(
      spaceURI: new.uri.uriString(), did: Self.migrationMarker, reason: Self.migrationIncompleteReason
    )
    try await store.setPendingRewrap(
      spaceURI: old.uri.uriString(), did: Self.migrationTargetMarker, reason: new.uri.uriString()
    )
  }

  /// Persists the upgrade plan of `new`: the DIDs `v1` is wrapped to and the
  /// next unfinished step. Written with the marker, before `v1` is wrapped.
  func setMigrationPlan(circle new: CircleSummary, eligible: [DID], step: Int) async throws {
    try await store.setMigrationPlan(
      spaceURI: new.uri.uriString(), eligible: eligible.map { $0.didString() }, step: step)
  }

  func migrationPlan(circle new: CircleSummary) async throws -> (eligible: [DID], step: Int)? {
    guard let plan = try await store.migrationPlan(spaceURI: new.uri.uriString()) else { return nil }
    return (eligible: try plan.eligible.map { try DID(didString: $0) }, step: plan.step)
  }

  /// Clears both upgrade markers and the plan once the old Space carries `migratedTo`.
  func clearMigrationMarkers(from old: CircleSummary, to new: CircleSummary) async throws {
    try await store.clearMigrationPlan(spaceURI: new.uri.uriString())
    try await store.clearPendingRewrap(spaceURI: new.uri.uriString(), did: Self.migrationMarker)
    try await store.clearPendingRewrap(spaceURI: old.uri.uriString(), did: Self.migrationTargetMarker)
  }

  /// The URI of the new Space of an unfinished upgrade from `old`, if any.
  /// One recorded during the Spaces alpha is returned in the `at:space/` form.
  func pendingMigrationTarget(from old: CircleSummary) async throws -> String? {
    try await store.pendingRewraps(spaceURI: old.uri.uriString())
      .first { $0.did == Self.migrationTargetMarker }
      .map { LegacySpaceURI.normalized($0.reason) }
  }

  // MARK: - Serialization

  func serialized<T: Sendable>(
    circle: CircleSummary,
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    try await serialized(spaceURI: circle.uri.uriString(), operation)
  }

  func serialized<T: Sendable>(
    spaceURI: String,
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    let previous = tails[spaceURI]?.task
    nextTailID &+= 1
    let token = nextTailID
    let task = Task<T, Error> {
      await previous?.value
      return try await operation()
    }
    let tailTask = Task<Void, Never> {
      _ = try? await task.value
      self.evictTailIfCurrent(spaceURI: spaceURI, token: token)
    }
    tails[spaceURI] = (id: token, task: tailTask)
    return try await task.value
  }

  private func evictTailIfCurrent(spaceURI: String, token: UInt64) {
    if tails[spaceURI]?.id == token {
      tails.removeValue(forKey: spaceURI)
    }
  }

  // MARK: - Remote records

  /// Most `getKeys` pages one sync reads (64 rows each on the AppView).
  static let maxKeyPages = 32

  /// The Circle's owner: the authority of its Space URI. A summary whose
  /// `owner` claims anyone else is refused (`ownerMismatch`) before anything
  /// from it drives key trust.
  static func trustedOwner(_ circle: CircleSummary) throws -> DID {
    guard let authority = try? DID(didString: circle.uri.spaceDID), authority == circle.owner else {
      throw CircleError.ownerMismatch
    }
    return authority
  }

  /// Every key record newer than `sinceVersion`, paged with `sinceVersion` =
  /// the last version returned until the last one reaches the server's
  /// `latestKeyVersion` (at most `maxKeyPages` pages). `incomplete` when a
  /// page skipped rows or the cap was hit: the missing versions are retried by
  /// a later sync.
  private func fetchKeyRecords(
    circle: CircleSummary, sinceVersion: Int?
  ) async throws -> (entries: [CircleKeysResponse.Entry], latest: Int, incomplete: Bool) {
    var since = sinceVersion
    var entries: [CircleKeysResponse.Entry] = []
    var latest = 0
    var incomplete = false
    var reachedEnd = false
    for _ in 0..<Self.maxKeyPages {
      let page = try await transport.getKeys(space: circle.uri, sinceVersion: since)
      latest = max(latest, page.latestKeyVersion)
      if page.skipped > 0 { incomplete = true }
      entries.append(contentsOf: page.entries)
      let floor = since ?? 0
      guard let last = page.entries.map(\.keyVersion).max(),
        page.latestKeyVersion > last, last > floor
      else {
        reachedEnd = true
        break
      }
      since = last
    }
    if !reachedEnd { incomplete = true }
    return (entries, latest, incomplete)
  }

  /// Opens and stores remote versions. `full == false`: only versions newer
  /// than the latest local one. `full == true`: every version, re-adopting the
  /// remote key where the record CID differs from the stored one. Returns the
  /// server's latest key version.
  ///
  /// Trust: the owner is the Space authority (`trustedOwner`), and a key is
  /// stored only under the `keyVersion` (and for the `circleId`) read from the
  /// exact record bytes the FFI just accepted, never the AppView's index label.
  /// A record that fails to open or to match is skipped (and counted); it
  /// never blocks the versions after it.
  func syncRemote(circle: CircleSummary, full: Bool) async throws -> Int {
    let owner = try Self.trustedOwner(circle)
    let space = circle.uri.uriString()
    let local = try await store.latestVersion(spaceURI: space)
    let fetched = try await fetchKeyRecords(circle: circle, sinceVersion: full ? nil : local.map { Int($0) })
    var openedEntries: [SyncedKeyEntry] = []
    var trustFailures = 0
    for entry in fetched.entries where entry.keyVersion > 0 {
      let version = UInt64(entry.keyVersion)
      let held = try await store.key(spaceURI: space, keyVersion: version)
      if held != nil {
        guard full else { continue }
        if try await store.recordCID(spaceURI: space, keyVersion: version) == entry.cid.string { continue }
      }
      // The server's exact bytes: Swift never re-encodes a record for the FFI.
      let json = entry.recordJSON
      let opened: OpenedCircleKey
      do {
        guard
          let result = try await crypto.openCircleKey(
            recordJSON: json, spaceURI: space, ownerDID: owner.didString()
          )
        else { continue }
        opened = result
      } catch {
        // I3: one bad record is skipped; a transient failure aborts the sync
        // (retried later, nothing memoized); an owner/Space mismatch the Rust
        // layer found is the Circle's problem, not the record's.
        switch CircleOpenFailure(error) {
        case .ownerMismatch:
          throw CircleError.ownerMismatch
        case .transient:
          logger.notice(
            "Circles: key sync stopped by a transient failure (\(String(describing: type(of: error)), privacy: .public))"
          )
          throw error
        case .untrusted:
          trustFailures += 1
          logger.warning("Circles: a key record's sender could not be verified; skipped, retried on a later sync")
          continue
        case .rejected:
          trustFailures += 1
          logger.notice(
            "Circles: a key record failed to open (\(String(describing: type(of: error)), privacy: .public))")
          continue
        }
      }
      // C3: the version and Circle are the ones the wrap's AAD authenticated
      // (returned by the FFI), never the AppView's label or a re-parse.
      guard opened.keyVersion == version, opened.circleID == circle.circleId.description else {
        trustFailures += 1
        logger.error("Circles: a key record's authenticated version or Circle differs from its label; skipped")
        continue
      }
      openedEntries.append(
        SyncedKeyEntry(
          version: version,
          key: opened.circleKey,
          createdAt: entry.record.createdAt.date,
          reason: entry.record.reason,
          cid: entry.cid.string,
          head: Self.senderEpochHead(fromRecordJSON: json)
        )
      )
    }
    try await persistSyncedEntries(openedEntries, space: space)
    if trustFailures > 0 {
      logger.notice("Circles: key sync skipped \(trustFailures, privacy: .public) record(s)")
    }
    if fetched.incomplete {
      logger.notice("Circles: key sync incomplete (skipped rows or page cap); retried on the next sync")
    }
    return fetched.latest
  }

  private struct SyncedKeyEntry: Sendable {
    let version: UInt64
    let key: Data
    let createdAt: Date
    let reason: String
    let cid: String
    let head: Data?
  }

  private func persistSyncedEntries(_ entries: [SyncedKeyEntry], space: String) async throws {
    guard !entries.isEmpty else { return }
    try await store.update(spaceURI: space) { batch in
      for item in entries {
        if batch.key(forVersion: item.version) != item.key {
          batch.store(
            keyVersion: item.version, circleKey: item.key,
            createdAt: item.createdAt, reason: item.reason
          )
        }
        batch.setRecordCID(keyVersion: item.version, cid: item.cid)
        if let head = item.head {
          batch.setSenderEpochHead(keyVersion: item.version, head: head)
        }
      }
    }
  }

  func fetchRemoteMeta(circle: CircleSummary) async throws -> [UInt64: (createdAt: Date, reason: String)] {
    let fetched = try await fetchKeyRecords(circle: circle, sinceVersion: nil)
    var meta: [UInt64: (createdAt: Date, reason: String)] = [:]
    for entry in fetched.entries where entry.keyVersion > 0 {
      meta[UInt64(entry.keyVersion)] = (createdAt: entry.record.createdAt.date, reason: entry.record.reason)
    }
    return meta
  }

  /// `keyVersion` and `circleId` from a key record's exact JSON (the bytes the
  /// FFI authenticated; both are in the wrap AAD).
  static func recordHeader(fromRecordJSON json: String) -> (keyVersion: Int, circleId: String)? {
    guard
      let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
      let version = object["keyVersion"] as? NSNumber,
      CFGetTypeID(version) == CFNumberGetTypeID(),
      let circleId = object["circleId"] as? String
    else { return nil }
    return (version.intValue, circleId)
  }

  static func rkey(for version: UInt64) -> String {
    let digits = String(version)
    return digits.count >= 6 ? digits : String(repeating: "0", count: 6 - digits.count) + digits
  }

  /// Whether two raw JSON texts hold the same value, compared as canonical
  /// bytes (members sorted at every level, insignificant whitespace dropped).
  /// Member order may differ (the AppView stores records as `jsonb`, which
  /// reorders members); every member, nested ones included, must match, and
  /// values keep their JSON type: `true` is not `1` (a decoded `NSNumber`
  /// comparison would call them equal).
  static func sameJSON(_ lhs: String, _ rhs: String) -> Bool {
    guard let left = canonicalJSON(lhs), let right = canonicalJSON(rhs) else { return false }
    return left == right
  }

  /// `json` re-serialized with sorted members; nil unless it is an object.
  /// Booleans serialize as `true`/`false` and numbers as numbers, so the
  /// canonical bytes differ whenever the JSON types differ.
  static func canonicalJSON(_ json: String) -> Data? {
    guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)), object is NSDictionary else {
      return nil
    }
    return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
  }

  /// `sender.senderEpochHead` (`{"$bytes": base64}`) from a key record's JSON.
  static func senderEpochHead(fromRecordJSON json: String) -> Data? {
    guard
      let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
      let sender = object["sender"] as? [String: Any],
      let head = sender["senderEpochHead"] as? [String: Any],
      let encoded = head["$bytes"] as? String
    else { return nil }
    return decodeBase64(encoded)
  }

  /// Accepts padded or unpadded base64 (Rust emits unpadded, Petrel padded).
  private static func decodeBase64(_ string: String) -> Data? {
    var padded = string.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    let remainder = padded.count % 4
    if remainder > 0 { padded += String(repeating: "=", count: 4 - remainder) }
    return Data(base64Encoded: padded)
  }
}
