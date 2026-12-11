import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Accessibility policy and motion bridge", .serialized)
struct AccessibilityPolicyTests {

  @Test("Effective contrast uses logical OR between system and in-app policy")
  func effectiveContrastResolution() {
    let defaultPolicy = CatbirdAccessibilityPolicy.systemDefault
    #expect(!defaultPolicy.effectiveIncreaseContrast(systemContrast: .standard))
    #expect(defaultPolicy.effectiveColorSchemeContrast(systemContrast: .standard) == .standard)
    #expect(defaultPolicy.effectiveIncreaseContrast(systemContrast: .increased))
    #expect(defaultPolicy.effectiveColorSchemeContrast(systemContrast: .increased) == .increased)

    let appContrastPolicy = CatbirdAccessibilityPolicy(increaseContrast: true)
    #expect(appContrastPolicy.effectiveIncreaseContrast(systemContrast: .standard))
    #expect(appContrastPolicy.effectiveColorSchemeContrast(systemContrast: .standard) == .increased)
    #expect(appContrastPolicy.effectiveIncreaseContrast(systemContrast: .increased))
    #expect(appContrastPolicy.effectiveColorSchemeContrast(systemContrast: .increased) == .increased)
  }

  @Test("Effective motion and crossfade preserve logical OR semantics")
  func effectiveMotionAndCrossfadeResolution() {
    let defaultPolicy = CatbirdAccessibilityPolicy.systemDefault
    #expect(!defaultPolicy.effectiveReduceMotion(systemReduceMotion: false))
    #expect(defaultPolicy.effectiveReduceMotion(systemReduceMotion: true))
    #expect(!defaultPolicy.effectivePrefersCrossfade(systemReduceMotion: false, systemPrefersCrossfade: false))
    #expect(!defaultPolicy.effectivePrefersCrossfade(systemReduceMotion: false, systemPrefersCrossfade: true))
    #expect(defaultPolicy.effectivePrefersCrossfade(systemReduceMotion: true, systemPrefersCrossfade: true))

    let crossfadeOnly = CatbirdAccessibilityPolicy(reduceMotion: false, prefersCrossfade: true)
    #expect(!crossfadeOnly.effectiveReduceMotion(systemReduceMotion: false))
    #expect(!crossfadeOnly.effectivePrefersCrossfade(systemReduceMotion: false, systemPrefersCrossfade: false))
    #expect(crossfadeOnly.effectivePrefersCrossfade(systemReduceMotion: true, systemPrefersCrossfade: false))

    let appReduceOnly = CatbirdAccessibilityPolicy(reduceMotion: true, prefersCrossfade: false)
    #expect(appReduceOnly.effectiveReduceMotion(systemReduceMotion: false))
    #expect(!appReduceOnly.effectivePrefersCrossfade(systemReduceMotion: false, systemPrefersCrossfade: false))
    #expect(appReduceOnly.effectivePrefersCrossfade(systemReduceMotion: false, systemPrefersCrossfade: true))

    let appBoth = CatbirdAccessibilityPolicy(reduceMotion: true, prefersCrossfade: true)
    #expect(appBoth.effectiveReduceMotion(systemReduceMotion: false))
    #expect(appBoth.effectivePrefersCrossfade(systemReduceMotion: false, systemPrefersCrossfade: false))
  }

  @Test("Motion.resolved flattens springs under Reduce Motion and respects reducedFallback")
  func motionResolvedBehavior() {
    #expect(Motion.resolved(Motion.enter, reduceMotion: false) == Motion.enter)
    #expect(Motion.resolved(Motion.enter, reduceMotion: true) == Motion.reducedCrossfade)
    #expect(Motion.resolved(Motion.enter, reduceMotion: true, reducedFallback: nil) == nil)
    #expect(Motion.resolved(MotionIntent.enter, reduceMotion: false) == Motion.enter)
    #expect(Motion.resolved(MotionIntent.enter, reduceMotion: true) != Motion.enter)
  }

  @Test("CatbirdThemeColors resolves high-contrast flag from CatbirdAccessibilityPolicy")
  func themeColorsReflectHighContrastPolicy() {
    let policyOff = CatbirdAccessibilityPolicy(increaseContrast: false)
    let policyOn = CatbirdAccessibilityPolicy(increaseContrast: true)

    let standardLight = CatbirdThemeColors.resolve(
      colorScheme: .light,
      darkThemeMode: .dim,
      accent: .catbird,
      isHighContrast: policyOff.effectiveIncreaseContrast(systemContrast: .standard)
    )
    let highContrastLight = CatbirdThemeColors.resolve(
      colorScheme: .light,
      darkThemeMode: .dim,
      accent: .catbird,
      isHighContrast: policyOn.effectiveIncreaseContrast(systemContrast: .standard)
    )
    #expect(!standardLight.isHighContrast)
    #expect(highContrastLight.isHighContrast)

    let forcedDarkHighContrast = CatbirdThemeColors.resolve(
      colorScheme: .dark,
      darkThemeMode: .black,
      accent: .catbird,
      isHighContrast: policyOn.effectiveIncreaseContrast(systemContrast: .standard)
    )
    #expect(forcedDarkHighContrast.isDark)
    #expect(forcedDarkHighContrast.isTrueBlack)
    #expect(forcedDarkHighContrast.isHighContrast)
  }

  @Test("Runtime and UIKit motion bridges synchronize with AppSettings and system snapshots")
  @MainActor
  func motionBridgeSynchronizesWithAppSettings() {
    defer {
      CatbirdAccessibilityRuntime.reset()
      #if os(iOS)
      CatbirdUIMotion.resetAccessibilityPolicy()
      #endif
    }

    let settings = AppSettings()
    settings.refreshSystemAccessibility(SystemAccessibilitySnapshot(
      reduceMotion: false,
      prefersCrossfade: false,
      increaseContrast: false,
      boldText: false
    ))

    #expect(settings.accessibilityPolicy == CatbirdAccessibilityPolicy.systemDefault)
    #expect(CatbirdAccessibilityRuntime.currentPolicy == CatbirdAccessibilityPolicy.systemDefault)

    // Enabling system Reduce Motion updates effective flags and bridges.
    settings.refreshSystemAccessibility(SystemAccessibilitySnapshot(
      reduceMotion: true,
      prefersCrossfade: true,
      increaseContrast: true,
      boldText: false
    ))
    #expect(settings.effectiveReduceMotion)
    #expect(settings.effectivePrefersCrossfade)
    #expect(settings.effectiveIncreaseContrast)
    #expect(CatbirdAccessibilityRuntime.currentPolicy.reduceMotion)
    #expect(CatbirdAccessibilityRuntime.currentPolicy.prefersCrossfade)
    #expect(CatbirdAccessibilityRuntime.currentPolicy.increaseContrast)
    #expect(CatbirdAccessibilityRuntime.isReduceMotionEnabled)

    #if os(iOS)
    #expect(CatbirdUIMotion.isReduceMotionEnabled)
    #expect(CatbirdUIMotion.prefersCrossfade)
    #expect(CatbirdUIMotion.timing(.enter, reduceMotion: CatbirdUIMotion.isReduceMotionEnabled).dampingRatio == nil)
    #endif

    // Clearing system flags resets bridge when app toggles are off.
    settings.refreshSystemAccessibility(SystemAccessibilitySnapshot(
      reduceMotion: false,
      prefersCrossfade: false,
      increaseContrast: false,
      boldText: false
    ))
    #expect(!settings.effectiveReduceMotion)
    #expect(!settings.effectiveIncreaseContrast)
    #expect(!CatbirdAccessibilityRuntime.currentPolicy.reduceMotion)

    #if os(iOS)
    // Direct policy bridge update enables UIKit Reduce Motion independently of system flags.
    CatbirdUIMotion.updateAccessibilityPolicy(
      CatbirdAccessibilityPolicy(reduceMotion: true, prefersCrossfade: true, increaseContrast: false)
    )
    #expect(CatbirdUIMotion.isReduceMotionEnabled)
    #expect(CatbirdUIMotion.prefersCrossfade)
    #expect(CatbirdUIMotion.transcriptTiming(reduceMotion: CatbirdUIMotion.isReduceMotionEnabled).dampingRatio == nil)

    CatbirdUIMotion.resetAccessibilityPolicy()
    #expect(CatbirdUIMotion.isReduceMotionEnabled == UIAccessibility.isReduceMotionEnabled)
    #endif
  }
}
