import Foundation
import OSLog
import Petrel

// MARK: - Timed Mute Manager

/// Lifts account and thread mutes once their chosen length passes, for one account.
///
/// End dates live in a local copy (so a mute still ends when the network is down) and in the
/// account's private Bluesky preferences (so every signed-in Catbird device ends it). Expired
/// mutes are lifted when the account becomes active, when the app returns to the foreground,
/// and by a timer while the app runs.
@MainActor
@Observable
final class TimedMuteManager {
  struct Environment {
    /// Reads the account's NUX list, passes it to `transform`, and writes the returned list
    /// when it is not `nil`.
    var exchangeRecords: @MainActor (
      _ transform: @escaping ([AppBskyActorDefs.Nux]) throws -> [AppBskyActorDefs.Nux]?
    ) async throws -> Void
    var unmuteAccount: @MainActor (String) async throws -> Bool
    var unmuteThread: @MainActor (ATProtocolURI) async throws -> Bool
    /// Runs account-bound work that stops when the account is suspended.
    var startTask: @MainActor (@escaping @MainActor () async -> Void) -> Task<Void, Never>?
    var now: @MainActor () -> Date = { Date() }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
      try await Task.sleep(nanoseconds: UInt64(max(0, min(seconds, 86_400)) * 1_000_000_000))
    }
  }

  /// How long to wait before trying again after an unmute or a preferences sync fails.
  static let retryInterval: TimeInterval = 60
  /// Foreground returns within this long of the last successful sync only sweep.
  static let foregroundSyncInterval: TimeInterval = 300

  let accountDID: String

  /// Live timed mutes by record ID.
  private(set) var entries: [String: TimedMute] = [:]

  @ObservationIgnored private var pendingRemovals: [String: TimedMuteState.PendingRemoval] = [:]
  @ObservationIgnored private let store: TimedMuteStore
  @ObservationIgnored private var environment: Environment?
  @ObservationIgnored private var wakeTask: Task<Void, Never>?
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var isSweeping = false
  @ObservationIgnored private var sweepRetryAfter: Date?
  @ObservationIgnored private var syncRetryAfter: Date?
  @ObservationIgnored private var lastSuccessfulSync: Date?
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "TimedMutes")

  init(accountDID: String, store: TimedMuteStore? = nil) {
    self.accountDID = accountDID
    let resolvedStore = store ?? TimedMuteStore(accountDID: accountDID)
    self.store = resolvedStore
    let state = resolvedStore.load()
    entries = state.entries
    pendingRemovals = state.pendingRemovals
  }

  // MARK: Lookup

  func expiry(for kind: TimedMute.Kind, subject: String) -> Date? {
    entries[TimedMuteRecordCodec.recordID(kind: kind, subject: subject)]?.expiresAt
  }

  /// "Unmutes in 3 hours" for a timed mute, or `nil` for one without an end date.
  func remainingDescription(for kind: TimedMute.Kind, subject: String) -> String? {
    expiry(for: kind, subject: subject).map {
      TimedMuteFormatting.remainingDescription(until: $0, now: environment?.now() ?? Date())
    }
  }

  // MARK: Lifecycle

  /// Starts lifting expired mutes for this account and loads mutes set on other devices.
  func activate(environment: Environment) {
    self.environment = environment
    sweepRetryAfter = nil
    syncRetryAfter = nil
    scheduleSync()
    Task { @MainActor [weak self] in await self?.sweep() }
  }

  /// Stops timers while another account is active. Stored mutes are kept.
  func deactivate() {
    wakeTask?.cancel()
    wakeTask = nil
    syncTask?.cancel()
    syncTask = nil
    environment = nil
  }

  /// Lifts mutes that ended while the app was in the background, then refreshes the stored copy.
  func handleForeground() async {
    guard let environment else { return }
    sweepRetryAfter = nil
    await sweep()
    let now = environment.now()
    if !pendingRemovals.isEmpty || entries.values.contains(where: { !$0.isSynced })
      || lastSuccessfulSync.map({ now.timeIntervalSince($0) >= Self.foregroundSyncInterval }) ?? true {
      syncRetryAfter = nil
      scheduleSync()
    }
  }

  // MARK: Changes

  /// Records that `subject` was just muted and should be unmuted at `expiresAt`.
  func record(_ kind: TimedMute.Kind, subject: String, expiresAt: Date) {
    guard TimedMuteRecordCodec.isValidSubject(subject, kind: kind) else {
      logger.error("Refused a timed mute with an invalid subject")
      return
    }
    let now = environment?.now() ?? Date()
    let mute = TimedMute(
      kind: kind,
      subject: subject,
      expiresAt: Date(timeIntervalSince1970: expiresAt.timeIntervalSince1970.rounded(.down)),
      updatedAt: now,
      isSynced: false
    )
    entries[mute.id] = mute
    pendingRemovals.removeValue(forKey: mute.id)
    persist()
    scheduleSync()
    scheduleWake()
  }

  /// Clears the end date for `subject` after any mute or unmute, so a mute made without an
  /// end date stays, and an unmuted subject is not unmuted again later.
  ///
  /// The removal is recorded even when this device holds no end date, because another device
  /// may have set one that has not reached this device yet.
  func forget(_ kind: TimedMute.Kind, subject: String) {
    guard TimedMuteRecordCodec.isValidSubject(subject, kind: kind) else { return }
    let id = TimedMuteRecordCodec.recordID(kind: kind, subject: subject)
    let hadEndDate = entries.removeValue(forKey: id) != nil
    pendingRemovals[id] = TimedMuteState.PendingRemoval(
      kind: kind, subject: subject, removedAt: environment?.now() ?? Date()
    )
    persist()
    scheduleSync()
    if hadEndDate { scheduleWake() }
  }

  /// Installed on `GraphManager` so mutes and unmutes made anywhere in the app clear an end date.
  var muteStateObserver: @MainActor (TimedMute.Kind, String) -> Void {
    { [weak self] kind, subject in self?.forget(kind, subject: subject) }
  }

  // MARK: Expiry

  /// Unmutes every subject whose end date has passed.
  ///
  /// The stored copy is read first, so a mute another device extended, made permanent or lifted
  /// is never unmuted on the strength of this device's older end date.
  func sweep() async {
    guard let environment, !isSweeping else { return }
    if let retry = sweepRetryAfter, retry > environment.now() {
      scheduleWake()
      return
    }
    guard entries.values.contains(where: { $0.isExpired(at: environment.now()) }) else {
      scheduleWake()
      return
    }
    isSweeping = true
    let reconciled = await synchronize()
    guard self.environment != nil, !Task.isCancelled else {
      isSweeping = false
      return
    }
    guard reconciled else {
      // Without the stored copy a newer change from another device could be missed, so the
      // unmute waits for the next successful read.
      sweepRetryAfter = environment.now().addingTimeInterval(Self.retryInterval)
      isSweeping = false
      scheduleWake()
      return
    }
    let now = environment.now()
    let due = entries.values.filter { $0.isExpired(at: now) }.sorted { $0.expiresAt < $1.expiresAt }
    var failed = false
    for mute in due {
      guard !Task.isCancelled, self.environment != nil else {
        isSweeping = false
        return
      }
      do {
        let lifted: Bool
        switch mute.kind {
        case .account:
          lifted = try await environment.unmuteAccount(mute.subject)
        case .thread:
          lifted = try await environment.unmuteThread(try ATProtocolURI(uriString: mute.subject))
        }
        if lifted {
          // GraphManager reports the unmute through `muteStateObserver`; forget again in case
          // the unmute went through another path.
          forget(mute.kind, subject: mute.subject)
          logger.info("Lifted a timed \(mute.kind.rawValue, privacy: .public) mute")
        } else {
          failed = true
        }
      } catch is CancellationError {
        isSweeping = false
        return
      } catch {
        failed = true
        logger.error("Couldn't lift a timed mute: \(error.localizedDescription, privacy: .public)")
      }
    }
    sweepRetryAfter = failed ? environment.now().addingTimeInterval(Self.retryInterval) : nil
    isSweeping = false
    scheduleWake()
  }

  /// Arranges a sweep at the next end date. A running sweep reschedules when it finishes.
  private func scheduleWake() {
    guard !isSweeping else { return }
    wakeTask?.cancel()
    wakeTask = nil
    guard let environment, let nextExpiry = entries.values.map(\.expiresAt).min() else { return }
    let now = environment.now()
    var wakeAt = nextExpiry
    if let retry = sweepRetryAfter, retry > wakeAt { wakeAt = retry }
    let delay = max(wakeAt.timeIntervalSince(now), 1)
    wakeTask = environment.startTask { [weak self] in
      do { try await environment.sleep(delay) } catch { return }
      guard !Task.isCancelled else { return }
      await self?.sweep()
    }
  }

  // MARK: Sync

  /// Queues one reconcile with the stored copy after any earlier one finishes.
  private func scheduleSync() {
    guard let environment else { return }
    let previous = syncTask
    syncTask = environment.startTask { [weak self] in
      await previous?.value
      await self?.synchronize()
    }
  }

  /// Reconciles this device's timed mutes with the account's preferences.
  ///
  /// - Returns: Whether this device now matches the stored copy.
  @discardableResult
  func synchronize() async -> Bool {
    guard let environment else { return false }
    let started = environment.now()
    if let retry = syncRetryAfter, retry > started { return false }

    var plan: TimedMuteMergePlan?
    let snapshot = TimedMuteState(entries: entries, pendingRemovals: pendingRemovals)
    do {
      try await environment.exchangeRecords { remote in
        let made = TimedMuteMergePlan.make(local: snapshot, remote: remote, now: started)
        plan = made
        return made.outgoing
      }
    } catch is CancellationError {
      return false
    } catch {
      syncRetryAfter = environment.now().addingTimeInterval(Self.retryInterval)
      logger.error("Couldn't sync timed mutes: \(error.localizedDescription, privacy: .public)")
      let retryEnvironment = environment
      _ = retryEnvironment.startTask { [weak self] in
        do { try await retryEnvironment.sleep(Self.retryInterval) } catch { return }
        guard let self, self.environment != nil else { return }
        self.syncRetryAfter = nil
        self.scheduleSync()
      }
      return false
    }
    guard let plan, self.environment != nil else { return false }
    apply(plan, snapshot: snapshot)
    syncRetryAfter = nil
    lastSuccessfulSync = environment.now()
    return true
  }

  /// Applies a finished reconcile, leaving alone anything changed on this device meanwhile.
  private func apply(_ plan: TimedMuteMergePlan, snapshot: TimedMuteState) {
    for (id, expiresAt) in plan.confirmedEntries {
      guard var entry = entries[id], entry == snapshot.entries[id] else { continue }
      entry.expiresAt = expiresAt
      entry.isSynced = true
      entries[id] = entry
    }
    for id in plan.droppedEntryIDs where entries[id] == snapshot.entries[id] {
      entries.removeValue(forKey: id)
    }
    for (id, removedAt) in plan.settledRemovals where pendingRemovals[id]?.removedAt == removedAt {
      pendingRemovals.removeValue(forKey: id)
    }
    for mute in plan.adoptedEntries where entries[mute.id] == nil && pendingRemovals[mute.id] == nil {
      entries[mute.id] = mute
    }
    persist()
    // Changes made while the write was in flight queued their own sync behind this one.
    Task { @MainActor [weak self] in await self?.sweep() }
  }

  private func persist() {
    store.save(TimedMuteState(entries: entries, pendingRemovals: pendingRemovals))
  }
}

// MARK: - Store

/// The device's copy of one account's timed mutes.
struct TimedMuteStore: @unchecked Sendable {
  let defaults: UserDefaults
  let key: String

  init(accountDID: String, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    key = "blue.catbird.timedMutes.v1.\(accountDID)"
  }

  func load() -> TimedMuteState {
    guard let data = defaults.data(forKey: key),
          let state = try? JSONDecoder().decode(TimedMuteState.self, from: data) else {
      return TimedMuteState()
    }
    return state
  }

  func save(_ state: TimedMuteState) {
    if state.entries.isEmpty && state.pendingRemovals.isEmpty {
      defaults.removeObject(forKey: key)
      return
    }
    guard let data = try? JSONEncoder().encode(state) else { return }
    defaults.set(data, forKey: key)
  }
}
