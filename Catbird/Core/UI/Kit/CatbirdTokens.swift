//
//  CatbirdTokens.swift
//  Catbird
//
//  Token layer for the Catbird UI kit (docs/execution-plans/2026-11-25-catbird-ui-cohesion.md).
//  Spacing and motion intent come from CatbirdBrand; the radius scale is local
//  (decision 1 in the plan: the tuned feed is the reference, not Brand.radius).
//  Canonical 4pt token scale (Space, Radius, ControlHeight, AvatarSize, Motion).
//

import CatbirdBrand
import SwiftUI

// MARK: - Space

/// 4pt spacing scale sourced from `Brand.space`.
///
/// | name | pt | Brand key |
/// |------|----|-----------|
/// | hairline | 2 | fine |
/// | xs | 4 | s1 |
/// | sm | 8 | s2 |
/// | md | 12 | s3 |
/// | lg | 16 | s4 |
/// | xl | 20 | s5 |
/// | xxl | 24 | s6 |
/// | x3l | 32 | s8 |
/// | x4l | 40 | s10 |
/// | x5l | 48 | s12 |
/// | x6l | 64 | s16 |
enum Space {
  static let hairline = CGFloat(Brand.space.fine)
  static let xs = CGFloat(Brand.space.s1)
  static let sm = CGFloat(Brand.space.s2)
  static let md = CGFloat(Brand.space.s3)
  static let lg = CGFloat(Brand.space.s4)
  static let xl = CGFloat(Brand.space.s5)
  static let xxl = CGFloat(Brand.space.s6)
  static let x3l = CGFloat(Brand.space.s8)
  static let x4l = CGFloat(Brand.space.s10)
  static let x5l = CGFloat(Brand.space.s12)
  static let x6l = CGFloat(Brand.space.s16)

  /// Horizontal screen margin for full-width content.
  static let screenMargin: CGFloat = 16
}

// MARK: - Radius

/// In-app corner radius scale: 4 / 8 / 12 / 16 / 24, always `.continuous`.
enum Radius: CGFloat, CaseIterable, Sendable {
  case xs = 4
  case sm = 8
  case md = 12
  case lg = 16
  case xl = 24

  var value: CGFloat { rawValue }

  /// Continuous rounded rectangle at this radius.
  var shape: RoundedRectangle { RoundedRectangle(cornerRadius: rawValue, style: .continuous) }

  /// Pill shape (continuous).
  static var capsule: Capsule { Capsule(style: .continuous) }

  /// Concentric inner corner radius (`outer - inset`) snapped to the Catbird `4/8/12/16/24` scale
  /// and clamped to `Radius.xs` (`4pt`).
  func concentricInner(inset: CGFloat) -> Radius {
    let target = rawValue - inset
    if target >= Radius.xl.rawValue { return .xl }
    if target >= Radius.lg.rawValue { return .lg }
    if target >= Radius.md.rawValue { return .md }
    if target >= Radius.sm.rawValue { return .sm }
    return .xs
  }

  /// Snaps an arbitrary point radius to the nearest canonical continuous `Radius` token.
  static func nearest(to points: CGFloat) -> Radius {
    allCases.min { abs($0.rawValue - points) < abs($1.rawValue - points) } ?? .md
  }
}

extension View {
  /// Clip to a continuous rounded rectangle from the radius scale.
  func catbirdClip(_ radius: Radius) -> some View {
    clipShape(radius.shape)
  }

  /// Clip to a pill.
  func catbirdClipCapsule() -> some View {
    clipShape(Radius.capsule)
  }
}

#if canImport(UIKit)
import UIKit

extension UIView {
  /// Applies a Catbird continuous corner radius token to this view's layer.
  func applyCatbirdCornerRadius(_ radius: Radius) {
    layer.cornerRadius = radius.value
    layer.cornerCurve = .continuous
  }

  /// Applies a capsule (pill) corner radius (`bounds.height / 2`) with `.continuous` curve.
  func applyCatbirdCapsuleRadius() {
    layer.cornerRadius = bounds.height / 2
    layer.cornerCurve = .continuous
  }

  /// A capsule while the view is short, capped at `maximum` once it grows taller
  /// (for example a composer that expands from one line to several).
  func applyCatbirdCapsuleRadius(maximum: Radius) {
    layer.cornerRadius = min(bounds.height / 2, maximum.value)
    layer.cornerCurve = .continuous
  }
}
#endif

// MARK: - Control sizes

/// Visual control heights. Hit targets are always at least 44pt regardless.
enum ControlHeight {
  static let sm: CGFloat = 32
  static let md: CGFloat = 40
  static let lg: CGFloat = 48
  /// Minimum interactive hit target.
  static let minHitTarget: CGFloat = 44
}

/// Floating input bars along the bottom of a screen (the thread's "Write your
/// reply" prompt and the chat composer) share one side margin and one width cap,
/// so they line up from screen to screen.
enum FloatingBarMetrics {
  /// Space between the bar's glass and each side of its container.
  static let sideMargin = Space.xxl
  /// The widest the bar's glass grows, on iPad and in wide windows.
  static let maximumWidth: CGFloat = 400
}

/// Avatar diameters.
enum AvatarSize {
  static let xs: CGFloat = 24
  static let sm: CGFloat = 32
  static let md: CGFloat = 40
  static let lg: CGFloat = 48
  static let xl: CGFloat = 64
  static let xxl: CGFloat = 96
}

// MARK: - Measure

/// Reading-column measure roles synced with `docs/brand/tokens/Type.pkl` (`v0.2.2`).
enum MeasureRole: CaseIterable, Hashable, Sendable {
  case feed
  case prose
  case form
  case wide
}

/// Font-relative reading-column widths snapped to the 4pt spacing grid (`docs/brand/tokens/Type.pkl` v0.2.2).
///
/// Mirrors `Brand.type.measure` locally (matching `ControlHeight` and `AvatarSize`) until the
/// remote `CatbirdBrand` package pin advances from `0.2.1` to `0.2.2`.
enum Measure {
  struct Spec: Equatable, Sendable {
    let targetEm: CGFloat
    let rowChromePt: CGFloat
    let minPt: CGFloat
    let maxPt: CGFloat
  }

  /// Line-length compensation in em for non-normal line spacing (`<= 0.85` tight -> `-1.5`,
  /// `>= 1.2` relaxed -> `+1.5`, normal -> `0`).
  static let lineSpacingEmDelta: CGFloat = 1.5
  static let tightLineSpacingThreshold: CGFloat = 0.85
  static let relaxedLineSpacingThreshold: CGFloat = 1.2

  static let feed = Spec(targetEm: 30.5, rowChromePt: 78, minPt: 520, maxPt: 740)
  static let prose = Spec(targetEm: 31.0, rowChromePt: 32, minPt: 480, maxPt: 680)
  static let form = Spec(targetEm: 27.5, rowChromePt: 32, minPt: 440, maxPt: 560)
  static let wide = Spec(targetEm: 40.5, rowChromePt: 32, minPt: 720, maxPt: 800)

  static func spec(for role: MeasureRole) -> Spec {
    switch role {
    case .feed: return feed
    case .prose: return prose
    case .form: return form
    case .wide: return wide
    }
  }

  /// Pure deterministic column width in points, clamped to `[minPt, maxPt]` and rounded to the
  /// 4pt grid: `round4(clamp(bodyPt * (targetEm + lineDelta) + rowChromePt, minPt, maxPt))`.
  static func width(
    for role: MeasureRole,
    bodyPointSize: CGFloat,
    lineSpacingMultiplier: CGFloat = 1.0
  ) -> CGFloat {
    let spec = spec(for: role)
    let lineDelta: CGFloat
    if lineSpacingMultiplier <= tightLineSpacingThreshold {
      lineDelta = -lineSpacingEmDelta
    } else if lineSpacingMultiplier >= relaxedLineSpacingThreshold {
      lineDelta = lineSpacingEmDelta
    } else {
      lineDelta = 0
    }
    let raw = bodyPointSize * (spec.targetEm + lineDelta) + spec.rowChromePt
    let clamped = min(spec.maxPt, max(spec.minPt, raw))
    return roundTo4pt(clamped)
  }

  /// Resolves the measure width from live `FontManager` typography settings and an optional
  /// content size category.
  static func width(
    for role: MeasureRole,
    fontManager: FontManager,
    contentSizeCategory: CrossPlatformContentSizeCategory? = nil
  ) -> CGFloat {
    let bodyPointSize = fontManager.effectiveBodyPointSize(for: contentSizeCategory)
    let lineSpacingMultiplier = fontManager.activeTypographySnapshot.lineSpacingMultiplier
    return width(
      for: role,
      bodyPointSize: bodyPointSize,
      lineSpacingMultiplier: lineSpacingMultiplier
    )
  }

  /// Resolves the measure width from live `FontManager` settings and a SwiftUI `DynamicTypeSize`.
  static func width(
    for role: MeasureRole,
    fontManager: FontManager,
    dynamicTypeSize: DynamicTypeSize
  ) -> CGFloat {
    width(
      for: role,
      fontManager: fontManager,
      contentSizeCategory: CrossPlatformContentSizeCategory(from: dynamicTypeSize)
    )
  }

  #if os(iOS)
  /// Resolves the measure width from live `FontManager` settings and a UIKit `UIContentSizeCategory`.
  static func width(
    for role: MeasureRole,
    fontManager: FontManager,
    contentSize: UIContentSizeCategory
  ) -> CGFloat {
    width(
      for: role,
      fontManager: fontManager,
      contentSizeCategory: CrossPlatformContentSizeCategory(from: contentSize)
    )
  }
  #endif

  private static func roundTo4pt(_ value: CGFloat) -> CGFloat {
    (value / Space.xs).rounded() * Space.xs
  }
}

private struct CatbirdMeasureModifier: ViewModifier {
  @Environment(\.fontManager) private var environmentFontManager
  @Environment(AppState.self) private var appState: AppState?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  #if !os(macOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  #endif

  let role: MeasureRole
  let alignment: HorizontalAlignment

  private var resolvedFontManager: FontManager {
    if environmentFontManager !== FontManager.environmentDefault {
      return environmentFontManager
    }
    return appState?.fontManager ?? environmentFontManager
  }

  private var isConstrained: Bool {
    #if os(macOS)
    return true
    #else
    return horizontalSizeClass == .regular
    #endif
  }

  private var resolvedContentSizeCategory: CrossPlatformContentSizeCategory {
    #if DEBUG
    if let overridden = FontManager.overrideCrossPlatformContentSizeCategory {
      return overridden
    }
    #endif
    return CrossPlatformContentSizeCategory(from: dynamicTypeSize)
  }

  private var resolvedMaxWidth: CGFloat {
    guard isConstrained else { return .infinity }
    return Measure.width(
      for: role,
      fontManager: resolvedFontManager,
      contentSizeCategory: resolvedContentSizeCategory
    )
  }

  func body(content: Content) -> some View {
    let frameAlignment = Alignment(horizontal: alignment, vertical: .center)
    content
      .frame(maxWidth: resolvedMaxWidth, alignment: frameAlignment)
      .frame(maxWidth: .infinity, alignment: frameAlignment)
  }
}

extension View {
  /// Constrains content to a font-relative Catbird reading measure (`Measure.width(for:...)`) in
  /// regular horizontal size classes on iOS and always on macOS, while remaining unconstrained in
  /// compact iOS size classes. Centered inside `.frame(maxWidth: .infinity)` by default.
  func catbirdMeasure(
    _ role: MeasureRole = .feed,
    alignment: HorizontalAlignment = .center
  ) -> some View {
    modifier(CatbirdMeasureModifier(role: role, alignment: alignment))
  }
}

// MARK: - Motion

/// Semantic motion intents aligned with `docs/brand/05-motion.md`.
enum MotionIntent: CaseIterable, Sendable {
  case instant
  case enter
  case exit
  case emphasis
  case gesture

  /// Native animation curve respecting Reduce Motion (`docs/brand/05-motion.md §Reduce Motion`:
  /// springs flatten to gentle non-overshooting linear/easeOut crossfades rather than bouncing).
  func animation(reduceMotion: Bool) -> Animation {
    if reduceMotion {
      switch self {
      case .instant, .gesture:
        return .linear(duration: 0.15)
      case .enter:
        return .easeOut(duration: 0.22)
      case .exit:
        return .easeOut(duration: 0.18)
      case .emphasis:
        return .easeOut(duration: 0.20)
      }
    }
    switch self {
    case .instant: return Motion.instant
    case .enter: return Motion.enter
    case .exit: return Motion.exit
    case .emphasis: return Motion.emphasis
    case .gesture: return Motion.gesture
    }
  }
}

/// Motion intents.
///
/// Source: `Brand.motion.<intent>.iosSwiftUI`. Those bindings are strings
/// (e.g. `.spring(response: 0.35, dampingFraction: 0.85)`), so they are
/// hand-mapped here and must be kept in sync with `docs/brand/05-motion.md`.
/// `gesture` is "runtime configured" in the spec; mapped to an interactive spring.
enum Motion {
  /// `.smooth(duration: 0.15)`
  static let instant: Animation = .smooth(duration: 0.15)
  /// `.spring(response: 0.35, dampingFraction: 0.85)`
  static let enter: Animation = .spring(response: 0.35, dampingFraction: 0.85)
  /// `.easeOut(duration: 0.22)`
  static let exit: Animation = .easeOut(duration: 0.22)
  /// `.spring(response: 0.4, dampingFraction: 0.65)`
  static let emphasis: Animation = .spring(response: 0.4, dampingFraction: 0.65)
  /// Interactive spring for drag-tracking.
  static let gesture: Animation = .interactiveSpring()
  /// Gentle non-overshooting fallback curve used when Reduce Motion flattens springs.
  static let reducedCrossfade: Animation = .easeOut(duration: 0.15)

  /// Resolve an animation under Reduce Motion.
  /// Per `docs/brand/05-motion.md`, springs flatten to a gentle crossfade (`reducedCrossfade`)
  /// by default; pass `reducedFallback: nil` when motion should be omitted completely.
  static func resolved(
    _ animation: Animation,
    reduceMotion: Bool,
    reducedFallback: Animation? = Motion.reducedCrossfade
  ) -> Animation? {
    reduceMotion ? reducedFallback : animation
  }

  /// Resolve a semantic motion intent under Reduce Motion.
  static func resolved(_ intent: MotionIntent, reduceMotion: Bool) -> Animation {
    intent.animation(reduceMotion: reduceMotion)
  }

  /// `withAnimation` that honors Reduce Motion semantics.
  static func withAnimation<Result>(
    _ animation: Animation,
    reduceMotion: Bool,
    reducedFallback: Animation? = Motion.reducedCrossfade,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try SwiftUI.withAnimation(
      resolved(animation, reduceMotion: reduceMotion, reducedFallback: reducedFallback),
      body
    )
  }

  /// `withAnimation` for a semantic motion intent.
  static func withAnimation<Result>(
    _ intent: MotionIntent,
    reduceMotion: Bool,
    _ body: () throws -> Result
  ) rethrows -> Result {
    try SwiftUI.withAnimation(intent.animation(reduceMotion: reduceMotion), body)
  }

  /// Resolve a transition under Reduce Motion and Prefer Crossfade semantics.
  static func resolvedTransition(
    _ transition: AnyTransition,
    reduceMotion: Bool,
    prefersCrossfade: Bool
  ) -> AnyTransition {
    guard reduceMotion else { return transition }
    return prefersCrossfade ? .opacity : .identity
  }

  /// Resolve whether an indefinite symbol effect (such as `.pulse`) should be active under Reduce Motion.
  static func isSymbolEffectActive(_ isActive: Bool = true, reduceMotion: Bool) -> Bool {
    reduceMotion ? false : isActive
  }

  /// Resolve whether a discrete symbol bounce should animate under Reduce Motion.
  static func shouldAnimateSymbolBounce(reduceMotion: Bool) -> Bool {
    !reduceMotion
  }

  /// Resolve whether `.contentTransition(.symbolEffect(.replace))` should be used under Reduce Motion.
  static func shouldUseSymbolReplaceTransition(
    isEnabled: Bool = true,
    reduceMotion: Bool
  ) -> Bool {
    isEnabled && !reduceMotion
  }

  /// Resolve whether a shimmer placeholder should run its continuous sweep animation.
  static func isShimmerAnimating(reduceMotion: Bool) -> Bool {
    !reduceMotion
  }
}

private struct CatbirdAnimationModifier<V: Equatable>: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  let animation: Animation
  let reducedFallback: Animation?
  let value: V

  func body(content: Content) -> some View {
    let effectiveReduceMotion = AccessibilityAccommodationPolicy.isEnabled(
      system: systemReduceMotion,
      app: accessibilityPolicy.reduceMotion
    )
    content.animation(
      Motion.resolved(
        animation,
        reduceMotion: effectiveReduceMotion,
        reducedFallback: reducedFallback
      ),
      value: value
    )
  }
}

private struct CatbirdMotionIntentModifier<V: Equatable>: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  let intent: MotionIntent
  let value: V

  func body(content: Content) -> some View {
    let effectiveReduceMotion = AccessibilityAccommodationPolicy.isEnabled(
      system: systemReduceMotion,
      app: accessibilityPolicy.reduceMotion
    )
    content.animation(intent.animation(reduceMotion: effectiveReduceMotion), value: value)
  }
}

private struct CatbirdTransitionModifier: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  let transition: AnyTransition

  func body(content: Content) -> some View {
    let effectiveReduceMotion = AccessibilityAccommodationPolicy.isEnabled(
      system: systemReduceMotion,
      app: accessibilityPolicy.reduceMotion
    )
    let effectivePrefersCrossfade = accessibilityPolicy.effectivePrefersCrossfade(
      systemReduceMotion: systemReduceMotion
    )
    content.transition(
      Motion.resolvedTransition(
        transition,
        reduceMotion: effectiveReduceMotion,
        prefersCrossfade: effectivePrefersCrossfade
      )
    )
  }
}

private struct CatbirdSymbolPulseModifier: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  let options: SymbolEffectOptions
  let isActive: Bool

  func body(content: Content) -> some View {
    let effectiveReduceMotion = accessibilityPolicy.effectiveReduceMotion(
      systemReduceMotion: systemReduceMotion
    )
    content.symbolEffect(
      .pulse,
      options: options,
      isActive: Motion.isSymbolEffectActive(isActive, reduceMotion: effectiveReduceMotion)
    )
  }
}

private struct CatbirdSymbolBounceModifier<V: Equatable>: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  let options: SymbolEffectOptions
  let value: V

  @ViewBuilder
  func body(content: Content) -> some View {
    let effectiveReduceMotion = accessibilityPolicy.effectiveReduceMotion(
      systemReduceMotion: systemReduceMotion
    )
    if Motion.shouldAnimateSymbolBounce(reduceMotion: effectiveReduceMotion) {
      content.symbolEffect(.bounce, options: options, value: value)
    } else {
      content
    }
  }
}

private struct CatbirdSymbolReplaceModifier: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  let isEnabled: Bool

  func body(content: Content) -> some View {
    let effectiveReduceMotion = accessibilityPolicy.effectiveReduceMotion(
      systemReduceMotion: systemReduceMotion
    )
    let useReplace = Motion.shouldUseSymbolReplaceTransition(
      isEnabled: isEnabled,
      reduceMotion: effectiveReduceMotion
    )
    content.contentTransition(useReplace ? .symbolEffect(.replace) : .identity)
  }
}

private struct CatbirdShimmerModifier: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @State private var isAnimating = false

  func body(content: Content) -> some View {
    let effectiveReduceMotion = accessibilityPolicy.effectiveReduceMotion(
      systemReduceMotion: systemReduceMotion
    )
    let shouldAnimate = Motion.isShimmerAnimating(reduceMotion: effectiveReduceMotion)

    content
      .overlay {
        if shouldAnimate {
          GeometryReader { geometry in
            LinearGradient(
              colors: [
                Color.white.opacity(0),
                Color.white.opacity(0.25),
                Color.white.opacity(0)
              ],
              startPoint: .leading,
              endPoint: .trailing
            )
            .frame(width: geometry.size.width * 1.5)
            .offset(
              x: isAnimating
                ? geometry.size.width * 1.5
                : -geometry.size.width * 1.5
            )
            .animation(
              .easeInOut(duration: 1.5).repeatForever(autoreverses: false),
              value: isAnimating
            )
          }
          .allowsHitTesting(false)
        } else {
          Color.white.opacity(0.12)
            .allowsHitTesting(false)
        }
      }
      .clipped()
      .onAppear {
        isAnimating = shouldAnimate
      }
      .onChange(of: shouldAnimate) { _, allowed in
        isAnimating = allowed
      }
  }
}

extension View {
  /// `.animation(_:value:)` that respects Reduce Motion (flattening springs to a gentle crossfade by default).
  func catbirdAnimation<V: Equatable>(
    _ animation: Animation = Motion.enter,
    reducedFallback: Animation? = Motion.reducedCrossfade,
    value: V
  ) -> some View {
    modifier(
      CatbirdAnimationModifier(animation: animation, reducedFallback: reducedFallback, value: value)
    )
  }

  /// `.animation(_:value:)` for a semantic `MotionIntent` that flattens springs under Reduce Motion.
  func catbirdAnimation<V: Equatable>(_ intent: MotionIntent, value: V) -> some View {
    modifier(CatbirdMotionIntentModifier(intent: intent, value: value))
  }

  /// `.transition(_:)` that honors Reduce Motion and Prefer Crossfade from system and in-app policy.
  func catbirdTransition(_ transition: AnyTransition) -> some View {
    modifier(CatbirdTransitionModifier(transition: transition))
  }

  /// `.symbolEffect(.pulse, ...)` that sets `isActive` to `false` when effective Reduce Motion is enabled.
  func catbirdSymbolPulse(
    options: SymbolEffectOptions = .default,
    isActive: Bool = true
  ) -> some View {
    modifier(CatbirdSymbolPulseModifier(options: options, isActive: isActive))
  }

  /// Discrete `.symbolEffect(.bounce, ...)` that suppresses motion when effective Reduce Motion is enabled.
  func catbirdSymbolBounce<V: Equatable>(
    options: SymbolEffectOptions = .default,
    value: V
  ) -> some View {
    modifier(CatbirdSymbolBounceModifier(options: options, value: value))
  }

  /// `.contentTransition(.symbolEffect(.replace))` that falls back to `.identity` under Reduce Motion.
  func catbirdSymbolReplace(isEnabled: Bool = true) -> some View {
    modifier(CatbirdSymbolReplaceModifier(isEnabled: isEnabled))
  }

  /// Shimmer placeholder overlay that renders a static highlight under Reduce Motion
  /// and runs the sweep animation only when motion is allowed.
  func catbirdShimmer() -> some View {
    modifier(CatbirdShimmerModifier())
  }
}

// MARK: - Elevation

/// Surface elevation. Subtle shadows in Light/Dim; suppressed on OLED True Black per `docs/brand/06-materials.md`.
enum Elevation: CaseIterable, Sendable {
  case flat
  case raised
  case floating

  fileprivate var metrics: (opacityFactor: Double, radius: CGFloat, y: CGFloat) {
    switch self {
    case .flat: return (0, 0, 0)
    case .raised: return (0.45, 4, 1)
    case .floating: return (0.90, 16, 6)
    }
  }
}

private struct CatbirdElevationModifier: ViewModifier {
  @Environment(\.catbirdTheme) private var theme
  let elevation: Elevation

  func body(content: Content) -> some View {
    let m = elevation.metrics
    let color: Color =
      (elevation == .flat || theme.isTrueBlack)
      ? .clear
      : theme.shadowColor().opacity(m.opacityFactor)
    content.shadow(color: color, radius: m.radius, x: 0, y: m.y)
  }
}

extension View {
  /// Apply a theme-aware token elevation shadow (suppressed in True Black OLED mode).
  func catbirdElevation(_ elevation: Elevation) -> some View {
    modifier(CatbirdElevationModifier(elevation: elevation))
  }
}

// MARK: - Glow

/// Accent light around an active surface (a selected tile or chip). It reads as
/// "lit" on blurred and glass backgrounds where a fill would wash out, and it stays
/// visible on OLED True Black, where drop shadows are suppressed.
enum Glow: CaseIterable, Sendable {
  case active

  fileprivate var metrics: (opacity: Double, radius: CGFloat, y: CGFloat) {
    switch self {
    case .active: return (0.45, 14, 3)
    }
  }
}

private struct CatbirdGlowModifier: ViewModifier {
  @Environment(\.catbirdTheme) private var theme
  let glow: Glow
  let isActive: Bool

  func body(content: Content) -> some View {
    let m = glow.metrics
    content.shadow(
      color: isActive ? theme.accentChrome.opacity(m.opacity) : .clear,
      radius: m.radius,
      x: 0,
      y: m.y
    )
  }
}

extension View {
  /// Apply a theme-accent glow; pass `isActive: false` to keep the view identity while unlit.
  func catbirdGlow(_ glow: Glow = .active, isActive: Bool = true) -> some View {
    modifier(CatbirdGlowModifier(glow: glow, isActive: isActive))
  }

  /// Apply a semantic reaction glow (e.g. coral-red Like or emerald-green Repost) over dark glass.
  func catbirdReactionGlow(color: Color, isActive: Bool) -> some View {
    let metrics = Glow.active.metrics
    return shadow(
      color: isActive ? color.opacity(metrics.opacity) : .clear,
      radius: metrics.radius,
      x: 0,
      y: metrics.y
    )
  }
}

// MARK: - Cinema Scrims & Media Overlay Tokens

/// Canonical dark-cinema backdrop, atmospheric scrims, and ink tokens for full-screen media players.
enum CatbirdScrim {
  /// True full-bleed dark cinema backdrop behind video frames.
  static let backdrop = Color.black

  /// Subtle downward dark atmospheric scrim behind floating top navigation controls.
  static let topGradient = LinearGradient(
    colors: [
      Color.black.opacity(0.75),
      Color.black.opacity(0.28),
      Color.clear
    ],
    startPoint: .top,
    endPoint: .bottom
  )

  /// Gentle upward dark atmospheric scrim keeping lower video metadata and controls legible.
  static let bottomGradient = LinearGradient(
    colors: [
      Color.clear,
      Color.black.opacity(0.28),
      Color.black.opacity(0.88)
    ],
    startPoint: .center,
    endPoint: .bottom
  )

  /// Soft translucent dark backdrop behind expanded inline captions.
  static let captionBackdrop = Color.black.opacity(0.50)

  /// Translucent dark card surface for playback loading and error overlays.
  static let statusBackdrop = Color.black.opacity(0.68)

  /// Crisp white primary ink over dark cinema media.
  static let inkPrimary = Color.white

  /// Muted translucent white secondary ink for handles and subtitles over media.
  static let inkSecondary = Color.white.opacity(0.82)

  /// Subtle translucent white ink for empty-state glyphs and placeholders over media.
  static let inkMuted = Color.white.opacity(0.60)

  /// Scrubber inactive track fill over dark video.
  static let scrubberTrack = Color.white.opacity(0.25)

  /// Scrubber buffered range fill over dark video.
  static let scrubberBuffered = Color.white.opacity(0.45)

  /// Scrubber active elapsed fill and thumb over dark video.
  static let scrubberFill = Color.white
}

// MARK: - Invite Pass Sky Palette

/// Canonical atmospheric sky palettes and contrast-locked QR plate tokens for
/// `CatbirdQRPassCard` (`InviteFriendsView` and `StarterPackQRCodeCard`).
/// All ink/background pairs maintain >= 7:1 contrast across Light, Dim, and OLED True Black exports.
enum CatbirdInvitePalette {
  struct Entry: Sendable {
    let gradientColors: [Color]
    let isDark: Bool
    let inkPrimary: Color
    let inkSecondary: Color
    let border: Color
    let avatarPlaceholderFill: Color
    let avatarRing: Color
    let qrBackground: Color
    let qrForeground: Color
    let qrPlateBorder: Color
  }

  private static let lightInkPrimary = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 1.0)
  private static let lightInkSecondary = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 0.78)
  private static let lightBorder = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 0.12)
  private static let lightAvatarPlaceholder = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.45)
  private static let lightAvatarRing = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.80)

  private static let darkInkPrimary = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1.0)
  private static let darkInkSecondary = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.86)
  private static let darkBorder = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.22)
  private static let darkAvatarPlaceholder = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.20)
  private static let darkAvatarRing = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 0.32)

  /// Locked pure light QR backing plate and pure black modules (21:1 contrast).
  static let qrBackground = Color(.sRGB, red: 1.0, green: 1.0, blue: 1.0, opacity: 1.0)
  static let qrForeground = Color(.sRGB, red: 0.0, green: 0.0, blue: 0.0, opacity: 1.0)
  static let qrPlateBorder = Color(.sRGB, red: 0.043, green: 0.051, blue: 0.071, opacity: 0.10)

  /// Dawn rose sky.
  static let dawn = Entry(
    gradientColors: [
      Color(.sRGB, red: 1.0, green: 0.90, blue: 0.90, opacity: 1.0),
      Color(.sRGB, red: 0.98, green: 0.74, blue: 0.74, opacity: 1.0)
    ],
    isDark: false,
    inkPrimary: lightInkPrimary,
    inkSecondary: lightInkSecondary,
    border: lightBorder,
    avatarPlaceholderFill: lightAvatarPlaceholder,
    avatarRing: lightAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Sunlight amber sky.
  static let sunlight = Entry(
    gradientColors: [
      Color(.sRGB, red: 1.0, green: 0.95, blue: 0.78, opacity: 1.0),
      Color(.sRGB, red: 1.0, green: 0.80, blue: 0.44, opacity: 1.0)
    ],
    isDark: false,
    inkPrimary: lightInkPrimary,
    inkSecondary: lightInkSecondary,
    border: lightBorder,
    avatarPlaceholderFill: lightAvatarPlaceholder,
    avatarRing: lightAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Day cerulean sky.
  static let day = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.86, green: 0.94, blue: 1.0, opacity: 1.0),
      Color(.sRGB, red: 0.62, green: 0.82, blue: 0.99, opacity: 1.0)
    ],
    isDark: false,
    inkPrimary: lightInkPrimary,
    inkSecondary: lightInkSecondary,
    border: lightBorder,
    avatarPlaceholderFill: lightAvatarPlaceholder,
    avatarRing: lightAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Dusk plum-sunset sky.
  static let dusk = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.56, green: 0.21, blue: 0.27, opacity: 1.0),
      Color(.sRGB, red: 0.31, green: 0.14, blue: 0.44, opacity: 1.0)
    ],
    isDark: true,
    inkPrimary: darkInkPrimary,
    inkSecondary: darkInkSecondary,
    border: darkBorder,
    avatarPlaceholderFill: darkAvatarPlaceholder,
    avatarRing: darkAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Twilight indigo sky.
  static let twilight = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.24, green: 0.17, blue: 0.48, opacity: 1.0),
      Color(.sRGB, red: 0.11, green: 0.12, blue: 0.32, opacity: 1.0)
    ],
    isDark: true,
    inkPrimary: darkInkPrimary,
    inkSecondary: darkInkSecondary,
    border: darkBorder,
    avatarPlaceholderFill: darkAvatarPlaceholder,
    avatarRing: darkAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )

  /// Night slate sky.
  static let night = Entry(
    gradientColors: [
      Color(.sRGB, red: 0.14, green: 0.17, blue: 0.24, opacity: 1.0),
      Color(.sRGB, red: 0.07, green: 0.08, blue: 0.13, opacity: 1.0)
    ],
    isDark: true,
    inkPrimary: darkInkPrimary,
    inkSecondary: darkInkSecondary,
    border: darkBorder,
    avatarPlaceholderFill: darkAvatarPlaceholder,
    avatarRing: darkAvatarRing,
    qrBackground: qrBackground,
    qrForeground: qrForeground,
    qrPlateBorder: qrPlateBorder
  )
}

// MARK: - Brand gradient

/// 135° gradient derived from the active accent palette (`docs/brand/02-color.md`),
/// computed in sRGB so both stops preserve `onAccent` contrast (>= 3.0:1 normal, >= 4.5:1 High Contrast).
/// Use sparingly: hero buttons, brand moments (`CatbirdButtonKind.brand`).
enum BrandGradient {
  static let startPoint = UnitPoint.topLeading
  static let endPoint = UnitPoint.bottomTrailing

  /// True when the palette's gradient start and partner are identical in `scheme`
  /// (common in Dark mode), so callers can render a solid fill without 1-LSB gradient dithering.
  static func isSolid(for option: AccentColorOption, scheme: ColorScheme) -> Bool {
    let entry = CatbirdThemePaletteTable.accents[option.ordinal]
    return scheme == .dark ? entry.isSolidDark : entry.isSolidLight
  }

  /// Start and end sRGB stops for an accent palette, guaranteed to keep `onAccent` legible
  /// (>= 3.0:1 normal, >= 4.5:1 High Contrast) across the full button surface.
  static func srgbStops(
    for option: AccentColorOption,
    scheme: ColorScheme,
    isHighContrast: Bool = false
  ) -> (start: CatbirdSRGBColor, end: CatbirdSRGBColor) {
    let entry = CatbirdThemePaletteTable.accents[option.ordinal]
    if scheme == .dark {
      return isHighContrast ? entry.gradDarkHCStopsSRGB : entry.gradDarkStopsSRGB
    }
    return isHighContrast ? entry.gradLightHCStopsSRGB : entry.gradLightStopsSRGB
  }

  /// Start and end colours for an accent palette in sRGB.
  static func colors(
    for option: AccentColorOption,
    scheme: ColorScheme,
    isHighContrast: Bool = false
  ) -> (start: Color, end: Color) {
    let entry = CatbirdThemePaletteTable.accents[option.ordinal]
    if scheme == .dark {
      return isHighContrast ? entry.gradDarkHCColors : entry.gradDarkColors
    }
    return isHighContrast ? entry.gradLightHCColors : entry.gradLightColors
  }

  /// Gradient for an explicit resolved `CatbirdThemeColors`.
  static func current(theme: CatbirdThemeColors) -> LinearGradient {
    theme.brandLinearGradient
  }

  /// Gradient for the active theme accent.
  static func current(themeManager: ThemeManager?, scheme: ColorScheme = .light) -> LinearGradient {
    guard let themeManager else { return fallback }
    let effective = themeManager.effectiveColorScheme(for: scheme)
    let entry = CatbirdThemePaletteTable.accents[themeManager.currentAccentColor.ordinal]
    return effective == .dark ? entry.gradDarkLinear : entry.gradLightLinear
  }

  /// Environment-free fallback: accent colour to a lighter tint of itself.
  static let fallback: LinearGradient = CatbirdThemePaletteTable.accents[AccentColorOption.catbird.ordinal].gradLightLinear
}

/// Fills its frame with the brand gradient for the active theme.
struct BrandGradientFill: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Rectangle().fill(BrandGradient.current(theme: theme))
  }
}

#Preview("Tokens") {
  VStack(alignment: .leading, spacing: Space.md) {
    ForEach(Radius.allCases, id: \.self) { r in
      r.shape.fill(Color.accentColor.opacity(0.2)).frame(height: 32)
        .overlay(Text("Radius \(Int(r.value))").appFont(AppTextRole.caption))
    }
    BrandGradientFill().frame(height: 48).catbirdClip(.lg)
  }
  .padding(Space.screenMargin)
}
