import CatbirdBrand
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import CoreText
import OSLog


/// Centralized navigation font configuration to ensure consistency across the app
enum NavigationFontConfig {
    #if os(iOS)

    // MARK: - Brand display role
    /// Weight, width and tracking come from `Brand.type.display`; the base size is 32pt
    /// (Brand minSize is 34) so long settings titles ("Privacy & Security") still fit a
    /// 402pt iPhone, since UIKit large titles do not shrink. Provisional, see DECISIONS.
    private static let displayRole = Brand.type.display
    private static let largeTitleBaseSize: CGFloat = 32
    /// Expanded width for small/inline navigation bar titles (120% width carrying Catbird's
    /// signature wide title voice alongside 125% wide display large titles).
    static let inlineTitleWidthPercent: Double = 120

    // MARK: - Font Cache
    private static let signposter = OSSignposter(subsystem: "blue.catbird.performance", category: "NavigationFont")
    private static var sharedDefaultFontManager: FontManager?
    private static func defaultFontManager() -> FontManager {
        if let manager = sharedDefaultFontManager {
            return manager
        }
        let manager = FontManager()
        let defaults = UserDefaults.standard
        let fontStyle = defaults.string(forKey: "fontStyle") ?? "system"
        let fontSize = defaults.string(forKey: "fontSize") ?? "default"
        let dynamicTypeEnabled = defaults.object(forKey: "dynamicTypeEnabled") != nil 
            ? defaults.bool(forKey: "dynamicTypeEnabled") 
            : true
        let maxDynamicTypeSize = defaults.string(forKey: "maxDynamicTypeSize") ?? "accessibility1"
        manager.fontStyle = fontStyle
        manager.fontSize = fontSize
        manager.dynamicTypeEnabled = dynamicTypeEnabled
        manager.maxDynamicTypeSize = maxDynamicTypeSize
        sharedDefaultFontManager = manager
        return manager
    }

    /// Resolves the app's active FontManager from the current AppState (via AppStateManager.shared),
    /// falling back to a default FontManager populated from UserDefaults if none is available.
    static func resolveActiveFontManager() -> FontManager {
        #if os(iOS)
        if Thread.isMainThread {
            if let activeManager = MainActor.assumeIsolated({
                AppStateManager.shared.lifecycle.appState?.fontManager
            }) {
                return activeManager
            }
        }
        #endif
        return defaultFontManager()
    }

    /// Cached title font to avoid expensive Core Text operations
    private static var cachedTitleFont: UIFont?
    /// Cached large title font to avoid expensive Core Text operations
    private static var cachedLargeTitleFont: UIFont?

    /// Cache validation properties
    private static var lastFontDesign: Font.Design?
    private static var lastFontSize: CGFloat?
    private static var lastDynamicTypeEnabled: Bool?
    private static var lastMaxContentSizeCategory: String?
    private static var lastSystemContentSizeCategory: String?

    /// Invalidate font cache when font settings change
    static func invalidateCache() {
        cachedTitleFont = nil
        cachedLargeTitleFont = nil
        lastFontDesign = nil
        lastFontSize = nil
        lastDynamicTypeEnabled = nil
        lastMaxContentSizeCategory = nil
        lastSystemContentSizeCategory = nil
        sharedDefaultFontManager = nil
    }

    /// Check if cache is valid for current FontManager settings
    private static func isCacheValid(for fontManager: FontManager) -> Bool {
        return lastFontDesign == fontManager.fontDesign &&
               lastFontSize == fontManager.sizeScale &&
               lastDynamicTypeEnabled == fontManager.dynamicTypeEnabled &&
               lastMaxContentSizeCategory == fontManager.maxDynamicTypeSize &&
               lastSystemContentSizeCategory == fontManager.currentContentSizeCategory.rawValue
    }

    /// Update cache validation properties
    private static func updateCacheValidation(for fontManager: FontManager) {
        lastFontDesign = fontManager.fontDesign
        lastFontSize = fontManager.sizeScale
        lastDynamicTypeEnabled = fontManager.dynamicTypeEnabled
        lastMaxContentSizeCategory = fontManager.maxDynamicTypeSize
        lastSystemContentSizeCategory = fontManager.currentContentSizeCategory.rawValue
    }

    /// Creates the custom large title font with Core Text variations and FontManager integration
    static func createLargeTitleFont(fontManager: FontManager) -> UIFont {
        // Check cache validity first to avoid expensive Core Text operations.
        // Clear BOTH cached fonts on mismatch so updating validation in one getter
        // can never leave the sibling font stale for the rest of the session.
        if isCacheValid(for: fontManager) {
            if let cached = cachedLargeTitleFont {
                return cached
            }
        } else {
            cachedTitleFont = nil
            cachedLargeTitleFont = nil
        }

        let baseLargeTitleSize = largeTitleBaseSize
        let scaledSize = fontManager.scaledSize(baseLargeTitleSize)

        // Define the OpenType variation axes as hex integers (4-char codes)
        let wdthAxisID: Int = 0x7764_7468  // 'wdth' in hex
        let wghtAxisID: Int = 0x7767_6874  // 'wght' in hex
        let opszAxisID: Int = 0x6F70_737A  // 'opsz' in hex

        // Convert FontManager's font design to numeric weight
        let baseWeight = CGFloat(displayRole.weight)  // Brand.type.display weight
        let adjustedWeight = adjustWeightForFontStyle(baseWeight, fontManager: fontManager)

        // Create variations dictionary for large title
        let largeTitleVariations: [Int: Any] = [
            wdthAxisID: displayRole.widthPercent,  // Brand.type.display widthPercent
            wghtAxisID: adjustedWeight,  // Weight: Adjusted based on FontManager
            opszAxisID: Double(scaledSize)  // Optical size matching scaled point size
        ]

        // Start with the system font using FontManager's design
        let baseFont = createBaseFontWithDesign(size: scaledSize, design: fontManager.fontDesign)
        let largeTitleFontDesc = baseFont.fontDescriptor

        // Apply the variations to the font descriptor
        let largeTitleDescriptor = largeTitleFontDesc.addingAttributes([
            kCTFontVariationAttribute as UIFontDescriptor.AttributeName: largeTitleVariations
        ])

        // Create the font with the modified descriptor
        let customUIFont = UIFont(descriptor: largeTitleDescriptor, size: 0)

        // Scale for accessibility if FontManager has Dynamic Type enabled
        let finalFont: UIFont
        if fontManager.dynamicTypeEnabled {
            let metrics = UIFontMetrics(forTextStyle: .largeTitle)
            if let limit = fontManager.dynamicTypeLimit {
                let maxPointSize = UIFont.preferredFont(
                    forTextStyle: .largeTitle,
                    compatibleWith: UITraitCollection(preferredContentSizeCategory: limit.uiContentSizeCategory)
                ).pointSize
                finalFont = metrics.scaledFont(for: customUIFont, maximumPointSize: maxPointSize)
            } else {
                finalFont = metrics.scaledFont(for: customUIFont)
            }
        } else {
            finalFont = customUIFont
        }

        // Update cache
        cachedLargeTitleFont = finalFont
        updateCacheValidation(for: fontManager)

        return finalFont
    }
    
    /// Creates the custom title font with Core Text variations and FontManager integration
    static func createTitleFont(fontManager: FontManager) -> UIFont {
        // Check cache validity first to avoid expensive Core Text operations.
        // Clear BOTH cached fonts on mismatch so updating validation in one getter
        // can never leave the sibling font stale for the rest of the session.
        if isCacheValid(for: fontManager) {
            if let cached = cachedTitleFont {
                return cached
            }
        } else {
            cachedTitleFont = nil
            cachedLargeTitleFont = nil
        }

        let baseTitleSize: CGFloat = 17
        let scaledSize = fontManager.scaledSize(baseTitleSize)

        // Define the OpenType variation axes as hex integers (4-char codes)
        let wdthAxisID: Int = 0x7764_7468  // 'wdth' in hex
        let wghtAxisID: Int = 0x7767_6874  // 'wght' in hex
        let opszAxisID: Int = 0x6F70_737A  // 'opsz' in hex

        // Convert FontManager's font design to numeric weight
        let baseWeight: CGFloat = 600.0 // Semibold for titles
        let adjustedWeight = adjustWeightForFontStyle(baseWeight, fontManager: fontManager)

        // Create variations dictionary for inline title (120% expanded width restoring Catbird's
        // signature wide title voice on small/inline navigation bars).
        let titleVariations: [Int: Any] = [
            wdthAxisID: inlineTitleWidthPercent,
            wghtAxisID: adjustedWeight,  // Weight: Adjusted based on FontManager
            opszAxisID: Double(scaledSize)  // Optical size matching scaled point size
        ]

        let titleFontDesc = createBaseFontWithDesign(size: scaledSize, design: fontManager.fontDesign).fontDescriptor
        let titleDescriptor = titleFontDesc.addingAttributes([
            kCTFontVariationAttribute as UIFontDescriptor.AttributeName: titleVariations
        ])

        let customTitleFont = UIFont(descriptor: titleDescriptor, size: 0)

        // Scale for accessibility if FontManager has Dynamic Type enabled
        let finalFont: UIFont
        if fontManager.dynamicTypeEnabled {
            let metrics = UIFontMetrics(forTextStyle: .headline)
            if let limit = fontManager.dynamicTypeLimit {
                let maxPointSize = UIFont.preferredFont(
                    forTextStyle: .headline,
                    compatibleWith: UITraitCollection(preferredContentSizeCategory: limit.uiContentSizeCategory)
                ).pointSize
                finalFont = metrics.scaledFont(for: customTitleFont, maximumPointSize: maxPointSize)
            } else {
                finalFont = metrics.scaledFont(for: customTitleFont)
            }
        } else {
            finalFont = customTitleFont
        }

        // Update cache
        cachedTitleFont = finalFont
        updateCacheValidation(for: fontManager)

        return finalFont
    }
    
    /// Creates the custom large title font with Core Text variations (legacy method for backward compatibility)
    static func createLargeTitleFont() -> UIFont {
        return createLargeTitleFont(fontManager: resolveActiveFontManager())
    }
    
    /// Creates the custom title font with Core Text variations (legacy method for backward compatibility)
    static func createTitleFont() -> UIFont {
        return createTitleFont(fontManager: resolveActiveFontManager())
    }
    
    // MARK: - Helper Methods
    
    /// Create a base font with the specified design
    private static func createBaseFontWithDesign(size: CGFloat, design: Font.Design) -> UIFont {
        let uiDesign: UIFontDescriptor.SystemDesign
        switch design {
        case .serif: uiDesign = .serif
        case .rounded: uiDesign = .rounded
        case .monospaced: uiDesign = .monospaced
        default: uiDesign = .default
        }
        
        let baseFont = UIFont.systemFont(ofSize: size)
        if let descriptor = baseFont.fontDescriptor.withDesign(uiDesign) {
            return UIFont(descriptor: descriptor, size: size)
        } else {
            return baseFont
        }
    }
    
    /// Adjust weight based on font style preference (serif fonts typically need slightly lighter weights)
    private static func adjustWeightForFontStyle(_ baseWeight: CGFloat, fontManager: FontManager) -> CGFloat {
        switch fontManager.fontDesign {
        case .serif:
            // Serif fonts often look heavier, so reduce weight slightly
            return max(baseWeight - 100, 400) // Reduce by 100, but never go below regular (400)
        case .rounded:
            // Rounded fonts can handle slightly more weight
            return min(baseWeight + 50, 900) // Increase by 50, but never exceed black (900)
        case .monospaced:
            // Monospaced fonts work well with standard weights
            return baseWeight
        default:
            return baseWeight
        }
    }
    
    /// Apply custom fonts to a navigation bar appearance with FontManager integration.
    /// Returns `true` when title or large-title attributes actually changed.
    @discardableResult
    static func applyFonts(to appearance: UINavigationBarAppearance, fontManager: FontManager) -> Bool {
        // Get the custom fonts with FontManager integration
        let titleFont = createTitleFont(fontManager: fontManager)
        let largeTitleFont = createLargeTitleFont(fontManager: fontManager)
        
        let currentTitleFont = appearance.titleTextAttributes[.font] as? UIFont
        let currentLargeTitleFont = appearance.largeTitleTextAttributes[.font] as? UIFont
        if currentTitleFont == titleFont && currentLargeTitleFont == largeTitleFont {
            return false
        }
        
        // Update title attributes while preserving other attributes
        var titleAttrs = appearance.titleTextAttributes
        titleAttrs[.font] = titleFont
        appearance.titleTextAttributes = titleAttrs
        
        // Update large title attributes while preserving other attributes
        var largeTitleAttrs = appearance.largeTitleTextAttributes
        largeTitleAttrs[.font] = largeTitleFont
        largeTitleAttrs[.kern] = CGFloat(displayRole.trackingEm) * largeTitleFont.pointSize  // Brand.type.display trackingEm
        appearance.largeTitleTextAttributes = largeTitleAttrs
        return true
    }
    
    /// Apply custom fonts to a navigation bar appearance (legacy method for backward compatibility)
    static func applyFonts(to appearance: UINavigationBarAppearance) {
        applyFonts(to: appearance, fontManager: resolveActiveFontManager())
    }
    
    // MARK: - Early Initialization
    
    /// Apply navigation bar appearance proxy early at app launch to prevent font flicker.
    /// This reads font settings directly from UserDefaults (synchronous) and sets
    /// UINavigationBar.appearance() before any views are rendered.
    /// Call this from CatbirdApp.init() for best results.
    static func applyEarlyNavigationBarAppearance() {
        // Read font settings directly from UserDefaults (fast, synchronous)
        let defaults = UserDefaults.standard
        let fontStyle = defaults.string(forKey: "fontStyle") ?? "system"
        let fontSize = defaults.string(forKey: "fontSize") ?? "default"
        let dynamicTypeEnabled = defaults.object(forKey: "dynamicTypeEnabled") != nil 
            ? defaults.bool(forKey: "dynamicTypeEnabled") 
            : true
        let maxDynamicTypeSize = defaults.string(forKey: "maxDynamicTypeSize") ?? "accessibility1"
        
        // Create a FontManager with these settings
        let fontManager = FontManager()
        fontManager.fontStyle = fontStyle
        fontManager.fontSize = fontSize
        fontManager.dynamicTypeEnabled = dynamicTypeEnabled
        fontManager.maxDynamicTypeSize = maxDynamicTypeSize
        
        // Create and configure appearances
        let standardAppearance = UINavigationBarAppearance()
        let scrollEdgeAppearance = UINavigationBarAppearance()
        let compactAppearance = UINavigationBarAppearance()
        
        standardAppearance.configureWithDefaultBackground()
        if #available(iOS 26.0, *) {
            scrollEdgeAppearance.configureWithTransparentBackground()
        } else {
            scrollEdgeAppearance.configureWithDefaultBackground()
        }
        compactAppearance.configureWithOpaqueBackground()
        
        // Apply custom fonts to all appearances
        applyFonts(to: standardAppearance, fontManager: fontManager)
        applyFonts(to: scrollEdgeAppearance, fontManager: fontManager)
        applyFonts(to: compactAppearance, fontManager: fontManager)
        
        // Set the appearance proxy (affects all future navigation bars)
        UINavigationBar.appearance().standardAppearance = standardAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = scrollEdgeAppearance
        UINavigationBar.appearance().compactAppearance = compactAppearance
    }
    
    /// Force apply fonts to all current navigation bars in the app with FontManager integration
    /// Call this after theme changes to ensure fonts are respected
    static func forceApplyToAllNavigationBars(fontManager: FontManager) {
        // Ensure we're on the main thread for all UI operations
        if Thread.isMainThread {
            performFontUpdate(fontManager: fontManager)
        } else {
            DispatchQueue.main.async {
                performFontUpdate(fontManager: fontManager)
            }
        }
    }
    
    /// Force apply fonts to all current navigation bars in the app (legacy method for backward compatibility)
    /// Call this after theme changes to ensure fonts are respected
    static func forceApplyToAllNavigationBars() {
        forceApplyToAllNavigationBars(fontManager: resolveActiveFontManager())
    }
    
    /// Perform the actual font update (must be called on main thread)
    private static func performFontUpdate(fontManager: FontManager) {
        signposter.emitEvent("NavFontApply")
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                forceUpdateNavigationBarsRecursively(in: window.rootViewController, fontManager: fontManager)
            }
        }
    }
    
    /// Perform the actual font update (must be called on main thread) - legacy method
    private static func performFontUpdate() {
        performFontUpdate(fontManager: resolveActiveFontManager())
    }
    
    /// Apply fonts to a specific navigation bar instance (for UIKit views) with FontManager integration
    static func applyFonts(to navigationBar: UINavigationBar, fontManager: FontManager) {
        // Apply fonts to all appearances of this specific navigation bar
        var didChange = applyFonts(to: navigationBar.standardAppearance, fontManager: fontManager)
        
        if let scrollEdge = navigationBar.scrollEdgeAppearance {
            if applyFonts(to: scrollEdge, fontManager: fontManager) {
                didChange = true
            }
        }
        
        if let compact = navigationBar.compactAppearance {
            if applyFonts(to: compact, fontManager: fontManager) {
                didChange = true
            }
        }
        
        // Only trigger relayout when an appearance attribute actually changed
        if didChange {
            navigationBar.setNeedsLayout()
        }
    }
    
    /// Apply fonts to a specific navigation bar instance (for UIKit views) - legacy method
    static func applyFonts(to navigationBar: UINavigationBar) {
        applyFonts(to: navigationBar, fontManager: resolveActiveFontManager())
    }
    
    /// Recursively find and update navigation bars with custom fonts
    private static func forceUpdateNavigationBarsRecursively(in viewController: UIViewController?, fontManager: FontManager) {
        guard let vc = viewController else { return }
        
        if let navController = vc as? UINavigationController {
            let navBar = navController.navigationBar
            
            // Use the new method to apply fonts with FontManager integration
            applyFonts(to: navBar, fontManager: fontManager)
        }
        
        // Check children
        for child in vc.children {
            forceUpdateNavigationBarsRecursively(in: child, fontManager: fontManager)
        }
        
        // Check presented view controller
        if let presented = vc.presentedViewController {
            forceUpdateNavigationBarsRecursively(in: presented, fontManager: fontManager)
        }
    }
    
    /// Recursively find and update navigation bars with custom fonts - legacy method
    private static func forceUpdateNavigationBarsRecursively(in viewController: UIViewController?) {
        forceUpdateNavigationBarsRecursively(in: viewController, fontManager: resolveActiveFontManager())
    }
    
    #else
    // macOS stubs - navigation bar customization not available
    static func createLargeTitleFont(fontManager: FontManager) -> NSFont {
        return NSFont.systemFont(ofSize: 32, weight: NSFont.Weight.heavy)
    }

    static func createTitleFont(fontManager: FontManager) -> NSFont {
        return NSFont.systemFont(ofSize: 17, weight: NSFont.Weight.semibold)
    }

    static func createLargeTitleFont() -> NSFont {
        return createLargeTitleFont(fontManager: FontManager())
    }

    static func createTitleFont() -> NSFont {
        return createTitleFont(fontManager: FontManager())
    }

    /// No-op on macOS (no font caching needed for navigation bars)
    static func invalidateCache() {
        // No-op on macOS
    }

    static func forceApplyToAllNavigationBars(fontManager: FontManager) {
        // No-op on macOS
    }

    static func forceApplyToAllNavigationBars() {
        // No-op on macOS
    }
    #endif
}

// MARK: - SwiftUI Integration

#if os(iOS)
/// ViewModifier that ensures navigation titles use the correct Core Text fonts with FontManager integration
struct NavigationFontModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
    }
}

/// ViewModifier that forces font application for deep navigation contexts with FontManager integration
struct DeepNavigationFontModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
    }
}

extension View {
    /// No-op compatibility modifier; navigation title typography is configured via `NavigationFontConfig`.
    @available(*, deprecated, message: "No-op; remove call site")
    func ensureNavigationFonts() -> some View {
        self.modifier(NavigationFontModifier())
    }
    
    /// No-op compatibility modifier for deep navigation contexts.
    @available(*, deprecated, message: "No-op; remove call site")
    func ensureDeepNavigationFonts() -> some View {
        self.modifier(DeepNavigationFontModifier())
    }
}

#else

// macOS stubs for SwiftUI modifiers
extension View {
    /// No-op on macOS
    @available(*, deprecated, message: "No-op; remove call site")
    func ensureNavigationFonts() -> some View {
        self
    }
    
    /// No-op on macOS
    @available(*, deprecated, message: "No-op; remove call site")
    func ensureDeepNavigationFonts() -> some View {
        self
    }
}

#endif

