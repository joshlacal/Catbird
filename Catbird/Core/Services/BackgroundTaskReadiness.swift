import Foundation

/// Lets background task handlers wait for launch work that is still in progress.
///
/// On a cold background launch the system can run a task before the saved account has
/// been restored, so a handler that reads the lifecycle immediately sees no account.
@MainActor
enum BackgroundTaskReadiness {
  /// Polls `condition` until it is true.
  ///
  /// - Returns: `false` if `timeout` passes first or the current task is cancelled,
  ///   which is how background task expiry reaches the wait.
  static func waitUntil(
    timeout: Duration,
    pollInterval: Duration = .milliseconds(100),
    _ condition: @MainActor () -> Bool
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)

    while !condition() {
      guard clock.now < deadline else { return false }
      do {
        try await Task.sleep(for: pollInterval)
      } catch {
        return false
      }
    }
    return true
  }

  /// The signed-in account's state once the launch has finished restoring it.
  ///
  /// Observes the restore that `App.init` starts instead of awaiting
  /// `AppStateManager.initialize()`, which would not end when a background task expires.
  ///
  /// - Returns: `nil` if no account is signed in, or the restore did not finish in time.
  static func restoredAppState(
    from manager: AppStateManager? = nil,
    timeout: Duration = .seconds(15)
  ) async -> AppState? {
    // Resolved here because a default argument cannot read a main-actor property.
    let manager = manager ?? .shared
    _ = await waitUntil(timeout: timeout) { manager.lifecycle != .launching }
    return manager.lifecycle.appState
  }

  /// Waits for push registration to finish unless push is already unavailable for this refresh.
  ///
  /// - Returns: `true` if push notifications are registered and enabled when the wait ends,
  ///   or `false` if push is unavailable, timed out, or the task was cancelled.
  static func waitForPushRegistration(
    on notificationManager: NotificationManager,
    timeout: Duration = .seconds(8)
  ) async -> Bool {
    let settled = await waitUntil(timeout: timeout) {
      notificationManager.backgroundPushReadiness != .pending
    }
    guard settled else { return false }
    return notificationManager.backgroundPushReadiness == .registered
  }
}
