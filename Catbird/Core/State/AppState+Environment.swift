import SwiftUI

extension EnvironmentValues {
    @Entry var adultContentEnabled = false
}

private struct AppStateThemeEnvironmentModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let themeManager: ThemeManager
    let appSettings: AppSettings

    func body(content: Content) -> some View {
        let accessibilityPolicy = appSettings.accessibilityPolicy
        let effectiveScheme = themeManager.effectiveColorScheme(for: colorScheme)
        let effectiveContrast = accessibilityPolicy.effectiveColorSchemeContrast(
            systemContrast: colorSchemeContrast
        )
        let resolvedTheme = themeManager.resolvedTheme(
            for: effectiveScheme,
            contrast: effectiveContrast
        )
        content
            .environment(\.colorScheme, effectiveScheme)
            .environment(\.themeManager, themeManager)
            .environment(\.catbirdTheme, resolvedTheme)
            .environment(\.catbirdAccessibilityPolicy, accessibilityPolicy)
    }
}

private struct AppStateMediaZoomEnvironmentModifier: ViewModifier {
    let appState: AppState

    func body(content: Content) -> some View {
        #if os(iOS)
        content.environment(appState.mediaZoomCoordinator)
        #else
        content
        #endif
    }
}

extension View {
    func applyAppStateEnvironment(_ appState: AppState) -> some View {
        self
            .environment(appState)
            .environment(\.appSettings, appState.appSettings)
            .environment(\.moderationPolicy, appState.moderationPolicy)
            .environment(\.adultContentEnabled, appState.moderationPolicy.adultContentEnabled)
            .modifier(
                AppStateThemeEnvironmentModifier(
                    themeManager: appState.themeManager,
                    appSettings: appState.appSettings
                )
            )
            .modifier(AppStateMediaZoomEnvironmentModifier(appState: appState))
    }
}
