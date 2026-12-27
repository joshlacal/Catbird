import CatbirdShared
import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
@Suite("Notification visible unread reconciliation", .serialized)
struct NotificationUnreadReconciliationTests {
  @Test("hasInAppVisibilityRestrictions reflects only in-app list and follows rules")
  func visibilityRestrictionHelper() {
    var defaults = NotificationPreferences()
    #expect(!defaults.hasInAppVisibilityRestrictions)

    // Push-only and chat-only changes do not restrict the in-app notification list.
    defaults.chat = .init(include: "accepted", push: false)
    defaults.like = .init(include: "all", list: true, push: false)
    defaults.verified = .init(list: true, push: false)
    #expect(!defaults.hasInAppVisibilityRestrictions)

    // Unknown audience values fall back to "all" in NotificationListVisibilityPolicy.
    defaults.reply = .init(include: "future-audience", list: true, push: true)
    #expect(!defaults.hasInAppVisibilityRestrictions)

    let filterableKeyPaths: [WritableKeyPath<NotificationPreferences, AppBskyNotificationDefs.FilterablePreference>] = [
      \.follow, \.like, \.likeViaRepost, \.mention, \.quote, \.reply, \.repost, \.repostViaRepost
    ]
    for keyPath in filterableKeyPaths {
      var listHidden = NotificationPreferences()
      listHidden[keyPath: keyPath] = .init(include: "all", list: false, push: true)
      #expect(listHidden.hasInAppVisibilityRestrictions)

      var followsOnly = NotificationPreferences()
      followsOnly[keyPath: keyPath] = .init(include: "follows", list: true, push: true)
      #expect(followsOnly.hasInAppVisibilityRestrictions)
    }

    let simpleKeyPaths: [WritableKeyPath<NotificationPreferences, AppBskyNotificationDefs.Preference>] = [
      \.starterpackJoined, \.subscribedPost, \.unverified, \.verified
    ]
    for keyPath in simpleKeyPaths {
      var listHidden = NotificationPreferences()
      listHidden[keyPath: keyPath] = .init(list: false, push: true)
      #expect(listHidden.hasInAppVisibilityRestrictions)
    }
  }

  @Test("Default in-app visibility settings reconcile positive raw unread counts via listNotifications")
  func defaultPreferencesReconcileUnreadList() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    fixture.service.snapshots[fixture.didA] = NotificationPreferences()
    fixture.service.rawUnreadCounts[fixture.didA] = 7
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(reason: "like", token: "l1", isRead: false),
          try fixture.makeNotification(reason: "reply", token: "r1", isRead: false),
          try fixture.makeNotification(reason: "quote", token: "q1", isRead: true)
        ])
    ]
    await fixture.manager.updateClient(fixture.clientA)

    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 2)
    #expect(fixture.service.unreadRequests == [fixture.didA])
    #expect(fixture.service.listRequests.count == 1)
  }

  @Test("Zero raw unread count skips listNotifications even when restrictions are active")
  func zeroRawUnreadCountSkipsListNotifications() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.rawUnreadCounts[fixture.didA] = 0
    await fixture.manager.updateClient(fixture.clientA)

    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 0)
    #expect(fixture.service.unreadRequests == [fixture.didA])
    #expect(fixture.service.listRequests.isEmpty)
  }

  @Test("Muted likes with only unread likes reconcile to zero and are ineligible for catch-up")
  func mutedLikesReconcileToZero() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.rawUnreadCounts[fixture.didA] = 3
    fixture.service.pages[fixture.didA] = [
      nil: .init(cursor: nil, notifications: [
        try fixture.makeNotification(reason: "like", token: "like-1", isRead: false),
        try fixture.makeNotification(reason: "like", token: "like-2", isRead: false),
        try fixture.makeNotification(reason: "like", token: "like-3", isRead: false)
      ])
    ]
    await fixture.manager.updateClient(fixture.clientA)

    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 0)
    #expect(fixture.service.listRequests.count == 1)
    #expect(!AskCatbirdCatchUpPolicy.isEligible(
      isCopilotAvailable: true,
      accountDID: fixture.didA,
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      unreadCount: fixture.manager.unreadCount
    ))
  }

  @Test("Mixed list:false rules count only visible unread items and ignore read items")
  func mixedListFalseRulesCountOnlyVisibleUnread() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    restricted.repost = .init(include: "all", list: false, push: true)
    restricted.verified = .init(list: false, push: true)
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.rawUnreadCounts[fixture.didA] = 6
    fixture.service.pages[fixture.didA] = [
      nil: .init(cursor: "page-2", notifications: [
        try fixture.makeNotification(reason: "like", token: "l1", isRead: false),
        try fixture.makeNotification(reason: "reply", token: "r1", isRead: false),
        try fixture.makeNotification(reason: "repost", token: "rp1", isRead: false),
        try fixture.makeNotification(reason: "mention", token: "m1", isRead: false),
        try fixture.makeNotification(reason: "verified", token: "v1", isRead: false),
        try fixture.makeNotification(reason: "quote", token: "q1", isRead: true)
      ]),
      "page-2": .init(cursor: nil, notifications: [
        try fixture.makeNotification(reason: "mention", token: "m2", isRead: false)
      ])
    ]
    await fixture.manager.updateClient(fixture.clientA)

    await fixture.manager.checkUnreadNotifications()

    // Only unread reply + mention on page 1 pass; pagination stops on the read quote.
    #expect(fixture.manager.unreadCount == 2)
    #expect(fixture.service.listRequests.map(\.cursor) == [nil])
  }

  @Test("Follows-only reply filtering counts only unread replies from followed authors")
  func followsAuthorFilteringCountsOnlyFollowedAuthors() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var restricted = NotificationPreferences()
    restricted.reply = .init(include: "follows", list: true, push: true)
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.rawUnreadCounts[fixture.didA] = 4

    let following = try ATProtocolURI(uriString: "at://\(fixture.didA)/app.bsky.graph.follow/author1")
    let followedBy = try ATProtocolURI(uriString: "at://did:plc:author2/app.bsky.graph.follow/viewer")
    fixture.service.pages[fixture.didA] = [
      nil: .init(cursor: nil, notifications: [
        try fixture.makeNotification(reason: "reply", token: "followed", viewer: .init(following: following), isRead: false),
        try fixture.makeNotification(reason: "reply", token: "followed-by-only", viewer: .init(followedBy: followedBy), isRead: false),
        try fixture.makeNotification(reason: "reply", token: "stranger", viewer: nil, isRead: false),
        try fixture.makeNotification(reason: "reply", token: "followed-read", viewer: .init(following: following), isRead: true),
        try fixture.makeNotification(reason: "mention", token: "stranger-mention", viewer: nil, isRead: false)
      ])
    ]
    await fixture.manager.updateClient(fixture.clientA)

    await fixture.manager.checkUnreadNotifications()

    // 1 unread reply from a followed author + 1 unread mention (which remains "all").
    #expect(fixture.manager.unreadCount == 2)
  }

}

extension NotificationUnreadReconciliationTests {
  @Test("Unread badges exclude only matching bots and active spam, including after changes")
  func accountFiltersReconcileBadges() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    // Opt out of the default moderation spam shield so this test isolates NotificationPreferences toggles.
    fixture.policy = AutomatedFunnelTestFixtures.policy(
      viewerDID: fixture.didA,
      labelPrefs: [
        ContentLabelPreference(
          labelerDid: nil,
          label: AutomatedFunnelLabelPolicy.labelValue,
          visibility: "ignore"
        )
      ]
    )
    let actor = "did:plc:author1"
    let bot = try AutomatedFunnelTestFixtures.label(val: "bot", uri: actor, src: actor)
    let spam = try AutomatedFunnelTestFixtures.label(uri: actor)
    let follows = try ATProtocolURI(uriString: "at://\(fixture.didA)/app.bsky.graph.follow/author1")
    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .notFollowing
    fixture.service.snapshots[fixture.didA] = preferences
    fixture.service.rawUnreadCounts[fixture.didA] = 4
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(reason: "reply", token: "bot", labels: [bot], isRead: false),
          try fixture.makeNotification(
            reason: "reply", token: "friend", viewer: .init(following: follows), labels: [bot], isRead: false),
          try fixture.makeNotification(reason: "mention", token: "spam", labels: [spam], isRead: false),
          try fixture.makeNotification(reason: "like", token: "human", isRead: false)
        ])
    ]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 3)
    preferences.filterSuspectedSpam = true
    try await fixture.manager.updatePreferences(preferences, expectedAccountDID: fixture.didA)
    try await fixture.waitUntil { fixture.manager.unreadCount == 2 }
    preferences.filterAutomatedAccounts = .all
    try await fixture.manager.updatePreferences(preferences, expectedAccountDID: fixture.didA)
    try await fixture.waitUntil { fixture.manager.unreadCount == 1 }
    try await fixture.manager.updatePreferences(NotificationPreferences(), expectedAccountDID: fixture.didA)
    try await fixture.waitUntil { fixture.manager.unreadCount == 4 }
  }

  @Test("Pagination stops at NotificationManager.unreadReconciliationPageLimit for high-volume unread feeds")
  func boundedPaginationStopsAtPageLimit() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.rawUnreadCounts[fixture.didA] = 20

    let totalPages = NotificationManager.unreadReconciliationPageLimit + 3
    var pages: [String?: AppBskyNotificationListNotifications.Output] = [:]
    for pageIndex in 0..<totalPages {
      let currentCursor: String? = pageIndex == 0 ? nil : "cursor-\(pageIndex)"
      let nextCursor = "cursor-\(pageIndex + 1)"
      pages[currentCursor] = .init(cursor: nextCursor, notifications: [
        try fixture.makeNotification(reason: "like", token: "like-\(pageIndex)", isRead: false),
        try fixture.makeNotification(reason: "reply", token: "reply-\(pageIndex)", isRead: false)
      ])
    }
    fixture.service.pages[fixture.didA] = pages
    await fixture.manager.updateClient(fixture.clientA)

    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.service.listRequests.count == NotificationManager.unreadReconciliationPageLimit)
    #expect(fixture.manager.unreadCount == NotificationManager.unreadReconciliationPageLimit)
  }

  @Test("Updating preferences and rolling back a failed save re-reconciles unreadCount")
  func preferenceUpdatesAndRollbacksReconcileUnreadCount() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    fixture.service.snapshots[fixture.didA] = NotificationPreferences()
    fixture.service.rawUnreadCounts[fixture.didA] = 3
    fixture.service.pages[fixture.didA] = [
      nil: .init(cursor: nil, notifications: [
        try fixture.makeNotification(reason: "like", token: "l1", isRead: false),
        try fixture.makeNotification(reason: "like", token: "l2", isRead: false),
        try fixture.makeNotification(reason: "reply", token: "r1", isRead: false)
      ])
    ]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 3)

    // Muting likes triggers re-reconciliation and lowers unreadCount to 1.
    try await fixture.manager.updatePreferences(
      { $0.like = .init(include: "all", list: false, push: true) },
      expectedAccountDID: fixture.didA
    )
    try await fixture.waitUntil { fixture.manager.unreadCount == 1 }
    #expect(fixture.manager.unreadCount == 1)

    // A failed save that attempts to mute replies rolls back and keeps unreadCount at 1.
    fixture.service.failingSaveAccounts.insert(fixture.didA)
    let unreadRequestsBeforeRollback = fixture.service.unreadRequests.count
    do {
      try await fixture.manager.updatePreferences(
        { $0.reply = .init(include: "all", list: false, push: true) },
        expectedAccountDID: fixture.didA
      )
      Issue.record("Expected fixture save failure")
    } catch {
      #expect(error as? UnreadReconciliationError == .save)
    }
    try await fixture.waitUntil { fixture.service.unreadRequests.count > unreadRequestsBeforeRollback }
    #expect(fixture.manager.preferences.reply.list)
    #expect(fixture.manager.unreadCount == 1)
  }

  @Test("Marking notifications as seen discards a pending unread page but accepts a fresh poll")
  func markSeenDiscardsStaleReconciliation() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    await fixture.manager.updateClient(fixture.clientA)
    fixture.manager.unreadCount = 1
    fixture.service.rawUnreadCounts[fixture.didA] = 1
    let heldPage = UnreadSuspendedResponse<AppBskyNotificationListNotifications.Output>()
    fixture.service.heldList = (fixture.didA, heldPage)
    let staleCheck = Task { @MainActor in
      await fixture.manager.checkUnreadNotifications()
    }
    defer {
      staleCheck.cancel()
      heldPage.resolve(.failure(CancellationError()))
    }
    try await heldPage.waitUntilSuspended()

    fixture.manager.updateUnreadCountAfterSeen()
    try await fixture.waitUntil { fixture.manager.isUnreadCountResetByMarkSeen }
    #expect(fixture.manager.unreadCount == 0)

    let stale = try fixture.makeNotification(reason: "reply", token: "before-seen", isRead: false)
    heldPage.resolve(.success(.init(cursor: nil, notifications: [stale])))
    await staleCheck.value
    #expect(fixture.manager.unreadCount == 0)
    #expect(fixture.manager.isUnreadCountResetByMarkSeen)
    #expect(fixture.service.spamLabelRequests.isEmpty)

    let fresh = try fixture.makeNotification(reason: "reply", token: "after-seen", isRead: false)
    fixture.service.pages[fixture.didA] = [nil: .init(cursor: nil, notifications: [fresh])]
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 1)
    #expect(!fixture.manager.isUnreadCountResetByMarkSeen)
  }

  @Test("Account switch during in-flight listNotifications cancels and discards stale reconciled count")
  func accountSwitchCancelsStaleReconciliation() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.snapshots[fixture.didB] = NotificationPreferences()
    fixture.service.rawUnreadCounts[fixture.didA] = 4
    fixture.service.rawUnreadCounts[fixture.didB] = 0
    await fixture.manager.updateClient(fixture.clientA)

    let heldPage = UnreadSuspendedResponse<AppBskyNotificationListNotifications.Output>()
    fixture.service.heldList = (fixture.didA, heldPage)

    let staleCheck = Task { @MainActor in
      await fixture.manager.checkUnreadNotifications()
    }
    defer {
      staleCheck.cancel()
      heldPage.resolve(.failure(CancellationError()))
    }
    try await heldPage.waitUntilSuspended()

    // Switch accounts while account A's listNotifications call is in flight.
    fixture.account.did = fixture.didB
    await fixture.manager.updateClient(fixture.clientB)

    // Resolve account A's stale page with visible unread replies.
    heldPage.resolve(.success(.init(cursor: nil, notifications: [
      try fixture.makeNotification(reason: "reply", token: "stale-r1", isRead: false),
      try fixture.makeNotification(reason: "reply", token: "stale-r2", isRead: false)
    ])))
    await staleCheck.value

    #expect(fixture.manager.unreadCount == 0)
  }

  @Test("Default preferences reconcile spam-labeled unread items to zero and count only visible non-spam items")
  func spamLabeledUnreadItemsReconcileUnderDefaultPreferences() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    fixture.service.snapshots[fixture.didA] = NotificationPreferences()

    let followBot = "did:plc:followspam1"
    let promoBot = "did:plc:promospam1"
    let funnelBot = "did:plc:solicitation1"
    let followSpam = try AutomatedFunnelTestFixtures.label(val: "follow-spam", uri: followBot)
    let promoSpam = try AutomatedFunnelTestFixtures.label(val: "mention-spam", uri: promoBot)
    let solicitation = try AutomatedFunnelTestFixtures.label(val: "solicitation-funnel", uri: funnelBot)

    fixture.service.rawUnreadCounts[fixture.didA] = 3
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(
            reason: "follow", token: "fs1", isRead: false,
            options: .init(authorDID: followBot, labels: [followSpam])),
          try fixture.makeNotification(
            reason: "mention", token: "ps1", isRead: false,
            options: .init(authorDID: promoBot, labels: [promoSpam])),
          try fixture.makeNotification(
            reason: "reply", token: "sf1", isRead: false,
            options: .init(authorDID: funnelBot, labels: [solicitation]))
        ])
    ]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 0)
    #expect(
      !AskCatbirdCatchUpPolicy.isEligible(
        isCopilotAvailable: true, accountDID: fixture.didA,
        isAccountSwitchSuspended: false, allowsGeneralContent: true,
        unreadCount: fixture.manager.unreadCount
      ))
  }

  @Test("Mixed spam and normal unread items count only the visible notifications")
  func mixedSpamAndVisibleUnread() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    let followBot = "did:plc:followspam1"
    let promoBot = "did:plc:promospam1"
    let followSpam = try AutomatedFunnelTestFixtures.label(val: "follow-spam", uri: followBot)
    let promoSpam = try AutomatedFunnelTestFixtures.label(val: "mention-spam", uri: promoBot)
    await fixture.manager.updateClient(fixture.clientA)
    fixture.service.rawUnreadCounts[fixture.didA] = 4
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(
            reason: "mention", token: "ps2", isRead: false,
            options: .init(authorDID: promoBot, labels: [promoSpam])),
          try fixture.makeNotification(reason: "reply", token: "human-r1", isRead: false),
          try fixture.makeNotification(
            reason: "follow", token: "fs2", isRead: false,
            options: .init(authorDID: followBot, labels: [followSpam])),
          try fixture.makeNotification(reason: "like", token: "human-l1", isRead: false)
        ])
    ]
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 2)
  }

  @Test("Default preferences exclude V1 self-URI and V2 own-repo cold-mention structural reply cloaks")
  func structuralReplyCloaksReconcileToZero() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    fixture.service.snapshots[fixture.didA] = NotificationPreferences()

    let cloakBot1 = "did:plc:cloakbot1"
    let selfURI = try ATProtocolURI(uriString: "at://\(cloakBot1)/app.bsky.feed.post/selfcloak")
    let v1Record = fixture.makeReplyRecord(parentURI: selfURI, rootURI: selfURI)

    let cloakBot2 = "did:plc:cloakbot2"
    let ownParentURI = try ATProtocolURI(uriString: "at://\(cloakBot2)/app.bsky.feed.post/ownparent")
    let v2Record = fixture.makeReplyRecord(parentURI: ownParentURI, rootURI: ownParentURI)

    let selfReply = try fixture.makeNotification(
      reason: "reply", token: "selfcloak", isRead: false,
      options: .init(authorDID: cloakBot1, record: v1Record))
    let coldMention = try fixture.makeNotification(
      reason: "mention", token: "coldmention", isRead: false,
      options: .init(authorDID: cloakBot2, record: v2Record))

    fixture.service.rawUnreadCounts[fixture.didA] = 2
    fixture.service.pages[fixture.didA] = [nil: .init(cursor: nil, notifications: [selfReply, coldMention])]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 0)

    let normal = try fixture.makeNotification(reason: "reply", token: "normal-r1", isRead: false)
    fixture.service.rawUnreadCounts[fixture.didA] = 3
    fixture.service.pages[fixture.didA] = [nil: .init(cursor: nil, notifications: [selfReply, coldMention, normal])]
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 1)
  }

  @Test("Default preferences exclude !hide authors even when followed")
  func bangHideAuthorsReconcileToZero() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    fixture.service.snapshots[fixture.didA] = NotificationPreferences()

    let hiddenAuthor = "did:plc:hiddenauthor1"
    let hideLabel = try AutomatedFunnelTestFixtures.label(
      val: "!hide", uri: hiddenAuthor, src: ModerationPrefs.blueskyModerationDID)
    let following = try ATProtocolURI(uriString: "at://\(fixture.didA)/app.bsky.graph.follow/hidden")

    fixture.service.rawUnreadCounts[fixture.didA] = 2
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(
            reason: "reply", token: "hide-unfollowed", isRead: false,
            options: .init(authorDID: hiddenAuthor, labels: [hideLabel])),
          try fixture.makeNotification(
            reason: "mention", token: "hide-followed", isRead: false,
            options: .init(authorDID: hiddenAuthor, viewer: .init(following: following), labels: [hideLabel]))
        ])
    ]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 0)
  }

  @Test("Posting moderationPolicyDidChange re-reconciles unreadCount for the matching account only")
  func moderationPolicyChangeReReconcilesUnreadCount() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    fixture.service.snapshots[fixture.didA] = NotificationPreferences()

    let adultAuthor = "did:plc:adultauthor1"
    let pornLabel = try AutomatedFunnelTestFixtures.label(
      val: "porn", uri: adultAuthor, src: ModerationPrefs.blueskyModerationDID)
    fixture.service.rawUnreadCounts[fixture.didA] = 1
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(
            reason: "mention", token: "adult-m1", isRead: false,
            options: .init(authorDID: adultAuthor, labels: [pornLabel]))
        ])
    ]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 0)

    // Allow adult content; a policy change for another account must be ignored.
    fixture.policy = AutomatedFunnelTestFixtures.policy(
      viewerDID: fixture.didA,
      labelPrefs: [ContentLabelPreference(labelerDid: nil, label: "porn", visibility: "ignore")])
    let requestsBefore = fixture.service.unreadRequests.count
    NotificationCenter.default.post(
      name: .moderationPolicyDidChange, object: nil, userInfo: ["accountDID": fixture.didB])
    await Task.yield()
    #expect(fixture.service.unreadRequests.count == requestsBefore)
    #expect(fixture.manager.unreadCount == 0)

    // Matching account re-reconciles up to 1, then back down to 0 when restricted again.
    NotificationCenter.default.post(
      name: .moderationPolicyDidChange, object: nil, userInfo: ["accountDID": fixture.didA])
    try await fixture.waitUntil { fixture.manager.unreadCount == 1 }
    #expect(fixture.manager.unreadCount == 1)

    fixture.policy = fixture.makeDefaultPolicy(accountDID: fixture.didA)
    NotificationCenter.default.post(
      name: .moderationPolicyDidChange, object: nil, userInfo: ["accountDID": fixture.didA])
    try await fixture.waitUntil { fixture.manager.unreadCount == 0 }
    #expect(!fixture.manager.isUnreadCountResetByMarkSeen)
  }

  @Test("markNotificationsAsSeen sends updateSeen when only folded spam items are unread")
  func markNotificationsAsSeenUpdatesServerForFoldedSpam() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    let promoBot = "did:plc:foldedspam1"
    let promoLabel = try AutomatedFunnelTestFixtures.label(val: "mention-spam", uri: promoBot)
    let spamUnread = try fixture.makeNotification(
      reason: "mention", token: "folded-1", isRead: false,
      options: .init(authorDID: promoBot, labels: [promoLabel]))

    let seenCalls = SeenUpdateRecorder()
    let viewModel = NotificationsViewModel(
      client: nil,
      notificationManager: fixture.manager,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(viewerDID: fixture.didA),
      pageLoader: { _, _ in (200, .init(cursor: nil, notifications: [spamUnread])) },
      seenUpdater: { _ in await seenCalls.record() }
    )

    await viewModel.loadNotifications()
    #expect(viewModel.groupedNotifications.isEmpty)
    #expect(viewModel.foldedSpamCount == 1)
    #expect(fixture.manager.unreadCount == 0)

    try await viewModel.markNotificationsAsSeen(force: false)
    #expect(await seenCalls.count == 1)

    // When all unfiltered items are already read and unreadCount is 0, updateSeen is skipped.
    let spamRead = try fixture.makeNotification(
      reason: "mention", token: "folded-read", isRead: true,
      options: .init(authorDID: promoBot, labels: [promoLabel]))
    let readSeenCalls = SeenUpdateRecorder()
    let readViewModel = NotificationsViewModel(
      client: nil,
      notificationManager: fixture.manager,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(viewerDID: fixture.didA),
      pageLoader: { _, _ in (200, .init(cursor: nil, notifications: [spamRead])) },
      seenUpdater: { _ in await readSeenCalls.record() }
    )

    await readViewModel.loadNotifications()
    try await readViewModel.markNotificationsAsSeen(force: false)
    #expect(await readSeenCalls.count == 0)
  }

  @Test("markNotificationsAsSeen sends updateSeen when only !hide-filtered items are unread")
  func markNotificationsAsSeenUpdatesServerForHiddenItems() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    let hiddenAuthor = "did:plc:hiddenonly1"
    let hideLabel = try AutomatedFunnelTestFixtures.label(
      val: "!hide", uri: hiddenAuthor, src: ModerationPrefs.blueskyModerationDID)
    let hiddenUnread = try fixture.makeNotification(
      reason: "reply", token: "hidden-1", isRead: false,
      options: .init(authorDID: hiddenAuthor, labels: [hideLabel]))

    let seenCalls = SeenUpdateRecorder()
    let viewModel = NotificationsViewModel(
      client: nil,
      notificationManager: fixture.manager,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(viewerDID: fixture.didA),
      pageLoader: { _, _ in (200, .init(cursor: nil, notifications: [hiddenUnread])) },
      seenUpdater: { _ in await seenCalls.record() }
    )

    await viewModel.loadNotifications()
    #expect(viewModel.groupedNotifications.isEmpty)
    #expect(viewModel.foldedSpamNotifications.isEmpty)

    // Under App Lock the list is covered, so nothing counts as seen.
    viewModel.isCoveredByAppLock = { true }
    try await viewModel.markNotificationsAsSeen(force: true)
    #expect(await seenCalls.count == 0)

    viewModel.isCoveredByAppLock = { false }
    try await viewModel.markNotificationsAsSeen(force: false)
    #expect(await seenCalls.count == 1)
  }
}

private actor SeenUpdateRecorder {
  private(set) var count = 0
  func record() { count += 1 }
}

@MainActor
final class UnreadReconciliationFixture {
  let didA: String
  let didB: String
  let suiteName: String
  let defaults: UserDefaults
  let service: UnreadReconciliationFakeService
  let account: UnreadFixtureAccount
  let clientA: ATProtoClient
  let clientB: ATProtoClient
  private let policyBox: UnreadFixturePolicy
  var policy: ModerationPolicy {
    get { policyBox.policy }
    set { policyBox.policy = newValue }
  }
  let manager: NotificationManager

  init() async throws {
    let didA = "did:plc:unread-reconcile-a"
    let didB = "did:plc:unread-reconcile-b"
    let suiteName = "NotificationUnreadReconciliationTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let service = UnreadReconciliationFakeService()
    let account = UnreadFixtureAccount(did: didA)
    let policyBox = UnreadFixturePolicy(
      policy: ModerationPolicy(
        accountDID: didA,
        serverAdultContentEnabled: false,
        contentLabelPrefs: [],
        labelerDIDs: [],
        labelerDefinitions: [:],
        isConfirmed: true
      )
    )
    let localURL = try #require(URL(string: "http://127.0.0.1:1"))
    let clientA = await ATProtoClient(baseURL: localURL)
    let clientB = await ATProtoClient(baseURL: localURL)
    service.accountDIDs[ObjectIdentifier(clientA)] = didA
    service.accountDIDs[ObjectIdentifier(clientB)] = didB
    service.snapshots[didA] = NotificationPreferences()
    service.snapshots[didB] = NotificationPreferences()
    defaults.set(false, forKey: "masterPushNotificationsEnabled_\(didA)")
    defaults.set(false, forKey: "masterPushNotificationsEnabled_\(didB)")
    self.didA = didA
    self.didB = didB
    self.suiteName = suiteName
    self.defaults = defaults
    self.service = service
    self.account = account
    self.clientA = clientA
    self.clientB = clientB
    self.policyBox = policyBox
    self.manager = NotificationManager(
      notificationServiceDIDString: "did:web:notification-unread.invalid",
      notificationDefaults: defaults,
      preferencesService: service.operations,
      accountDIDProvider: { account.did },
      moderationPolicyProvider: { policyBox.policy },
      seedsDebugWidgetData: false
    )
  }

  func removeDefaultsSuite() {
    defaults.removePersistentDomain(forName: suiteName)
  }

  func waitUntil(
    timeout: Duration = .seconds(10),
    _ condition: () -> Bool
  ) async throws {
    for _ in 0..<16 {
      if condition() { return }
      await Task.yield()
    }
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      guard ContinuousClock.now < deadline else {
        throw UnreadReconciliationError.didNotSuspend
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  struct NotificationOptions {
    var authorDID: String = "did:plc:author1"
    var viewer: AppBskyActorDefs.ViewerState?
    var labels: [ComAtprotoLabelDefs.Label]?
    var record: ATProtocolUnknown = .data(.object([:]))
  }

  func makeDefaultPolicy(accountDID: String) -> ModerationPolicy {
    ModerationPolicy(
      accountDID: accountDID,
      serverAdultContentEnabled: false,
      contentLabelPrefs: [],
      labelerDIDs: [],
      labelerDefinitions: [:],
      isConfirmed: true
    )
  }

  func makeReplyRecord(parentURI: ATProtocolURI, rootURI: ATProtocolURI) -> ATProtocolUnknown {
    let parentRef = ComAtprotoRepoStrongRef(
      uri: parentURI,
      cid: CIDString(CID.fromDAGCBOR(Data("\(parentURI.uriString())-cid".utf8)))
    )
    let rootRef = ComAtprotoRepoStrongRef(
      uri: rootURI,
      cid: CIDString(CID.fromDAGCBOR(Data("\(rootURI.uriString())-cid".utf8)))
    )
    let post = AppBskyFeedPost(
      text: "Hello",
      entities: nil,
      facets: nil,
      reply: AppBskyFeedPost.ReplyRef(root: rootRef, parent: parentRef),
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
    return .record(post)
  }

  func makeNotification(
    reason: String,
    token: String,
    authorDID: String = "did:plc:author1",
    viewer: AppBskyActorDefs.ViewerState? = nil,
    labels: [ComAtprotoLabelDefs.Label]? = nil,
    isRead: Bool
  ) throws -> AppBskyNotificationListNotifications.Notification {
    try makeNotification(
      reason: reason,
      token: token,
      isRead: isRead,
      options: .init(authorDID: authorDID, viewer: viewer, labels: labels)
    )
  }

  func makeNotification(
    reason: String,
    token: String,
    isRead: Bool,
    options: NotificationOptions
  ) throws -> AppBskyNotificationListNotifications.Notification {
    let author = AppBskyActorDefs.ProfileView(
      did: try DID(didString: options.authorDID),
      handle: try Handle(handleString: "author1.bsky.social"),
      displayName: "Author \(token)",
      viewer: options.viewer,
      labels: options.labels
    )
    return AppBskyNotificationListNotifications.Notification(
      uri: try ATProtocolURI(uriString: "at://\(options.authorDID)/app.bsky.feed.post/\(token)"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      reason: reason,
      reasonSubject: nil,
      record: options.record,
      isRead: isRead,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
  }
}

@MainActor
private final class UnreadFixturePolicy {
  var policy: ModerationPolicy
  init(policy: ModerationPolicy) { self.policy = policy }
}

final class UnreadFixtureAccount {
  var did: String
  init(did: String) { self.did = did }
}

@MainActor
final class UnreadReconciliationFakeService {
  struct ListRequest {
    let accountDID: String
    let cursor: String?
    let limit: Int
  }

  var accountDIDs: [ObjectIdentifier: String] = [:]
  var snapshots: [String: NotificationPreferences] = [:]
  var rawUnreadCounts: [String: Int] = [:]
  var pages: [String: [String?: AppBskyNotificationListNotifications.Output]] = [:]
  var failingSaveAccounts: Set<String> = []
  var unreadRequests: [String] = []
  var listRequests: [ListRequest] = []
  var spamLabelRequests: [[String]] = []
  var spamLabelsByDID: [String: [ComAtprotoLabelDefs.Label]] = [:]
  fileprivate var heldList: (String, UnreadSuspendedResponse<AppBskyNotificationListNotifications.Output>)?

  var operations: NotificationPreferencesService {
    .init(
      authenticatedDID: { [self] client in try self.accountDID(for: client) },
      fetch: { [self] client in
        let did = try self.accountDID(for: client)
        guard let snapshot = self.snapshots[did] else { throw UnreadReconciliationError.unknownAccount }
        return snapshot.toServerPreferences()
      },
      save: { [self] client, patch in
        let did = try self.accountDID(for: client)
        if self.failingSaveAccounts.contains(did) { throw UnreadReconciliationError.save }
        guard var snapshot = self.snapshots[did] else { throw UnreadReconciliationError.unknownAccount }
        if let value = patch.filterAutomatedAccounts { snapshot.filterAutomatedAccounts = value }
        if let value = patch.filterSuspectedSpam { snapshot.filterSuspectedSpam = value }
        let input = patch.categories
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
        self.unreadRequests.append(did)
        return self.rawUnreadCounts[did] ?? 0
      },
      listNotifications: { [self] client, cursor, limit in
        let did = try self.accountDID(for: client)
        self.listRequests.append(.init(accountDID: did, cursor: cursor, limit: limit))
        if let (heldDID, response) = self.heldList, heldDID == did {
          self.heldList = nil
          return try await response.suspend()
        }
        return self.pages[did]?[cursor] ?? .init(cursor: nil, notifications: [])
      },
      hydrateSpamLabels: { [self] _, dids in
        self.spamLabelRequests.append(dids)
        var result: [String: [ComAtprotoLabelDefs.Label]] = [:]
        for did in dids {
          if let labels = self.spamLabelsByDID[did] {
            result[did] = labels
          }
        }
        return result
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

  func waitUntilSuspended(timeout: Duration = .seconds(10)) async throws {
    for _ in 0..<16 {
      if isSuspended { return }
      await Task.yield()
    }
    let deadline = ContinuousClock.now + timeout
    while !isSuspended {
      guard ContinuousClock.now < deadline else {
        throw UnreadReconciliationError.didNotSuspend
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func resolve(_ result: Result<Value, any Error>) {
    guard resolution == nil else { return }
    resolution = result
    continuation?.resume(with: result)
    continuation = nil
  }
}

private enum UnreadReconciliationError: Error, LocalizedError, Equatable {
  case save, unknownAccount, didNotSuspend

  var errorDescription: String? {
    switch self {
    case .save: return "Fixture PUT failed"
    case .unknownAccount: return "Unexpected fixture account"
    case .didNotSuspend: return "The fixture operation did not reach its suspension point"
    }
  }
}
