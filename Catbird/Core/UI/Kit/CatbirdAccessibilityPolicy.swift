//
//  CatbirdAccessibilityPolicy.swift
//  Catbird
//
//  Decoupled accessibility policy value type injected via SwiftUI EnvironmentValues
//  so Kit components and feature views honor in-app accessibility accommodations
//  without importing AppState or AppSettings.
//

import SwiftUI

/// Value-type snapshot of Catbird's in-app accessibility overrides.
///
/// When unset (e.g. standalone previews, `CatbirdKitGallery`, or widgets), all flags
/// default to `false` so Kit modifiers fall back cleanly to system accessibility flags
/// using logical OR semantics.
struct CatbirdAccessibilityPolicy: Equatable, Sendable {
  var reduceMotion: Bool = false
  var prefersCrossfade: Bool = false
  var increaseContrast: Bool = false

  static let systemDefault = Self()

  /// Logical OR resolution: turning off an in-app toggle never disables a system accommodation.
  func effectiveReduceMotion(systemReduceMotion: Bool) -> Bool {
    AccessibilityAccommodationPolicy.isEnabled(system: systemReduceMotion, app: reduceMotion)
  }

  /// Crossfade applies only when effective Reduce Motion is enabled and either system or app prefers crossfade.
  func effectivePrefersCrossfade(
    systemReduceMotion: Bool,
    systemPrefersCrossfade: Bool = false
  ) -> Bool {
    effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
      && AccessibilityAccommodationPolicy.isEnabled(
        system: systemPrefersCrossfade,
        app: prefersCrossfade
      )
  }

  /// Logical OR resolution for Increase Contrast.
  func effectiveIncreaseContrast(systemContrast: ColorSchemeContrast) -> Bool {
    AccessibilityAccommodationPolicy.isEnabled(
      system: systemContrast == .increased,
      app: increaseContrast
    )
  }

  /// Resolves the effective `ColorSchemeContrast` for theme palette lookup.
  func effectiveColorSchemeContrast(systemContrast: ColorSchemeContrast) -> ColorSchemeContrast {
    effectiveIncreaseContrast(systemContrast: systemContrast) ? .increased : .standard
  }
}

extension EnvironmentValues {
  @Entry var catbirdAccessibilityPolicy: CatbirdAccessibilityPolicy = .systemDefault
}

/// Cross-platform `@MainActor` runtime bridge for non-View controllers and state managers
/// (such as UIKit controllers or `@Observable` models) that cannot read SwiftUI `@Environment`.
@MainActor
enum CatbirdAccessibilityRuntime {
  private static var policy = CatbirdAccessibilityPolicy.systemDefault

  static var currentPolicy: CatbirdAccessibilityPolicy { policy }

  static var isReduceMotionEnabled: Bool {
    AccessibilityAccommodationPolicy.isEnabled(
      system: SystemAccessibilitySnapshot.current.reduceMotion,
      app: policy.reduceMotion
    )
  }

  static func update(_ policy: CatbirdAccessibilityPolicy) {
    self.policy = policy
  }

  static func reset() {
    policy = .systemDefault
  }
}
