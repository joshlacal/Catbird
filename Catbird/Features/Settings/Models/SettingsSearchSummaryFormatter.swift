import Foundation

/// Shared search result summary formatter used by both iOS (`SettingsView`)
/// and macOS (`MacOSSettingsView`) Settings search.
enum SettingsSearchSummaryFormatter {
  /// Formats a search result's breadcrumb, scope, and optional confirmed live value.
  static func summary(
    for entry: SettingsSearchEntry,
    confirmedValue: String?
  ) -> String {
    let location = "\(entry.breadcrumb) · \(entry.scope)"
    guard let value = confirmedValue, !value.isEmpty else { return location }
    return "\(location) · \(value)"
  }

  /// Formats a search result summary with live confirmed values from `appState`.
  @MainActor
  static func summary(
    for entry: SettingsSearchEntry,
    appState: AppState,
    appLockEnabled: Bool? = nil
  ) -> String {
    let resolvedAppLockEnabled = appLockEnabled ?? AppStateManager.shared.appLock.isEnabled
    return summary(
      for: entry,
      confirmedValue: confirmedValue(
        for: entry.target,
        appState: appState,
        appLockEnabled: resolvedAppLockEnabled
      )
    )
  }

  /// Returns the confirmed live value for a search target, or `nil` when no live summary applies.
  @MainActor
  static func confirmedValue(
    for target: SettingsTarget,
    appState: AppState,
    appLockEnabled: Bool? = nil
  ) -> String? {
    guard let controlID = target.control?.rawValue else {
      return target.screen == .notifications ? appState.notificationManager.settingsSummary : nil
    }
    if controlID == "account.appLock" {
      return booleanLabel(appLockEnabled ?? AppStateManager.shared.appLock.isEnabled)
    }
    guard appState.appSettings.persistenceState == .ready else { return nil }
    return persistedControlValue(
      for: controlID,
      settings: appState.appSettings,
      isLanguageFilterEnabled: appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language")
    )
  }

  static func booleanLabel(_ enabled: Bool) -> String {
    if enabled {
      return String(localized: "On", comment: "Toggle state value shown in Settings search results.")
    }
    return String(localized: "Off", comment: "Toggle state value shown in Settings search results.")
  }

  static func themeLabel(for theme: String) -> String {
    switch theme {
    case "system":
      return String(localized: "Follow System", comment: "Theme setting value.")
    case "light":
      return String(localized: "Light", comment: "Theme setting value.")
    case "dark":
      return String(localized: "Dark", comment: "Theme setting value.")
    default:
      return theme.localizedCapitalized
    }
  }

  static func fontSizeLabel(for fontSize: String) -> String {
    switch fontSize {
    case "small":
      return String(localized: "Small", comment: "Font size setting value.")
    case "default":
      return String(localized: "Default", comment: "Font size setting value.")
    case "large":
      return String(localized: "Large", comment: "Font size setting value.")
    case "extraLarge":
      return String(localized: "Extra Large", comment: "Font size setting value.")
    default:
      return fontSize.localizedCapitalized
    }
  }

  @MainActor
  private static func persistedControlValue(
    for controlID: String,
    settings: AppSettings,
    isLanguageFilterEnabled: Bool
  ) -> String? {
    if controlID == "appearance.theme" {
      return themeLabel(for: settings.theme)
    }
    if controlID == "text.fontSize" {
      return fontSizeLabel(for: settings.fontSize)
    }
    let toggleStates: [String: Bool] = [
      "media.autoplayVideos": settings.autoplayVideos,
      "accessibility.altText": settings.requireAltText,
      "accessibility.reduceMotion": settings.effectiveReduceMotion,
      "accessibility.increaseContrast": settings.effectiveIncreaseContrast,
      "accessibility.boldText": settings.effectiveBoldText,
      "languages.hideOtherLanguages": settings.hideNonPreferredLanguages || isLanguageFilterEnabled,
      "privacy.attribution": settings.enableViaAttribution
    ]
    guard let enabled = toggleStates[controlID] else { return nil }
    return booleanLabel(enabled)
  }
}
