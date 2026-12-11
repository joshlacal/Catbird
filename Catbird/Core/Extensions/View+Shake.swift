import SwiftUI

// A modern shake effect modifier for SwiftUI views
// Adds a more interactive and responsive visual feedback for users
extension View {
    /// Applies a shake animation to a view when triggered
    /// - Parameters:
    ///   - animatableParameter: The parameter to trigger animation when changed
    ///   - intensity: How strong the shake should be (default: 5)
    ///   - cycles: How many times to shake back and forth (default: 4)
    ///   - duration: How long the animation lasts (default: 0.6 seconds)
    ///   - appSettings: App settings to check motion reduction preferences
    @ViewBuilder
    func shake(animatableParameter: Bool, intensity: CGFloat = 5, cycles: CGFloat = 4, duration: CGFloat = 0.6, appSettings: AppSettings) -> some View {
        modifier(ShakeEffect(animating: animatableParameter, intensity: intensity, cycles: cycles, duration: duration, appSettings: appSettings))
    }
}

/// A view modifier that applies a shake animation
struct ShakeEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

    // Animation state
    var animating: Bool
    var intensity: CGFloat
    var cycles: CGFloat
    var duration: CGFloat
    var appSettings: AppSettings
    
    // Animatable binding for smooth transitions
    @State private var animatableParameter: CGFloat = 0

    init(animating: Bool, intensity: CGFloat, cycles: CGFloat, duration: CGFloat, appSettings: AppSettings) {
        self.animating = animating
        self.intensity = intensity
        self.cycles = cycles
        self.duration = duration
        self.appSettings = appSettings
    }
    
    func body(content: Content) -> some View {
        let effectiveReduceMotion = AccessibilityAccommodationPolicy.isEnabled(
            system: systemReduceMotion,
            app: accessibilityPolicy.reduceMotion || appSettings.effectiveReduceMotion
        )
        content
            .offset(x: animatableParameter)
            .onChange(of: animating) { _, newValue in
                guard newValue else { return }
                
                // Skip animation if motion reduction is enabled or shake is disabled
                if effectiveReduceMotion || !appSettings.shakeToUndo {
                    return
                }
                
                Task { @MainActor in
                    Motion.withAnimation(
                        .interactiveSpring(response: duration * 0.3, dampingFraction: 0.6),
                        reduceMotion: effectiveReduceMotion,
                        reducedFallback: nil
                    ) {
                        animatableParameter = intensity * 0.5
                    }
                    
                    try? await Task.sleep(nanoseconds: UInt64(duration * 0.3 * 1_000_000_000))
                    
                    Motion.withAnimation(
                        .bouncy(duration: duration * 0.4, extraBounce: 0.1),
                        reduceMotion: effectiveReduceMotion,
                        reducedFallback: nil
                    ) {
                        animatableParameter = -intensity
                    }
                    
                    try? await Task.sleep(nanoseconds: UInt64(duration * 0.4 * 1_000_000_000))
                    
                    Motion.withAnimation(
                        .interpolatingSpring(mass: 1.0, stiffness: 100, damping: 10),
                        reduceMotion: effectiveReduceMotion,
                        reducedFallback: nil
                    ) {
                        animatableParameter = 0
                    }
                }
            }
    }
}
