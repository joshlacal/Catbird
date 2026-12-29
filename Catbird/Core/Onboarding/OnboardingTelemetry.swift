import Foundation
import OSLog

/// Privacy-preserving `os_signpost` instrumentation and platform-disciplined haptics for Catbird Onboarding.
/// Never records raw DIDs, handles, or picked/quieted cluster IDs.
public enum OnboardingTelemetry {
  public static let signposter = OSSignposter(subsystem: "blue.catbird.app", category: "Onboarding")
  private static let logger = Logger(subsystem: "blue.catbird.app", category: "Onboarding")

  public static func emitSheetPresented(isWarmStart: Bool) {
    signposter.emitEvent("Onboarding.SheetPresented", "warmStart=\(isWarmStart ? 1 : 0)")
  }

  public static func beginWarmBundleInterval() -> OSSignpostIntervalState {
    signposter.beginInterval("Onboarding.WarmBundleReady")
  }

  public static func endWarmBundleInterval(
    _ state: OSSignpostIntervalState,
    elapsedMs: Double,
    clusterCount: Int
  ) {
    signposter.endInterval("Onboarding.WarmBundleReady", state, "clusters=\(clusterCount)")
    #if DEBUG
    if elapsedMs > 500.0 {
      logger.debug("WarmBundleReady exceeded 500ms p95 target: \(elapsedMs, format: .fixed(precision: 1))ms")
    } else {
      logger.debug("WarmBundleReady met <500ms budget: \(elapsedMs, format: .fixed(precision: 1))ms")
    }
    #endif
  }

  public static func beginVDSPRerankInterval() -> OSSignpostIntervalState {
    signposter.beginInterval("Onboarding.VDSPRerank")
  }

  public static func endVDSPRerankInterval(
    _ state: OSSignpostIntervalState,
    elapsedMs: Double,
    candidateCount: Int
  ) {
    signposter.endInterval("Onboarding.VDSPRerank", state, "candidates=\(candidateCount)")
    #if DEBUG
    if elapsedMs > 2.0 {
      logger.debug("VDSPRerank exceeded 2ms target: \(elapsedMs, format: .fixed(precision: 2))ms")
    } else {
      logger.debug("VDSPRerank met <2ms budget: \(elapsedMs, format: .fixed(precision: 2))ms")
    }
    #endif
  }

  public static func emitPrimerCompleted(skipped: Bool) {
    signposter.emitEvent("Onboarding.PrimerCompleted", "skipped=\(skipped ? 1 : 0)")
  }

  public static func emitProfileIdentityCompleted(
    skipped: Bool,
    setDisplayName: Bool,
    setBio: Bool,
    setAvatar: Bool
  ) {
    signposter.emitEvent(
      "Onboarding.ProfileIdentityCompleted",
      "skipped=\(skipped ? 1 : 0) name=\(setDisplayName ? 1 : 0) bio=\(setBio ? 1 : 0) avatar=\(setAvatar ? 1 : 0)"
    )
  }

  public static func emitCalibrationCommitted(batchCount: Int, skipped: Bool) {
    signposter.emitEvent(
      "Onboarding.CalibrationCommitted",
      "batches=\(batchCount) skipped=\(skipped ? 1 : 0)"
    )
  }

  public static func emitFirstTimelineInteraction() {
    signposter.emitEvent("Onboarding.FirstTimelineInteraction")
  }
}

/// Enforces `docs/brand/01-dna.md` §7: tactile haptics on iOS, 100% silent on macOS (never `NSSound.beep()`).
@MainActor
public enum OnboardingHaptics {
  public static func selection() {
    #if os(iOS)
    PlatformHaptics.selection()
    #endif
  }

  public static func lightImpact() {
    #if os(iOS)
    PlatformHaptics.impact(.light)
    #endif
  }

  public static func success() {
    #if os(iOS)
    PlatformHaptics.notification(.success)
    #endif
  }
}
