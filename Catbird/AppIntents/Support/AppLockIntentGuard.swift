//
//  AppLockIntentGuard.swift
//  Catbird
//
//  Verifies shared Keychain App Lock status before sensitive App Intents (Bluesky
//  direct messages and encrypted chat) access credentials, storage or network clients.
//

import Foundation

enum AppLockIntentGuard {
  /// Ensures App Lock requirements are satisfied before a direct-message App Intent
  /// reads or sends messages.
  ///
  /// Reads the shared Keychain preference directly so background or cold-launch intent
  /// invocations cannot bypass App Lock. If App Lock is enabled and currently locked,
  /// prompts for device-owner authentication and throws `IntentError.appLocked` unless
  /// unlock succeeds.
  static func requireUnlockedForDirectMessages(
    preferenceStore: AppLockPreferenceStore = .shared,
    isCoordinatorUnlocked: (@MainActor () -> Bool)? = nil,
    authenticate: (@MainActor () async -> Bool)? = nil
  ) async throws {
    try await requireUnlocked(
      reason: String(localized: "Unlock Catbird to access direct messages"),
      lockedError: .appLocked,
      preferenceStore: preferenceStore,
      isCoordinatorUnlocked: isCoordinatorUnlocked,
      authenticate: authenticate
    )
  }

  /// The same check before an App Intent or entity query reaches encrypted chat. Throws
  /// `IntentError.encryptedChatLocked` unless App Lock is off, already unlocked, or unlocked now.
  static func requireUnlockedForEncryptedChat(
    preferenceStore: AppLockPreferenceStore = .shared,
    isCoordinatorUnlocked: (@MainActor () -> Bool)? = nil,
    authenticate: (@MainActor () async -> Bool)? = nil
  ) async throws {
    try await requireUnlocked(
      reason: String(
        localized: "Unlock Catbird to access encrypted chats",
        comment:
          "Reason shown in the device unlock prompt when Siri or Shortcuts needs encrypted chat while App Lock is on."
      ),
      lockedError: .encryptedChatLocked,
      preferenceStore: preferenceStore,
      isCoordinatorUnlocked: isCoordinatorUnlocked,
      authenticate: authenticate
    )
  }

  /// Ensures App Lock requirements are satisfied before any App Intent reads or modifies
  /// account data.
  ///
  /// Reads the shared Keychain preference directly so background or cold-launch intent
  /// invocations cannot bypass App Lock. If App Lock is enabled and currently locked,
  /// prompts via `AppLockCoordinator.unlock(reason:)` and fails closed with `lockedError`
  /// (defaulting to `IntentError.appLocked`) unless unlock succeeds.
  static func requireUnlocked(
    reason: String = String(
      localized: "Unlock Catbird to run this shortcut",
      comment: "Reason shown in the device unlock prompt when Siri or Shortcuts runs while App Lock is enabled."
    ),
    lockedError: IntentError = .appLocked,
    preferenceStore: AppLockPreferenceStore = .shared,
    coordinator: AppLockCoordinator? = nil,
    isCoordinatorUnlocked: (@MainActor () -> Bool)? = nil,
    authenticate: (@MainActor () async -> Bool)? = nil
  ) async throws {
    guard preferenceStore.isEnabled() else { return }

    let alreadyUnlocked: Bool
    if let isCoordinatorUnlocked {
      alreadyUnlocked = await isCoordinatorUnlocked()
    } else {
      alreadyUnlocked = await MainActor.run {
        (coordinator ?? AppStateManager.shared.appLock).isUnlockedNow()
      }
    }
    if alreadyUnlocked {
      return
    }

    let didUnlock: Bool
    if let authenticate {
      didUnlock = await authenticate()
    } else {
      let appLock = await MainActor.run { coordinator ?? AppStateManager.shared.appLock }
      didUnlock = await appLock.unlock(reason: reason)
    }

    guard didUnlock else {
      throw lockedError
    }
  }
}
