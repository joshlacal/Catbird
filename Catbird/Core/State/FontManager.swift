import SwiftUI
import CoreText
#if canImport(CatbirdBrand)
import CatbirdBrand
#endif
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import os
import OSLog

// MARK: - Cross-Platform Content Size Category

/// Cross-platform abstraction for content size categories
/// Provides consistent font scaling across iOS and macOS
enum CrossPlatformContentSizeCategory: String, CaseIterable, Sendable {
    case extraSmall = "extraSmall"
    case small = "small"
    case medium = "medium"
    case large = "large"
    case extraLarge = "extraLarge"
    case extraExtraLarge = "extraExtraLarge"
    case extraExtraExtraLarge = "extraExtraExtraLarge"
    case accessibilityMedium = "accessibilityMedium"
    case accessibilityLarge = "accessibilityLarge"
    case accessibilityExtraLarge = "accessibilityExtraLarge"
    case accessibilityExtraExtraLarge = "accessibilityExtraExtraLarge"
    case accessibilityExtraExtraExtraLarge = "accessibilityExtraExtraExtraLarge"
    
    /// Get current system content size category
    /// Note: This may be called before UIApplication.shared is available (e.g., during App.init()).
    /// In that case, we return a safe default.
    static var current: CrossPlatformContentSizeCategory {
        #if DEBUG
        if let overridden = FontManager.overrideCrossPlatformContentSizeCategory {
            return overridden
        }
        #endif
        #if os(iOS)
        // Guard against early access before UIApplication is available
        // During CatbirdApp.init(), UIApplication.shared may not exist yet
        // Use the safer approach of checking if we can access the shared instance
        // through reflection to avoid the crash
        guard let app = UIApplication.value(forKeyPath: "sharedApplication") as? UIApplication else {
            // UIApplication not ready yet (during App.init() or very early launch)
            return .large  // Safe default - matches iOS system default
        }
        return CrossPlatformContentSizeCategory(from: app.preferredContentSizeCategory)
        #elseif os(macOS)
        // Pure macOS - use a default medium size since there's no system Dynamic Type
        return .medium
        #endif
    }
    
    #if os(iOS)
    /// Convert to UIContentSizeCategory (iOS only)
    var uiContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .extraSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .extraLarge: return .extraLarge
        case .extraExtraLarge: return .extraExtraLarge
        case .extraExtraExtraLarge: return .extraExtraExtraLarge
        case .accessibilityMedium: return .accessibilityMedium
        case .accessibilityLarge: return .accessibilityLarge
        case .accessibilityExtraLarge: return .accessibilityExtraLarge
        case .accessibilityExtraExtraLarge: return .accessibilityExtraExtraLarge
        case .accessibilityExtraExtraExtraLarge: return .accessibilityExtraExtraExtraLarge
        }
    }
    
    /// Initialize from UIContentSizeCategory (iOS only)
    init(from uiCategory: UIContentSizeCategory) {
        switch uiCategory {
        case .extraSmall: self = .extraSmall
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        case .extraLarge: self = .extraLarge
        case .extraExtraLarge: self = .extraExtraLarge
        case .extraExtraExtraLarge: self = .extraExtraExtraLarge
        case .accessibilityMedium: self = .accessibilityMedium
        case .accessibilityLarge: self = .accessibilityLarge
        case .accessibilityExtraLarge: self = .accessibilityExtraLarge
        case .accessibilityExtraExtraLarge: self = .accessibilityExtraExtraLarge
        case .accessibilityExtraExtraExtraLarge: self = .accessibilityExtraExtraExtraLarge
        default: self = .medium
        }
    }
    #endif
    
    /// Initialize from SwiftUI `DynamicTypeSize`
    init(from dynamicTypeSize: DynamicTypeSize) {
        switch dynamicTypeSize {
        case .xSmall: self = .extraSmall
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        case .xLarge: self = .extraLarge
        case .xxLarge: self = .extraExtraLarge
        case .xxxLarge: self = .extraExtraExtraLarge
        case .accessibility1: self = .accessibilityMedium
        case .accessibility2: self = .accessibilityLarge
        case .accessibility3: self = .accessibilityExtraLarge
        case .accessibility4: self = .accessibilityExtraExtraLarge
        case .accessibility5: self = .accessibilityExtraExtraExtraLarge
        @unknown default: self = .large
        }
    }

    /// Scale factor for this content size category
    var scaleFactor: CGFloat {
        switch self {
        case .extraSmall: return 0.82
        case .small: return 0.88
        case .medium: return 1.0
        case .large: return 1.12
        case .extraLarge: return 1.23
        case .extraExtraLarge: return 1.35
        case .extraExtraExtraLarge: return 1.47
        case .accessibilityMedium: return 1.64
        case .accessibilityLarge: return 1.95
        case .accessibilityExtraLarge: return 2.35
        case .accessibilityExtraExtraLarge: return 2.76
        case .accessibilityExtraExtraExtraLarge: return 3.12
        }
    }
    
    /// Whether this is an accessibility size
    var isAccessibilitySize: Bool {
        switch self {
        case .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge, 
             .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge:
            return true
        default:
            return false
        }
    }

    var ordinal: UInt8 {
        switch self {
        case .extraSmall: return 1
        case .small: return 2
        case .medium: return 3
        case .large: return 4
        case .extraLarge: return 5
        case .extraExtraLarge: return 6
        case .extraExtraExtraLarge: return 7
        case .accessibilityMedium: return 8
        case .accessibilityLarge: return 9
        case .accessibilityExtraLarge: return 10
        case .accessibilityExtraExtraLarge: return 11
        case .accessibilityExtraExtraExtraLarge: return 12
        }
    }
}

/// Manages font application throughout the app
@Observable final class FontManager {
    private let logger = Logger(subsystem: "blue.catbird", category: "FontManager")

    /// General UI chrome scale factor on native macOS (`13 / 17 ≈ 0.765`).
    static let macOSChromeScale: CGFloat = 0.765
    /// Reading-body scale factor on native macOS (`15 / 17 ≈ 0.882`, synced with `Type.pkl` v0.2.2).
    static let macOSReadingBodyScale: CGFloat = 0.882
    /// Shared default instance backing `EnvironmentValues.fontManager` when no explicit manager is injected.
    static let environmentDefault = FontManager()

    struct TypographySnapshot: Sendable {
        let design: Font.Design
        let designOrdinal: UInt8
        let sizeScale: CGFloat
        let readingBodySizeScale: CGFloat
        let lineSpacingMultiplier: CGFloat
        let letterSpacingValue: CGFloat
        let dynamicTypeEnabled: Bool
        let maxContentSizeCategory: CrossPlatformContentSizeCategory
        let dynamicTypeLimit: CrossPlatformContentSizeCategory?
        let dynamicTypeLimitOrdinal: UInt8
        let contentSizeCategory: CrossPlatformContentSizeCategory
        let contentSizeOrdinal: UInt8
        let lineHeightFactor: CGFloat?
        let isNormalLetterSpacing: Bool
        let effectiveBoldText: Bool
    }
    
    // MARK: - Properties
    /// Incremented whenever font cache or settings change, allowing consumers to invalidate dependent caches
    public private(set) var generation: Int = 0

    /// Whether bold text accessibility accommodation is active
    var effectiveBoldText: Bool = false {
        didSet {
            guard effectiveBoldText != oldValue else { return }
            invalidateFontCache()
        }
    }
    
    /// Current font style setting
    var fontStyle: String = "system" {
        didSet {
            guard fontStyle != oldValue else { return }
            invalidateFontCache()
        }
    }

    /// Current font size setting
    var fontSize: String = "default" {
        didSet {
            guard fontSize != oldValue else { return }
            invalidateFontCache()
        }
    }

    /// Current line spacing setting
    var lineSpacing: String = "normal" {
        didSet {
            guard lineSpacing != oldValue else { return }
            invalidateFontCache()
        }
    }

    /// Current letter spacing setting
    var letterSpacing: String = "normal" {
        didSet {
            guard letterSpacing != oldValue else { return }
            invalidateFontCache()
        }
    }

    /// Whether Dynamic Type is enabled
    var dynamicTypeEnabled: Bool = true {
        didSet {
            guard dynamicTypeEnabled != oldValue else { return }
            invalidateFontCache()
        }
    }

    /// Maximum Dynamic Type size to allow
    var maxDynamicTypeSize: String = "accessibility1" {
        didSet {
            guard maxDynamicTypeSize != oldValue else { return }
            invalidateFontCache()
        }
    }

    /// Current system content size category
    private(set) var currentContentSizeCategory: CrossPlatformContentSizeCategory = .current {
        didSet {
            guard currentContentSizeCategory != oldValue else { return }
            invalidateFontCache()
        }
    }

    // MARK: - Font Memo Cache

    /// Identifies a resolved `Font` by every input that affects how it is built.
    /// Packed into compact integer/value fields for fast hashing without String or Optional boxing.
    private struct FontCacheKey: Hashable {
        let baseSizeBits: UInt64
        let widthBits: UInt64
        let sizeScaleBits: UInt64
        let weight: Font.Weight
        let packedFlags: UInt64
    }

    /// Upper bound on cached fonts; the cache is dropped wholesale when exceeded.
    private static let fontCacheLimit = 512

    @ObservationIgnored private var typographySnapshot: TypographySnapshot = TypographySnapshot(
        design: .default,
        designOrdinal: 0,
        sizeScale: 1.0,
        readingBodySizeScale: 1.0,
        lineSpacingMultiplier: 1.0,
        letterSpacingValue: 0.1,
        dynamicTypeEnabled: true,
        maxContentSizeCategory: .accessibilityMedium,
        dynamicTypeLimit: .accessibilityMedium,
        dynamicTypeLimitOrdinal: CrossPlatformContentSizeCategory.accessibilityMedium.ordinal,
        contentSizeCategory: .large,
        contentSizeOrdinal: CrossPlatformContentSizeCategory.large.ordinal,
        lineHeightFactor: nil,
        isNormalLetterSpacing: true,
        effectiveBoldText: false
    )

    /// Memoized fonts built by `scaledFont`/`accessibleFont`/`fontForTextRole`.
    @ObservationIgnored private let fontCache = OSAllocatedUnfairLock<[FontCacheKey: Font]>(
        initialState: Dictionary(minimumCapacity: 64)
    )

    /// Snapshot accessor that registers a single observation read on `generation`.
    var activeTypographySnapshot: TypographySnapshot {
        _ = generation
        return typographySnapshot
    }

    private func rebuildTypographySnapshot() {
        let baseScale: CGFloat
        switch fontSize {
        case "small": baseScale = 0.85
        case "default": baseScale = 1.0
        case "large": baseScale = 1.15
        case "extraLarge": baseScale = 1.3
        default: baseScale = 1.0
        }
        #if targetEnvironment(macCatalyst)
        let resolvedScale = baseScale
        let resolvedReadingBodyScale = baseScale
        #elseif os(macOS)
        let resolvedScale = baseScale * Self.macOSChromeScale
        let resolvedReadingBodyScale = baseScale * Self.macOSReadingBodyScale
        #else
        let resolvedScale = baseScale
        let resolvedReadingBodyScale = baseScale
        #endif

        let resolvedDesign: Font.Design
        let resolvedDesignOrdinal: UInt8
        switch fontStyle {
        case "serif":
            resolvedDesign = .serif
            resolvedDesignOrdinal = 1
        case "rounded":
            resolvedDesign = .rounded
            resolvedDesignOrdinal = 2
        case "monospaced":
            resolvedDesign = .monospaced
            resolvedDesignOrdinal = 3
        default:
            resolvedDesign = .default
            resolvedDesignOrdinal = 0
        }

        let resolvedLineMultiplier: CGFloat
        switch lineSpacing {
        case "tight": resolvedLineMultiplier = 0.8
        case "normal": resolvedLineMultiplier = 1.0
        case "relaxed": resolvedLineMultiplier = 1.3
        default: resolvedLineMultiplier = 1.0
        }

        let resolvedLetterSpacing: CGFloat
        switch letterSpacing {
        case "tight": resolvedLetterSpacing = -0.3
        case "normal": resolvedLetterSpacing = 0.1
        case "loose": resolvedLetterSpacing = 0.4
        default: resolvedLetterSpacing = 0.1
        }

        let resolvedMaxCategory: CrossPlatformContentSizeCategory
        switch maxDynamicTypeSize {
        case "xxLarge": resolvedMaxCategory = .extraExtraLarge
        case "xxxLarge": resolvedMaxCategory = .extraExtraExtraLarge
        case "accessibility1": resolvedMaxCategory = .accessibilityMedium
        case "accessibility2": resolvedMaxCategory = .accessibilityLarge
        case "accessibility3": resolvedMaxCategory = .accessibilityExtraLarge
        case "accessibility4": resolvedMaxCategory = .accessibilityExtraExtraLarge
        case "accessibility5", AppTextSizeLimit.fullSystemRange:
            resolvedMaxCategory = .accessibilityExtraExtraExtraLarge
        default: resolvedMaxCategory = .accessibilityMedium
        }

        let resolvedLimit: CrossPlatformContentSizeCategory? =
            maxDynamicTypeSize == AppTextSizeLimit.fullSystemRange ? nil : resolvedMaxCategory
        let cat = currentContentSizeCategory

        typographySnapshot = TypographySnapshot(
            design: resolvedDesign,
            designOrdinal: resolvedDesignOrdinal,
            sizeScale: resolvedScale,
            readingBodySizeScale: resolvedReadingBodyScale,
            lineSpacingMultiplier: resolvedLineMultiplier,
            letterSpacingValue: resolvedLetterSpacing,
            dynamicTypeEnabled: dynamicTypeEnabled,
            maxContentSizeCategory: resolvedMaxCategory,
            dynamicTypeLimit: resolvedLimit,
            dynamicTypeLimitOrdinal: resolvedLimit?.ordinal ?? 0,
            contentSizeCategory: cat,
            contentSizeOrdinal: cat.ordinal,
            lineHeightFactor: Self.lineHeightFactor(for: lineSpacing, supportsLineHeight: Self.supportsLineHeight),
            isNormalLetterSpacing: letterSpacing == "normal",
            effectiveBoldText: effectiveBoldText
        )
    }

    /// Drop every memoized font and refresh the pre-resolved typography snapshot.
    private func invalidateFontCache() {
        rebuildTypographySnapshot()
        generation &+= 1
        fontCache.withLock { cache in
            cache.removeAll(keepingCapacity: true)
        }
    }

    private static func designOrdinal(_ design: Font.Design) -> UInt8 {
        switch design {
        case .serif: return 1
        case .rounded: return 2
        case .monospaced: return 3
        default: return 0
        }
    }

    private static func textStyleOrdinal(_ style: Font.TextStyle?) -> UInt8 {
        guard let style else { return 0 }
        switch style {
        case .largeTitle: return 1
        case .title: return 2
        case .title2: return 3
        case .title3: return 4
        case .headline: return 5
        case .subheadline: return 6
        case .body: return 7
        case .callout: return 8
        case .footnote: return 9
        case .caption: return 10
        case .caption2: return 11
        @unknown default: return 12
        }
    }

    /// Resolve (and memoize) the font for the given inputs.
    ///
    /// `textStyle` is `nil` when the caller wants a fixed-size font; when non-nil the
    /// font scales with Dynamic Type from the app-scaled base size.
    private func resolvedFont(
        baseSize: CGFloat,
        weight: Font.Weight,
        design designOverride: Font.Design? = nil,
        width: CGFloat = 100,
        monospacedDigits: Bool = false,
        relativeTo textStyle: Font.TextStyle?,
        useReadingBodyScale: Bool = false
    ) -> Font {
        let snap = activeTypographySnapshot
        let scale = useReadingBodyScale ? snap.readingBodySizeScale : snap.sizeScale
        let design = designOverride ?? snap.design
        let designOrd = designOverride.map(Self.designOrdinal) ?? snap.designOrdinal
        let effectiveTextStyle = snap.dynamicTypeEnabled ? textStyle : nil
        let styleOrd = Self.textStyleOrdinal(effectiveTextStyle)
        #if DEBUG
        let overrideOrd = Self.overrideCrossPlatformContentSizeCategory?.ordinal ?? 0
        #else
        let overrideOrd: UInt8 = 0
        #endif

        var packed: UInt64 = UInt64(designOrd)
        if monospacedDigits { packed |= (1 << 3) }
        packed |= UInt64(styleOrd) << 8
        packed |= UInt64(snap.dynamicTypeLimitOrdinal) << 16
        packed |= UInt64(snap.contentSizeOrdinal) << 24
        packed |= UInt64(overrideOrd) << 32

        let key = FontCacheKey(
            baseSizeBits: Double(baseSize).bitPattern,
            widthBits: Double(width).bitPattern,
            sizeScaleBits: Double(scale).bitPattern,
            weight: weight,
            packedFlags: packed
        )

        if let cached = fontCache.withLock({ $0[key] }) {
            return cached
        }

        let scaledSize = baseSize * scale
        var font: Font
        if width != 100 {
            font = Font.customSystemFont(
                size: scaledSize,
                weight: weight,
                width: width,
                design: design,
                relativeTo: effectiveTextStyle,
                maxContentSizeCategory: snap.dynamicTypeLimit
            )
        } else if let effectiveTextStyle {
            font = Font.customDynamicFont(
                baseSize: scaledSize,
                weight: weight,
                design: design,
                relativeTo: effectiveTextStyle,
                maxContentSizeCategory: snap.dynamicTypeLimit
            )
        } else {
            font = Font.system(size: scaledSize, weight: weight, design: design)
        }
        if monospacedDigits {
            font = font.monospacedDigit()
        }

        fontCache.withLock { cache in
            if cache.count >= Self.fontCacheLimit {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = font
        }

        return font
    }

    // MARK: - Initialization
    
    init() {
        rebuildTypographySnapshot()
        setupDynamicTypeObserver()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    // MARK: - Dynamic Type Observer
    
    /// Setup observer for Dynamic Type changes
    private func setupDynamicTypeObserver() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(contentSizeCategoryDidChange),
            name: UIContentSizeCategory.didChangeNotification,
            object: nil
        )
        #elseif os(macOS)
        // Pure macOS doesn't have system Dynamic Type
        logger.debug("Dynamic Type observer setup completed for macOS (no system notifications available)")
        #endif
    }
    
    @objc private func contentSizeCategoryDidChange(_ notification: Notification) {
        #if os(iOS)
        let newCategory = CrossPlatformContentSizeCategory(from: UIApplication.shared.preferredContentSizeCategory)
        if Thread.isMainThread {
            currentContentSizeCategory = newCategory
        } else {
            Task { @MainActor in
                self.currentContentSizeCategory = newCategory
            }
        }

        logger.info("Dynamic Type size changed to: \(newCategory.rawValue)")
        #elseif os(macOS)
        // Pure macOS - no automatic update
        logger.info("Content size category change notification received on macOS (no automatic update)")
        #endif

        // Post notification when Dynamic Type is enabled
        if dynamicTypeEnabled {
            NotificationCenter.default.post(name: NSNotification.Name("FontChanged"), object: nil)
        }
    }
    
    // MARK: - Caching Properties
    
    /// Cache current font settings to avoid redundant applications
    private var currentFontStyle: String = ""
    private var currentFontSize: String = ""
    private var currentLineSpacing: String = ""
    private var currentLetterSpacing: String = ""
    private var currentDynamicTypeEnabled: Bool = true
    private var currentMaxDynamicTypeSize: String = ""

    /// Whether `applyFontSettings` has noted that this system draws a stored "tight" as Normal.
    @ObservationIgnored private var loggedTightUnavailable = false
    
    // MARK: - Computed Properties
    
    /// Scale factor based on font size preference
    ///
    /// On native macOS (`!macCatalyst`), applies `macOSChromeScale` (`0.765`, ~13pt) to convert
    /// iOS-based `Typography.Size` constants for general UI chrome. Reading-body text (`AppTextRole.body`)
    /// uses `readingBodySizeScale` (`0.882`, ~15pt).
    var sizeScale: CGFloat {
        activeTypographySnapshot.sizeScale
    }

    /// Scale factor for reading-body text (`AppTextRole.body`, `.appBody()`, post and DM copy).
    ///
    /// On native macOS (`!macCatalyst`), applies `macOSReadingBodyScale` (`0.882`, ~15pt at default)
    /// while UI chrome stays on `sizeScale` (`0.765`, ~13pt). Identical to `sizeScale` on iOS/Catalyst.
    var readingBodySizeScale: CGFloat {
        activeTypographySnapshot.readingBodySizeScale
    }

    /// Scale factor for a specific semantic text role.
    func sizeScale(for role: AppTextRole) -> CGFloat {
        role.usesReadingBodyScale
            ? activeTypographySnapshot.readingBodySizeScale
            : activeTypographySnapshot.sizeScale
    }

    /// Effective rendered body point size after app font size preference, macOS reading-body scale,
    /// and iOS Dynamic Type scaling + maximum Dynamic Type cap.
    ///
    /// Mirrors `AppUIFont.font(self, size: Typography.Size.body, weight: .regular, textStyle: .body).pointSize`
    /// on iOS so SwiftUI `Measure` and UIKit `NativeFeedRowCoordinator` resolve identical column widths.
    func effectiveBodyPointSize(
        for contentSizeCategory: CrossPlatformContentSizeCategory? = nil
    ) -> CGFloat {
        let snap = activeTypographySnapshot
        let baseBodySize = Typography.Size.body * snap.readingBodySizeScale
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard snap.dynamicTypeEnabled else {
            return baseBodySize
        }
        let resolvedCategory: CrossPlatformContentSizeCategory
        if let contentSizeCategory {
            resolvedCategory = contentSizeCategory
        } else {
            #if DEBUG
            resolvedCategory = Self.overrideCrossPlatformContentSizeCategory ?? snap.contentSizeCategory
            #else
            resolvedCategory = snap.contentSizeCategory
            #endif
        }
        let traitCollection = UITraitCollection(
            preferredContentSizeCategory: resolvedCategory.uiContentSizeCategory
        )
        let metrics = UIFontMetrics(forTextStyle: .body)
        let baseFont = UIFont.systemFont(ofSize: baseBodySize)
        if let limit = snap.dynamicTypeLimit {
            let maximum = UIFont.preferredFont(
                forTextStyle: .body,
                compatibleWith: UITraitCollection(
                    preferredContentSizeCategory: limit.uiContentSizeCategory
                )
            ).pointSize
            return metrics.scaledFont(
                for: baseFont,
                maximumPointSize: maximum,
                compatibleWith: traitCollection
            ).pointSize
        } else {
            return metrics.scaledFont(for: baseFont, compatibleWith: traitCollection).pointSize
        }
        #else
        return baseBodySize
        #endif
    }
    
    /// Font design based on style preference
    var fontDesign: Font.Design {
        activeTypographySnapshot.design
    }
    
    /// Line spacing multiplier based on preference
    var lineSpacingMultiplier: CGFloat {
        activeTypographySnapshot.lineSpacingMultiplier
    }
    
    /// Letter spacing (tracking) value based on preference
    var letterSpacingValue: CGFloat {
        activeTypographySnapshot.letterSpacingValue
    }
    
    /// Maximum allowed content size category
    var maxContentSizeCategory: CrossPlatformContentSizeCategory {
        activeTypographySnapshot.maxContentSizeCategory
    }
    
    /// Nil removes the limit without altering any existing saved cap.
    var dynamicTypeLimit: CrossPlatformContentSizeCategory? {
        activeTypographySnapshot.dynamicTypeLimit
    }

    // MARK: - Methods
    
    /// Apply font settings from AppSettings.
    /// Pass `notify: false` during initial `AppState.init` bootstrap before views mount so a
    /// delayed `FontChanged` notification does not wipe feed row-height caches or trigger a
    /// redundant 20-item `FeedSnapshot` reconfigure and second `NavFontApply` right after launch.
    func applyFontSettings(
        fontStyle: String,
        fontSize: String,
        lineSpacing: String,
        letterSpacing: String,
        dynamicTypeEnabled: Bool,
        maxDynamicTypeSize: String,
        effectiveBoldText: Bool = false,
        notify: Bool = true
    ) {
        // Skip if settings haven't changed to prevent infinite loops
        if fontStyle == currentFontStyle &&
           fontSize == currentFontSize &&
           lineSpacing == currentLineSpacing &&
           letterSpacing == currentLetterSpacing &&
           dynamicTypeEnabled == currentDynamicTypeEnabled &&
           maxDynamicTypeSize == currentMaxDynamicTypeSize {
            logger.debug("Font settings unchanged, skipping update")
            return
        }
        
        let platformInfo: String
        #if targetEnvironment(macCatalyst)
        platformInfo = "Mac Catalyst"
        #elseif os(iOS)
        platformInfo = "iOS"
        #elseif os(macOS)
        platformInfo = "macOS"
        #else
        platformInfo = "Unknown"
        #endif

        // Log current system Dynamic Type state for debugging
        let systemContentSize = CrossPlatformContentSizeCategory.current
        let currentSizeScale = sizeScale

        logger.info("Applying font settings on \(platformInfo) - style: \(fontStyle), size: \(fontSize), spacing: \(lineSpacing), tracking: \(letterSpacing), dynamic: \(dynamicTypeEnabled), maxSize: \(maxDynamicTypeSize)")
        logger.info("System Dynamic Type: \(systemContentSize.rawValue) (scale: \(systemContentSize.scaleFactor)), App size scale: \(currentSizeScale)")
        logger.debug("Previous settings - style: \(self.currentFontStyle), size: \(self.currentFontSize), spacing: \(self.currentLineSpacing), tracking: \(self.currentLetterSpacing), dynamic: \(self.currentDynamicTypeEnabled), maxSize: \(self.currentMaxDynamicTypeSize)")
        if lineSpacing == "tight" && !Self.supportsLineHeight && !loggedTightUnavailable {
            loggedTightUnavailable = true
            logger.info("Tight line spacing needs iOS 26 or macOS 26; text uses Normal spacing")
        }
        
        // Update cache FIRST to prevent re-entrance
        currentFontStyle = fontStyle
        currentFontSize = fontSize
        currentLineSpacing = lineSpacing
        currentLetterSpacing = letterSpacing
        currentDynamicTypeEnabled = dynamicTypeEnabled
        currentMaxDynamicTypeSize = maxDynamicTypeSize
        
        // Update actual settings immediately on main actor
        // Since FontManager is @Observable, changes should trigger UI updates
        if Thread.isMainThread {
            self.fontStyle = fontStyle
            self.fontSize = fontSize
            self.lineSpacing = lineSpacing
            self.letterSpacing = letterSpacing
            self.dynamicTypeEnabled = dynamicTypeEnabled
            self.maxDynamicTypeSize = maxDynamicTypeSize
            self.effectiveBoldText = effectiveBoldText
        } else {
            Task { @MainActor in
                self.fontStyle = fontStyle
                self.fontSize = fontSize
                self.lineSpacing = lineSpacing
                self.letterSpacing = letterSpacing
                self.dynamicTypeEnabled = dynamicTypeEnabled
                self.maxDynamicTypeSize = maxDynamicTypeSize
                self.effectiveBoldText = effectiveBoldText
            }
        }
        
        // Also remove an earlier override when system scaling is turned off.
        applyDynamicTypeConstraints()

        if notify {
            // Post notification for any components that need manual updates
            Task { @MainActor in
                NotificationCenter.default.post(name: NSNotification.Name("FontChanged"), object: nil)
                self.logger.debug("Posted FontChanged notification")
            }
        } else {
            // Keep the navigation bar appearance proxy synced with account-scoped font
            // settings on bootstrap without firing a post-mount FontChanged storm.
            #if os(iOS)
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    let proxy = UINavigationBar.appearance()
                    let standard = proxy.standardAppearance
                    if NavigationFontConfig.applyFonts(to: standard, fontManager: self) {
                        proxy.standardAppearance = standard
                    }
                    if let scrollEdge = proxy.scrollEdgeAppearance {
                        if NavigationFontConfig.applyFonts(to: scrollEdge, fontManager: self) {
                            proxy.scrollEdgeAppearance = scrollEdge
                        }
                    } else {
                        let scrollEdge = UINavigationBarAppearance()
                        if #available(iOS 26.0, *) {
                            scrollEdge.configureWithTransparentBackground()
                        } else {
                            scrollEdge.configureWithDefaultBackground()
                        }
                        NavigationFontConfig.applyFonts(to: scrollEdge, fontManager: self)
                        proxy.scrollEdgeAppearance = scrollEdge
                    }
                    if let compact = proxy.compactAppearance {
                        if NavigationFontConfig.applyFonts(to: compact, fontManager: self) {
                            proxy.compactAppearance = compact
                        }
                    } else {
                        let compact = UINavigationBarAppearance()
                        compact.configureWithOpaqueBackground()
                        NavigationFontConfig.applyFonts(to: compact, fontManager: self)
                        proxy.compactAppearance = compact
                    }
                }
            }
            #endif
        }
    }
    
    /// Apply font settings from AppSettings with accessibility features
    func applyAllFontSettings(from appSettings: AppSettingsModel, notify: Bool = true) {
        #if os(iOS)
        let systemBold = UIAccessibility.isBoldTextEnabled
        #else
        let systemBold = false
        #endif
        let effectiveBold = systemBold || appSettings.boldText
        applyFontSettings(
            fontStyle: appSettings.fontStyle,
            fontSize: appSettings.fontSize,
            lineSpacing: appSettings.lineSpacing,
            letterSpacing: appSettings.letterSpacing,
            dynamicTypeEnabled: appSettings.dynamicTypeEnabled,
            maxDynamicTypeSize: appSettings.maxDynamicTypeSize,
            effectiveBoldText: effectiveBold,
            notify: notify
        )
    }
    
    /// Apply Dynamic Type size constraints at the app level
    private func applyDynamicTypeConstraints() {
        guard dynamicTypeEnabled else {
            #if os(iOS)
            removeContentSizeCategoryOverride()
            #endif
            logger.debug("Dynamic Type disabled, no constraints to apply")
            return
        }
        
        let currentCategory = CrossPlatformContentSizeCategory.current
        guard let maxCategory = dynamicTypeLimit else {
            #if os(iOS)
            removeContentSizeCategoryOverride()
            #endif
            currentContentSizeCategory = currentCategory
            return
        }
        
        logger.info("Applying Dynamic Type constraints - current: \(currentCategory.rawValue), max allowed: \(maxCategory.rawValue)")
        
        // Check if current size exceeds our maximum allowed size
        if shouldLimitContentSizeCategory(current: currentCategory, maximum: maxCategory) {
            logger.info("Current Dynamic Type size (\(currentCategory.rawValue)) exceeds maximum (\(maxCategory.rawValue)), applying constraint")
            
            // Apply the constraint by setting up a custom trait collection override (iOS only)
            #if os(iOS)
            applyContentSizeCategoryOverride(maxCategory)
            #elseif os(macOS)
            // On macOS, we don't have trait collections, so we'll store the constraint
            // and use it in our font scaling calculations
            currentContentSizeCategory = maxCategory
            logger.info("Applied content size constraint on macOS by updating current category")
            #endif
        } else {
            logger.debug("Current Dynamic Type size is within allowed limits")
            #if os(iOS)
            removeContentSizeCategoryOverride()
            #elseif os(macOS)
            // On macOS, update to the actual system preference (or keep current)
            currentContentSizeCategory = currentCategory
            #endif
        }
    }
    
    /// Check if the current content size category should be limited
    private func shouldLimitContentSizeCategory(
        current: CrossPlatformContentSizeCategory,
        maximum: CrossPlatformContentSizeCategory
    ) -> Bool {
        // Define size category hierarchy for comparison
        let sizeHierarchy: [CrossPlatformContentSizeCategory] = [
            .extraSmall,
            .small,
            .medium,
            .large,
            .extraLarge,
            .extraExtraLarge,
            .extraExtraExtraLarge,
            .accessibilityMedium,
            .accessibilityLarge,
            .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge,
            .accessibilityExtraExtraExtraLarge
        ]
        
        guard let currentIndex = sizeHierarchy.firstIndex(of: current),
              let maxIndex = sizeHierarchy.firstIndex(of: maximum) else {
            // If we can't determine the order, don't limit
            logger.warning("Unable to compare content size categories")
            return false
        }
        
        return currentIndex > maxIndex
    }
    
    /// Apply content size category override to limit Dynamic Type (iOS only)
    #if os(iOS)
    private func applyContentSizeCategoryOverride(_ maxCategory: CrossPlatformContentSizeCategory) {
        // Create a custom trait collection with the maximum allowed content size category
        let customTraitCollection = UITraitCollection(preferredContentSizeCategory: maxCategory.uiContentSizeCategory)
        
        // Apply this trait collection to all windows in the app
        // This ensures that UIFont.preferredFont calls will use the limited size
        Task { @MainActor in
            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                for window in windowScene.windows {
                    // Override the trait collection for this window
                    // This affects all UIFont.preferredFont calls within this window
                    window.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle // Preserve existing style override
                    
                    // Store reference to original traits for potential restoration
                    self.storeOriginalTraitCollection(for: window)
                    
                    // Apply the content size override
                    self.applyTraitCollectionOverride(to: window, with: customTraitCollection)
                }
            }
        }
        
        // Post notification that constraint has been applied
        NotificationCenter.default.post(
            name: NSNotification.Name("DynamicTypeConstraintApplied"),
            object: nil,
            userInfo: ["maxCategory": maxCategory.rawValue]
        )
    }
    #endif
    
    /// Remove content size category override to restore normal Dynamic Type behavior (iOS only)
    #if os(iOS)
    private func removeContentSizeCategoryOverride() {
        Task { @MainActor in
            if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                for window in windowScene.windows {
                    // Restore original trait collection if we stored one
                    self.restoreOriginalTraitCollection(for: window)
                }
            }
        }
        
        // Post notification that constraint has been removed
        NotificationCenter.default.post(
            name: NSNotification.Name("DynamicTypeConstraintRemoved"),
            object: nil
        )
    }
    #endif
    
    // MARK: - Trait Collection Management (iOS only)
    
    #if os(iOS)
    /// Storage for original trait collections before override
    private var originalTraitCollections: [ObjectIdentifier: UITraitCollection] = [:]
    
    /// Store the original trait collection for a window before applying override
    private func storeOriginalTraitCollection(for window: UIWindow) {
        let windowId = ObjectIdentifier(window)
        if originalTraitCollections[windowId] == nil {
            originalTraitCollections[windowId] = window.traitCollection
        }
    }
    
    /// Apply trait collection override to a specific window
    private func applyTraitCollectionOverride(to window: UIWindow, with traitCollection: UITraitCollection) {
        // Create a custom trait collection that combines existing traits with our content size override
        let combinedTraitCollection: UITraitCollection
        if #available(iOS 17.0, *) {
            combinedTraitCollection = window.traitCollection.modifyingTraits { mutableTraits in
                mutableTraits.preferredContentSizeCategory = traitCollection.preferredContentSizeCategory
            }
        } else {
            combinedTraitCollection = UITraitCollection(traitsFrom: [
                window.traitCollection,
                traitCollection
            ])
        }
        
        // Apply the override using a custom trait collection implementation
        // This is done by temporarily setting the window's trait collection
        if let rootViewController = window.rootViewController {
            rootViewController.setOverrideTraitCollection(combinedTraitCollection, forChild: rootViewController)
        }
    }
    
    /// Restore the original trait collection for a window
    private func restoreOriginalTraitCollection(for window: UIWindow) {
        let windowId = ObjectIdentifier(window)
        
        if let originalTraitCollection = originalTraitCollections[windowId] {
            // Restore the original trait collection
            if let rootViewController = window.rootViewController {
                rootViewController.setOverrideTraitCollection(nil, forChild: rootViewController)
            }
            
            // Clean up stored reference
            originalTraitCollections.removeValue(forKey: windowId)
        }
    }
    #endif
    
    /// Get scaled font size
    func scaledSize(_ baseSize: CGFloat) -> CGFloat {
        return baseSize * sizeScale
    }

    /// Get scaled font size for a specific text role (applies `macOSReadingBodyScale` to `.body` on macOS).
    func scaledSize(_ baseSize: CGFloat, for role: AppTextRole) -> CGFloat {
        return baseSize * sizeScale(for: role)
    }
    
    /// Create a scaled system font
    ///
    /// This method combines two scaling mechanisms:
    /// 1. User font size preference (85% to 130% scale factor, with Mac Catalyst 20% boost)
    /// 2. iOS Dynamic Type (accessibility scaling)
    ///
    /// When Dynamic Type is enabled, the font will scale with both:
    /// - The user's font size setting (small/default/large/extraLarge)
    /// - The system's Dynamic Type setting (including accessibility sizes)
    ///
    /// When Dynamic Type is disabled, only the user's font size preference applies.
    func scaledFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        relativeTo textStyle: Font.TextStyle? = nil
    ) -> Font {
        return resolvedFont(
            baseSize: size,
            weight: weight,
            relativeTo: textStyle
        )
    }
    
    /// Create a scaled custom font with width variant
    func scaledCustomFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        width: CGFloat = 120,
        relativeTo textStyle: Font.TextStyle? = nil
    ) -> Font {
        resolvedFont(baseSize: size, weight: weight, width: width, relativeTo: textStyle)
    }
    
    /// Get line spacing for a given font size
    ///
    /// Never negative: neither SwiftUI's `Text` nor `UILabel` draws negative spacing, so "Tight"
    /// adds none and tightens lines with `lineHeightFactor` instead.
    func getLineSpacing(for fontSize: CGFloat) -> CGFloat {
        return max(0, fontSize * (activeTypographySnapshot.lineSpacingMultiplier - 1.0))
    }

    /// The spacing `appFont(_: AppTextRole)` gives body text: the body size's spacing scaled
    /// by the line-spacing multiplier. Retained for native feed parity tests.
    var roleLineSpacing: CGFloat {
        let m = activeTypographySnapshot.lineSpacingMultiplier
        return max(0, Typography.Size.body * (m - 1.0)) * m
    }

    /// Per-role line spacing scaled by the role's base point size and line-spacing multiplier.
    func lineSpacing(for role: AppTextRole) -> CGFloat {
        let m = activeTypographySnapshot.lineSpacingMultiplier
        return max(0, role.baseSize * (m - 1.0)) * m
    }

    #if DEBUG
    private static let overrideCategoryLock = OSAllocatedUnfairLock<CrossPlatformContentSizeCategory?>(initialState: nil)

    /// Cross-platform Dynamic Type override for deterministic snapshot/catalog harnesses.
    static var overrideCrossPlatformContentSizeCategory: CrossPlatformContentSizeCategory? {
        get { overrideCategoryLock.withLock { $0 } }
        set { overrideCategoryLock.withLock { $0 = newValue } }
    }

    #if os(iOS)
    /// Deterministic Dynamic Type override for snapshot/catalog harnesses.
    /// Read before `UIApplication.shared.preferredContentSizeCategory`.
    static var overrideContentSizeCategory: UIContentSizeCategory? {
        get { overrideCategoryLock.withLock { $0?.uiContentSizeCategory } }
        set {
            overrideCategoryLock.withLock { state in
                state = newValue.map { CrossPlatformContentSizeCategory(from: $0) }
            }
        }
    }
    #endif

    /// Re-reads the active content size category (honoring `overrideContentSizeCategory`),
    /// invalidating the memo cache so tests can toggle Dynamic Type mid-process.
    func refreshContentSizeCategory() {
        let next = CrossPlatformContentSizeCategory.current
        if currentContentSizeCategory != next {
            currentContentSizeCategory = next
        } else {
            invalidateFontCache()
        }
    }
    #endif

    // MARK: - Line Height

    /// "Tight" draws every line of text at this multiple of its font's point size, the distance
    /// between two baselines: `View.lineHeight(.multiple(factor:))` in SwiftUI
    /// (`AppLineHeightModifier`), and `AppLineHeightPlacement` in UIKit. The system fonts' own
    /// line height is about 1.19 times their point size.
    static let tightLineHeightFactor: CGFloat = 1.075

    /// Whether the platform supports the constant line height used for Tight. On iOS 26,
    /// linked post text uses our UIKit renderer because linked SwiftUI `Text` ignores it.
    /// Where this is false, "Tight" is not offered and a stored "tight" draws as Normal.
    /// `AppLineHeightModifier` checks the same availability.
    static let supportsLineHeight: Bool = {
        if #available(iOS 26.0, macOS 26.0, *) { return true }
        return false
    }()

    /// The constant line height factor of a line-spacing setting: Tight's where the system draws
    /// it, otherwise nil (each font's own line height).
    static func lineHeightFactor(for setting: String, supportsLineHeight: Bool) -> CGFloat? {
        guard supportsLineHeight, setting == "tight" else { return nil }
        return tightLineHeightFactor
    }

    /// `lineHeightFactor(for:supportsLineHeight:)` of the current setting on this system.
    var lineHeightFactor: CGFloat? {
        activeTypographySnapshot.lineHeightFactor
    }

    /// The line-spacing choices Settings offers, Tight only where it can be drawn.
    static func lineSpacingOptions(supportsLineHeight: Bool) -> [(value: String, title: String)] {
        let options: [(value: String, title: String)] = [
            ("tight", String(localized: "Tight", comment: "Line spacing option in typography settings.")),
            ("normal", String(localized: "Normal", comment: "Line spacing option in typography settings.")),
            ("relaxed", String(localized: "Relaxed", comment: "Line spacing option in typography settings."))
        ]
        return supportsLineHeight ? options : options.filter { $0.value != "tight" }
    }

    /// The choice Settings shows for a stored line-spacing setting: where Tight draws as Normal, a
    /// stored "tight" shows as Normal. The stored value itself is kept.
    static func displayedLineSpacing(_ stored: String, supportsLineHeight: Bool) -> String {
        stored == "tight" && !supportsLineHeight ? "normal" : stored
    }
    
    /// Create a font that respects accessibility settings
    /// 
    /// This hijacks the system by creating a custom UIFont that combines:
    /// 1. Dynamic Type scaling (for accessibility)
    /// 2. User's app-specific font size preference
    /// 3. User's chosen font design (serif, rounded, etc.)
    func accessibleFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        relativeTo textStyle: Font.TextStyle
    ) -> Font {
        return resolvedFont(
            baseSize: size,
            weight: weight,
            relativeTo: textStyle
        )
    }
    
    /// Get appropriate font for a specific text role, optionally with an explicit weight
    func fontForTextRole(_ role: AppTextRole, weight: Font.Weight? = nil) -> Font {
        let resolvedWeight = weight ?? role.weightOverride ?? role.defaultWeight
        return resolvedFont(
            baseSize: role.baseSize,
            weight: resolvedWeight,
            design: role.designOverride,
            width: role.widthPercent,
            monospacedDigits: role.usesMonospacedDigits,
            relativeTo: role.textStyle,
            useReadingBodyScale: role.usesReadingBodyScale
        )
    }
}

// MARK: - Text Role Value Type

/// Semantic typography role carrying optional weight, design, and monospaced-digits overrides.
/// Value type so `.weight(_:)`, `.design(_:)`, `.monospaced()`, and `.monospacedDigits()` actually apply
/// while staying 100% source-compatible with `AppTextRole.*` static dot syntax.
struct AppTextRole: Hashable, Sendable, CaseIterable {
    enum Kind: String, CaseIterable, Hashable, Sendable {
        case display
        case largeTitle
        case title1
        case title2
        case title3
        case headline
        case subheadline
        case body
        case callout
        case footnote
        case caption
        case caption2
    }

    let kind: Kind
    let weightOverride: Font.Weight?
    let designOverride: Font.Design?
    let usesMonospacedDigits: Bool
    let widthPercentOverride: CGFloat?
    let trackingEmOverride: CGFloat?

    init(
        kind: Kind,
        weightOverride: Font.Weight? = nil,
        designOverride: Font.Design? = nil,
        usesMonospacedDigits: Bool = false,
        widthPercentOverride: CGFloat? = nil,
        trackingEmOverride: CGFloat? = nil
    ) {
        self.kind = kind
        self.weightOverride = weightOverride
        self.designOverride = designOverride
        self.usesMonospacedDigits = usesMonospacedDigits
        self.widthPercentOverride = widthPercentOverride
        self.trackingEmOverride = trackingEmOverride
    }

    /// Brand display role (`Brand.type.display`: 125% width, 800/heavy weight, -0.02em tracking).
    static let display = AppTextRole(kind: .display)
    /// Inline navigation bar title role matching `NavigationFontConfig.inlineTitleWidthPercent`
    /// (17pt headline, semibold 600, 120% expanded width).
    static let inlineNavigationTitle = AppTextRole(
        kind: .headline,
        widthPercentOverride: 120
    )
    /// Restrained wide profile header display name role (22pt title2, bold 700, 115% width,
    /// -0.015em tracking) so long multi-line display names with emoji wrap cleanly.
    static let profileDisplayName = AppTextRole(
        kind: .title2,
        weightOverride: .bold,
        widthPercentOverride: 115,
        trackingEmOverride: -0.015
    )
    static let largeTitle = AppTextRole(kind: .largeTitle)
    static let title1 = AppTextRole(kind: .title1)
    static let title2 = AppTextRole(kind: .title2)
    static let title3 = AppTextRole(kind: .title3)
    static let headline = AppTextRole(kind: .headline)
    static let subheadline = AppTextRole(kind: .subheadline)
    static let body = AppTextRole(kind: .body)
    static let callout = AppTextRole(kind: .callout)
    static let footnote = AppTextRole(kind: .footnote)
    static let caption = AppTextRole(kind: .caption)
    static let caption2 = AppTextRole(kind: .caption2)

    static var allCases: [AppTextRole] {
        Kind.allCases.map { AppTextRole(kind: $0) }
    }

    #if canImport(CatbirdBrand)
    private static let displayBaseSize = CGFloat(Brand.type.display.minSize)
    private static let displayWidthPercent = CGFloat(Brand.type.display.widthPercent)
    private static let displayTrackingEm = CGFloat(Brand.type.display.trackingEm)
    #else
    private static let displayBaseSize: CGFloat = 34
    private static let displayWidthPercent: CGFloat = 125
    private static let displayTrackingEm: CGFloat = -0.02
    #endif

    var baseSize: CGFloat {
        switch kind {
        case .display: return Self.displayBaseSize
        case .largeTitle: return Typography.Size.largeTitle
        case .title1: return Typography.Size.title1
        case .title2: return Typography.Size.title2
        case .title3: return Typography.Size.title3
        case .headline: return Typography.Size.headline
        case .subheadline: return Typography.Size.subheadline
        case .body: return Typography.Size.body
        case .callout: return Typography.Size.callout
        case .footnote: return Typography.Size.footnote
        case .caption: return Typography.Size.caption
        case .caption2: return Typography.Size.micro
        }
    }

    var defaultWeight: Font.Weight {
        switch kind {
        case .display: return .heavy
        case .largeTitle, .title1: return .bold
        case .title2, .title3, .headline: return .semibold
        case .subheadline: return .medium
        case .body, .callout, .footnote: return .regular
        case .caption, .caption2: return .medium
        }
    }

    var textStyle: Font.TextStyle {
        switch kind {
        case .display, .largeTitle: return .largeTitle
        case .title1: return .title
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .body: return .body
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption
        case .caption2: return .caption2
        }
    }

    var widthPercent: CGFloat {
        if let widthPercentOverride {
            return widthPercentOverride
        }
        switch kind {
        case .display: return Self.displayWidthPercent
        default: return 100
        }
    }

    var trackingEm: CGFloat {
        if let trackingEmOverride {
            return trackingEmOverride
        }
        switch kind {
        case .display: return Self.displayTrackingEm
        default: return 0
        }
    }

    /// Whether this role uses the macOS reading-body scale (`0.882`, ~15pt) instead of
    /// the general UI chrome scale (`0.765`, ~13pt).
    var usesReadingBodyScale: Bool {
        kind == .body
    }

    /// Convert SwiftUI Font.TextStyle to AppTextRole
    static func from(_ textStyle: Font.TextStyle) -> AppTextRole {
        switch textStyle {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .body: return .body
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption
        case .caption2: return .caption2
        @unknown default: return .body
        }
    }

    /// Override the font weight for this role.
    func weight(_ weight: Font.Weight) -> AppTextRole {
        AppTextRole(
            kind: kind,
            weightOverride: weight,
            designOverride: designOverride,
            usesMonospacedDigits: usesMonospacedDigits,
            widthPercentOverride: widthPercentOverride,
            trackingEmOverride: trackingEmOverride
        )
    }

    /// Override the font design for this role.
    func design(_ design: Font.Design) -> AppTextRole {
        AppTextRole(
            kind: kind,
            weightOverride: weightOverride,
            designOverride: design,
            usesMonospacedDigits: usesMonospacedDigits,
            widthPercentOverride: widthPercentOverride,
            trackingEmOverride: trackingEmOverride
        )
    }

    /// Render this role using the monospaced system design.
    func monospaced() -> AppTextRole {
        design(.monospaced)
    }

    /// Enable tabular/monospaced digits for numeric counters and timestamps.
    func monospacedDigits(_ enabled: Bool = true) -> AppTextRole {
        AppTextRole(
            kind: kind,
            weightOverride: weightOverride,
            designOverride: designOverride,
            usesMonospacedDigits: enabled,
            widthPercentOverride: widthPercentOverride,
            trackingEmOverride: trackingEmOverride
        )
    }
}

// MARK: - View Modifiers

struct AppFontModifier: ViewModifier {
    @Environment(\.fontManager) private var fontManager
    @Environment(\.legibilityWeight) private var legibilityWeight

    let role: AppTextRole

    func body(content: Content) -> some View {
        let snap = fontManager.activeTypographySnapshot
        let baseWeight = role.weightOverride ?? role.defaultWeight
        let bold = legibilityWeight == .bold || snap.effectiveBoldText
        let adjustedWeight = adjustFontWeight(baseWeight: baseWeight, boldText: bold)
        let roleTracking = resolvedTracking(snapshot: snap)
        let lineMult = snap.lineSpacingMultiplier
        let roleLineSpacing = max(0, role.baseSize * (lineMult - 1.0)) * lineMult

        content
            .font(fontManager.fontForTextRole(role, weight: adjustedWeight))
            .lineSpacing(roleLineSpacing)
            .tracking(roleTracking)
            .modifier(AppLineHeightModifier(factor: snap.lineHeightFactor))
    }

    private func resolvedTracking(snapshot: FontManager.TypographySnapshot) -> CGFloat {
        guard role.trackingEm != 0 else {
            return snapshot.letterSpacingValue
        }
        let scale = role.usesReadingBodyScale ? snapshot.readingBodySizeScale : snapshot.sizeScale
        let emTracking = role.trackingEm * (role.baseSize * scale)
        return snapshot.isNormalLetterSpacing
            ? emTracking
            : emTracking + snapshot.letterSpacingValue
    }

    private func adjustFontWeight(baseWeight: Font.Weight, boldText: Bool) -> Font.Weight {
        guard boldText else { return baseWeight }

        // Increase font weight for accessibility
        switch baseWeight {
        case .ultraLight: return .light
        case .thin: return .regular
        case .light: return .medium
        case .regular: return .semibold
        case .medium: return .semibold
        case .semibold: return .bold
        case .bold: return .heavy
        case .heavy: return .black
        default: return .semibold
        }
    }
}

struct CustomAppFontModifier: ViewModifier {
    @Environment(\.fontManager) private var fontManager
    @Environment(\.legibilityWeight) private var legibilityWeight

    let size: CGFloat
    let weight: Font.Weight
    let textStyle: Font.TextStyle?

    func body(content: Content) -> some View {
        let snap = fontManager.activeTypographySnapshot
        let bold = legibilityWeight == .bold || snap.effectiveBoldText
        let adjustedWeight = adjustFontWeight(baseWeight: weight, boldText: bold)
        let sizeLineSpacing = max(0, size * (snap.lineSpacingMultiplier - 1.0))
        
        content
            .font(fontManager.scaledFont(
                size: size,
                weight: adjustedWeight,
                relativeTo: textStyle ?? .body
            ))
            .lineSpacing(sizeLineSpacing)
            .tracking(snap.letterSpacingValue)
            .modifier(AppLineHeightModifier(factor: snap.lineHeightFactor))
    }
    
    
    private func adjustFontWeight(baseWeight: Font.Weight, boldText: Bool) -> Font.Weight {
        guard boldText else { return baseWeight }
        
        // Increase font weight for accessibility
        switch baseWeight {
        case .ultraLight: return .light
        case .thin: return .regular
        case .light: return .medium
        case .regular: return .semibold
        case .medium: return .semibold
        case .semibold: return .bold
        case .bold: return .heavy
        case .heavy: return .black
        default: return .semibold
        }
    }
}

struct DirectFontModifier: ViewModifier {
    @Environment(\.fontManager) private var fontManager
    
    let font: Font
    
    func body(content: Content) -> some View {
        content
            .font(font)
            .lineSpacing(fontManager.getLineSpacing(for: Typography.Size.body))
            .modifier(AppLineHeightModifier(factor: fontManager.lineHeightFactor))
    }
}

// MARK: - Environment Key

private struct FontManagerKey: EnvironmentKey {
    static let defaultValue = FontManager.environmentDefault
}

extension EnvironmentValues {
    var fontManager: FontManager {
        get { self[FontManagerKey.self] }
        set { self[FontManagerKey.self] = newValue }
    }
}

// MARK: - View Extensions

extension View {
    /// Apply app font based on text role, with optional weight, design, and tabular-digit overrides.
    func appFont(
        _ role: AppTextRole,
        weight: Font.Weight? = nil,
        design: Font.Design? = nil,
        monospacedDigits: Bool = false
    ) -> some View {
        var resolved = role
        if let weight { resolved = resolved.weight(weight) }
        if let design { resolved = resolved.design(design) }
        if monospacedDigits { resolved = resolved.monospacedDigits(true) }
        return self.modifier(AppFontModifier(role: resolved))
    }
    
    /// Apply custom app font with specific parameters
    func appFont(
        size: CGFloat,
        weight: Font.Weight = .regular,
        relativeTo textStyle: Font.TextStyle? = nil
    ) -> some View {
        self.modifier(CustomAppFontModifier(size: size, weight: weight, textStyle: textStyle))
    }
    
    /// Apply app font with a Font object (compatibility layer)
    func appFont(_ font: Font) -> some View {
        self.modifier(DirectFontModifier(font: font))
    }
    
    /// Apply app font with SwiftUI's built-in text styles (compatibility layer)
    func appFont(_ textStyle: Font.TextStyle) -> some View {
        let appRole = AppTextRole.from(textStyle)
        return self.modifier(AppFontModifier(role: appRole))
    }
    
    /// Compatibility layer for .system() method calls on AppTextRole
    @ViewBuilder
    func appFont(_ systemCall: SystemFontCall) -> some View {
        switch systemCall {
        case .system(let textStyle, _, _):
            let appRole = AppTextRole.from(textStyle)
            self.modifier(AppFontModifier(role: appRole))
        case .systemSize(let size, let weight, _):
            self.modifier(CustomAppFontModifier(size: size, weight: weight, textStyle: .body))
        }
    }
    
    /// Provide font manager to the environment
    func fontManager(_ manager: FontManager) -> some View {
        self.environment(\.fontManager, manager)
    }
    
    /// Apply line spacing based on font manager settings
    func appLineSpacing() -> some View {
        modifier(AppLineSpacingModifier())
    }
}

struct AppLineSpacingModifier: ViewModifier {
    @Environment(\.fontManager) private var fontManager
    
    func body(content: Content) -> some View {
        content
            .lineSpacing(fontManager.getLineSpacing(for: Typography.Size.body))
            .modifier(AppLineHeightModifier(factor: fontManager.lineHeightFactor))
    }
}

/// Draws text at a constant line height of `factor` times each text's own point size, the
/// distance between two baselines (`View.lineHeight(.multiple(factor:))`), on the systems where
/// `FontManager.supportsLineHeight` offers Tight. A nil factor leaves the line height an ancestor
/// set, or the font's own.
///
/// The body branches on availability alone, never on `factor`: turning Tight on or off keeps the
/// view's identity, so views under a container's `appFont` keep their state, and other systems get
/// the content itself rather than an `AnyView`. The availability is `supportsLineHeight`'s, so no
/// system transforms the environment of every `appFont` text for a factor it never receives.
struct AppLineHeightModifier: ViewModifier {
    let factor: CGFloat?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            return content.transformEnvironment(\.lineHeight) { lineHeight in
                if let factor {
                    lineHeight = .multiple(factor: factor)
                }
            }
        } else {
            return content
        }
    }
}

// MARK: - Compatibility Types

/// Represents system font calls found in existing code for compatibility
enum SystemFontCall {
    case system(Font.TextStyle, design: Font.Design = .default, weight: Font.Weight = .regular)
    case systemSize(CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default)
}

// MARK: - Font Compatibility Extensions

/// Extensions to handle common font patterns and method calls
extension Font {
    /// Compatibility layer for .system calls
    static func appSystem(
        _ textStyle: Font.TextStyle,
        design: Font.Design = .default,
        weight: Font.Weight = .regular
    ) -> Font {
        return .system(textStyle, design: design).weight(weight)
    }
    
    /// Compatibility layer for size-based system calls
    static func appSystem(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> Font {
        return .system(size: size, weight: weight, design: design)
    }
}

// MARK: - Global Compatibility Functions

/// Global function to handle .system() calls that might appear in migrated code
func system(
    _ textStyle: Font.TextStyle,
    design: Font.Design = .default
) -> AppTextRole {
    return AppTextRole.from(textStyle)
}

/// Global function to handle .system() calls with size
func system(
    size: CGFloat,
    weight: Font.Weight = .regular,
    design: Font.Design = .default
) -> SystemFontCall {
    return .systemSize(size, weight: weight, design: design)
}

// MARK: - Font Builder for System Calls

/// A builder that can handle various system font calls and convert them to app font specifications
struct SystemFontBuilder {
    private let spec: SystemFontSpec
    
    enum SystemFontSpec {
        case textStyle(Font.TextStyle, design: Font.Design, weight: Font.Weight)
        case size(CGFloat, weight: Font.Weight, design: Font.Design)
    }
    
    private init(_ spec: SystemFontSpec) {
        self.spec = spec
    }
    
    /// Create a system font with text style
    static func system(
        _ textStyle: Font.TextStyle,
        design: Font.Design = .default
    ) -> SystemFontBuilder {
        return SystemFontBuilder(.textStyle(textStyle, design: design, weight: .regular))
    }
    
    /// Create a system font with size
    static func system(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> SystemFontBuilder {
        return SystemFontBuilder(.size(size, weight: weight, design: design))
    }
    
    /// Add weight to the font
    func weight(_ weight: Font.Weight) -> SystemFontBuilder {
        switch spec {
        case .textStyle(let textStyle, let design, _):
            return SystemFontBuilder(.textStyle(textStyle, design: design, weight: weight))
        case .size(let size, _, let design):
            return SystemFontBuilder(.size(size, weight: weight, design: design))
        }
    }
    
    /// Add design to the font
    func design(_ design: Font.Design) -> SystemFontBuilder {
        switch spec {
        case .textStyle(let textStyle, _, let weight):
            return SystemFontBuilder(.textStyle(textStyle, design: design, weight: weight))
        case .size(let size, let weight, _):
            return SystemFontBuilder(.size(size, weight: weight, design: design))
        }
    }
    
    /// Convert to AppTextRole for role-based fonts
    func toAppTextRole() -> AppTextRole {
        switch spec {
        case .textStyle(let textStyle, _, _):
            return AppTextRole.from(textStyle)
        case .size:
            return .body // Default for size-based fonts
        }
    }
    
    /// Convert to SystemFontCall for custom size fonts
    func toSystemFontCall() -> SystemFontCall {
        switch spec {
        case .textStyle(let textStyle, let design, let weight):
            return .system(textStyle, design: design, weight: weight)
        case .size(let size, let weight, let design):
            return .systemSize(size, weight: weight, design: design)
        }
    }
}

// MARK: - Accessibility Helpers

extension FontManager {
    /// Check if current settings are accessibility-friendly
    var isAccessibilityOptimized: Bool {
        return dynamicTypeEnabled && fontSize != "small"
    }
    
    /// Get recommended settings for accessibility
    static func accessibilityRecommendedSettings() -> (fontSize: String, lineSpacing: String, dynamicTypeEnabled: Bool) {
        return (fontSize: "large", lineSpacing: "relaxed", dynamicTypeEnabled: true)
    }
    
    /// Apply accessibility-optimized settings
    func applyAccessibilityOptimizations() {
        let recommended = Self.accessibilityRecommendedSettings()
        applyFontSettings(
            fontStyle: fontStyle, // Keep current style
            fontSize: recommended.fontSize,
            lineSpacing: recommended.lineSpacing,
            letterSpacing: letterSpacing, // Keep current letter spacing
            dynamicTypeEnabled: recommended.dynamicTypeEnabled,
            maxDynamicTypeSize: "accessibility3" // Allow higher accessibility sizes
        )
    }
}
