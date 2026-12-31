import Foundation
import Testing
@testable import Catbird

@MainActor
@Suite("AppBadgeCoordinator", .serialized)
struct AppBadgeCoordinatorTests {
  private enum StubBadgeWriteError: Error {
    case failed
  }

  private struct PendingBadgeWrite {
    let count: Int
    let completion: AppBadgeCoordinator.BadgeWriteCompletion
  }

  @MainActor
  private final class GuardState {
    var isActive = true
    var canClear = true
  }

  @Test("Computes OS badge total as social + chat + MLS")
  func combinesSocialChatAndMLSUnreads() {
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      completion(nil)
    })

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
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      completion(nil)
    })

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
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      completion(nil)
    })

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
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      completion(nil)
    })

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
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      completion(nil)
    })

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
    let state = GuardState()
    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(
      canWriteBadge: { state.isActive },
      canClearBadgeOnCleanup: { state.canClear },
      badgeWriter: { count, completion in
        written.append(count)
        completion(nil)
      }
    )

    coordinator.updateSocialUnread(2)
    coordinator.updateChatUnread(1)
    #expect(written == [2, 3])

    state.isActive = false
    coordinator.updateSocialUnread(5)
    coordinator.updateMLSUnread(4)
    coordinator.reconcile(force: true)
    #expect(written == [2, 3])

    state.canClear = false
    coordinator.resetForAccountCleanup()
    #expect(coordinator.totalUnreadCount == 0)
    #expect(written == [2, 3])

    state.canClear = true
    coordinator.resetForAccountCleanup()
    #expect(written == [2, 3, 0])
  }
}

extension AppBadgeCoordinatorTests {
  @Test("Keeps failed target eligible for retry and deduplicates after subsequent success")
  func failedWriteRemainsEligibleForSameTargetRetry() {
    var pending: [PendingBadgeWrite] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      pending.append(PendingBadgeWrite(count: count, completion: completion))
    })

    coordinator.updateSocialUnread(3)
    #expect(pending.map(\.count) == [3])

    // While write #1 is still in flight, duplicate polls for the same target are deduplicated.
    coordinator.updateSocialUnread(3)
    #expect(pending.map(\.count) == [3])

    // When write #1 fails, the same target becomes eligible for retry on the next poll.
    pending[0].completion(StubBadgeWriteError.failed)
    coordinator.updateSocialUnread(3)
    #expect(pending.map(\.count) == [3, 3])

    // Once write #2 succeeds, subsequent polls at the same target are deduplicated again.
    pending[1].completion(nil)
    coordinator.updateSocialUnread(3)
    #expect(pending.map(\.count) == [3, 3])
  }

  @Test("Ignores late failure after replacement update and preserves confirmed deduplication")
  func lateFailureAfterReplacementDoesNotClearConfirmedTarget() {
    var pending: [PendingBadgeWrite] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      pending.append(PendingBadgeWrite(count: count, completion: completion))
    })

    coordinator.updateSocialUnread(2)
    coordinator.updateSocialUnread(5)
    #expect(pending.map(\.count) == [2, 5])

    // Newer write succeeds first, then the superseded write fails late.
    pending[1].completion(nil)
    pending[0].completion(StubBadgeWriteError.failed)

    // Confirmed target (5) remains deduplicated.
    coordinator.updateSocialUnread(5)
    #expect(pending.map(\.count) == [2, 5])
  }

  @Test("Ignores late failure after cleanup and guards late completion after account switch")
  func lateCompletionAfterCleanupOrAccountSwitchIsGuarded() {
    let state = GuardState()
    var pending: [PendingBadgeWrite] = []
    let coordinator = AppBadgeCoordinator(
      canWriteBadge: { state.isActive },
      canClearBadgeOnCleanup: { state.canClear },
      badgeWriter: { count, completion in
        pending.append(PendingBadgeWrite(count: count, completion: completion))
      }
    )

    coordinator.updateSocialUnread(4)
    #expect(pending.map(\.count) == [4])

    // Cleanup supersedes the in-flight write and clears the OS badge to 0.
    coordinator.resetForAccountCleanup()
    #expect(pending.map(\.count) == [4, 0])

    pending[1].completion(nil)
    pending[0].completion(StubBadgeWriteError.failed)

    // Confirmed cleanup write (0) remains deduplicated despite the late pre-cleanup failure.
    coordinator.updateSocialUnread(0)
    #expect(pending.map(\.count) == [4, 0])

    // Account switch while a write is in flight prevents a late success from marking it confirmed.
    coordinator.updateSocialUnread(6)
    #expect(pending.map(\.count) == [4, 0, 6])

    state.isActive = false
    pending[2].completion(nil)

    // Once active again, target 6 is still eligible to be written.
    state.isActive = true
    coordinator.updateSocialUnread(6)
    #expect(pending.map(\.count) == [4, 0, 6, 6])

    // Superseded cleanup (canClear == false) also invalidates in-flight writes.
    state.canClear = false
    coordinator.resetForAccountCleanup()
    pending[3].completion(nil)
    state.canClear = true
    coordinator.updateSocialUnread(0)
    #expect(pending.map(\.count) == [4, 0, 6, 6, 0])
  }

  @Test("NotificationManager retries failed badge write on next poll with unchanged social count")
  func notificationManagerRetriesFailedWriteOnUnchangedPoll() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    var written: [Int] = []
    var shouldFailNextWrite = true
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      if shouldFailNextWrite {
        shouldFailNextWrite = false
        completion(StubBadgeWriteError.failed)
      } else {
        completion(nil)
      }
    })
    fixture.manager.setBadgeCoordinator(coordinator)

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

    // Poll 1: count changes 0 -> 2, OS badge write fails.
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 2)
    #expect(written == [2])

    // Poll 2: social count is unchanged (2), coordinator still retries and succeeds.
    await fixture.manager.checkUnreadNotifications()
    #expect(fixture.manager.unreadCount == 2)
    #expect(written == [2, 2])

    // Poll 3: social count is still 2, now deduplicated after successful write.
    await fixture.manager.checkUnreadNotifications()
    #expect(written == [2, 2])
  }

  @Test("NotificationManager routes unread polling, mark-seen, and cleanup through AppBadgeCoordinator")
  func notificationManagerRoutesUpdatesThroughCoordinator() async throws {
    let fixture = try await UnreadReconciliationFixture()
    defer { fixture.removeDefaultsSuite() }

    var written: [Int] = []
    let coordinator = AppBadgeCoordinator(badgeWriter: { count, completion in
      written.append(count)
      completion(nil)
    })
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
