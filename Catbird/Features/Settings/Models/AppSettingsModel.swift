import CatbirdShared
import CatbirdMacros
import Foundation
import SwiftData
import Observation

/// SwiftData model for app settings that aren't synced with the Bluesky server
@Model
@AppSettingsSchema(
    appearanceKeys: [
        "theme",
        "darkThemeMode",
        "accentColor",
        "fontStyle",
        "fontSize",
        "lineSpacing",
        "letterSpacing",
    ],
    unscopedMigrationKeys: ["appLanguage"],
    ignoredKeys: [
        "id",
        "externalMediaConsents",
        "longPressDuration",
        "shakeToUndo",
        "showSavedFeedSamples",
        "mlsMessageRetentionDays"
    ],
    computedStringArrayDefaults: ["contentLanguages": ["en"]],
    hasCustomHooks: true
)
final class AppSettingsModel {
    // Legacy singleton ID (used for migration from shared row)
    static let legacySharedId = "app_settings"

    private static let appGroupSuiteName = AppGroupConstants.suiteName
    private static let activeSettingsAccountDIDKey = "lastActiveSettingsAccountDID"

    /// Per-account settings ID
    static func settingsId(for accountDID: String) -> String {
        "app_settings_\(accountDID)"
    }

    static func sharedDefaults() -> UserDefaults {
        UserDefaults(suiteName: appGroupSuiteName) ?? .standard
    }

    static func scopedKey(_ baseKey: String, accountDID: String?) -> String {
        guard let accountDID, !accountDID.isEmpty else { return baseKey }
        return "\(baseKey).\(accountDID)"
    }

    static func stringValue(
        for baseKey: String,
        accountDID: String?,
        defaults: UserDefaults = .standard,
        includeLegacyFallback: Bool = true
    )
        -> String?
    {
        if let accountDID, !accountDID.isEmpty,
            let value = defaults.string(forKey: scopedKey(baseKey, accountDID: accountDID))
        {
            return value
        }

        guard includeLegacyFallback else { return nil }
        return defaults.string(forKey: baseKey)
    }

    static func stringArrayValue(
        for baseKey: String,
        accountDID: String?,
        defaults: UserDefaults = .standard,
        includeLegacyFallback: Bool = true
    ) -> [String]? {
        if let accountDID, !accountDID.isEmpty,
            let value = defaults.stringArray(forKey: scopedKey(baseKey, accountDID: accountDID))
        {
            return value
        }

        guard includeLegacyFallback else { return nil }
        return defaults.stringArray(forKey: baseKey)
    }

    static func boolValue(
        for baseKey: String,
        accountDID: String?,
        defaults: UserDefaults = .standard,
        includeLegacyFallback: Bool = true
    )
        -> Bool?
    {
        if let accountDID, !accountDID.isEmpty {
            let scopedKey = scopedKey(baseKey, accountDID: accountDID)
            if defaults.object(forKey: scopedKey) != nil {
                return defaults.bool(forKey: scopedKey)
            }
        }

        guard includeLegacyFallback else { return nil }
        guard defaults.object(forKey: baseKey) != nil else { return nil }
        return defaults.bool(forKey: baseKey)
    }

    static func doubleValue(
        for baseKey: String,
        accountDID: String?,
        defaults: UserDefaults = .standard,
        includeLegacyFallback: Bool = true
    ) -> Double? {
        if let accountDID, !accountDID.isEmpty {
            let scopedKey = scopedKey(baseKey, accountDID: accountDID)
            if defaults.object(forKey: scopedKey) != nil {
                return defaults.double(forKey: scopedKey)
            }
        }

        guard includeLegacyFallback else { return nil }
        guard defaults.object(forKey: baseKey) != nil else { return nil }
        return defaults.double(forKey: baseKey)
    }

    static func intValue(
        for baseKey: String,
        accountDID: String?,
        defaults: UserDefaults = .standard,
        includeLegacyFallback: Bool = true
    )
        -> Int?
    {
        if let accountDID, !accountDID.isEmpty {
            let scopedKey = scopedKey(baseKey, accountDID: accountDID)
            if defaults.object(forKey: scopedKey) != nil {
                return defaults.integer(forKey: scopedKey)
            }
        }

        guard includeLegacyFallback else { return nil }
        guard defaults.object(forKey: baseKey) != nil else { return nil }
        return defaults.integer(forKey: baseKey)
    }

    static func hasPerAccountSettings(in modelContext: ModelContext) throws -> Bool {
        let legacyId = legacySharedId
        let descriptor = FetchDescriptor<AppSettingsModel>(
            predicate: #Predicate { $0.id != legacyId }
        )
        return try !modelContext.fetch(descriptor).isEmpty
    }

    static func shouldUseLegacyFallback(for accountDID: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let accountDID, !accountDID.isEmpty else { return true }
        guard let activeAccountDID = defaults.string(forKey: activeSettingsAccountDIDKey) else {
            return true
        }
        return activeAccountDID == accountDID
    }

    static func markActiveSettingsAccount(_ accountDID: String?, defaults: UserDefaults = .standard) {
        guard let accountDID, !accountDID.isEmpty else {
            defaults.removeObject(forKey: activeSettingsAccountDIDKey)
            return
        }
        defaults.set(accountDID, forKey: activeSettingsAccountDIDKey)
    }

    static func legacySettingsForMigration(in modelContext: ModelContext) throws -> AppSettingsModel? {
        let legacyId = legacySharedId
        let legacyDescriptor = FetchDescriptor<AppSettingsModel>(
            predicate: #Predicate { $0.id == legacyId }
        )
        guard let legacy = try modelContext.fetch(legacyDescriptor).first else {
            return nil
        }

        let perAccountDescriptor = FetchDescriptor<AppSettingsModel>(
            predicate: #Predicate { $0.id != legacyId }
        )
        let existingPerAccountSettings = try modelContext.fetch(perAccountDescriptor)
        return existingPerAccountSettings.isEmpty ? legacy : nil
    }

    private static func copyCustomSettings(
        from source: AppSettingsModel,
        to target: AppSettingsModel,
        changedFrom baseline: AppSettingsModel?
    ) {
        if let baseline {
            let providerKeys = Set(baseline.externalMediaConsents.keys).union(source.externalMediaConsents.keys)
            for key in providerKeys where baseline.externalMediaConsents[key] != source.externalMediaConsents[key] {
                target.externalMediaConsents[key] = source.externalMediaConsents[key]
            }
        } else {
            target.externalMediaConsents = source.externalMediaConsents
        }
    }

    // Unique identifier — per-account, set via init(accountDID:)
    @Attribute(.unique) var id: String = ""
    
    // MARK: - Stored Properties
    
    // Appearance
    var theme: String = "system"
    var darkThemeMode: String = "dim"
    var accentColor: String = "default"  // default, twilight, lavender, sunrise, aurora, dusk, midnight
    
    // Typography Settings
    var fontStyle: String = "system"  // system, serif, rounded, monospaced
    var fontSize: String = "default"  // small, default, large, extraLarge
    var lineSpacing: String = "normal"  // tight, normal, relaxed
    var letterSpacing: String = "normal"  // tight, normal, loose
    var dynamicTypeEnabled: Bool = true
    var maxDynamicTypeSize: String = "accessibility1"  // xxLarge, xxxLarge, accessibility1, accessibility2, accessibility3, accessibility4, accessibility5
    
    // Accessibility
    var requireAltText: Bool = false
    var largerAltTextBadges: Bool = false
    var disableHaptics: Bool = false
    
    // Motion Settings
    var reduceMotion: Bool = false
    var prefersCrossfade: Bool = false
    
    // Display Settings
    var increaseContrast: Bool = false
    var boldText: Bool = false
    var displayScale: Double = 1.0
    
    // Reading Settings
    var showReadingTimeEstimates: Bool = false
    var highlightLinks: Bool = true
    var linkStyle: String = "color" // "underline", "color", "both"
    
    // Interaction Settings
    var confirmBeforeActions: Bool = false
    /// Deprecated: Retained in SwiftData schema for store compatibility; not tracked by `AppSettings`.
    var longPressDuration: Double = 0.5
    /// Deprecated: Retained in SwiftData schema for store compatibility; shake honors Reduce Motion only.
    var shakeToUndo: Bool = true
    
    // Attribution Settings
    var enableViaAttribution: Bool = true
    
    // Content and Media
    var sensitiveContentScanningEnabled: Bool = true
    var autoplayVideos: Bool = true
    var useInAppBrowser: Bool = true
    var showTrendingTopics: Bool = true
    var showTrendingVideos: Bool = true
    var trendingTopicsSource: String = "communities"
    
    // Thread Preferences (local-only overrides)
    var threadSortOrder: String = "hot"
    var prioritizeFollowedUsers: Bool = true
    var threadedReplies: Bool = false
    var showHiddenPosts: Bool = false  // Auto-load posts hidden by threadgate (otherwise shows button)
    
    // Local Feed Preferences (used in addition to server preferences)
    /// Deprecated: Retained in SwiftData schema for store compatibility; not tracked by `AppSettings`.
    var showSavedFeedSamples: Bool = false
    
    // External Media Preferences (Tri-state consent per provider, default .undecided)
    var externalMediaConsents: [String: String] = [:]

    func consent(for provider: ExternalMediaProvider) -> ExternalMediaConsent {
        if let raw = externalMediaConsents[provider.rawValue],
           let consent = ExternalMediaConsent(rawValue: raw) {
            return consent
        }
        return .undecided
    }

    func setConsent(_ consent: ExternalMediaConsent, for provider: ExternalMediaProvider) {
        externalMediaConsents[provider.rawValue] = consent.rawValue
    }
    // WebView Embeds
    var useWebViewEmbeds: Bool = true
    
    // Languages
    var appLanguage: String = "system"
    var primaryLanguage: String = "en"
    
    // We need a special case for array in SwiftData
    private var _contentLanguagesString: String = "en"
    var contentLanguages: [String] {
        get {
            _contentLanguagesString.split(separator: ",").map(String.init)
        }
        set {
            _contentLanguagesString = newValue.joined(separator: ",")
        }
    }
    
    // Language Filtering Options
    var hideNonPreferredLanguages: Bool = false
    var showLanguageIndicators: Bool = true
    
    // Privacy
    var loggedOutVisibility: Bool = true

    // MLS Chat Settings
    /// Deprecated: Retained in SwiftData schema for store compatibility; not tracked by `AppSettings`.
    var mlsMessageRetentionDays: Int = 30  // Default: 30 days (balanced policy)

    // Developer Settings
    
    
    // MARK: - Initializers

    init() {}

    /// Create settings scoped to a specific account DID
    init(accountDID: String) {
        self.id = Self.settingsId(for: accountDID)
    }
    
    // MARK: - Schema Custom Hooks

    private func migrateCustomSettingsFromUserDefaults(
        accountDID: String?,
        includeLegacyFallback: Bool,
        writeWidgetBackup: Bool,
        defaults: UserDefaults
    ) {
        // AppSettings defers this backup until its private persistence transaction succeeds.
        if writeWidgetBackup {
            let groupDefaults = Self.sharedDefaults()
            groupDefaults.set(theme, forKey: "theme")
            groupDefaults.set(darkThemeMode, forKey: "darkThemeMode")
        }

        // External Media
        for provider in ExternalMediaProvider.allCases {
            if let raw = Self.stringValue(
                for: "externalMediaConsent.\(provider.rawValue)",
                accountDID: accountDID,
                defaults: defaults,
                includeLegacyFallback: false
            ), let consent = ExternalMediaConsent(rawValue: raw) {
                externalMediaConsents[provider.rawValue] = consent.rawValue
            }
        }
    }

    private func resetCustomSettingsToDefaults() {
        externalMediaConsents = [:]

        // Also update UserDefaults
        let defaults = UserDefaults.standard
        defaults.set(theme, forKey: "theme")
        defaults.set(darkThemeMode, forKey: "darkThemeMode")

        // Also update app group
        let groupDefaults = Self.sharedDefaults()
        groupDefaults.set(theme, forKey: "theme")
        groupDefaults.set(darkThemeMode, forKey: "darkThemeMode")
    }
}
