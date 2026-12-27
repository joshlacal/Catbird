import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import Synchronization

/// Who a story can be offered to: the server's member list and newest key
/// version, both unverified.
struct CircleStoryAudience: Sendable, Equatable {
  let memberDIDs: [String]
  let highestKeyVersion: UInt64
}

/// The account's encryption, once its MLS client is up.
struct CircleStoryContext: Sendable {
  let crypto: any CircleStoryCrypto
  let audience: @Sendable (CircleSummary) async throws -> CircleStoryAudience
}

/// What the screens show, as of the last refresh.
struct CircleStorySnapshot: Sendable {
  var isSupported = false
  var stories: [CircleStory] = []
  var seen: Set<String> = []
}

/// Stories of one account. Pictures, keys and halves are held only while a
/// caller holds them; this actor keeps none.
///
/// The client is shared between accounts, so every operation remembers the
/// account generation it started in and stops once that has passed.
actor CircleStoryService {
  struct Dependencies: Sendable {
    var transport: any CircleTransport
    var context: @Sendable () async -> CircleStoryContext?
    var capability: @Sendable () async throws -> CircleCapability
    /// The age check; throws when this account may not post.
    var authorizePosting: @Sendable () async throws -> Void
    var clock = CircleStoryClock()
    var newRecordKey: @Sendable () async -> String = { await TIDGenerator.shared.nextTID().description }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var endedRecordCleanupCooldown: TimeInterval = 300
    /// Synchronous mode for tests that assert housekeeping finished during `refresh()`.
    var awaitHousekeeping = false
  }

  private final class Generation: Sendable {
    private let value = Mutex<UInt64>(0)
    var current: UInt64 { value.withLock { $0 } }
    func advance() { value.withLock { $0 &+= 1 } }
  }

  static let logger = Logger(subsystem: "blue.catbird", category: "CircleStories")
  private static let maxPages = 10
  /// Close together while the service usually learns of a new record, then past
  /// its four-minute sweep for records it was not told of.
  private static let listingDelays: [Duration] = [2, 4, 4, 4, 4, 8, 16, 32, 64, 128].map { .seconds($0) }

  nonisolated let accountDID: String
  nonisolated let dependencies: Dependencies
  nonisolated let store: CircleStoryLocalStore
  private nonisolated let generation = Generation()
  private nonisolated let notifications: NotificationCenter
  private nonisolated(unsafe) var observer: (any NSObjectProtocol)?

  private var stories: [CircleStory] = []
  private var isSupported = false
  private var cacheGeneration: UInt64 = 0
  /// Each with the number of listings started when it was dropped: only a
  /// later one can bring it back.
  private var deletedSpaces: [String: UInt64] = [:]
  /// Kept out of listings that were answered before the delete.
  private var deletedStories: Set<String> = []
  private var listingsStarted: UInt64 = 0
  private var listingsApplied: UInt64 = 0
  /// Stories being posted or changed right now, which pending work leaves alone.
  var busy: Set<String> = []
  var retryTask: Task<Void, Never>?
  /// The pass now running over each unfinished story.
  var passes: [String: Task<Void, Never>] = [:]
  private var housekeepingTask: Task<Void, Never>?
  private var housekeepingToken: UInt64?
  private var housekeepingNeedsPendingPass = false
  var endedCleanupTask: (generation: UInt64, task: Task<Void, Never>)?
  var lastEndedCleanup: (generation: UInt64, date: Date)?

  init(
    accountDID: String, dependencies: Dependencies, store: CircleStoryLocalStore? = nil,
    notifications: NotificationCenter = .default
  ) {
    self.accountDID = accountDID
    self.dependencies = dependencies
    self.store = store ?? CircleStoryLocalStore(accountDID: accountDID)
    self.notifications = notifications
    let generation = self.generation
    observer = notifications.addObserver(forName: .circleAccountInvalidated, object: nil, queue: nil) { note in
      let departing = note.userInfo?["accountDID"] as? String ?? note.userInfo?["did"] as? String
      if departing == nil || departing == accountDID { generation.advance() }
    }
  }

  deinit {
    if let observer { notifications.removeObserver(observer) }
  }

  /// Stops whatever is in flight and empties the cache.
  nonisolated func invalidate() { generation.advance() }

  nonisolated var currentGeneration: UInt64 { generation.current }

  /// Throws once the account has been switched away from since `token`.
  nonisolated func check(_ token: UInt64) throws {
    try Task.checkCancellation()
    guard generation.current == token else { throw CancellationError() }
  }

  nonisolated func serverNow() -> Date? { dependencies.clock.now() }

  func postChange() {
    notifications.post(name: .circleStoriesChanged, object: nil, userInfo: ["accountDID": accountDID])
  }

  // MARK: - Listing

  func snapshot() -> CircleStorySnapshot {
    guard cacheGeneration == generation.current else { return CircleStorySnapshot() }
    let now = serverNow()
    let hidden = Set(store.pending.filter { $0.step == .delete }.map(\.story))
    let running = stories.filter { story in
      !hidden.contains(story.id) && !deletedStories.contains(story.id)
        && deletedSpaces[story.circle.uri.uriString()] == nil
        && now.map { story.endsAt > $0 } == true
    }
    return CircleStorySnapshot(isSupported: isSupported, stories: running, seen: Set(store.seen.keys))
  }

  /// Every running story, then the owner's housekeeping: unfinished changes
  /// and records of stories that have ended.
  @discardableResult
  func refresh(housekeeping: Bool = true) async throws -> CircleStorySnapshot {
    let token = generation.current
    listingsStarted += 1
    let listing = listingsStarted
    let capability = try await dependencies.capability()
    try check(token)
    guard capability.isCompatible, capability.supportsStories else {
      guard listing > listingsApplied else { return snapshot() }
      listingsApplied = listing
      cacheGeneration = token
      stories = []
      isSupported = false
      postChange()
      return snapshot()
    }
    var listed: [CircleStory] = []
    var cursor: String?
    for _ in 0..<Self.maxPages {
      let page = try await dependencies.transport.listStories(space: nil, cursor: cursor)
      try check(token)
      dependencies.clock.sync(serverTime: page.serverTime)
      listed.append(contentsOf: page.stories)
      cursor = page.cursor
      if cursor?.isEmpty ?? true { break }
    }
    // A newer refresh has already answered.
    guard listing > listingsApplied else { return snapshot() }
    listingsApplied = listing
    cacheGeneration = token
    stories = listed
    for space in Set(listed.map { $0.circle.uri.uriString() }) {
      if let droppedAt = deletedSpaces[space], listing > droppedAt { deletedSpaces[space] = nil }
    }
    isSupported = true
    if let now = serverNow() { store.prune(now: now) }
    postChange()
    guard housekeeping else { return snapshot() }
    if dependencies.awaitHousekeeping {
      await runHousekeeping(token: token)
      try check(token)
      return snapshot()
    }
    let current = snapshot()
    scheduleHousekeeping(token: token)
    return current
  }

  // periphery:ignore - exercised by CircleStoryHousekeepingTests to run housekeeping directly.
  /// Runs pending retries and ended-record cleanup for the current account generation.
  func runHousekeeping() async {
    await runHousekeeping(token: currentGeneration)
  }

  func runHousekeeping(token: UInt64) async {
    guard currentGeneration == token else { return }
    await finishPending(token: token)
    guard currentGeneration == token else { return }
    await deleteEndedRecords(token: token)
  }

  // periphery:ignore - exercised by CircleStoryHousekeepingTests to await background housekeeping.
  /// Waits for any background housekeeping scheduled by `refresh()`.
  func waitForHousekeeping() async {
    if let task = housekeepingTask {
      await task.value
    }
    if let ended = endedCleanupTask?.task {
      await ended.value
    }
  }

  private func scheduleHousekeeping(token: UInt64) {
    guard currentGeneration == token else { return }
    if let running = housekeepingTask {
      if housekeepingToken == token {
        if !store.pending.isEmpty { housekeepingNeedsPendingPass = true }
        return
      }
      running.cancel()
    }
    housekeepingToken = token
    housekeepingNeedsPendingPass = false
    housekeepingTask = Task(priority: .utility) { [weak self] in
      guard let self else { return }
      await self.performScheduledHousekeeping(token: token)
    }
  }

  private func performScheduledHousekeeping(token: UInt64) async {
    defer {
      if housekeepingToken == token {
        housekeepingTask = nil
        housekeepingToken = nil
        housekeepingNeedsPendingPass = false
      }
    }
    await runHousekeeping(token: token)
    while housekeepingToken == token, housekeepingNeedsPendingPass, currentGeneration == token {
      housekeepingNeedsPendingPass = false
      await finishPending(token: token)
    }
  }

  /// The service learns of a new record a little after it was written. Lists
  /// again until the story is there, so that it appears without a refresh.
  /// `token` is the account generation the story was posted in.
  func lookFor(_ story: ATProtocolURI, since token: UInt64) async {
    let id = story.uriString()
    for delay in Self.listingDelays {
      if deletedStories.contains(id) || stories.contains(where: { $0.id == id }) { return }
      guard currentGeneration == token else { return }
      do { try await dependencies.sleep(delay) } catch { return }
      guard currentGeneration == token else { return }
      if let listed = try? await refresh(housekeeping: false), !listed.isSupported { return }
    }
  }

  /// The Circle was deleted, or this account lost access to it.
  func drop(space: SpaceRef) {
    deletedSpaces[space.uriString()] = listingsStarted
    postChange()
  }

  func markSeen(_ story: CircleStory) {
    store.markSeen(story.id, endsAt: story.endsAt)
    postChange()
  }

  /// Takes a Circle's stories out of the cache.
  func forget(space: SpaceRef) {
    stories.removeAll { $0.circle.uri == space }
    postChange()
  }

  /// Takes a deleted story out of the cache.
  func forget(story id: String) {
    deletedStories.insert(id)
    stories.removeAll { $0.id == id }
    postChange()
  }
}
