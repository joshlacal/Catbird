import CatbirdMLSCore
import CryptoKit
import Foundation
import Observation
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

// MARK: - Persistence Coordination

private struct PendingPersistenceWork {
  var needsDelete = false
  var needsBlueskyWrite = false
  var needsMLSWrite = false
}

private struct HydrationRequest: Sendable {
  let accountDID: String
  let hydrationID: UUID
  let generation: UInt64
  let loadBluesky: Bool
  let loadMLS: Bool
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
/// - All disk I/O, Keychain access, and AES-GCM operations run on a dedicated background actor
///   with a per-account symmetric key cache so `@MainActor` reads and mutations never block UI.
@MainActor
@Observable
final class ChatPendingSendStore {
  static let shared = ChatPendingSendStore()

  nonisolated static let keychainService = "blue.catbird.chat.pending-sends.key"
  nonisolated static let keychainAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
  nonisolated static let coldLaunchNotDeliveredReason = String(
    localized: "Not Delivered",
    comment: "Failure status applied on app launch to outgoing chat messages interrupted mid-send"
  )
  nonisolated static let fileFormatVersion = 1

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
  @ObservationIgnored private var loadedBlueskyAccounts: Set<String> = []
  @ObservationIgnored private var loadedMLSAccounts: Set<String> = []
  @ObservationIgnored private var mlsKeyUnavailableAccounts: Set<String> = []
  @ObservationIgnored private var inFlightHydrations: [String: (id: UUID, task: Task<Void, Never>)] = [:]
  @ObservationIgnored private var accountGenerations: [String: UInt64] = [:]
  @ObservationIgnored private var dirtyBlueskyConversations: [String: Set<String>] = [:]
  @ObservationIgnored private var dirtyMLSConversations: [String: Set<String>] = [:]
  @ObservationIgnored private var pendingRemovedBlueskyIDs: [ChatPendingSendKey: Set<String>] = [:]
  @ObservationIgnored private var pendingRemovedMLSIDs: [ChatPendingSendKey: Set<String>] = [:]
  @ObservationIgnored private var deferredBlueskyWriteAccounts: Set<String> = []
  @ObservationIgnored private var deferredMLSWriteAccounts: Set<String> = []
  @ObservationIgnored private var pendingPersistenceWork: [String: PendingPersistenceWork] = [:]
  @ObservationIgnored private var persistenceTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private let storageDirectory: URL
  @ObservationIgnored private let persistence: ChatPendingSendPersistenceActor

  init(
    storageDirectory: URL? = nil,
    keychain: any ChatPendingSendKeychain = SystemChatPendingSendKeychain(),
    fileManager: FileManager = .default
  ) {
    let resolvedDirectory = storageDirectory ?? Self.defaultStorageDirectory(fileManager: fileManager)
    self.storageDirectory = resolvedDirectory
    self.persistence = ChatPendingSendPersistenceActor(
      storageDirectory: resolvedDirectory,
      keychain: keychain
    )
  }

  // MARK: - Queries

  /// Whether this conversation currently has at least one failed outgoing message.
  /// Non-blocking: reads cached in-memory state and triggers deduplicated background hydration if needed.
  func hasFailedSend(for key: ChatPendingSendKey) -> Bool {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return false }
    triggerHydrationIfNeeded(accountDID: key.accountDID)
    return entry(for: key).hasFailedSend
  }

  /// Number of failed outgoing messages in this conversation.
  /// Non-blocking: reads cached in-memory state and triggers deduplicated background hydration if needed.
  func failedSendCount(for key: ChatPendingSendKey) -> Int {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return 0 }
    triggerHydrationIfNeeded(accountDID: key.accountDID)
    return entry(for: key).failedSendCount
  }

  /// Cached Bluesky pending sends for this conversation (triggering background hydration if needed).
  func blueskyPendingSends(for key: ChatPendingSendKey) -> [PersistedBlueskyPendingSend] {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return [] }
    triggerHydrationIfNeeded(accountDID: key.accountDID)
    return entry(for: key).blueskySends
  }

  /// Cached MLS pending sends for this conversation (triggering background hydration if needed).
  func mlsPendingSends(for key: ChatPendingSendKey) -> [PersistedMLSPendingSend] {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return [] }
    triggerHydrationIfNeeded(accountDID: key.accountDID)
    return entry(for: key).mlsSends
  }

  /// Awaits deduplicated background hydration for `accountDID`, retrying MLS decryption if
  /// Keychain was previously unavailable.
  func ensureHydrated(accountDID: String) async {
    let canonical = ChatPendingSendKey.canonicalAccountDID(accountDID)
    guard !canonical.isEmpty else { return }
    if loadedBlueskyAccounts.contains(canonical), loadedMLSAccounts.contains(canonical) {
      return
    }
    let task = startHydrationTaskIfNeeded(accountDID: canonical)
    await task.value
  }

  // MARK: - Mutations

  /// Replaces the Bluesky pending sends for `key` and enqueues a coalesced background write.
  func replaceBlueskyPendingSends(_ sends: [PersistedBlueskyPendingSend], for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    let entry = entry(for: key)
    let isLoaded = loadedBlueskyAccounts.contains(key.accountDID)
    if isLoaded, entry.blueskySends == sends { return }
    entry.blueskySends = sends
    if var removed = pendingRemovedBlueskyIDs[key] {
      removed.subtract(sends.map(\.id))
      if removed.isEmpty {
        pendingRemovedBlueskyIDs.removeValue(forKey: key)
      } else {
        pendingRemovedBlueskyIDs[key] = removed
      }
    }
    if isLoaded {
      enqueueWrite(accountDID: key.accountDID, bluesky: true, mls: false)
    } else {
      dirtyBlueskyConversations[key.accountDID, default: []].insert(key.conversationID)
      deferredBlueskyWriteAccounts.insert(key.accountDID)
      _ = startHydrationTaskIfNeeded(accountDID: key.accountDID)
    }
  }

  /// Replaces the MLS pending sends for `key` and enqueues a coalesced encrypted background write.
  func replaceMLSPendingSends(_ sends: [PersistedMLSPendingSend], for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    let entry = entry(for: key)
    let isLoaded = loadedMLSAccounts.contains(key.accountDID)
    if isLoaded, entry.mlsSends == sends { return }
    entry.mlsSends = sends
    if var removed = pendingRemovedMLSIDs[key] {
      removed.subtract(sends.map(\.id))
      if removed.isEmpty {
        pendingRemovedMLSIDs.removeValue(forKey: key)
      } else {
        pendingRemovedMLSIDs[key] = removed
      }
    }
    if isLoaded {
      enqueueWrite(accountDID: key.accountDID, bluesky: false, mls: true)
    } else {
      dirtyMLSConversations[key.accountDID, default: []].insert(key.conversationID)
      deferredMLSWriteAccounts.insert(key.accountDID)
      _ = startHydrationTaskIfNeeded(accountDID: key.accountDID)
    }
  }

  /// Removes a single Bluesky pending send by ID if present and enqueues a coalesced background write.
  func removeBlueskyPendingSend(id: String, for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    let entry = entry(for: key)
    let updated = entry.blueskySends.filter { $0.id != id }
    let changedInMemory = updated != entry.blueskySends
    if changedInMemory {
      entry.blueskySends = updated
    }
    if loadedBlueskyAccounts.contains(key.accountDID) {
      if changedInMemory {
        enqueueWrite(accountDID: key.accountDID, bluesky: true, mls: false)
      }
    } else {
      pendingRemovedBlueskyIDs[key, default: []].insert(id)
      if changedInMemory {
        deferredBlueskyWriteAccounts.insert(key.accountDID)
      }
      _ = startHydrationTaskIfNeeded(accountDID: key.accountDID)
    }
  }

  /// Removes a single MLS pending send by ID if present and enqueues a coalesced background write.
  func removeMLSPendingSend(id: String, for key: ChatPendingSendKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    let entry = entry(for: key)
    let updated = entry.mlsSends.filter { $0.id != id }
    let changedInMemory = updated != entry.mlsSends
    if changedInMemory {
      entry.mlsSends = updated
    }
    if loadedMLSAccounts.contains(key.accountDID) {
      if changedInMemory {
        enqueueWrite(accountDID: key.accountDID, bluesky: false, mls: true)
      }
    } else {
      pendingRemovedMLSIDs[key, default: []].insert(id)
      if changedInMemory {
        deferredMLSWriteAccounts.insert(key.accountDID)
      }
      _ = startHydrationTaskIfNeeded(accountDID: key.accountDID)
    }
  }

  /// Clears all in-memory entries immediately and enqueues background deletion of on-disk files,
  /// Keychain key, and cached symmetric key for `accountDID`.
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

    accountGenerations[canonical, default: 0] &+= 1
    if let inFlight = inFlightHydrations.removeValue(forKey: canonical) {
      inFlight.task.cancel()
    }
    loadedBlueskyAccounts.insert(canonical)
    loadedMLSAccounts.insert(canonical)
    mlsKeyUnavailableAccounts.remove(canonical)
    dirtyBlueskyConversations.removeValue(forKey: canonical)
    dirtyMLSConversations.removeValue(forKey: canonical)
    deferredBlueskyWriteAccounts.remove(canonical)
    deferredMLSWriteAccounts.remove(canonical)
    pendingRemovedBlueskyIDs = pendingRemovedBlueskyIDs.filter { $0.key.accountDID != canonical }
    pendingRemovedMLSIDs = pendingRemovedMLSIDs.filter { $0.key.accountDID != canonical }

    pendingPersistenceWork[canonical] = PendingPersistenceWork(needsDelete: true)
    startPersistenceDrainIfNeeded(accountDID: canonical)
  }

  /// Clears all state for `accountDID` and awaits completion of background file deletion,
  /// Keychain deletion, and key cache eviction.
  func removeAllAndWait(accountDID: String) async {
    removeAll(accountDID: accountDID)
    await flush(accountDID: accountDID)
  }

  /// Awaits all in-flight hydrations and queued background persistence work for `accountDID`
  /// (or all accounts when `accountDID` is `nil`).
  func flush(accountDID: String? = nil) async {
    if let accountDID {
      let canonical = ChatPendingSendKey.canonicalAccountDID(accountDID)
      guard !canonical.isEmpty else { return }
      while true {
        if let hydration = inFlightHydrations[canonical]?.task {
          await hydration.value
          continue
        }
        if let task = persistenceTasks[canonical] {
          await task.value
          continue
        }
        break
      }
      return
    }

    while true {
      if let hydration = inFlightHydrations.values.first?.task {
        await hydration.value
        continue
      }
      if let task = persistenceTasks.values.first {
        await task.value
        continue
      }
      break
    }
  }

  // MARK: - Helpers

  private func entry(for key: ChatPendingSendKey) -> Entry {
    if let existing = entries[key] { return existing }
    let created = Entry()
    entries[key] = created
    return created
  }

  func blueskyFileURL(for accountDID: String) -> URL {
    Self.blueskyFileURL(in: storageDirectory, accountDID: accountDID)
  }

  func mlsFileURL(for accountDID: String) -> URL {
    Self.mlsFileURL(in: storageDirectory, accountDID: accountDID)
  }

  nonisolated static func blueskyFileURL(in storageDirectory: URL, accountDID: String) -> URL {
    storageDirectory.appendingPathComponent("\(accountHash(accountDID)).bluesky.json")
  }

  nonisolated static func mlsFileURL(in storageDirectory: URL, accountDID: String) -> URL {
    storageDirectory.appendingPathComponent("\(accountHash(accountDID)).mls.enc")
  }

  private nonisolated static func accountHash(_ accountDID: String) -> String {
    let canonical = ChatPendingSendKey.canonicalAccountDID(accountDID)
    let digest = SHA256.hash(data: Data(canonical.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private static func defaultStorageDirectory(fileManager: FileManager) -> URL {
    let appSupport =
      fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? fileManager.temporaryDirectory
    return appSupport.appendingPathComponent("Catbird/PendingSends", isDirectory: true)
  }
}

// MARK: - Cold-Launch Hydration & Coalesced Ordered Persistence

extension ChatPendingSendStore {
  /// Marks the in-progress sends of a retired account as Not Delivered and awaits the write.
  ///
  /// Entries stay loaded on purpose: a send that finishes late removes its item through
  /// `replaceBlueskyPendingSends` or `replaceMLSPendingSends`, and an unloaded account would merge
  /// the delivered message back from disk as Not Delivered.
  func settleInterruptedSends(accountDID: String) async {
    let canonical = ChatPendingSendKey.canonicalAccountDID(accountDID)
    guard !canonical.isEmpty else { return }
    await flush(accountDID: canonical)

    let failed = PersistedPendingSendState.failed(Self.coldLaunchNotDeliveredReason)
    var changedBluesky: Set<String> = []
    var changedMLS: Set<String> = []
    for (key, entry) in entries where key.accountDID == canonical {
      let bluesky = entry.blueskySends.map { send in
        var settled = send
        if settled.state.isStaleOnColdLaunch { settled.state = failed }
        return settled
      }
      if bluesky != entry.blueskySends {
        entry.blueskySends = bluesky
        changedBluesky.insert(key.conversationID)
      }
      let mls = entry.mlsSends.map { send in
        var settled = send
        if settled.state.isStaleOnColdLaunch { settled.state = failed }
        return settled
      }
      if mls != entry.mlsSends {
        entry.mlsSends = mls
        changedMLS.insert(key.conversationID)
      }
    }

    if !changedBluesky.isEmpty {
      if loadedBlueskyAccounts.contains(canonical) {
        enqueueWrite(accountDID: canonical, bluesky: true, mls: false)
      } else {
        dirtyBlueskyConversations[canonical, default: []].formUnion(changedBluesky)
        deferredBlueskyWriteAccounts.insert(canonical)
      }
    }
    if !changedMLS.isEmpty {
      if loadedMLSAccounts.contains(canonical) {
        enqueueWrite(accountDID: canonical, bluesky: false, mls: true)
      } else {
        dirtyMLSConversations[canonical, default: []].formUnion(changedMLS)
        deferredMLSWriteAccounts.insert(canonical)
      }
    }
    await flush(accountDID: canonical)
  }

  private func hasAttemptedHydration(for accountDID: String) -> Bool {
    loadedBlueskyAccounts.contains(accountDID)
      && (loadedMLSAccounts.contains(accountDID) || mlsKeyUnavailableAccounts.contains(accountDID))
  }

  private func triggerHydrationIfNeeded(accountDID: String) {
    guard !accountDID.isEmpty, !hasAttemptedHydration(for: accountDID) else { return }
    _ = startHydrationTaskIfNeeded(accountDID: accountDID)
  }

  private func startHydrationTaskIfNeeded(accountDID: String) -> Task<Void, Never> {
    if let existing = inFlightHydrations[accountDID] {
      return existing.task
    }

    let request = HydrationRequest(
      accountDID: accountDID,
      hydrationID: UUID(),
      generation: accountGenerations[accountDID, default: 0],
      loadBluesky: !loadedBlueskyAccounts.contains(accountDID),
      loadMLS: !loadedMLSAccounts.contains(accountDID)
    )
    let precedingPersistenceTask = persistenceTasks[accountDID]

    let task = Task { @MainActor [weak self] in
      defer {
        if let self, self.inFlightHydrations[request.accountDID]?.id == request.hydrationID {
          self.inFlightHydrations.removeValue(forKey: request.accountDID)
        }
      }
      if let precedingPersistenceTask {
        await precedingPersistenceTask.value
      }
      guard let self,
        !Task.isCancelled,
        self.accountGenerations[request.accountDID, default: 0] == request.generation
      else {
        return
      }
      let payload = await self.persistence.loadAccount(
        accountDID: request.accountDID,
        loadBluesky: request.loadBluesky,
        loadMLS: request.loadMLS
      )
      self.finishHydration(request: request, payload: payload)
    }

    inFlightHydrations[accountDID] = (id: request.hydrationID, task: task)
    return task
  }

  private func finishHydration(request: HydrationRequest, payload: HydratedAccountPayload) {
    if inFlightHydrations[request.accountDID]?.id == request.hydrationID {
      inFlightHydrations.removeValue(forKey: request.accountDID)
    }
    guard accountGenerations[request.accountDID, default: 0] == request.generation else { return }

    if request.loadBluesky {
      mergeHydratedBluesky(accountDID: request.accountDID, conversations: payload.bluesky)
    }
    if request.loadMLS {
      mergeHydratedMLS(
        accountDID: request.accountDID,
        conversations: payload.mls,
        keyUnavailable: payload.mlsKeyUnavailable
      )
    }
  }

  private func mergeHydratedBluesky(
    accountDID: String,
    conversations: [String: [PersistedBlueskyPendingSend]]
  ) {
    let dirty = dirtyBlueskyConversations.removeValue(forKey: accountDID) ?? []
    var needsRewrite = deferredBlueskyWriteAccounts.remove(accountDID) != nil
    for (conversationID, sends) in conversations {
      let key = ChatPendingSendKey(accountDID: accountDID, conversationID: conversationID)
      let removedIDs = pendingRemovedBlueskyIDs.removeValue(forKey: key) ?? []
      let filtered = removedIDs.isEmpty ? sends : sends.filter { !removedIDs.contains($0.id) }
      if filtered.count != sends.count {
        needsRewrite = true
      }
      let target = entry(for: key)
      if dirty.contains(conversationID) {
        let merged = mergeBlueskySends(inMemory: target.blueskySends, hydrated: filtered)
        if merged != target.blueskySends {
          target.blueskySends = merged
          needsRewrite = true
        }
      } else {
        target.blueskySends = filtered
      }
    }
    pendingRemovedBlueskyIDs = pendingRemovedBlueskyIDs.filter { $0.key.accountDID != accountDID }
    loadedBlueskyAccounts.insert(accountDID)
    if needsRewrite {
      enqueueWrite(accountDID: accountDID, bluesky: true, mls: false)
    }
  }

  private func mergeHydratedMLS(
    accountDID: String,
    conversations: [String: [PersistedMLSPendingSend]],
    keyUnavailable: Bool
  ) {
    if keyUnavailable {
      mlsKeyUnavailableAccounts.insert(accountDID)
      return
    }
    let dirty = dirtyMLSConversations.removeValue(forKey: accountDID) ?? []
    var needsRewrite = deferredMLSWriteAccounts.remove(accountDID) != nil
    for (conversationID, sends) in conversations {
      let key = ChatPendingSendKey(accountDID: accountDID, conversationID: conversationID)
      let removedIDs = pendingRemovedMLSIDs.removeValue(forKey: key) ?? []
      let filtered = removedIDs.isEmpty ? sends : sends.filter { !removedIDs.contains($0.id) }
      if filtered.count != sends.count {
        needsRewrite = true
      }
      let target = entry(for: key)
      if dirty.contains(conversationID) {
        let merged = mergeMLSSends(inMemory: target.mlsSends, hydrated: filtered)
        if merged != target.mlsSends {
          target.mlsSends = merged
          needsRewrite = true
        }
      } else {
        target.mlsSends = filtered
      }
    }
    pendingRemovedMLSIDs = pendingRemovedMLSIDs.filter { $0.key.accountDID != accountDID }
    mlsKeyUnavailableAccounts.remove(accountDID)
    loadedMLSAccounts.insert(accountDID)
    if needsRewrite {
      enqueueWrite(accountDID: accountDID, bluesky: false, mls: true)
    }
  }

  private func mergeBlueskySends(
    inMemory: [PersistedBlueskyPendingSend],
    hydrated: [PersistedBlueskyPendingSend]
  ) -> [PersistedBlueskyPendingSend] {
    guard !hydrated.isEmpty else { return inMemory }
    let existingIDs = Set(inMemory.map(\.id))
    let nonColliding = hydrated.filter { !existingIDs.contains($0.id) }
    guard !nonColliding.isEmpty else { return inMemory }
    return (nonColliding + inMemory).sorted { $0.sentAt < $1.sentAt }
  }

  private func mergeMLSSends(
    inMemory: [PersistedMLSPendingSend],
    hydrated: [PersistedMLSPendingSend]
  ) -> [PersistedMLSPendingSend] {
    guard !hydrated.isEmpty else { return inMemory }
    let existingIDs = Set(inMemory.map(\.id))
    let existingClientMessageIDs = Set(inMemory.map(\.clientMessageID))
    let nonColliding = hydrated.filter {
      !existingIDs.contains($0.id) && !existingClientMessageIDs.contains($0.clientMessageID)
    }
    guard !nonColliding.isEmpty else { return inMemory }
    return (nonColliding + inMemory).sorted { $0.createdAt < $1.createdAt }
  }

  private func enqueueWrite(accountDID: String, bluesky: Bool, mls: Bool) {
    var work = pendingPersistenceWork[accountDID] ?? PendingPersistenceWork()
    if bluesky { work.needsBlueskyWrite = true }
    if mls { work.needsMLSWrite = true }
    pendingPersistenceWork[accountDID] = work
    startPersistenceDrainIfNeeded(accountDID: accountDID)
  }

  private func startPersistenceDrainIfNeeded(accountDID: String) {
    guard persistenceTasks[accountDID] == nil else { return }
    persistenceTasks[accountDID] = Task { @MainActor [weak self] in
      guard let self else { return }
      await self.drainPersistence(accountDID: accountDID)
    }
  }

  private func drainPersistence(accountDID: String) async {
    while var work = pendingPersistenceWork[accountDID] {
      if work.needsDelete {
        work.needsDelete = false
        updateOrClearPendingWork(work, for: accountDID)
        await persistence.deleteAccount(accountDID: accountDID)
        continue
      }
      if work.needsBlueskyWrite {
        work.needsBlueskyWrite = false
        updateOrClearPendingWork(work, for: accountDID)
        let snapshot = snapshotBlueskyConversations(for: accountDID)
        await persistence.persistBlueskyAccount(accountDID: accountDID, conversations: snapshot)
        continue
      }
      if work.needsMLSWrite {
        work.needsMLSWrite = false
        updateOrClearPendingWork(work, for: accountDID)
        let snapshot = snapshotMLSConversations(for: accountDID)
        await persistence.persistMLSAccount(accountDID: accountDID, conversations: snapshot)
        continue
      }
      pendingPersistenceWork.removeValue(forKey: accountDID)
      break
    }
    persistenceTasks.removeValue(forKey: accountDID)
  }

  private func updateOrClearPendingWork(_ work: PendingPersistenceWork, for accountDID: String) {
    if work.needsDelete || work.needsBlueskyWrite || work.needsMLSWrite {
      pendingPersistenceWork[accountDID] = work
    } else {
      pendingPersistenceWork.removeValue(forKey: accountDID)
    }
  }

  private func snapshotBlueskyConversations(for accountDID: String) -> [String: [PersistedBlueskyPendingSend]] {
    var conversations: [String: [PersistedBlueskyPendingSend]] = [:]
    for (key, entry) in entries where key.accountDID == accountDID && !entry.blueskySends.isEmpty {
      conversations[key.conversationID] = entry.blueskySends
    }
    return conversations
  }

  private func snapshotMLSConversations(for accountDID: String) -> [String: [PersistedMLSPendingSend]] {
    var conversations: [String: [PersistedMLSPendingSend]] = [:]
    for (key, entry) in entries where key.accountDID == accountDID && !entry.mlsSends.isEmpty {
      conversations[key.conversationID] = entry.mlsSends
    }
    return conversations
  }
}
