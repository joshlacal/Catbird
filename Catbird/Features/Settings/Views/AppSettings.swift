import CatbirdMacros
import Foundation
import SwiftUI
import SwiftData
import Observation
import OSLog
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// AppSettings manages all app-specific settings that aren't synced with the Bluesky server
@Observable final class AppSettings {
    enum PersistenceState: Equatable {
        case unavailable
        case ready
        case saving
        case saveFailed
    }

    /// The narrow local-store boundary also lets failure fixtures exercise the real manager.
    struct Persistence {
        var fetch: (ModelContext, String) throws -> AppSettingsModel?
        var save: (ModelContext) throws -> Void
        var isActiveAccount: @MainActor (String, AppSettings) -> Bool = { accountDID, settings in
            let lifecycle = AppStateManager.shared.lifecycle
            guard let active = lifecycle.appState else { return false }
            return lifecycle.userDID == accountDID && active.appSettings === settings
        }
        var scheduleSave: (@escaping () -> Void) -> Timer? = { action in
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { _ in action() }
        }
        var standardDefaults: UserDefaults = .standard
        var sharedDefaults: UserDefaults = AppSettingsModel.sharedDefaults()
        // Production binds the account's drained work queue. Rejection keeps the effect pending.
        var startEffect: @MainActor (@escaping @MainActor () async -> Void) -> Bool = { _ in false }

        static let live = Persistence(
            fetch: { context, accountDID in
                let targetId = AppSettingsModel.settingsId(for: accountDID)
                let descriptor = FetchDescriptor<AppSettingsModel>(predicate: #Predicate { $0.id == targetId })
                return try context.fetch(descriptor).first
            },
            save: { try $0.save() }
        )
    }

    private let logger = Logger(subsystem: "blue.catbird", category: "AppSettings")
    @ObservationIgnored private var modelContext: ModelContext?
    @ObservationIgnored private var modelContainer: ModelContainer?
    // These are detached copies. Failed writes cannot be autosaved by the shared context.
    @ObservationIgnored private var settingsModel: AppSettingsModel? {
        // Getters observe per key, and replacing the whole model (load, account
        // switch, rollback) mutates no key, so every getter also observes this.
        didSet {
            if oldValue !== settingsModel {
                settingsModelRevision &+= 1
            }
            syncUIMotionPolicy()
        }
    }
    private var settingsModelRevision: UInt64 = 0
    @ObservationIgnored private var savedSettings: AppSettingsModel? {
        didSet { confirmedReadingSnapshotIdentity = UUID() }
    }
    @ObservationIgnored private var confirmedReadingSnapshotIdentity = UUID()
    @ObservationIgnored private var pendingDrafts: [String: AppSettingsModel] = [:]
    @ObservationIgnored private var pendingBaselines: [String: AppSettingsModel] = [:]
    private struct PendingEffect {
        let identity = UUID()
        let description: String?
        let action: @MainActor () async -> Void
    }
    @ObservationIgnored private var pendingEffects: [String: [String: PendingEffect]] = [:]
    @ObservationIgnored private var admittedEffectIdentities: Set<UUID> = []
    @ObservationIgnored private var startedEffectIdentities: [String: Set<UUID>] = [:]
    @ObservationIgnored private var accountDID: String?
    @ObservationIgnored private var suspendedAccountDID: String?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var defaults = AppSettingsModel()
    @ObservationIgnored private var isInitializing = true
    @ObservationIgnored private var notificationDebounceTimer: Timer?
    @ObservationIgnored private var accessibilityObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private(set) var systemAccessibility = SystemAccessibilitySnapshot()
    var persistence = Persistence.live
    private(set) var persistenceState: PersistenceState = .unavailable

    // MARK: - Per-Key Observation Helpers

    private func getSetting<T>(
        _ keyPath: KeyPath<AppSettings, T>,
        _ modelKeyPath: KeyPath<AppSettingsModel, T>,
        default defaultValue: @autoclosure () -> T
    ) -> T {
        access(keyPath: keyPath)
        access(keyPath: \.settingsModelRevision)
        if let settingsModel {
            return settingsModel[keyPath: modelKeyPath]
        }
        return defaultValue()
    }

    private func setSetting<T: Equatable>(
        _ keyPath: KeyPath<AppSettings, T>,
        _ modelKeyPath: ReferenceWritableKeyPath<AppSettingsModel, T>,
        _ newValue: T,
        default defaultValue: @autoclosure () -> T,
        alwaysSave: Bool = false
    ) {
        guard canEditPersistedSettings else { return }
        let current = settingsModel?[keyPath: modelKeyPath] ?? defaultValue()
        if current != newValue {
            withMutation(keyPath: keyPath) {
                settingsModel?[keyPath: modelKeyPath] = newValue
            }
            if keyPath == \AppSettings.reduceMotion || keyPath == \AppSettings.prefersCrossfade || keyPath == \AppSettings.increaseContrast {
                syncUIMotionPolicy()
            }
        } else if !alwaysSave {
            return
        }
        saveChanges()
    }

    var canEditPersistedSettings: Bool {
        !isLocalChangesSuspended && (persistenceState == .ready || persistenceState == .saving)
    }

    var isLocalChangesSuspended: Bool { suspendedAccountDID != nil }

    /// Describes the retained attempt while controls show the last confirmed values.
    var pendingChangesDescription: String {
        pendingChangesDescription(supportsLineHeight: FontManager.supportsLineHeight)
    }

    /// `pendingChangesDescription`, naming each value as Settings shows it on a system that does
    /// (`supportsLineHeight`) or does not draw Tight line spacing.
    func pendingChangesDescription(supportsLineHeight: Bool) -> String {
        guard let accountDID,
              let pending = pendingDrafts[accountDID] ?? settingsModel ?? savedSettings,
              let savedSettings = pendingBaselines[accountDID] ?? savedSettings else {
            return String(localized: "Pending changes will be available after your saved settings load.", comment: "Placeholder when pending settings changes cannot be formatted yet.")
        }
        let onText = String(localized: "On", comment: "Enabled toggle value in pending settings summary.")
        let offText = String(localized: "Off", comment: "Disabled toggle value in pending settings summary.")
        var changes: [String] = []
        func bool(_ title: String, _ path: KeyPath<AppSettingsModel, Bool>) {
            if pending[keyPath: path] != savedSettings[keyPath: path] {
                let stateLabel = pending[keyPath: path] ? onText : offText
                changes.append(String(localized: "\(title): \(stateLabel)", comment: "Pending setting summary line — first variable is setting name, second is On/Off value."))
            }
        }
        func string(
            _ title: String, _ path: KeyPath<AppSettingsModel, String>, _ names: [String: String] = [:],
            shown: (String) -> String = { $0 }
        ) {
            let value = pending[keyPath: path]
            if value != savedSettings[keyPath: path] {
                let shownValue = shown(value)
                let display = names[shownValue] ?? shownValue
                changes.append(String(localized: "\(title): \(display)", comment: "Pending setting summary line — first variable is setting name, second is chosen value."))
            }
        }
        string(String(localized: "Theme"), \.theme, [
            "system": String(localized: "Follow System"),
            "light": String(localized: "Light"),
            "dark": String(localized: "Dark")
        ])
        string(String(localized: "Dark Mode Style"), \.darkThemeMode, [
            "dim": String(localized: "Dim"),
            "black": String(localized: "True Black"),
            "pureBlack": String(localized: "Pure Black")
        ])
        string(String(localized: "Accent Color"), \.accentColor, [
            "default": String(localized: "Default"),
            "twilight": String(localized: "Twilight"),
            "lavender": String(localized: "Lavender"),
            "sunrise": String(localized: "Sunrise"),
            "aurora": String(localized: "Aurora"),
            "dusk": String(localized: "Dusk"),
            "midnight": String(localized: "Midnight")
        ])
        string(String(localized: "Font Style"), \.fontStyle, [
            "system": String(localized: "System"),
            "serif": String(localized: "Serif"),
            "rounded": String(localized: "Rounded"),
            "monospaced": String(localized: "Monospaced")
        ])
        string(String(localized: "Font Size"), \.fontSize, [
            "small": String(localized: "Small"),
            "default": String(localized: "Default"),
            "large": String(localized: "Large"),
            "extraLarge": String(localized: "Extra Large")
        ])
        string(String(localized: "Line Spacing"), \.lineSpacing, [
            "tight": String(localized: "Tight"),
            "normal": String(localized: "Normal"),
            "relaxed": String(localized: "Relaxed")
        ]) {
            FontManager.displayedLineSpacing($0, supportsLineHeight: supportsLineHeight)
        }
        string(String(localized: "Letter Spacing"), \.letterSpacing, [
            "tight": String(localized: "Tight"),
            "normal": String(localized: "Normal"),
            "loose": String(localized: "Loose")
        ])
        bool(String(localized: "Use System Text Size"), \.dynamicTypeEnabled)
        string(String(localized: "Maximum Text Size"), \.maxDynamicTypeSize, [
            "system": String(localized: "Full System Range"),
            "xxLarge": String(localized: "Extra Extra Large"),
            "xxxLarge": String(localized: "Extra Extra Extra Large"),
            "accessibility1": String(localized: "Accessibility Medium"),
            "accessibility2": String(localized: "Accessibility Large"),
            "accessibility3": String(localized: "Accessibility Extra Large"),
            "accessibility4": String(localized: "Accessibility Extra Extra Large"),
            "accessibility5": String(localized: "Accessibility Extra Extra Extra Large")
        ])
        bool(String(localized: "Require Alt Text"), \.requireAltText)
        bool(String(localized: "Larger Alt Text Badges"), \.largerAltTextBadges)
        bool(String(localized: "Disable Haptics"), \.disableHaptics)
        bool(String(localized: "Reduce Motion"), \.reduceMotion)
        bool(String(localized: "Prefer Crossfade Transitions"), \.prefersCrossfade)
        bool(String(localized: "Increase Contrast"), \.increaseContrast)
        bool(String(localized: "Bold Text"), \.boldText)
        if pending.displayScale != savedSettings.displayScale {
            let formattedScale = pending.displayScale.formatted(.percent.precision(.fractionLength(0)))
            changes.append(String(localized: "Display Scale: \(formattedScale)", comment: "Pending display scale setting summary — variable is formatted percentage."))
        }
        bool(String(localized: "Show Reading Time Estimates"), \.showReadingTimeEstimates)
        bool(String(localized: "Highlight Links"), \.highlightLinks)
        string(String(localized: "Link Style"), \.linkStyle, [
            "color": String(localized: "Color"),
            "underline": String(localized: "Underline"),
            "both": String(localized: "Color and Underline")
        ])
        bool(String(localized: "Confirm Before Actions"), \.confirmBeforeActions)
        if pending.longPressDuration != savedSettings.longPressDuration {
            changes.append(String(localized: "Long Press Duration: \(pending.longPressDuration) seconds", comment: "Pending long-press duration summary — variable is seconds."))
        }
        bool(String(localized: "Shake to Undo"), \.shakeToUndo)
        bool(String(localized: "Credit Repost Discovery"), \.enableViaAttribution)
        bool(String(localized: "Sensitive Content Scanning"), \.sensitiveContentScanningEnabled)
        bool(String(localized: "Autoplay Videos"), \.autoplayVideos)
        bool(String(localized: "Open Links in Catbird"), \.useInAppBrowser)
        bool(String(localized: "Show Trending Topics"), \.showTrendingTopics)
        bool(String(localized: "Show Trending Videos"), \.showTrendingVideos)
        string(String(localized: "Trending Topics Source"), \.trendingTopicsSource, [
            TrendingTopicsSource.communities.rawValue: String(localized: "Your Communities"),
            TrendingTopicsSource.global.rawValue: String(localized: "Global")
        ])
        string(String(localized: "Thread Sort Order"), \.threadSortOrder, [
            "hot": String(localized: "Top"),
            "top": String(localized: "Top"),
            "oldest": String(localized: "Oldest First"),
            "newest": String(localized: "Newest First"),
            "random": String(localized: "Random")
        ])
        bool(String(localized: "Prioritize Users I Follow"), \.prioritizeFollowedUsers)
        bool(String(localized: "Threaded Replies"), \.threadedReplies)
        bool(String(localized: "Show Hidden Posts"), \.showHiddenPosts)
        bool(String(localized: "Show Saved Feed Samples"), \.showSavedFeedSamples)
        for provider in ExternalMediaProvider.allCases where pending.consent(for: provider) != savedSettings.consent(for: provider) {
            changes.append(String(localized: "\(provider.displayName): \(pending.consent(for: provider).title)", comment: "Pending external media consent summary — first variable is provider name, second is consent level."))
        }
        bool(String(localized: "Use External Players"), \.useWebViewEmbeds)
        let languageName: (String) -> String = { code in
            code == "system" ? String(localized: "System Default") : Locale.current.localizedString(forIdentifier: code) ?? code
        }
        string(String(localized: "App Language"), \.appLanguage, [pending.appLanguage: languageName(pending.appLanguage)])
        string(String(localized: "Primary Language"), \.primaryLanguage, [pending.primaryLanguage: languageName(pending.primaryLanguage)])
        if pending.contentLanguages != savedSettings.contentLanguages {
            changes.append(String(localized: "Content Languages: \(pending.contentLanguages.map(languageName).joined(separator: ", "))", comment: "Pending content languages summary — variable is localized list of languages."))
        }
        bool(String(localized: "Hide Other Languages"), \.hideNonPreferredLanguages)
        bool(String(localized: "Show Language Indicators"), \.showLanguageIndicators)
        bool(String(localized: "Logged-out Visibility"), \.loggedOutVisibility)
        if pending.mlsMessageRetentionDays != savedSettings.mlsMessageRetentionDays {
            changes.append(
                String(
                    localized: "Message Retention: \(pending.mlsMessageRetentionDays) days",
                    comment: "Pending MLS message retention summary — variable is days."
                )
            )
        }
        changes.append(contentsOf: (pendingEffects[accountDID] ?? [:]).sorted { $0.key < $1.key }.compactMap { $0.value.description })
        return changes.isEmpty ? String(localized: "Your selected settings are waiting to be saved.", comment: "Fallback description when settings have pending changes.") : changes.joined(separator: "\n")
    }

    struct PendingChangesSummary: Equatable {
        let accountDID: String
        let description: String
        let persistenceState: PersistenceState
    }

    enum PendingDecision { case save, discard }
    enum PendingResolution: Equatable { case resolved, saveFailed, accountChanged, unavailable }

    enum AccountSwitchFlushFailure: LocalizedError, Equatable {
        case accountChanged, saveFailed, unfinishedChanges

        var errorDescription: String? {
            switch self {
            case .accountChanged:
                return String(localized: "The original account could not be verified for its settings changes.", comment: "Error when switching accounts while settings belong to another account.")
            case .saveFailed:
                return String(localized: "Your local settings could not be saved. Retry saving or discard the pending changes before switching accounts.", comment: "Error when saving local settings fails during account switch.")
            case .unfinishedChanges:
                return String(localized: "Some settings changes still need to finish before you switch accounts. Return to Settings on the current account and try again.", comment: "Error when async settings changes are still in flight during account switch.")
            }
        }
    }

    private(set) var accountSwitchFlushFailure: AccountSwitchFlushFailure?

    struct ConfirmedReadingLanguages: Equatable, Sendable {
        fileprivate let identity: UUID
        let accountDID: String
        let primaryLanguage: String
        let contentLanguages: [String]
    }

    /// Explicit compatibility Retry may use only this account's immutable confirmed choice.
    @MainActor
    func confirmedReadingLanguages(for accountDID: String) -> ConfirmedReadingLanguages? {
        guard self.accountDID == accountDID, persistenceState == .ready,
              !isLocalChangesSuspended, pendingDrafts[accountDID] == nil,
              persistence.isActiveAccount(accountDID, self), let savedSettings else { return nil }
        return ConfirmedReadingLanguages(identity: confirmedReadingSnapshotIdentity, accountDID: accountDID,
            primaryLanguage: savedSettings.primaryLanguage, contentLanguages: savedSettings.contentLanguages)
    }

    var hasPendingChanges: Bool {
        guard let accountDID else { return false }
        return pendingDrafts[accountDID] != nil || !(pendingEffects[accountDID] ?? [:]).isEmpty
    }

    var pendingChangesSummary: PendingChangesSummary? {
        guard let accountDID, hasPendingChanges else { return nil }
        return PendingChangesSummary(accountDID: accountDID, description: pendingChangesDescription, persistenceState: persistenceState)
    }

    var effectiveReduceMotion: Bool {
        access(keyPath: \.effectiveReduceMotion)
        access(keyPath: \.settingsModelRevision)
        return AccessibilityAccommodationPolicy.isEnabled(system: systemAccessibility.reduceMotion, app: reduceMotion)
    }

    var effectivePrefersCrossfade: Bool {
        access(keyPath: \.effectivePrefersCrossfade)
        access(keyPath: \.settingsModelRevision)
        return AccessibilityAccommodationPolicy.usesCrossfade(system: systemAccessibility, reduceMotion: reduceMotion, prefersCrossfade: prefersCrossfade)
    }

    var effectiveIncreaseContrast: Bool {
        access(keyPath: \.effectiveIncreaseContrast)
        access(keyPath: \.settingsModelRevision)
        return AccessibilityAccommodationPolicy.isEnabled(system: systemAccessibility.increaseContrast, app: increaseContrast)
    }

    var effectiveBoldText: Bool {
        access(keyPath: \.effectiveBoldText)
        access(keyPath: \.settingsModelRevision)
        return AccessibilityAccommodationPolicy.isEnabled(system: systemAccessibility.boldText, app: boldText)
    }

    var accessibilityPolicy: CatbirdAccessibilityPolicy {
        CatbirdAccessibilityPolicy(
            reduceMotion: effectiveReduceMotion,
            prefersCrossfade: effectivePrefersCrossfade,
            increaseContrast: effectiveIncreaseContrast
        )
    }

    @MainActor
    private static func applyAccessibilityPolicy(_ policy: CatbirdAccessibilityPolicy) {
        CatbirdAccessibilityRuntime.update(policy)
        #if os(iOS)
        CatbirdUIMotion.updateAccessibilityPolicy(policy)
        #endif
    }

    private func syncUIMotionPolicy() {
        let policy = accessibilityPolicy
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                Self.applyAccessibilityPolicy(policy)
            }
        } else {
            Task { @MainActor in
                Self.applyAccessibilityPolicy(policy)
            }
        }
    }

    init() {
        #if os(iOS)
        let center = NotificationCenter.default
        let names = [UIAccessibility.reduceMotionStatusDidChangeNotification,
                     UIAccessibility.prefersCrossFadeTransitionsStatusDidChange,
                     UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
                     UIAccessibility.boldTextStatusDidChangeNotification]
        #elseif os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.accessibilityDisplayOptionsDidChangeNotification]
        #endif
        for name in names {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshSystemAccessibility() }
            }
            accessibilityObservers.append((center, observer))
        }
        Task { @MainActor [weak self] in self?.refreshSystemAccessibility() }
    }

    deinit {
        for (center, observer) in accessibilityObservers { center.removeObserver(observer) }
        notificationDebounceTimer?.invalidate()
    }

    @MainActor func refreshSystemAccessibility(_ snapshot: SystemAccessibilitySnapshot? = nil) {
        systemAccessibility = snapshot ?? .current
        syncUIMotionPolicy()
    }

    @MainActor
    func resolvePendingChanges(for accountDID: String, decision: PendingDecision) async -> PendingResolution {
        guard self.accountDID == accountDID else { return .accountChanged }
        guard !isLocalChangesSuspended else { return .unavailable }
        switch decision {
        case .save:
            guard modelContext != nil, savedSettings != nil else { return .unavailable }
            return persistPendingChanges(for: accountDID) ? .resolved : .saveFailed
        case .discard:
            guard hasPendingChanges else { return persistenceState == .ready ? .resolved : .unavailable }
            let confirmedDisplay = savedSettings ?? pendingBaselines[accountDID]
            generation &+= 1
            notificationDebounceTimer?.invalidate()
            notificationDebounceTimer = nil
            pendingDrafts.removeValue(forKey: accountDID)
            pendingBaselines.removeValue(forKey: accountDID)
            pendingEffects.removeValue(forKey: accountDID)
            if let confirmedDisplay, let current = settingsModel, current.id == confirmedDisplay.id {
                updateModelIfChanged(from: confirmedDisplay, into: current)
                syncUIMotionPolicy()
            } else {
                settingsModel = confirmedDisplay.map { snapshot($0, accountDID: accountDID) }
            }
            persistenceState = savedSettings == nil ? .unavailable : .ready
            return .resolved
        }
    }

    @discardableResult
    func persistPendingChanges(for accountDID: String) -> Bool {
        guard self.accountDID == accountDID, !isLocalChangesSuspended else { return false }
        return persistPendingChanges()
    }

    /// Close every ordinary edit path before the account switch's first suspension point.
    @MainActor @discardableResult
    func suspendLocalChanges(for accountDID: String) -> Bool {
        guard self.accountDID == accountDID,
              suspendedAccountDID == nil || suspendedAccountDID == accountDID else { return false }
        suspendedAccountDID = accountDID
        accountSwitchFlushFailure = nil
        generation &+= 1
        notificationDebounceTimer?.invalidate()
        notificationDebounceTimer = nil
        admittedEffectIdentities.removeAll()
        return true
    }

    /// The switch owner calls this synchronously after draining the account's actual work.
    @MainActor @discardableResult
    func flushPendingChangesForAccountSwitch(for accountDID: String) -> Bool {
        guard self.accountDID == accountDID, suspendedAccountDID == accountDID else {
            accountSwitchFlushFailure = .accountChanged
            return false
        }
        if pendingDrafts[accountDID] != nil, !persistPendingChanges(allowSuspended: true) {
            accountSwitchFlushFailure = .saveFailed
            return false
        }
        // Retirement would destroy this manager. A committed row alone cannot replace
        // a retained compatibility action, such as clearing the legacy language filter.
        guard (pendingEffects[accountDID] ?? [:]).isEmpty,
              (startedEffectIdentities[accountDID] ?? []).isEmpty else {
            accountSwitchFlushFailure = .unfinishedChanges
            return false
        }
        accountSwitchFlushFailure = nil
        return true
    }

    /// Reopen only the retained source that the lifecycle owner has verified as active.
    @MainActor @discardableResult
    func resumeLocalChanges(for accountDID: String) -> Bool {
        guard self.accountDID == accountDID, suspendedAccountDID == accountDID,
              persistence.isActiveAccount(accountDID, self) else { return false }
        suspendedAccountDID = nil
        generation &+= 1
        admittedEffectIdentities.removeAll()
        if pendingDrafts[accountDID] != nil, persistenceState == .saving {
            settingsModel = savedSettings.map { snapshot($0, accountDID: accountDID) }
            persistenceState = .saveFailed
        }
        publishSavedSettings(accountDID: accountDID, generation: generation, notify: true, allowPendingDraft: true)
        return true
    }

    /// A player may open only after the complete provider choice is committed.
    @MainActor @discardableResult
    func applyExternalMediaConsent(_ consent: ExternalMediaConsent, providers: [ExternalMediaProvider]) -> Bool {
        guard canEditPersistedSettings, let settingsModel, let accountDID,
              persistence.isActiveAccount(accountDID, self) else { return false }
        for provider in providers { settingsModel.setConsent(consent, for: provider) }
        saveChanges()
        return persistPendingChanges()
    }

    /// Detaches the SwiftData context and its retained container when the owning AppState cleans up.
    @MainActor
    func detachModelContext() {
        modelContext = nil
        modelContainer = nil
    }

    func configure(accountDID: String) {
        guard !isLocalChangesSuspended else { return }
        guard self.accountDID != accountDID else { return }
        generation &+= 1
        // Retain the originating account's attempt until Save or Discard resolves it.
        notificationDebounceTimer?.invalidate()
        notificationDebounceTimer = nil
        self.accountDID = accountDID
        modelContext = nil
        modelContainer = nil
        settingsModel = nil
        savedSettings = nil
        persistenceState = .unavailable
        isInitializing = true
    }

    func initialize(with modelContext: ModelContext, accountDID: String, notifyOnSuccess: Bool = false) {
        guard !isLocalChangesSuspended else { return }
        configure(accountDID: accountDID)
        generation &+= 1
        let attemptGeneration = generation
        notificationDebounceTimer?.invalidate()
        notificationDebounceTimer = nil
        self.modelContext = modelContext
        self.modelContainer = modelContext.container
        isInitializing = true
        let context = ModelContext(modelContext.container)
        context.autosaveEnabled = false
        do {
            let row: AppSettingsModel
            let existing = try persistence.fetch(context, accountDID)
            guard isCurrent(accountDID, generation: attemptGeneration) else { return }
            if let existing {
                row = existing
            } else {
                row = AppSettingsModel(accountDID: accountDID)
                if let legacy = try AppSettingsModel.legacySettingsForMigration(in: context) {
                    AppSettingsModel.copySettings(from: legacy, to: row)
                    context.delete(legacy)
                } else {
                    let allowLegacyFallback = try !AppSettingsModel.hasPerAccountSettings(in: context)
                    row.migrateFromUserDefaults(accountDID: accountDID, includeLegacyFallback: allowLegacyFallback, writeWidgetBackup: false, defaults: standardDefaults)
                }
                context.insert(row)
                try persistence.save(context)
            }
            guard isCurrent(accountDID, generation: attemptGeneration) else { return }
            savedSettings = snapshot(row, accountDID: accountDID)
            if let existingModel = settingsModel, existingModel.id == row.id {
                updateModelIfChanged(from: row, into: existingModel)
                syncUIMotionPolicy()
            } else {
                settingsModel = snapshot(row, accountDID: accountDID)
            }
            // A repeat initialization must not silently discard a failed or debounced attempt.
            persistenceState = pendingDrafts[accountDID] == nil ? .ready : .saveFailed
            isInitializing = false
            // A successful reload confirms this snapshot even while an older edit awaits Retry Saving.
            saveThemeSettingsToUserDefaults(allowPendingDraft: true)
            publishSavedSettings(
                accountDID: accountDID, generation: attemptGeneration,
                notify: notifyOnSuccess, allowPendingDraft: true
            )
        } catch {
            guard isCurrent(accountDID, generation: attemptGeneration) else { return }
            if let saved = savedSettings, let current = settingsModel, current.id == saved.id {
                updateModelIfChanged(from: saved, into: current)
                syncUIMotionPolicy()
            } else {
                settingsModel = savedSettings.map { snapshot($0, accountDID: accountDID) }
            }
            persistenceState = .unavailable
            isInitializing = false
            logger.error("Local settings could not be loaded: \(error.localizedDescription)")
        }
    }

    func retryPersistence() {
        guard !isLocalChangesSuspended, let accountDID, let modelContext else { return }
        switch persistenceState {
        case .unavailable:
            initialize(with: modelContext, accountDID: accountDID, notifyOnSuccess: true)
        case .saveFailed:
            _ = persistPendingChanges()
        case .ready, .saving:
            break
        }
    }

    /// Coalesce effects by purpose; retries apply only the effect belonging to the retained draft.
    func afterPendingSave(key: String = "settings", description: String? = nil, _ action: @escaping @MainActor () async -> Void) {
        guard !isLocalChangesSuspended, let accountDID, pendingDrafts[accountDID] != nil else { return }
        pendingEffects[accountDID, default: [:]][key] = PendingEffect(description: description, action: action)
    }

    private func publishSavedSettings(
        accountDID: String, generation: UInt64, notify: Bool, allowPendingDraft: Bool = false
    ) {
        let confirmed = savedSettings
        Task { @MainActor [weak self] in
            guard let self, self.isCurrent(accountDID, generation: generation),
                  !self.isLocalChangesSuspended,
                  self.savedSettings === confirmed,
                  self.persistenceState == .ready || (allowPendingDraft && self.persistenceState == .saveFailed)
            else { return }
            if self.persistence.isActiveAccount(accountDID, self) {
                self.saveThemeSettingsToUserDefaults(writesActiveBackup: true, allowPendingDraft: allowPendingDraft)
                PlatformHaptics.isEnabled = HapticsPolicy.isEnabled(disableHaptics: confirmed?.disableHaptics ?? false)
            }
            if notify {
                NotificationCenter.default.post(
                    name: NSNotification.Name("AppSettingsChanged"), object: self,
                    userInfo: ["accountDID": accountDID]
                )
            }
            self.applyPendingEffects(accountDID: accountDID, generation: generation)
        }
    }

    @MainActor
    private func applyPendingEffects(accountDID: String, generation: UInt64) {
        for (key, effect) in pendingEffects[accountDID] ?? [:] {
            guard !isLocalChangesSuspended, isCurrent(accountDID, generation: generation),
                  persistenceState == .ready, persistence.isActiveAccount(accountDID, self),
                  !admittedEffectIdentities.contains(effect.identity) else { continue }
            admittedEffectIdentities.insert(effect.identity)
            let admitted = persistence.startEffect { @MainActor [weak self] in
                defer {
                    self?.admittedEffectIdentities.remove(effect.identity)
                    self?.startedEffectIdentities[accountDID]?.remove(effect.identity)
                }
                guard let self, self.isCurrent(accountDID, generation: generation),
                      !self.isLocalChangesSuspended,
                      self.persistenceState == .ready,
                      self.persistence.isActiveAccount(accountDID, self),
                      self.pendingEffects[accountDID]?[key]?.identity == effect.identity else { return }
                self.pendingEffects[accountDID]?.removeValue(forKey: key)
                self.startedEffectIdentities[accountDID, default: []].insert(effect.identity)
                await effect.action()
            }
            if !admitted { admittedEffectIdentities.remove(effect.identity) }
        }
    }

    /// Flush the current account's pending edit. Returns true only after a successful save.
    @discardableResult
    func persistPendingChanges() -> Bool {
        guard !isLocalChangesSuspended else { return false }
        return persistPendingChanges(allowSuspended: false)
    }

    private func persistPendingChanges(allowSuspended: Bool) -> Bool {
        guard allowSuspended || !isLocalChangesSuspended else { return false }
        guard let accountDID, let modelContext, let draft = pendingDrafts[accountDID] else {
            if !isLocalChangesSuspended, persistenceState == .ready, let accountDID {
                publishSavedSettings(accountDID: accountDID, generation: generation, notify: false)
            }
            return persistenceState == .ready
        }
        let attemptGeneration = generation
        notificationDebounceTimer?.invalidate()
        notificationDebounceTimer = nil
        let context = ModelContext(modelContext.container)
        context.autosaveEnabled = false
        do {
            guard let row = try persistence.fetch(context, accountDID) else {
                throw CocoaError(.persistentStoreOperation)
            }
            guard isCurrent(accountDID, generation: attemptGeneration) else { return false }
            AppSettingsModel.copySettings(from: draft, to: row, changedFrom: pendingBaselines[accountDID])
            try persistence.save(context)
            guard isCurrent(accountDID, generation: attemptGeneration) else { return false }
            savedSettings = snapshot(row, accountDID: accountDID)
            if let existingModel = settingsModel, existingModel.id == row.id {
                updateModelIfChanged(from: row, into: existingModel)
                syncUIMotionPolicy()
            } else {
                settingsModel = snapshot(row, accountDID: accountDID)
            }
            pendingDrafts.removeValue(forKey: accountDID)
            pendingBaselines.removeValue(forKey: accountDID)
            persistenceState = .ready
            saveThemeSettingsToUserDefaults()
            publishSavedSettings(accountDID: accountDID, generation: attemptGeneration, notify: true)
            return true
        } catch {
            guard isCurrent(accountDID, generation: attemptGeneration) else { return false }
            // Drop the private context; only the detached attempted values survive for Retry.
            if let saved = savedSettings, let current = settingsModel, current.id == saved.id {
                updateModelIfChanged(from: saved, into: current)
                syncUIMotionPolicy()
            } else {
                settingsModel = savedSettings.map { snapshot($0, accountDID: accountDID) }
            }
            persistenceState = .saveFailed
            logger.error("Local settings were not saved: \(error.localizedDescription)")
            return false
        }
    }

    private func snapshot(_ source: AppSettingsModel, accountDID: String) -> AppSettingsModel {
        let copy = AppSettingsModel(accountDID: accountDID)
        AppSettingsModel.copySettings(from: source, to: copy)
        return copy
    }

    private func isCurrent(_ accountDID: String, generation: UInt64) -> Bool {
        self.accountDID == accountDID && self.generation == generation
    }

    private var standardDefaults: UserDefaults { persistence.standardDefaults }
    private var accountScopedDefaultsDID: String? { accountDID }
    private var shouldUseRuntimeLegacyFallback: Bool {
        AppSettingsModel.shouldUseLegacyFallback(for: accountScopedDefaultsDID, defaults: standardDefaults)
    }

    private func saveChanges() {
        guard !isInitializing, canEditPersistedSettings,
              let accountDID, let settingsModel else { return }
        if pendingBaselines[accountDID] == nil, let savedSettings {
            pendingBaselines[accountDID] = snapshot(savedSettings, accountDID: accountDID)
        }
        pendingDrafts[accountDID] = snapshot(settingsModel, accountDID: accountDID)
        persistenceState = .saving
        let attemptGeneration = generation
        notificationDebounceTimer?.invalidate()
        notificationDebounceTimer = persistence.scheduleSave { [weak self] in
            guard let self, self.isCurrent(accountDID, generation: attemptGeneration) else { return }
            self.persistPendingChanges()
        }
    }

    /// Save critical settings to UserDefaults as backup
    private func saveThemeSettingsToUserDefaults(writesActiveBackup: Bool = false, allowPendingDraft: Bool = false) {
        guard !writesActiveBackup || !isLocalChangesSuspended else { return }
        guard persistenceState == .ready || (allowPendingDraft && persistenceState == .saveFailed),
              let confirmed = savedSettings else { return }
        let theme = confirmed.theme
        let darkThemeMode = confirmed.darkThemeMode
        let accentColor = confirmed.accentColor
        let fontStyle = confirmed.fontStyle
        let fontSize = confirmed.fontSize
        let lineSpacing = confirmed.lineSpacing
        let letterSpacing = confirmed.letterSpacing
        let dynamicTypeEnabled = confirmed.dynamicTypeEnabled
        let maxDynamicTypeSize = confirmed.maxDynamicTypeSize
        let useWebViewEmbeds = confirmed.useWebViewEmbeds
        let defaults = standardDefaults
        if writesActiveBackup {
            AppSettingsModel.markActiveSettingsAccount(accountScopedDefaultsDID, defaults: defaults)
        }

        // The global/widget backup belongs only to the active account.
        if writesActiveBackup {
        // Save theme settings
        defaults.set(theme, forKey: "theme")
        defaults.set(darkThemeMode, forKey: "darkThemeMode")
        defaults.set(accentColor, forKey: "accentColor")
        
        // Save font settings for reliability
        defaults.set(fontStyle, forKey: "fontStyle")
        defaults.set(fontSize, forKey: "fontSize")
        defaults.set(lineSpacing, forKey: "lineSpacing")
        defaults.set(letterSpacing, forKey: "letterSpacing")
        defaults.set(dynamicTypeEnabled, forKey: "dynamicTypeEnabled")
        defaults.set(maxDynamicTypeSize, forKey: "maxDynamicTypeSize")
        
        // Save webview settings for persistence
        defaults.set(useWebViewEmbeds, forKey: "useWebViewEmbeds")
        for provider in ExternalMediaProvider.allCases {
            let consent = confirmed.consent(for: provider)
            defaults.set(consent.rawValue, forKey: "externalMediaConsent.\(provider.rawValue)")
        }
        }
        if let accountDID = accountScopedDefaultsDID {
            let accountScopedThemeKeys = [
                ("theme", theme),
                ("darkThemeMode", darkThemeMode),
                ("accentColor", accentColor),
                ("fontStyle", fontStyle),
                ("fontSize", fontSize),
                ("lineSpacing", lineSpacing),
                ("letterSpacing", letterSpacing),
                ("maxDynamicTypeSize", maxDynamicTypeSize),
            ]

            for (key, value) in accountScopedThemeKeys {
                defaults.set(value, forKey: AppSettingsModel.scopedKey(key, accountDID: accountDID))
            }

            let accountScopedBoolKeys: [(String, Bool)] = [
                ("dynamicTypeEnabled", dynamicTypeEnabled),
                ("useWebViewEmbeds", useWebViewEmbeds),
            ]
            for provider in ExternalMediaProvider.allCases {
                let consent = confirmed.consent(for: provider)
                defaults.set(
                    consent.rawValue,
                    forKey: AppSettingsModel.scopedKey("externalMediaConsent.\(provider.rawValue)", accountDID: accountDID)
                )
            }

            for (key, value) in accountScopedBoolKeys {
                defaults.set(value, forKey: AppSettingsModel.scopedKey(key, accountDID: accountDID))
            }
        }
        
        // Also save to app group for widgets
        if writesActiveBackup {
            let groupDefaults = persistence.sharedDefaults
            groupDefaults.set(theme, forKey: "theme")
            groupDefaults.set(darkThemeMode, forKey: "darkThemeMode")
        }
        
        logger.debug("Settings saved to UserDefaults: theme=\(self.theme), darkMode=\(self.darkThemeMode), webViewEmbeds=\(self.useWebViewEmbeds)")
    }
    
    /// Load theme settings from UserDefaults if SwiftData is not available
    private func loadThemeSettingsFromUserDefaults() -> (theme: String, darkThemeMode: String) {
        let defaults = standardDefaults
        let savedTheme = AppSettingsModel.stringValue(
            for: "theme",
            accountDID: accountScopedDefaultsDID,
            defaults: defaults,
            includeLegacyFallback: shouldUseRuntimeLegacyFallback
        ) ?? "system"
        let savedDarkMode = AppSettingsModel.stringValue(
            for: "darkThemeMode",
            accountDID: accountScopedDefaultsDID,
            defaults: defaults,
            includeLegacyFallback: shouldUseRuntimeLegacyFallback
        ) ?? "dim"
        
        return (theme: savedTheme, darkThemeMode: savedDarkMode)
    }

    /// Load accent color from UserDefaults if SwiftData is not available
    private func loadAccentColorFromUserDefaults() -> String {
        AppSettingsModel.stringValue(
            for: "accentColor",
            accountDID: accountScopedDefaultsDID,
            defaults: standardDefaults,
            includeLegacyFallback: shouldUseRuntimeLegacyFallback
        ) ?? "default"
    }
    
    /// Load font settings from UserDefaults if SwiftData is not available
    private func loadFontSettingsFromUserDefaults() -> (fontStyle: String, fontSize: String, lineSpacing: String, letterSpacing: String, dynamicTypeEnabled: Bool, maxDynamicTypeSize: String) {
        let defaults = standardDefaults
        
        let savedFontStyle = AppSettingsModel.stringValue(for: "fontStyle", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? "system"
        let savedFontSize = AppSettingsModel.stringValue(for: "fontSize", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? "default"
        let savedLineSpacing = AppSettingsModel.stringValue(for: "lineSpacing", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? "normal"
        let savedLetterSpacing = AppSettingsModel.stringValue(for: "letterSpacing", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? "normal"
        let savedDynamicTypeEnabled = AppSettingsModel.boolValue(for: "dynamicTypeEnabled", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? true
        let savedMaxDynamicTypeSize = AppSettingsModel.stringValue(for: "maxDynamicTypeSize", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? "accessibility1"
        
        return (
            fontStyle: savedFontStyle,
            fontSize: savedFontSize,
            lineSpacing: savedLineSpacing,
            letterSpacing: savedLetterSpacing,
            dynamicTypeEnabled: savedDynamicTypeEnabled,
            maxDynamicTypeSize: savedMaxDynamicTypeSize
        )
    }
    
    /// Load webview settings from UserDefaults if SwiftData is not available
    private func loadWebViewSettingsFromUserDefaults() -> (useWebViewEmbeds: Bool, placeholder: Void) {
        let defaults = standardDefaults
        let savedUseWebViewEmbeds = AppSettingsModel.boolValue(for: "useWebViewEmbeds", accountDID: accountScopedDefaultsDID, defaults: defaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? true
        return (
            useWebViewEmbeds: savedUseWebViewEmbeds,
            placeholder: ()
        )
    }
    // MARK: - External Media Preferences
    func externalMediaConsent(for provider: ExternalMediaProvider) -> ExternalMediaConsent {
        if let settingsModel = settingsModel {
            return settingsModel.consent(for: provider)
        }
        return loadExternalMediaConsentFromUserDefaults(for: provider)
    }

    func setExternalMediaConsent(_ consent: ExternalMediaConsent, for provider: ExternalMediaProvider) {
        guard canEditPersistedSettings else { return }
        guard externalMediaConsent(for: provider) != consent else { return }
        settingsModel?.setConsent(consent, for: provider)
        saveChanges()
    }

    func setExternalMediaConsentForAllProviders(_ consent: ExternalMediaConsent) {
        for provider in ExternalMediaProvider.allCases {
            setExternalMediaConsent(consent, for: provider)
        }
    }

    private func loadExternalMediaConsentFromUserDefaults(for provider: ExternalMediaProvider) -> ExternalMediaConsent {
        let key = "externalMediaConsent.\(provider.rawValue)"
        if let raw = AppSettingsModel.stringValue(
            for: key,
            accountDID: accountScopedDefaultsDID,
            defaults: standardDefaults,
            includeLegacyFallback: false
        ), let consent = ExternalMediaConsent(rawValue: raw) {
            return consent
        }
        return .undecided
    }

    // MARK: - Public Methods

    /// Reset only the visual choices managed by Appearance, preserving accessibility and account data.
    func resetAppearanceToDefaults() {
        guard canEditPersistedSettings, let settingsModel else { return }
        let reset = snapshot(settingsModel, accountDID: accountDID ?? "")
        reset.resetAppearanceToDefaults()
        updateModelIfChanged(from: reset, into: settingsModel)
        saveChanges()
    }

    /// Reset all settings to defaults
    func resetToDefaults() {
        guard canEditPersistedSettings, let settingsModel else { return }
        let reset = AppSettingsModel()
        updateModelIfChanged(from: reset, into: settingsModel)
        syncUIMotionPolicy()
        saveChanges()
    }
    
    /// Apply initial theme settings even before SwiftData is fully initialized
    /// This ensures theme is applied immediately on app startup
    func applyInitialThemeSettings(to themeManager: ThemeManager) {
        // Temporarily set isInitializing to true to prevent notification loops
        let wasInitializing = isInitializing
        isInitializing = true
        defer { isInitializing = wasInitializing }
        
        let themeSettings = loadThemeSettingsFromUserDefaults()
        
        logger.info("Applying initial theme settings from UserDefaults: theme=\(themeSettings.theme), darkMode=\(themeSettings.darkThemeMode)")
        
        let savedAccentColor = loadAccentColorFromUserDefaults()
        themeManager.applyTheme(
            theme: themeSettings.theme,
            darkThemeMode: themeSettings.darkThemeMode,
            accentColor: savedAccentColor,
            isInitialBootstrap: true
        )

        // Keep the legacy global backup aligned with the active account so early launch
        // reads (such as navigation font bootstrap) use the most recently active profile.
        saveThemeSettingsToUserDefaults()
    }
    
    /// Apply initial font settings immediately from UserDefaults if SwiftData is not available
    /// This ensures fonts are applied immediately on app startup
    func applyInitialFontSettings(to fontManager: FontManager) {
        // Temporarily set isInitializing to true to prevent notification loops
        let wasInitializing = isInitializing
        isInitializing = true
        defer { isInitializing = wasInitializing }
        
        // Create a temporary AppSettingsModel to get all current settings
        let currentSettings = AppSettingsModel()
        
        // Load settings from UserDefaults if SwiftData isn't available yet
        if settingsModel == nil {
            let fontSettings = loadFontSettingsFromUserDefaults()
            currentSettings.fontStyle = fontSettings.fontStyle
            currentSettings.fontSize = fontSettings.fontSize
            currentSettings.lineSpacing = fontSettings.lineSpacing
            currentSettings.letterSpacing = fontSettings.letterSpacing
            currentSettings.dynamicTypeEnabled = fontSettings.dynamicTypeEnabled
            currentSettings.maxDynamicTypeSize = fontSettings.maxDynamicTypeSize
            currentSettings.boldText = AppSettingsModel.boolValue(for: "boldText", accountDID: accountScopedDefaultsDID, defaults: standardDefaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? defaults.boldText
            currentSettings.increaseContrast = AppSettingsModel.boolValue(for: "increaseContrast", accountDID: accountScopedDefaultsDID, defaults: standardDefaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? defaults.increaseContrast
            currentSettings.displayScale = AppSettingsModel.doubleValue(for: "displayScale", accountDID: accountScopedDefaultsDID, defaults: standardDefaults, includeLegacyFallback: shouldUseRuntimeLegacyFallback) ?? defaults.displayScale
        } else {
            // Copy from existing settings model
            if let model = settingsModel {
                currentSettings.fontStyle = model.fontStyle
                currentSettings.fontSize = model.fontSize
                currentSettings.lineSpacing = model.lineSpacing
                currentSettings.letterSpacing = model.letterSpacing
                currentSettings.dynamicTypeEnabled = model.dynamicTypeEnabled
                currentSettings.maxDynamicTypeSize = model.maxDynamicTypeSize
                currentSettings.boldText = model.boldText
                currentSettings.increaseContrast = model.increaseContrast
                currentSettings.displayScale = model.displayScale
            }
        }
        
        logger.info("Applying initial font and accessibility settings: style=\(currentSettings.fontStyle), size=\(currentSettings.fontSize), spacing=\(currentSettings.lineSpacing), bold=\(currentSettings.boldText), contrast=\(currentSettings.increaseContrast), scale=\(currentSettings.displayScale)")
        
        fontManager.applyAllFontSettings(from: currentSettings, notify: false)
    }
}

// MARK: - Tracked Settings

@AppSettingsSync(modelType: AppSettingsModel.self, untrackedSyncKeys: ["externalMediaConsents"])
extension AppSettings: AppSettingsModelSchemaProtocol {
    // Appearance
    @TrackedSetting(fallback: .theme) var theme: String
    @TrackedSetting(fallback: .theme) var darkThemeMode: String
    @TrackedSetting(fallback: .accentColor) var accentColor: String
    @TrackedSetting(fallback: .font) var fontStyle: String
    @TrackedSetting(fallback: .font) var fontSize: String
    @TrackedSetting(fallback: .font) var lineSpacing: String
    @TrackedSetting(fallback: .font) var letterSpacing: String
    @TrackedSetting(fallback: .font) var dynamicTypeEnabled: Bool
    @TrackedSetting(fallback: .font) var maxDynamicTypeSize: String

    // Accessibility
    @TrackedSetting var requireAltText: Bool
    @TrackedSetting var largerAltTextBadges: Bool
    @TrackedSetting var disableHaptics: Bool

    // Motion Settings
    @TrackedSetting var reduceMotion: Bool
    @TrackedSetting var prefersCrossfade: Bool

    // Display Settings
    @TrackedSetting var increaseContrast: Bool
    @TrackedSetting var boldText: Bool
    @TrackedSetting var displayScale: Double

    // Reading Settings
    @TrackedSetting var showReadingTimeEstimates: Bool
    @TrackedSetting var highlightLinks: Bool
    @TrackedSetting var linkStyle: String

    // Interaction Settings
    @TrackedSetting var confirmBeforeActions: Bool
    @TrackedSetting var longPressDuration: Double
    @TrackedSetting var shakeToUndo: Bool

    // Attribution Settings
    @TrackedSetting var enableViaAttribution: Bool

    // Content and Media
    @TrackedSetting var sensitiveContentScanningEnabled: Bool
    @TrackedSetting var autoplayVideos: Bool
    @TrackedSetting var useInAppBrowser: Bool
    @TrackedSetting var showTrendingTopics: Bool
    @TrackedSetting var showTrendingVideos: Bool
    @TrackedSetting var trendingTopicsSource: String

    // Thread Preferences
    @TrackedSetting var threadSortOrder: String
    @TrackedSetting var prioritizeFollowedUsers: Bool
    @TrackedSetting var threadedReplies: Bool
    @TrackedSetting var showHiddenPosts: Bool

    // Feed Preferences
    @TrackedSetting var showSavedFeedSamples: Bool

    // WebView Embeds
    @TrackedSetting(fallback: .webView) var useWebViewEmbeds: Bool

    // Languages
    @TrackedSetting var appLanguage: String
    @TrackedSetting var primaryLanguage: String
    @TrackedSetting var contentLanguages: [String]
    @TrackedSetting(alwaysSave: true) var hideNonPreferredLanguages: Bool
    @TrackedSetting var showLanguageIndicators: Bool

    // Privacy
    @TrackedSetting var loggedOutVisibility: Bool

    // MLS Chat
    @TrackedSetting var mlsMessageRetentionDays: Int
}

extension AppSettings {
    var resolvedTrendingTopicsSource: TrendingTopicsSource {
        get { TrendingTopicsSource(rawValue: trendingTopicsSource) ?? .communities }
        set { trendingTopicsSource = newValue.rawValue }
    }

  /// Device-scoped ATProto Developer Mode preference (observable UserDefaults-backed).
  var atprotoDeveloperMode: Bool {
    get { ATProtoDeveloperSettings.shared.isEnabled }
    set {
      guard ATProtoDeveloperSettings.shared.isEnabled != newValue else { return }
      ATProtoDeveloperSettings.shared.isEnabled = newValue
      NotificationCenter.default.post(name: NSNotification.Name("AppSettingsChanged"), object: nil)
    }
  }
}

// MARK: - Environment

private enum AppSettingsEnvironmentDefault {
    static let value = AppSettings()
}

extension EnvironmentValues {
    @Entry var appSettings: AppSettings = AppSettingsEnvironmentDefault.value
}
