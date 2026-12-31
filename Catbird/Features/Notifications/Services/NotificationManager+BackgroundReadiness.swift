import Foundation
import UserNotifications

extension NotificationManager {
  /// Readiness of push registration for background refresh tasks.
  enum BackgroundPushReadiness: Equatable, Sendable {
    case registered
    case pending
    case unavailable
  }

  #if DEBUG
    private struct PushReadinessOverride {
      let status: NotificationStatus
      let notificationsEnabled: Bool
      let systemAuthorizationStatus: UNAuthorizationStatus?
    }

    @MainActor private static var pushReadinessOverridesForTesting: [ObjectIdentifier: PushReadinessOverride] = [:]

    // periphery:ignore - BackgroundPushReadinessTests drives push readiness state transitions.
    @MainActor
    func setPushReadinessForTesting(
      status: NotificationStatus,
      notificationsEnabled: Bool,
      systemAuthorizationStatus: UNAuthorizationStatus? = nil
    ) {
      Self.pushReadinessOverridesForTesting[ObjectIdentifier(self)] = PushReadinessOverride(
        status: status,
        notificationsEnabled: notificationsEnabled,
        systemAuthorizationStatus: systemAuthorizationStatus
      )
    }

    // periphery:ignore - BackgroundPushReadinessTests cleans up per-instance readiness overrides.
    @MainActor
    func clearPushReadinessOverrideForTesting() {
      Self.pushReadinessOverridesForTesting.removeValue(forKey: ObjectIdentifier(self))
    }
  #endif

  /// Returns the DEBUG test override for `notificationsEnabled`, or `nil` when not overridden.
  @MainActor
  var notificationsEnabledOverrideForTesting: Bool? {
    #if DEBUG
      return Self.pushReadinessOverridesForTesting[ObjectIdentifier(self)]?.notificationsEnabled
    #else
      return nil
    #endif
  }

  /// Classifies whether background refresh tasks should run, keep waiting, or exit early.
  @MainActor
  var backgroundPushReadiness: BackgroundPushReadiness {
    #if DEBUG
      if let override = Self.pushReadinessOverridesForTesting[ObjectIdentifier(self)] {
        return Self.classifyBackgroundPushReadiness(
          isPushRequested: isPushRequested,
          status: override.status,
          notificationsEnabled: override.notificationsEnabled,
          systemAuthorizationStatus: override.systemAuthorizationStatus
        )
      }
    #endif
    return Self.classifyBackgroundPushReadiness(
      isPushRequested: isPushRequested,
      status: status,
      notificationsEnabled: notificationsEnabled,
      systemAuthorizationStatus: systemAuthorizationStatus
    )
  }

  /// Pure classifier for background push readiness from notification manager state.
  static func classifyBackgroundPushReadiness(
    isPushRequested: Bool,
    status: NotificationStatus,
    notificationsEnabled: Bool,
    systemAuthorizationStatus: UNAuthorizationStatus?
  ) -> BackgroundPushReadiness {
    guard isPushRequested else {
      return .unavailable
    }
    switch status {
    case .registered:
      return notificationsEnabled ? .registered : .unavailable
    case .disabled, .permissionDenied, .waitingForPermission, .registrationFailed:
      return .unavailable
    case .unknown:
      if systemAuthorizationStatus != nil, !notificationsEnabled {
        return .unavailable
      }
      return .pending
    }
  }
}
