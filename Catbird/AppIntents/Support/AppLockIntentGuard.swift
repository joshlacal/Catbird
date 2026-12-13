//
//  AppLockIntentGuard.swift
//  Catbird
//
//  Verifies shared Keychain App Lock status before sensitive App Intents (such as
//  Bluesky direct messages) access credentials or network clients.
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
    guard preferenceStore.isEnabled() else { return }

    let alreadyUnlocked: Bool
    if let isCoordinatorUnlocked {
      alreadyUnlocked = await isCoordinatorUnlocked()
    } else {
      alreadyUnlocked = await MainActor.run {
        !AppStateManager.shared.appLock.isLocked
      }
    }
    if alreadyUnlocked {
      return
    }

    let didUnlock: Bool
    if let authenticate {
      didUnlock = await authenticate()
    } else {
      let reason = String(localized: "Unlock Catbird to access direct messages")
      let appLock = await MainActor.run { AppStateManager.shared.appLock }
      didUnlock = await appLock.unlock(reason: reason)
    }

    guard didUnlock else {
      throw IntentError.appLocked
    }
  }
}
