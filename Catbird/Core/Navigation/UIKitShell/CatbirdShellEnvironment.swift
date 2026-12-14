#if os(iOS)
  import Observation
  import SwiftData
  import SwiftUI

  /// Bridges SwiftUI `EnvironmentValues` from the single outer `CatbirdMainShellRepresentable`
  /// boundary into UIKit controllers and leaf `CatbirdHostingController`s without recreating them.
  @MainActor
  @Observable
  final class CatbirdShellEnvironment {
    var modelContext: ModelContext?
    var catbirdTheme: CatbirdThemeColors
    var fontManager: FontManager
    var displayScale: CGFloat
    var colorScheme: ColorScheme
    var colorSchemeContrast: ColorSchemeContrast
    var legibilityWeight: LegibilityWeight?
    var dynamicTypeSize: DynamicTypeSize
    var accessibilityReduceMotion: Bool
    var accessibilityReduceTransparency: Bool
    var composeOverlayActions: MainComposeOverlayActions

    init(
      modelContext: ModelContext? = nil,
      catbirdTheme: CatbirdThemeColors = .environmentDefault,
      fontManager: FontManager? = nil,
      displayScale: CGFloat = 2.0,
      colorScheme: ColorScheme = .light,
      colorSchemeContrast: ColorSchemeContrast = .standard,
      legibilityWeight: LegibilityWeight? = nil,
      dynamicTypeSize: DynamicTypeSize = .large,
      accessibilityReduceMotion: Bool = false,
      accessibilityReduceTransparency: Bool = false,
      composeOverlayActions: MainComposeOverlayActions? = nil
    ) {
      self.modelContext = modelContext
      self.catbirdTheme = catbirdTheme
      self.fontManager = fontManager ?? .environmentDefault
      self.displayScale = displayScale
      self.colorScheme = colorScheme
      self.colorSchemeContrast = colorSchemeContrast
      self.legibilityWeight = legibilityWeight
      self.dynamicTypeSize = dynamicTypeSize
      self.accessibilityReduceMotion = accessibilityReduceMotion
      self.accessibilityReduceTransparency = accessibilityReduceTransparency
      self.composeOverlayActions = composeOverlayActions ?? MainComposeOverlayActions()
    }

    func update(
      from env: EnvironmentValues,
      modelContext: ModelContext?,
      composeOverlayActions: MainComposeOverlayActions
    ) {
      if self.modelContext !== modelContext {
        self.modelContext = modelContext
      }
      if self.composeOverlayActions !== composeOverlayActions {
        self.composeOverlayActions = composeOverlayActions
      }
      self.updateAppearance(from: env)
      self.updateAccessibility(from: env)
    }

    private func updateAppearance(from env: EnvironmentValues) {
      if self.catbirdTheme != env.catbirdTheme {
        self.catbirdTheme = env.catbirdTheme
      }
      if self.fontManager !== env.fontManager {
        self.fontManager = env.fontManager
      }
      if self.displayScale != env.displayScale {
        self.displayScale = env.displayScale
      }
      if self.colorScheme != env.colorScheme {
        self.colorScheme = env.colorScheme
      }
      if self.colorSchemeContrast != env.colorSchemeContrast {
        self.colorSchemeContrast = env.colorSchemeContrast
      }
    }

    private func updateAccessibility(from env: EnvironmentValues) {
      if self.legibilityWeight != env.legibilityWeight {
        self.legibilityWeight = env.legibilityWeight
      }
      if self.dynamicTypeSize != env.dynamicTypeSize {
        self.dynamicTypeSize = env.dynamicTypeSize
      }
      if self.accessibilityReduceMotion != env.accessibilityReduceMotion {
        self.accessibilityReduceMotion = env.accessibilityReduceMotion
      }
      if self.accessibilityReduceTransparency != env.accessibilityReduceTransparency {
        self.accessibilityReduceTransparency = env.accessibilityReduceTransparency
      }
    }
  }
#endif
