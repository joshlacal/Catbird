import Foundation
import OSLog
import UserNotifications

/// Coordinates OS app icon and macOS Dock badge updates for a single account.
///
/// This is the sole component permitted to call `UNUserNotificationCenter.current().setBadgeCount(_:)`.
/// It combines active-account social notification unreads, unmuted Bluesky DM unreads, and
/// unmuted encrypted MLS chat unreads into one badge total.
@MainActor
final class AppBadgeCoordinator {
  typealias BadgeWriteCompletion = @MainActor (Error?) -> Void
  typealias BadgeWriter = @MainActor (Int, @escaping BadgeWriteCompletion) -> Void

  private struct InFlightWrite {
    let generation: UInt64
    let target: Int
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "AppBadge")

  private(set) var socialUnreadCount = 0
  private(set) var chatUnreadCount = 0
  private(set) var mlsUnreadCount = 0

  var totalUnreadCount: Int {
    max(0, socialUnreadCount + chatUnreadCount + mlsUnreadCount)
  }

  private var lastConfirmedBadgeCount: Int?
  private var inFlightWrite: InFlightWrite?
  private var writeGeneration: UInt64 = 0
  private let canWriteBadge: @MainActor () -> Bool
  private let canClearBadgeOnCleanup: @MainActor () -> Bool
  private let badgeWriter: BadgeWriter

  init(
    canWriteBadge: (@MainActor () -> Bool)? = nil,
    canClearBadgeOnCleanup: (@MainActor () -> Bool)? = nil,
    badgeWriter: BadgeWriter? = nil
  ) {
    self.canWriteBadge = canWriteBadge ?? { true }
    self.canClearBadgeOnCleanup = canClearBadgeOnCleanup ?? { true }
    self.badgeWriter = badgeWriter ?? Self.systemBadgeWriter
  }

  func updateSocialUnread(_ count: Int, force: Bool = false) {
    socialUnreadCount = max(0, count)
    syncBadge(force: force)
  }

  func updateChatUnread(_ count: Int, force: Bool = false) {
    chatUnreadCount = max(0, count)
    syncBadge(force: force)
  }

  func updateMLSUnread(_ count: Int, force: Bool = false) {
    mlsUnreadCount = max(0, count)
    syncBadge(force: force)
  }

  /// Reconciles the OS badge with the current combined unread total.
  ///
  /// Defaults to `force: true` so foreground resume and account-switch rollback
  /// always reconcile badges previously set by background push payloads.
  func reconcile(force: Bool = true) {
    syncBadge(force: force)
  }

  /// Resets all unread inputs and clears the OS badge to zero on sign-out or account switch.
  ///
  /// Skips the OS badge write only if a different `AppState` has already become active,
  /// preventing a departing account's late cleanup from clobbering the new account's badge.
  func resetForAccountCleanup() {
    socialUnreadCount = 0
    chatUnreadCount = 0
    mlsUnreadCount = 0
    inFlightWrite = nil
    lastConfirmedBadgeCount = nil

    guard canClearBadgeOnCleanup() else {
      writeGeneration &+= 1
      return
    }

    dispatchBadgeWrite(0, isCleanup: true)
  }

  private func syncBadge(force: Bool) {
    guard canWriteBadge() else { return }

    let target = totalUnreadCount
    let effectiveBadgeCount = inFlightWrite?.target ?? lastConfirmedBadgeCount
    if !force, effectiveBadgeCount == target {
      return
    }

    dispatchBadgeWrite(target, isCleanup: false)
  }

  private func dispatchBadgeWrite(_ target: Int, isCleanup: Bool) {
    writeGeneration &+= 1
    let generation = writeGeneration
    inFlightWrite = InFlightWrite(generation: generation, target: target)

    badgeWriter(target) { [weak self] error in
      self?.handleWriteCompletion(
        target: target,
        generation: generation,
        isCleanup: isCleanup,
        error: error
      )
    }
  }

  private func handleWriteCompletion(
    target: Int,
    generation: UInt64,
    isCleanup: Bool,
    error: Error?
  ) {
    guard generation == writeGeneration else { return }

    inFlightWrite = nil

    let isAuthorized = isCleanup ? canClearBadgeOnCleanup() : canWriteBadge()
    guard error == nil, isAuthorized else {
      lastConfirmedBadgeCount = nil
      return
    }

    lastConfirmedBadgeCount = target
  }

  private static func systemBadgeWriter(_ count: Int, completion: @escaping BadgeWriteCompletion) {
    let clamped = max(0, count)
    UNUserNotificationCenter.current().setBadgeCount(clamped) { error in
      Task { @MainActor in
        if let error {
          Self.logger.error("Failed to update badge count to \(clamped): \(error.localizedDescription)")
        }
        completion(error)
      }
    }
  }
}

extension AppState {
  @MainActor
  func makeBadgeCoordinator() -> AppBadgeCoordinator {
    AppBadgeCoordinator(
      canWriteBadge: { [weak self] in
        guard let self, !self.isAccountSwitchSuspended else { return false }
        return AppStateManager.shared.lifecycle.appState === self
      },
      canClearBadgeOnCleanup: { [weak self] in
        guard let self else { return false }
        if let activeState = AppStateManager.shared.lifecycle.appState {
          return activeState === self
        }
        return true
      }
    )
  }

  @MainActor
  func resetUnreadCountsForAccountCleanup() {
    chatUnreadCount = 0
    mlsUnreadCount = 0
    badgeCoordinator.resetForAccountCleanup()
  }
}
