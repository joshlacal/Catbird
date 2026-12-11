import SwiftUI
import Foundation

/// Manager for handling motion reduction and animation preferences
@available(*, deprecated, message: "Use Motion, .catbirdAnimation, .catbirdTransition, and CatbirdAccessibilityPolicy instead.")
struct MotionManager {
    
    /// Check if motion should be reduced based on user settings
    static func shouldReduceMotion(appSettings: AppSettings) -> Bool {
        return appSettings.effectiveReduceMotion
    }
    
    /// Check if crossfade transitions should be preferred
    static func shouldUseCrossfade(appSettings: AppSettings) -> Bool {
        return appSettings.effectiveReduceMotion && appSettings.effectivePrefersCrossfade
    }
    
    /// Get appropriate animation for user preferences
    static func animation(for appSettings: AppSettings, default defaultAnimation: Animation = .easeInOut(duration: 0.3)) -> Animation? {
        Motion.resolved(
            defaultAnimation,
            reduceMotion: shouldReduceMotion(appSettings: appSettings),
            reducedFallback: nil
        )
    }
    
    /// Get appropriate spring animation for user preferences
    static func springAnimation(for appSettings: AppSettings, duration: Double = 0.3, bounce: Double = 0.0) -> Animation? {
        Motion.resolved(
            .spring(duration: duration, bounce: bounce),
            reduceMotion: shouldReduceMotion(appSettings: appSettings),
            reducedFallback: nil
        )
    }
    
    /// Get appropriate transition for user preferences
    static func transition(for appSettings: AppSettings, default defaultTransition: AnyTransition = .opacity) -> AnyTransition {
        Motion.resolvedTransition(
            defaultTransition,
            reduceMotion: shouldReduceMotion(appSettings: appSettings),
            prefersCrossfade: shouldUseCrossfade(appSettings: appSettings)
        )
    }
    
    /// Execute animation block only if motion is allowed
    static func withAnimation<Result>(
        for appSettings: AppSettings,
        animation: Animation? = .easeInOut(duration: 0.3),
        _ body: () throws -> Result
    ) rethrows -> Result {
        guard let animation else {
            return try body()
        }
        return try Motion.withAnimation(
            animation,
            reduceMotion: shouldReduceMotion(appSettings: appSettings),
            reducedFallback: nil,
            body
        )
    }
    
    /// Execute spring animation block only if motion is allowed
    static func withSpringAnimation<Result>(
        for appSettings: AppSettings,
        duration: Double = 0.3,
        bounce: Double = 0.0,
        _ body: () throws -> Result
    ) rethrows -> Result {
        try Motion.withAnimation(
            .spring(duration: duration, bounce: bounce),
            reduceMotion: shouldReduceMotion(appSettings: appSettings),
            reducedFallback: nil,
            body
        )
    }
}

/// View modifier for applying motion-aware animations
@available(*, deprecated, message: "Use .catbirdAnimation(_:reducedFallback:value:) instead.")
struct MotionAwareAnimation<V: Equatable>: ViewModifier {
    let appSettings: AppSettings
    let animation: Animation
    let value: V
    
    func body(content: Content) -> some View {
        content.catbirdAnimation(
            animation,
            reducedFallback: nil,
            value: value
        )
    }
}

/// View modifier for applying motion-aware transitions
@available(*, deprecated, message: "Use .catbirdTransition(_:) instead.")
struct MotionAwareTransition: ViewModifier {
    let appSettings: AppSettings
    let transition: AnyTransition
    
    func body(content: Content) -> some View {
        content.transition(MotionManager.transition(for: appSettings, default: transition))
    }
}

/// Extensions for easier usage
extension View {
    /// Apply animation only if motion reduction is disabled
    @available(*, deprecated, message: "Use .catbirdAnimation(_:reducedFallback:value:) instead.")
    func motionAwareAnimation<V: Equatable>(
        _ animation: Animation,
        value: V,
        appSettings: AppSettings
    ) -> some View {
        modifier(MotionAwareAnimation(appSettings: appSettings, animation: animation, value: value))
    }
    
    /// Apply transition based on motion preferences
    @available(*, deprecated, message: "Use .catbirdTransition(_:) instead.")
    func motionAwareTransition(
        _ transition: AnyTransition,
        appSettings: AppSettings
    ) -> some View {
        modifier(MotionAwareTransition(appSettings: appSettings, transition: transition))
    }
}
