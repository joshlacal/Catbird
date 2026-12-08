import Foundation
import os
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Bundle Extension for Language Support

extension Bundle {
    fileprivate static let languageKey = "AppleLanguages"

    fileprivate struct LanguageBundleState: @unchecked Sendable {
        var isSwizzled = false
        var overrideBundle: Bundle?
        var activeLanguage = "system"
    }

    fileprivate static let languageState = OSAllocatedUnfairLock(initialState: LanguageBundleState())

    /// Returns the explicit app-domain `AppleLanguages` override, ignoring the OS global domain.
    fileprivate static var appDomainOverrideLanguage: String? {
        guard let bundleID = Bundle.main.bundleIdentifier,
              let domain = UserDefaults.standard.persistentDomain(forName: bundleID),
              let languages = domain[languageKey] as? [String] else {
            return nil
        }
        return languages.first
    }

    private static func resolveLocalizationBundle(forPreferences preferences: [String]?) -> Bundle? {
        guard let matched = Bundle.preferredLocalizations(
            from: Bundle.main.localizations,
            forPreferences: preferences
        ).first,
              let path = Bundle.main.path(forResource: matched, ofType: "lproj") else {
            return nil
        }
        return Bundle(path: path)
    }

    static func setLanguage(_ language: String) {
        let normalized = language.isEmpty ? "system" : language
        let previousOverride = appDomainOverrideLanguage

        if normalized == "system" {
            let hadAppOverride = previousOverride != nil
            // Only touch UserDefaults when an explicit app-domain override was previously stored.
            if hadAppOverride {
                UserDefaults.standard.removeObject(forKey: languageKey)
            }

            let wasSwizzled = languageState.withLock { $0.isSwizzled }
            guard hadAppOverride || wasSwizzled else {
                languageState.withLock { state in
                    state.overrideBundle = nil
                    state.activeLanguage = "system"
                }
                return
            }

            // Foundation locks `Bundle.main.preferredLocalizations` to the launch-time
            // `AppleLanguages` override for the process lifetime, so after clearing an
            // explicit override at runtime we resolve the system `.lproj` bundle once
            // and cache it in `LanguageBundle`.
            let systemPreferences = UserDefaults.standard.stringArray(forKey: languageKey)
            let systemBundle = resolveLocalizationBundle(forPreferences: systemPreferences)
            let needsSwizzle = languageState.withLock { state -> Bool in
                state.overrideBundle = systemBundle
                state.activeLanguage = "system"
                if !state.isSwizzled {
                    state.isSwizzled = true
                    return true
                }
                return false
            }
            if needsSwizzle {
                object_setClass(Bundle.main, LanguageBundle.self)
            }
            return
        }

        if previousOverride != normalized {
            UserDefaults.standard.set([normalized], forKey: languageKey)
        }

        let resolvedBundle = Bundle.main.path(forResource: normalized, ofType: "lproj")
            .flatMap { Bundle(path: $0) }
            ?? resolveLocalizationBundle(forPreferences: [normalized])

        let needsSwizzle = languageState.withLock { state -> Bool in
            state.overrideBundle = resolvedBundle
            state.activeLanguage = normalized
            if !state.isSwizzled {
                state.isSwizzled = true
                return true
            }
            return false
        }

        if needsSwizzle {
            // Only swizzle Bundle.main when a non-system override language is actually active.
            object_setClass(Bundle.main, LanguageBundle.self)
        }
    }

    static var currentLanguage: String {
        return UserDefaults.standard.stringArray(forKey: languageKey)?.first ?? "system"
    }
}

// MARK: - Private Language Bundle

private class LanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        let overrideBundle = Bundle.languageState.withLock { $0.overrideBundle }
        if let bundle = overrideBundle {
            return bundle.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}


/// The interface language belongs to the device, independently of account reading preferences.
struct InterfaceLanguagePreferences {
    var defaults: UserDefaults = AppSettingsModel.sharedDefaults()
    var apply: @MainActor (String) -> Void = { AppLanguageManager.shared.applyLanguage($0) }

    var selectedLanguage: String {
        defaults.string(forKey: "appLanguage") ?? Bundle.currentLanguage
    }

    @MainActor func select(_ language: String) {
        defaults.set(language, forKey: "appLanguage")
        apply(language)
    }

    static func availableLanguages(in bundle: Bundle = .main) -> [String] {
        let codes = bundle.localizations + [bundle.developmentLocalization].compactMap { $0 }
        return Set(codes.filter { $0 != "Base" && !$0.isEmpty }).sorted()
    }
}

// MARK: - App Language Manager

@MainActor
class AppLanguageManager {
    static let shared = AppLanguageManager()

    private init() {}

    /// Applies the persisted interface language during cold launch without forcing
    /// a synchronous window snapshot or rootViewController reset on the main thread.
    func applySavedLanguageAtLaunch(_ languageCode: String) {
        let normalized = languageCode.isEmpty ? "system" : languageCode
        let previousOverride = Bundle.appDomainOverrideLanguage ?? "system"
        guard normalized != "system" || previousOverride != "system" else {
            return
        }

        Bundle.setLanguage(normalized)

        if previousOverride != normalized {
            NotificationCenter.default.post(
                name: NSNotification.Name("AppLanguageDidChange"),
                object: nil,
                userInfo: ["language": normalized]
            )
        }
    }

    func applyLanguage(_ languageCode: String) {
        let normalized = languageCode.isEmpty ? "system" : languageCode
        let previousOverride = Bundle.appDomainOverrideLanguage ?? "system"
        Bundle.setLanguage(normalized)

        // Post notification for views to update
        NotificationCenter.default.post(
            name: NSNotification.Name("AppLanguageDidChange"),
            object: nil,
            userInfo: ["language": normalized]
        )

        guard previousOverride != normalized else { return }

        #if os(iOS)
        // For immediate effect, you might need to recreate the UI
        // This is typically done by resetting the root view controller
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let window = windowScene.windows.first {
            // Store the current root view controller
            let currentRoot = window.rootViewController

            // Create a snapshot for smooth transition
            if let snapshot = window.snapshotView(afterScreenUpdates: true) {
                window.addSubview(snapshot)

                // Recreate the root view controller
                // This forces all views to reload with the new language
                window.rootViewController = currentRoot

                // Animate the transition
                if UIAccessibility.isReduceMotionEnabled || (AppStateManager.shared.lifecycle.appState?.appSettings.effectiveReduceMotion ?? false) {
                    snapshot.removeFromSuperview()
                } else {
                    UIView.animate(withDuration: 0.3, animations: {
                        snapshot.alpha = 0
                    }) { _ in
                        snapshot.removeFromSuperview()
                    }
                }
            }
        }
        #elseif os(macOS)
        // On macOS, language changes typically require app restart
        // Post notification for any views that want to update immediately
        #endif
    }
}
