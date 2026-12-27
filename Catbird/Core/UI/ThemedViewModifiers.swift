import SwiftUI

// MARK: - Glass Intensity

enum GlassIntensity: Int {
    case subtle = 0
    case medium = 1
    case strong = 2
    
    var elevationLevel: ColorElevation {
        switch self {
        case .subtle: return .low
        case .medium: return .medium
        case .strong: return .high
        }
    }
}

// MARK: - Themed Background Modifiers

extension View {
    
    // MARK: - Primary Background
    
    /// Apply primary background color based on theme
    func themedPrimaryBackground(_ themeManager: ThemeManager, appSettings: AppSettings) -> some View {
        self.background {
            ThemedContrastAwareBackground(
                themeManager: themeManager,
                appSettings: appSettings
            ) { colorScheme, increaseContrast in
                CatbirdThemeColors.resolve(
                    themeManager: themeManager,
                    colorScheme: colorScheme,
                    contrast: increaseContrast ? .increased : .standard
                ).surface(.canvas)
            }
            .ignoresSafeArea(.all)
        }
    }
    
    // MARK: - Secondary Background
    
    /// Apply secondary background color based on theme
    func themedSecondaryBackground(_ themeManager: ThemeManager, appSettings: AppSettings) -> some View {
        self.background {
            ThemedContrastAwareBackground(
                themeManager: themeManager,
                appSettings: appSettings
            ) { colorScheme, increaseContrast in
                CatbirdThemeColors.resolve(
                    themeManager: themeManager,
                    colorScheme: colorScheme,
                    contrast: increaseContrast ? .increased : .standard
                ).surface(.card)
            }
            .ignoresSafeArea(.all)
        }
    }
    
    // MARK: - Elevated Background
    
    /// Apply elevated background color based on theme (for cards and modals)
    func themedElevatedBackground(_ themeManager: ThemeManager, elevation: ColorElevation = .low, appSettings: AppSettings) -> some View {
        self.background {
            ThemedElevatedBackground(themeManager: themeManager, elevation: elevation)
        }
    }
    
    // MARK: - Grouped Background
    
    /// Apply grouped background color based on theme (for list backgrounds)
    func themedGroupedBackground(_ themeManager: ThemeManager, appSettings: AppSettings) -> some View {
        self.background {
            ThemedContrastAwareBackground(
                themeManager: themeManager,
                appSettings: appSettings
            ) { colorScheme, increaseContrast in
                CatbirdThemeColors.resolve(
                    themeManager: themeManager,
                    colorScheme: colorScheme,
                    contrast: increaseContrast ? .increased : .standard
                ).surface(.grouped)
            }
            .ignoresSafeArea(.all)
        }
    }
}

// MARK: - Text Modifiers

extension View {
    /// Apply themed text color with automatic accessibility support
    func themedText(_ themeManager: ThemeManager, style: TextStyle = .primary, appSettings: AppSettings? = nil) -> some View {
        self.modifier(ThemedTextModifier(themeManager: themeManager, style: style, appSettings: appSettings))
    }
}

// MARK: - List Row Modifiers

extension View {
    /// Apply themed list row background
    func themedListRowBackground(_ themeManager: ThemeManager, appSettings: AppSettings) -> some View {
        self.listRowBackground(
            ThemedContrastAwareBackground(
                themeManager: themeManager,
                appSettings: appSettings
            ) { colorScheme, increaseContrast in
                CatbirdThemeColors.resolve(
                    themeManager: themeManager,
                    colorScheme: colorScheme,
                    contrast: increaseContrast ? .increased : .standard
                ).surface(.canvas)
            }
            .ignoresSafeArea(.all)
        )
    }
}

// MARK: - Accessibility Support

extension View {
    /// Apply contrast-aware background with app state
    func contrastAwareBackground(appState: AppState?, defaultColor: Color = .clear) -> some View {
        self.modifier(ContrastAwareBackgroundModifier(appState: appState, defaultColor: defaultColor))
    }
}

struct ContrastAwareBackgroundModifier: ViewModifier {
    let appState: AppState?
    let defaultColor: Color
    
    func body(content: Content) -> some View {
        content.background(Color.adaptiveBackground(appState: appState, defaultColor: defaultColor))
    }
}

// MARK: - Navigation Bar Modifiers

extension View {
    /// Apply themed navigation bar appearance
    func themedNavigationBar(_ themeManager: ThemeManager) -> some View {
        self.modifier(ThemedNavigationBarModifier(themeManager: themeManager))
    }
}

struct ThemedNavigationBarModifier: ViewModifier {
    let themeManager: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
    
    func body(content: Content) -> some View {
        content
            .onAppear {
                applyNavigationBarTheme()
            }
            .onChange(of: colorScheme) {
                applyNavigationBarTheme()
            }
            .onChange(of: themeManager.darkThemeMode) {
                applyNavigationBarTheme()
            }
            .onChange(of: themeManager.colorSchemeOverride) {
                applyNavigationBarTheme()
            }
    }
    
    private func applyNavigationBarTheme() {
        // Navigation bar typography and accent tint are owned by ThemeManager.applyTheme().
    }
}

// MARK: - Helper Views for Theme Access

struct ThemedContrastAwareBackground: View {
    let themeManager: ThemeManager
    let appSettings: AppSettings
    let colorProvider: (ColorScheme, Bool) -> Color
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var accessibilityContrast
    
    var body: some View {
        colorProvider(colorScheme, accessibilityContrast == .increased || appSettings.effectiveIncreaseContrast)
    }
}

struct ThemedElevatedBackground: View {
    let themeManager: ThemeManager
    let elevation: ColorElevation
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        Color.elevatedBackground(themeManager, elevation: elevation, currentScheme: colorScheme)
            .overlay(
                // Add subtle elevation effect in dark modes
                Group {
                    if themeManager.isDarkMode(for: colorScheme) && !themeManager.isUsingTrueBlack {
                        Rectangle()
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.05),
                                        Color.clear
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    }
                }
            )
    }
}

struct ThemedTextModifier: ViewModifier {
    let themeManager: ThemeManager
    let style: TextStyle
    let appSettings: AppSettings?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var accessibilityContrast
    
    init(themeManager: ThemeManager, style: TextStyle = .primary, appSettings: AppSettings? = nil) {
        self.themeManager = themeManager
        self.style = style
        self.appSettings = appSettings
    }
    
    func body(content: Content) -> some View {
        let increaseContrast = accessibilityContrast == .increased || (appSettings?.effectiveIncreaseContrast ?? false)
        let theme = CatbirdThemeColors.resolve(
            themeManager: themeManager,
            colorScheme: colorScheme,
            contrast: increaseContrast ? .increased : .standard
        )
        let role: CatbirdTextRoleColor = {
            switch style {
            case .primary: return .primary
            case .secondary: return .secondary
            case .tertiary: return .tertiary
            case .disabled: return .disabled
            }
        }()
        content.foregroundStyle(theme.text(role))
    }
}

#Preview("Themed Background") {
  let fontManager = FontManager()
  let themeManager = ThemeManager(fontManager: fontManager)
  VStack(spacing: Space.xl) {
    ThemedElevatedBackground(themeManager: themeManager, elevation: .low)
      .frame(height: 100)
      .overlay(Text(verbatim: "Low Elevation"))

    ThemedElevatedBackground(themeManager: themeManager, elevation: .high)
      .frame(height: 100)
      .overlay(Text(verbatim: "High Elevation"))
  }
  .padding()
}

// MARK: - Forced Dark Theme

/// Forces dark appearance on a subtree, such as media controls drawn over
/// video or photos, and re-resolves `catbirdTheme` to match. Setting
/// `colorScheme` alone leaves the semantic theme that was resolved upstream
/// for the outer scheme, so Kit controls would draw light-mode ink on dark
/// material.
private struct CatbirdForcedDarkThemeModifier: ViewModifier {
    @Environment(\.themeManager) private var themeManager
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

    func body(content: Content) -> some View {
        let darkTheme = CatbirdThemeColors.resolve(
            colorScheme: .dark,
            darkThemeMode: themeManager?.darkThemeMode ?? .dim,
            accent: themeManager?.currentAccentColor ?? .catbird,
            isHighContrast: accessibilityPolicy.effectiveIncreaseContrast(
                systemContrast: colorSchemeContrast
            )
        )
        content
            .environment(\.colorScheme, .dark)
            .environment(\.catbirdTheme, darkTheme)
    }
}

extension View {
    /// Dark appearance with a matching dark `catbirdTheme`, for media chrome
    /// that stays dark whatever the app's appearance.
    func catbirdForcedDarkTheme() -> some View {
        modifier(CatbirdForcedDarkThemeModifier())
    }
}
