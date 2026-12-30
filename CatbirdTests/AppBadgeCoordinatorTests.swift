import Foundation
import Testing
@testable import Catbird

@MainActor
@Suite("AppBadgeCoordinator", .serialized)
struct AppBadgeCoordinatorTests {
  @Test("Computes OS badge total as social + chat + MLS")
  func combinesSocialChatAndMLSUnreads() {
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { written.append($0) })

    coordinator.updateSocialUnread(2)
    coordinator.updateChatUnread(3)
    coordinator.updateMLSUnread(4)

    #expect(coordinator.socialUnreadCount == 2)
    #expect(coordinator.chatUnreadCount == 3)
    #expect(coordinator.mlsUnreadCount == 4)
    #expect(coordinator.totalUnreadCount == 9)
    #expect(written == [2, 5, 9])
  }

  @Test("Clamps negative unread counts to zero without reducing other channels")
  func clampsNegativeValuesToZero() {
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { written.append($0) })

    coordinator.updateSocialUnread(-5)
    #expect(coordinator.socialUnreadCount == 0)
    #expect(coordinator.totalUnreadCount == 0)

    coordinator.updateChatUnread(3)
    coordinator.updateMLSUnread(-2)
    #expect(coordinator.chatUnreadCount == 3)
    #expect(coordinator.mlsUnreadCount == 0)
    #expect(coordinator.totalUnreadCount == 3)
    #expect(written == [0, 3])
  }

  @Test("Deduplicates redundant OS badge writes during normal polling")
  func deduplicatesRedundantWritesDuringNormalPolling() {
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { written.append($0) })

    coordinator.updateSocialUnread(2)
    coordinator.updateSocialUnread(2)
    coordinator.updateChatUnread(0)
    coordinator.updateMLSUnread(0)
    #expect(written == [2])

    coordinator.updateChatUnread(1)
    #expect(written == [2, 3])

    coordinator.updateChatUnread(1)
    coordinator.updateSocialUnread(2)
    #expect(written == [2, 3])
  }

  @Test("Forces OS badge writes on mark-seen, foreground resume, and account cleanup")
  func forcesWritesOnMarkSeenForegroundResumeAndCleanup() {
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { written.append($0) })

    coordinator.updateSocialUnread(0)
    #expect(written == [0])

    coordinator.updateSocialUnread(0, force: true)
    #expect(written == [0, 0])

    coordinator.reconcile(force: true)
    #expect(written == [0, 0, 0])

    coordinator.resetForAccountCleanup()
    #expect(written == [0, 0, 0, 0])
  }

  @Test("Opening Notifications tab preserves unread DMs and MLS chats until those chats are read")
  func markSeenPreservesRemainingChatAndMLSUnreads() {
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { written.append($0) })

    coordinator.updateSocialUnread(4)
    coordinator.updateChatUnread(2)
    coordinator.updateMLSUnread(3)
    #expect(written == [4, 6, 9])

    coordinator.updateSocialUnread(0, force: true)
    #expect(coordinator.totalUnreadCount == 5)
    #expect(written == [4, 6, 9, 5])

    coordinator.updateChatUnread(0)
    coordinator.updateMLSUnread(0)
    #expect(coordinator.totalUnreadCount == 0)
    #expect(written == [4, 6, 9, 5, 3, 0])
  }

  @Test("Guards against stale writes during account switch and superseded cleanup")
  func accountSwitchGuardsPreventStaleWritesAndSupersededCleanup() {
    var isActive = true
    var canClear = true
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(
      canWriteBadge: { isActive },
      canClearBadgeOnCleanup: { canClear },
      badgeWriter: { written.append($0) }
    )

    coordinator.updateSocialUnread(2)
    coordinator.updateChatUnread(1)
    #expect(written == [2, 3])

    isActive = false
    coordinator.updateSocialUnread(5)
    coordinator.updateMLSUnread(4)
    coordinator.reconcile(force: true)
    #expect(written == [2, 3])

    canClear = false
    coordinator.resetForAccountCleanup()
    #expect(coordinator.totalUnreadCount == 0)
    #expect(written == [2, 3])

    canClear = true
    coordinator.resetForAccountCleanup()
    #expect(written == [2, 3, 0])
  }

  @Test("NotificationManager routes unread polling, mark-seen, and cleanup through AppBadgeCoordinator")
  func notificationManagerRoutesUpdatesThroughCoordinator() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { written.append($0) })
    fixture.manager.setBadgeCoordinator(coordinator)

    coordinator.updateChatUnread(2)
    coordinator.updateMLSUnread(1)
    #expect(written == [2, 3])

    fixture.service.rawUnreadCounts[fixture.didA] = 2
    fixture.service.pages[fixture.didA] = [
      nil: .init(
        cursor: nil,
        notifications: [
          try fixture.makeNotification(reason: "like", token: "l1", isRead: false),
          try fixture.makeNotification(reason: "reply", token: "r1", isRead: false)
        ])
    ]
    await fixture.manager.updateClient(fixture.clientA)
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 2)
    #expect(written == [2, 3, 5])

    fixture.manager.updateUnreadCountAfterSeen()
    try await fixture.waitUntil { written.count == 4 }
    #expect(fixture.manager.unreadCount == 0)
    #expect(written == [2, 3, 5, 3])

    coordinator.updateChatUnread(0)
    coordinator.updateMLSUnread(0)
    #expect(written == [2, 3, 5, 3, 1, 0])

    fixture.manager.updateUnreadCountAfterSeen()
    try await fixture.waitUntil { written.count == 7 }
    #expect(written == [2, 3, 5, 3, 1, 0, 0])

    fixture.manager.clearLocalNotificationState()
    #expect(written == [2, 3, 5, 3, 1, 0, 0, 0])
  }
}
