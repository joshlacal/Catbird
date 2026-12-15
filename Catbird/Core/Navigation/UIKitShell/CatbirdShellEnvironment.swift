#if os(iOS)
  import Observation
  import SwiftData
  import SwiftUI

  /// Bridges SwiftUI `EnvironmentValues` from the single outer `CatbirdMainShellRepresentable`
  /// boundary into UIKit controllers and leaf `CatbirdHostingController`s without recreating them.
  @MainActor
  @Observable
  final class CatbirdShellEnvironment {
    private struct AppliedSnapshot {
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
      var scenePhase: ScenePhase
      var platformAgePresenter: PlatformAgeScenePresenter?
      var composerTransitionNamespace: Namespace.ID?
      var composeOverlayActions: MainComposeOverlayActions
    }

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
    var scenePhase: ScenePhase
    var platformAgePresenter: PlatformAgeScenePresenter?
    var composerTransitionNamespace: Namespace.ID?
    var composeOverlayActions: MainComposeOverlayActions

    /// Untracked mirror of the last applied values so `update(from:...)` inside
    /// `CatbirdMainShellRepresentable.updateUIViewController` never registers `@Observable`
    /// read dependencies on `CatbirdShellEnvironment`.
    @ObservationIgnored private var applied: AppliedSnapshot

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
      scenePhase: ScenePhase = .active,
      platformAgePresenter: PlatformAgeScenePresenter? = nil,
      composerTransitionNamespace: Namespace.ID? = nil,
      composeOverlayActions: MainComposeOverlayActions? = nil
    ) {
      let resolvedFontManager = fontManager ?? .environmentDefault
      let resolvedActions = composeOverlayActions ?? MainComposeOverlayActions()
      self.modelContext = modelContext
      self.catbirdTheme = catbirdTheme
      self.fontManager = resolvedFontManager
      self.displayScale = displayScale
      self.colorScheme = colorScheme
      self.colorSchemeContrast = colorSchemeContrast
      self.legibilityWeight = legibilityWeight
      self.dynamicTypeSize = dynamicTypeSize
      self.accessibilityReduceMotion = accessibilityReduceMotion
      self.accessibilityReduceTransparency = accessibilityReduceTransparency
      self.scenePhase = scenePhase
      self.platformAgePresenter = platformAgePresenter
      self.composerTransitionNamespace = composerTransitionNamespace
      self.composeOverlayActions = resolvedActions
      self.applied = AppliedSnapshot(
        modelContext: modelContext,
        catbirdTheme: catbirdTheme,
        fontManager: resolvedFontManager,
        displayScale: displayScale,
        colorScheme: colorScheme,
        colorSchemeContrast: colorSchemeContrast,
        legibilityWeight: legibilityWeight,
        dynamicTypeSize: dynamicTypeSize,
        accessibilityReduceMotion: accessibilityReduceMotion,
        accessibilityReduceTransparency: accessibilityReduceTransparency,
        scenePhase: scenePhase,
        platformAgePresenter: platformAgePresenter,
        composerTransitionNamespace: composerTransitionNamespace,
        composeOverlayActions: resolvedActions
      )
    }

    func update(
      from env: EnvironmentValues,
      modelContext: ModelContext?,
      composeOverlayActions: MainComposeOverlayActions,
      scenePhase: ScenePhase? = nil,
      platformAgePresenter: PlatformAgeScenePresenter? = nil,
      composerTransitionNamespace: Namespace.ID? = nil
    ) {
      if self.applied.modelContext !== modelContext {
        self.applied.modelContext = modelContext
        self.modelContext = modelContext
      }
      if self.applied.composeOverlayActions !== composeOverlayActions {
        self.applied.composeOverlayActions = composeOverlayActions
        self.composeOverlayActions = composeOverlayActions
      }
      self.updateAppearance(from: env)
      self.updateAccessibility(from: env)
      self.updateSceneBridges(
        scenePhase: scenePhase ?? env.scenePhase,
        platformAgePresenter: platformAgePresenter ?? env.platformAgePresenter,
        composerTransitionNamespace: composerTransitionNamespace ?? env.composerTransitionNamespace
      )
    }

    private func updateAppearance(from env: EnvironmentValues) {
      if self.applied.catbirdTheme != env.catbirdTheme {
        self.applied.catbirdTheme = env.catbirdTheme
        self.catbirdTheme = env.catbirdTheme
      }
      if self.applied.fontManager !== env.fontManager {
        self.applied.fontManager = env.fontManager
        self.fontManager = env.fontManager
      }
      if self.applied.displayScale != env.displayScale {
        self.applied.displayScale = env.displayScale
        self.displayScale = env.displayScale
      }
      if self.applied.colorScheme != env.colorScheme {
        self.applied.colorScheme = env.colorScheme
        self.colorScheme = env.colorScheme
      }
      if self.applied.colorSchemeContrast != env.colorSchemeContrast {
        self.applied.colorSchemeContrast = env.colorSchemeContrast
        self.colorSchemeContrast = env.colorSchemeContrast
      }
    }

    private func updateAccessibility(from env: EnvironmentValues) {
      if self.applied.legibilityWeight != env.legibilityWeight {
        self.applied.legibilityWeight = env.legibilityWeight
        self.legibilityWeight = env.legibilityWeight
      }
      if self.applied.dynamicTypeSize != env.dynamicTypeSize {
        self.applied.dynamicTypeSize = env.dynamicTypeSize
        self.dynamicTypeSize = env.dynamicTypeSize
      }
      if self.applied.accessibilityReduceMotion != env.accessibilityReduceMotion {
        self.applied.accessibilityReduceMotion = env.accessibilityReduceMotion
        self.accessibilityReduceMotion = env.accessibilityReduceMotion
      }
      if self.applied.accessibilityReduceTransparency != env.accessibilityReduceTransparency {
        self.applied.accessibilityReduceTransparency = env.accessibilityReduceTransparency
        self.accessibilityReduceTransparency = env.accessibilityReduceTransparency
      }
    }

    private func updateSceneBridges(
      scenePhase: ScenePhase,
      platformAgePresenter: PlatformAgeScenePresenter?,
      composerTransitionNamespace: Namespace.ID?
    ) {
      if self.applied.scenePhase != scenePhase {
        self.applied.scenePhase = scenePhase
        self.scenePhase = scenePhase
      }
      if self.applied.platformAgePresenter !== platformAgePresenter {
        self.applied.platformAgePresenter = platformAgePresenter
        self.platformAgePresenter = platformAgePresenter
      }
      if self.applied.composerTransitionNamespace != composerTransitionNamespace {
        self.applied.composerTransitionNamespace = composerTransitionNamespace
        self.composerTransitionNamespace = composerTransitionNamespace
      }
    }
  }
#endif
