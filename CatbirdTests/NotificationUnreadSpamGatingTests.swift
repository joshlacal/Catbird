import Foundation
import Petrel
import Testing

@testable import Catbird

extension NotificationUnreadReconciliationTests {
  @Test("Activity filters and spam signals never move !hide items into the drawer", arguments: [false, true])
  func activityFiltersRespectHiddenAccounts(spam: Bool) async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }
    var preferences = NotificationPreferences()
    preferences.filterAutomatedAccounts = .all
    fixture.service.snapshots[fixture.didA] = preferences
    await fixture.manager.updateClient(fixture.clientA)

    let author = "did:plc:hiddenbot1"
    var labels = [
      try AutomatedFunnelTestFixtures.label(val: "bot", uri: author, src: author),
      try AutomatedFunnelTestFixtures.label(val: "!hide", uri: author, src: ModerationPrefs.blueskyModerationDID)
    ]
    if spam { labels.append(try AutomatedFunnelTestFixtures.label(uri: author)) }
    let hidden = try fixture.makeNotification(
      reason: "mention", token: "hidden-bot", authorDID: author, labels: labels, isRead: false
    )
    let viewModel = NotificationsViewModel(
      client: nil,
      notificationManager: fixture.manager,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(viewerDID: fixture.didA),
      pageLoader: { _, _ in (200, .init(cursor: nil, notifications: [hidden])) }
    )

    await viewModel.loadNotifications()
    #expect(fixture.manager.preferences.filterAutomatedAccounts == .all)
    #expect(!viewModel.hasDisplayableNotifications)
  }

  @Test("Unread reconciliation hydrates unread authors even when filterSuspectedSpam is false")
  func unreadReconciliationHydratesUnreadAuthorsWhenFilterDisabled() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    var restricted = NotificationPreferences()
    restricted.like = .init(include: "all", list: false, push: true)
    restricted.filterSuspectedSpam = false
    fixture.service.snapshots[fixture.didA] = restricted
    fixture.service.rawUnreadCounts[fixture.didA] = 2
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(reason: "like", token: "l1", authorDID: "did:plc:liker1", isRead: false),
          try fixture.makeNotification(reason: "reply", token: "r1", authorDID: "did:plc:replier1", isRead: false),
          try fixture.makeNotification(reason: "mention", token: "m1", authorDID: "did:plc:readauthor1", isRead: true)
        ]
      )
    ]

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 1)
    #expect(fixture.service.listRequests.count == 1)
    #expect(fixture.service.spamLabelRequests == [["did:plc:liker1", "did:plc:replier1"]])
  }

  @Test("Unread reconciliation hydrates spam labels only for unread authors when filterSuspectedSpam is true")
  func unreadReconciliationHydratesOnlyUnreadAuthorsWhenFilterEnabled() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    let unreadSpamDID = "did:plc:unreadspam1"
    let unreadHumanDID = "did:plc:unreadhuman1"
    let readAuthorDID = "did:plc:readauthor1"
    let spamLabel = try AutomatedFunnelTestFixtures.label(uri: unreadSpamDID)

    var preferences = NotificationPreferences()
    preferences.filterSuspectedSpam = true
    fixture.service.snapshots[fixture.didA] = preferences
    fixture.service.rawUnreadCounts[fixture.didA] = 2
    fixture.service.spamLabelsByDID = [unreadSpamDID: [spamLabel]]
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(reason: "mention", token: "u1", authorDID: unreadSpamDID, isRead: false),
          try fixture.makeNotification(reason: "reply", token: "u2", authorDID: unreadHumanDID, isRead: false),
          try fixture.makeNotification(reason: "like", token: "r1", authorDID: readAuthorDID, isRead: true)
        ]
      )
    ]

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 1)
    #expect(fixture.service.spamLabelRequests == [[unreadSpamDID, unreadHumanDID]])
  }

  @Test("Unread reconciliation skips spam hydration when page contains only already-read items")
  func unreadReconciliationSkipsSpamHydrationWhenPageHasOnlyReadItems() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    var preferences = NotificationPreferences()
    preferences.filterSuspectedSpam = true
    fixture.service.snapshots[fixture.didA] = preferences
    fixture.service.rawUnreadCounts[fixture.didA] = 1
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(reason: "reply", token: "r1", authorDID: "did:plc:readonly1", isRead: true)
        ]
      )
    ]

    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()

    #expect(fixture.manager.unreadCount == 0)
    #expect(fixture.service.spamLabelRequests.isEmpty)
  }
}
