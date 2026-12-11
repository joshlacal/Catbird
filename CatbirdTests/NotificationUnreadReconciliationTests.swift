import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
@Suite("Notification visible unread reconciliation", .serialized)
struct NotificationUnreadReconciliationTests {
  @Test("hasInAppVisibilityRestriction detects list-disabled and follows-filtered categories only")
  func hasInAppVisibilityRestrictionRules() {
    var preferences = NotificationPreferences()
    #expect(!preferences.hasInAppVisibilityRestriction)

    // Push-only toggles and chat settings do not restrict the in-app notification list.
    preferences.chat = .init(include: "follows", push: false)
    preferences.like = .init(include: "all", list: true, push: false)
    preferences.reply = .init(include: "future-audience", list: true, push: false)
    preferences.verified = .init(list: true, push: false)
    #expect(!preferences.hasInAppVisibilityRestriction)

    let filterableKeyPaths: [WritableKeyPath<NotificationPreferences, AppBskyNotificationDefs.FilterablePreference>] = [
      \.follow, \.like, \.likeViaRepost, \.mention, \.quote, \.reply, \.repost, \.repostViaRepost
    ]
    for keyPath in filterableKeyPaths {
      var listOff = NotificationPreferences()
      listOff[keyPath: keyPath] = .init(include: "all", list: false, push: true)
      #expect(listOff.hasInAppVisibilityRestriction)

      var followsOnly = NotificationPreferences()
      followsOnly[keyPath: keyPath] = .init(include: "follows", list: true, push: true)
      #expect(followsOnly.hasInAppVisibilityRestriction)
    }

    let simpleKeyPaths: [WritableKeyPath<NotificationPreferences, AppBskyNotificationDefs.Preference>] = [
      \.starterpackJoined, \.subscribedPost, \.unverified, \.verified
    ]
    for keyPath in simpleKeyPaths {
      var listOff = NotificationPreferences()
      listOff[keyPath: keyPath] = .init(list: false, push: true)
      #expect(listOff.hasInAppVisibilityRestriction)
    }
  }

  @Test("Default in-app visibility uses the single-request fast path")
  func defaultVisibilityUsesFastPath() async throws {
    let fixture = try await UnreadReconciliationFixture(preferencesA: NotificationPreferences())
    defer { fixture.removeDefaultsSuite() }
    fixture.service.rawUnreadCounts[fixture.didA] = 7

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 7)
    #expect(fixture.service.unreadCountCalls == [fixture.didA])
    #expect(fixture.service.listCalls.isEmpty)
  }

  @Test("Zero raw unread count skips listNotifications even when restrictions are active")
  func zeroRawCountSkipsPagination() async throws {
    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    let fixture = try await UnreadReconciliationFixture(preferencesA: restricted)
    defer { fixture.removeDefaultsSuite() }
    fixture.service.rawUnreadCounts[fixture.didA] = 0

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 0)
    #expect(fixture.service.unreadCountCalls == [fixture.didA])
    #expect(fixture.service.listCalls.isEmpty)
  }

  @Test("Muting likes suppresses phantom unread counts and catch-up eligibility")
  func mutedLikesSuppressUnreadCountAndCatchUp() async throws {
    var mutedLikes = NotificationPreferences()
    mutedLikes.like = .init(include: "all", list: false, push: true)
    let fixture = try await UnreadReconciliationFixture(preferencesA: mutedLikes)
    defer { fixture.removeDefaultsSuite() }

    let likes = try (0..<25).map { index in
      try UnreadReconciliationFixture.makeNotification(reason: "like", token: "like-\(index)", isRead: false)
    }
    fixture.service.rawUnreadCounts[fixture.didA] = likes.count
    fixture.service.pages[fixture.didA] = [
      nil: AppBskyNotificationListNotifications.Output(cursor: nil, notifications: likes)
    ]

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 0)
    #expect(fixture.service.listCalls.count == 1)

    let settings = AskCatbirdSettings.shared
    let eligible = AskCatbirdCatchUpPolicy.isEligible(
      isCopilotAvailable: true,
      settings: settings,
      accountDID: fixture.didA,
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      unreadCount: fixture.manager.unreadCount
    )
    #expect(!eligible)
  }

  @Test("Mixed list-disabled rules count only visible unread notifications and stop at first read item")
  func mixedListRulesStopAtReadNotification() async throws {
    var prefs = NotificationPreferences()
    prefs.like = .init(include: "all", list: false, push: true)
    prefs.repost = .init(include: "all", list: false, push: true)
    prefs.verified = .init(list: false, push: true)
    let fixture = try await UnreadReconciliationFixture(preferencesA: prefs)
    defer { fixture.removeDefaultsSuite() }

    let page1 = AppBskyNotificationListNotifications.Output(
      cursor: "page-2",
      notifications: [
        try UnreadReconciliationFixture.makeNotification(reason: "like", token: "p1-like", isRead: false),
        try UnreadReconciliationFixture.makeNotification(reason: "mention", token: "p1-mention", isRead: false),
        try UnreadReconciliationFixture.makeNotification(reason: "repost", token: "p1-repost", isRead: false),
        try UnreadReconciliationFixture.makeNotification(reason: "quote", token: "p1-quote", isRead: false)
      ]
    )
    let page2 = AppBskyNotificationListNotifications.Output(
      cursor: "page-3",
      notifications: [
        try UnreadReconciliationFixture.makeNotification(reason: "reply", token: "p2-reply", isRead: false),
        try UnreadReconciliationFixture.makeNotification(reason: "verified", token: "p2-verified", isRead: false),
        try UnreadReconciliationFixture.makeNotification(reason: "mention", token: "p2-read", isRead: true)
      ]
    )
    let page3 = AppBskyNotificationListNotifications.Output(
      cursor: nil,
      notifications: [
        try UnreadReconciliationFixture.makeNotification(reason: "mention", token: "p3-should-not-scan", isRead: false)
      ]
    )
    fixture.service.rawUnreadCounts[fixture.didA] = 6
    fixture.service.pages[fixture.didA] = [nil: page1, "page-2": page2, "page-3": page3]

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 3)
    #expect(fixture.service.listCalls.map(\.cursor) == [nil, "page-2"])
  }

  @Test("Follows filtering for replies counts only unread replies from followed authors")
  func followsFilteringCountsOnlyFollowedReplies() async throws {
    var prefs = NotificationPreferences()
    prefs.reply = .init(include: "follows", list: true, push: true)
    let fixture = try await UnreadReconciliationFixture(preferencesA: prefs)
    defer { fixture.removeDefaultsSuite() }

    let followingURI = try ATProtocolURI(uriString: "at://did:plc:viewer/app.bsky.graph.follow/followed")
    let followedByURI = try ATProtocolURI(uriString: "at://did:plc:stranger/app.bsky.graph.follow/viewer")
    let notifications = [
      try UnreadReconciliationFixture.makeNotification(
        reason: "reply", token: "followed", viewer: .init(following: followingURI), isRead: false
      ),
      try UnreadReconciliationFixture.makeNotification(
        reason: "reply", token: "mutual", viewer: .init(following: followingURI, followedBy: followedByURI), isRead: false
      ),
      try UnreadReconciliationFixture.makeNotification(
        reason: "reply", token: "follower-only", viewer: .init(followedBy: followedByURI), isRead: false
      ),
      try UnreadReconciliationFixture.makeNotification(
        reason: "reply", token: "no-viewer", viewer: nil, isRead: false
      ),
      try UnreadReconciliationFixture.makeNotification(
        reason: "reply", token: "followed-read", viewer: .init(following: followingURI), isRead: true
      )
    ]
    fixture.service.rawUnreadCounts[fixture.didA] = 4
    fixture.service.pages[fixture.didA] = [
      nil: AppBskyNotificationListNotifications.Output(cursor: nil, notifications: notifications)
    ]

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 2)
  }

  @Test("Bounded pagination caps listNotifications requests at maxUnreadReconciliationPages")
  func boundedPaginationCapsRequests() async throws {
    var prefs = NotificationPreferences()
    prefs.like = .init(include: "all", list: false, push: true)
    let fixture = try await UnreadReconciliationFixture(preferencesA: prefs)
    defer { fixture.removeDefaultsSuite() }

    let totalPages = NotificationManager.maxUnreadReconciliationPages + 3
    var pages: [String?: AppBskyNotificationListNotifications.Output] = [:]
    for index in 0..<totalPages {
      let key: String? = index == 0 ? nil : "cursor-\(index)"
      let nextCursor: String? = index + 1 < totalPages ? "cursor-\(index + 1)" : nil
      pages[key] = AppBskyNotificationListNotifications.Output(
        cursor: nextCursor,
        notifications: [
          try UnreadReconciliationFixture.makeNotification(reason: "mention", token: "m-\(index)", isRead: false),
          try UnreadReconciliationFixture.makeNotification(reason: "like", token: "l-\(index)", isRead: false)
        ]
      )
    }
    fixture.service.rawUnreadCounts[fixture.didA] = totalPages * 2
    fixture.service.pages[fixture.didA] = pages

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.service.listCalls.count == NotificationManager.maxUnreadReconciliationPages)
    #expect(fixture.manager.unreadCount == NotificationManager.maxUnreadReconciliationPages)
  }

  @Test("Updating preferences and rolling back failed saves re-reconcile unreadCount")
  func preferenceUpdatesAndRollbackReconcileUnreadCount() async throws {
    let fixture = try await UnreadReconciliationFixture(preferencesA: NotificationPreferences())
    defer { fixture.removeDefaultsSuite() }

    let notifications = [
      try UnreadReconciliationFixture.makeNotification(reason: "like", token: "like-1", isRead: false),
      try UnreadReconciliationFixture.makeNotification(reason: "like", token: "like-2", isRead: false),
      try UnreadReconciliationFixture.makeNotification(reason: "reply", token: "reply-1", isRead: false)
    ]
    fixture.service.rawUnreadCounts[fixture.didA] = 3
    fixture.service.pages[fixture.didA] = [
      nil: AppBskyNotificationListNotifications.Output(cursor: nil, notifications: notifications)
    ]

    let publishedCounts = PublishedCountBox()
    let observer = NotificationCenter.default.addObserver(
      forName: NSNotification.Name("UnreadNotificationCountChanged"),
      object: nil,
      queue: .main
    ) { note in
      if let count = note.userInfo?["count"] as? Int {
        publishedCounts.append(count)
      }
    }
    defer { NotificationCenter.default.removeObserver(observer) }

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 3)

    // Muting likes triggers re-reconciliation via applyNotificationPreferencesSnapshot.
    try await fixture.manager.updatePreferences(
      { $0.like = .init(include: "all", list: false, push: true) },
      expectedAccountDID: fixture.didA
    )
    try await fixture.waitUntil { fixture.manager.unreadCount == 1 }
    #expect(fixture.manager.unreadCount == 1)
    #expect(publishedCounts.last == 1)

    // A failed save rolls back preferences and re-reconciles against the prior confirmed snapshot.
    fixture.service.failingSaveAccounts.insert(fixture.didA)
    let unreadCallsBeforeRollback = fixture.service.unreadCountCalls.count
    do {
      try await fixture.manager.updatePreferences(
        { $0.reply = .init(include: "all", list: false, push: true) },
        expectedAccountDID: fixture.didA
      )
      Issue.record("Expected save failure to trigger rollback")
    } catch {
      #expect(error as? UnreadReconciliationError == .saveFailed)
    }
    try await fixture.waitUntil { fixture.service.unreadCountCalls.count > unreadCallsBeforeRollback }
    #expect(fixture.manager.preferences.reply.list)
    #expect(fixture.manager.unreadCount == 1)
  }

  @Test("Account-switch suspension cancels in-flight unread reconciliation without committing stale counts")
  func accountSwitchCancelsInFlightReconciliation() async throws {
    var prefs = NotificationPreferences()
    prefs.like = .init(include: "all", list: false, push: true)
    let fixture = try await UnreadReconciliationFixture(preferencesA: prefs)
    defer { fixture.removeDefaultsSuite() }

    let heldPage = UnreadSuspendedResponse<AppBskyNotificationListNotifications.Output>()
    fixture.service.rawUnreadCounts[fixture.didA] = 4
    fixture.service.heldList = (fixture.didA, heldPage)

    await fixture.manager.updateClient(fixture.clientA)
    let checkTask = Task { @MainActor in
      await fixture.manager.checkUnreadNotifications()
    }
    defer {
      checkTask.cancel()
      heldPage.resolve(.failure(CancellationError()))
    }

    try await heldPage.waitUntilSuspended()

    // Begin account switch while reconciliation is suspended on listNotifications.
    let suspendTask = Task { @MainActor in
      await fixture.manager.suspendForAccountSwitch()
    }
    // Let suspendForAccountSwitch() suspend the polling barrier and bump clientGeneration
    // before resolving the in-flight listNotifications response.
    for _ in 0..<5 {
      await Task.yield()
    }

    let staleOutput = AppBskyNotificationListNotifications.Output(
      cursor: nil,
      notifications: [
        try UnreadReconciliationFixture.makeNotification(reason: "mention", token: "stale-mention", isRead: false)
      ]
    )
    heldPage.resolve(.success(staleOutput))

    await checkTask.value
    await suspendTask.value

    #expect(fixture.manager.unreadCount == 0)
  }
}

@MainActor
private final class UnreadReconciliationFixture {
  let didA = "did:plc:unread-reconcile-a"
  let suiteName: String
  let defaults: UserDefaults
  let service: UnreadReconciliationFakeService
  let account: UnreadFixtureAccount
  let clientA: ATProtoClient
  let manager: NotificationManager

  init(preferencesA: NotificationPreferences) async throws {
    let suiteName = "NotificationUnreadReconciliationTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let service = UnreadReconciliationFakeService()
    let account = UnreadFixtureAccount(did: didA)
    let localURL = try #require(URL(string: "http://127.0.0.1:1"))
    let clientA = await ATProtoClient(baseURL: localURL)

    service.accountDIDs[ObjectIdentifier(clientA)] = didA
    service.snapshots[didA] = preferencesA
    defaults.set(false, forKey: "masterPushNotificationsEnabled_\(didA)")

    self.suiteName = suiteName
    self.defaults = defaults
    self.service = service
    self.account = account
    self.clientA = clientA
    self.manager = NotificationManager(
      notificationServiceDIDString: "did:web:notification-unread-reconcile.invalid",
      notificationDefaults: defaults,
      preferencesService: service.operations,
      accountDIDProvider: { account.did },
      seedsDebugWidgetData: false
    )
  }

  func removeDefaultsSuite() {
    defaults.removePersistentDomain(forName: suiteName)
  }

  func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1_000 {
      if condition() { return }
      await Task.yield()
    }
    throw UnreadReconciliationError.timedOut
  }

  static func makeNotification(
    reason: String,
    token: String,
    viewer: AppBskyActorDefs.ViewerState? = nil,
    timestamp: TimeInterval = 1_000,
    isRead: Bool
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let author = AppBskyActorDefs.ProfileView(
      did: try DID(didString: "did:plc:author1"),
      handle: try Handle(handleString: "author1.bsky.social"),
      displayName: "Test Author",
      viewer: viewer
    )
    return AppBskyNotificationListNotifications.Notification(
      uri: try ATProtocolURI(uriString: "at://did:plc:author1/app.bsky.feed.post/\(token)"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      reason: reason,
      reasonSubject: nil,
      record: .data(.object([:])),
      isRead: isRead,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: timestamp))
    )
  }
}

private final class UnreadFixtureAccount {
  var did: String
  init(did: String) { self.did = did }
}

@MainActor
private final class UnreadReconciliationFakeService {
  struct ListCall: Equatable {
    let accountDID: String
    let limit: Int
    let cursor: String?
  }

  var accountDIDs: [ObjectIdentifier: String] = [:]
  var snapshots: [String: NotificationPreferences] = [:]
  var rawUnreadCounts: [String: Int] = [:]
  var pages: [String: [String?: AppBskyNotificationListNotifications.Output]] = [:]
  var failingSaveAccounts: Set<String> = []
  var unreadCountCalls: [String] = []
  var listCalls: [ListCall] = []
  var heldList: (String, UnreadSuspendedResponse<AppBskyNotificationListNotifications.Output>)?

  var operations: NotificationPreferencesService {
    NotificationPreferencesService(
      authenticatedDID: { [self] client in try self.accountDID(for: client) },
      fetch: { [self] client in
        let did = try self.accountDID(for: client)
        guard let snapshot = self.snapshots[did] else { throw UnreadReconciliationError.unknownAccount }
        return snapshot.toServerPreferences()
      },
      save: { [self] client, input in
        let did = try self.accountDID(for: client)
        if self.failingSaveAccounts.contains(did) { throw UnreadReconciliationError.saveFailed }
        guard var snapshot = self.snapshots[did] else { throw UnreadReconciliationError.unknownAccount }
        if let value = input.chat { snapshot.chat = value }
        if let value = input.follow { snapshot.follow = value }
        if let value = input.like { snapshot.like = value }
        if let value = input.likeViaRepost { snapshot.likeViaRepost = value }
        if let value = input.mention { snapshot.mention = value }
        if let value = input.quote { snapshot.quote = value }
        if let value = input.reply { snapshot.reply = value }
        if let value = input.repost { snapshot.repost = value }
        if let value = input.repostViaRepost { snapshot.repostViaRepost = value }
        if let value = input.starterpackJoined { snapshot.starterpackJoined = value }
        if let value = input.subscribedPost { snapshot.subscribedPost = value }
        if let value = input.unverified { snapshot.unverified = value }
        if let value = input.verified { snapshot.verified = value }
        self.snapshots[did] = snapshot
        return snapshot.toServerPreferences()
      },
      unreadCount: { [self] client in
        let did = try self.accountDID(for: client)
        self.unreadCountCalls.append(did)
        return self.rawUnreadCounts[did] ?? 0
      },
      listNotifications: { [self] client, limit, cursor in
        let did = try self.accountDID(for: client)
        self.listCalls.append(ListCall(accountDID: did, limit: limit, cursor: cursor))
        if let (heldDID, response) = self.heldList, heldDID == did {
          self.heldList = nil
          return try await response.suspend()
        }
        return self.pages[did]?[cursor] ?? AppBskyNotificationListNotifications.Output(cursor: nil, notifications: [])
      }
    )
  }

  private func accountDID(for client: ATProtoClient) throws -> String {
    guard let did = accountDIDs[ObjectIdentifier(client)] else {
      throw UnreadReconciliationError.unknownAccount
    }
    return did
  }
}

@MainActor
private final class UnreadSuspendedResponse<Value: Sendable> {
  private var continuation: CheckedContinuation<Value, any Error>?
  private var resolution: Result<Value, any Error>?
  private(set) var isSuspended = false

  func suspend() async throws -> Value {
    if let resolution { return try resolution.get() }
    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
      self.isSuspended = true
    }
  }

  func waitUntilSuspended() async throws {
    for _ in 0..<1_000 {
      if isSuspended { return }
      await Task.yield()
    }
    throw UnreadReconciliationError.timedOut
  }

  func resolve(_ result: Result<Value, any Error>) {
    guard resolution == nil else { return }
    resolution = result
    continuation?.resume(with: result)
    continuation = nil
  }
}

private final class PublishedCountBox: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [Int] = []

  func append(_ count: Int) {
    lock.lock()
    counts.append(count)
    lock.unlock()
  }

  var last: Int? {
    lock.lock()
    defer { lock.unlock() }
    return counts.last
  }
}

private enum UnreadReconciliationError: Error, Equatable {
  case unknownAccount
  case saveFailed
  case timedOut
}
