//
//  CatbirdUIKitBackdrop.swift
//  Catbird
//
//  Shared UIKit backdrop helper that honors `UIAccessibility.isReduceTransparencyEnabled`
//  and True Black (`themeManager.isUsingTrueBlack`), switching `UIVisualEffectView`
//  between a blur effect and an opaque themed fill and observing runtime updates.
//

#if os(iOS)
  import SwiftUI
  import UIKit

  @MainActor
  enum CatbirdUIKitBackdrop {
    static func shouldUseOpaqueSurface(
      themeManager: ThemeManager?,
      traitCollection: UITraitCollection
    ) -> Bool {
      if UIAccessibility.isReduceTransparencyEnabled {
        return true
      }
      return isTrueBlackActive(themeManager: themeManager, traitCollection: traitCollection)
    }

    static func isTrueBlackActive(
      themeManager: ThemeManager?,
      traitCollection: UITraitCollection
    ) -> Bool {
      guard let themeManager, themeManager.isUsingTrueBlack else { return false }
      return effectiveColorScheme(themeManager: themeManager, traitCollection: traitCollection) == .dark
    }

    static func resolvedTheme(
      themeManager: ThemeManager?,
      traitCollection: UITraitCollection
    ) -> CatbirdThemeColors {
      let scheme = effectiveColorScheme(themeManager: themeManager, traitCollection: traitCollection)
      let contrast: ColorSchemeContrast =
        traitCollection.accessibilityContrast == .high ? .increased : .standard
      if let themeManager {
        return themeManager.resolvedTheme(for: scheme, contrast: contrast)
      }
      return CatbirdThemeColors.resolve(
        colorScheme: scheme,
        darkThemeMode: .dim,
        accent: .catbird,
        isHighContrast: contrast == .increased
      )
    }

    static func opaqueFillColor(
      themeManager: ThemeManager?,
      traitCollection: UITraitCollection,
      surface: CatbirdSurface = .elevated
    ) -> UIColor {
      UIColor(resolvedTheme(themeManager: themeManager, traitCollection: traitCollection).surface(surface))
    }

    static func borderColor(
      themeManager: ThemeManager?,
      traitCollection: UITraitCollection,
      role: CatbirdBorderRole = .prominent
    ) -> UIColor {
      UIColor(resolvedTheme(themeManager: themeManager, traitCollection: traitCollection).border(role))
    }

    static func blurEffect(style: UIBlurEffect.Style) -> UIBlurEffect {
      UIBlurEffect(style: style)
    }

    static func makeView(
      style: UIBlurEffect.Style,
      themeManager: ThemeManager?,
      surface: CatbirdSurface = .elevated
    ) -> UIVisualEffectView {
      let view = UIVisualEffectView(effect: nil)
      applyBackdrop(to: view, style: style, themeManager: themeManager, surface: surface)
      return view
    }

    static func applyBackdrop(
      to view: UIVisualEffectView,
      style: UIBlurEffect.Style,
      themeManager: ThemeManager?,
      surface: CatbirdSurface = .elevated
    ) {
      if shouldUseOpaqueSurface(themeManager: themeManager, traitCollection: view.traitCollection) {
        view.effect = nil
        view.contentView.backgroundColor = opaqueFillColor(
          themeManager: themeManager,
          traitCollection: view.traitCollection,
          surface: surface
        )
      } else {
        view.contentView.backgroundColor = nil
        view.effect = blurEffect(style: style)
      }
    }

    private static func effectiveColorScheme(
      themeManager: ThemeManager?,
      traitCollection: UITraitCollection
    ) -> ColorScheme {
      let systemScheme: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
      return themeManager?.effectiveColorScheme(for: systemScheme) ?? systemScheme
    }
  }

  /// Observes `UIAccessibility.reduceTransparencyStatusDidChangeNotification` and
  /// `ThemeChanged` notifications so UIKit backdrops update immediately at runtime.
  @MainActor
  final class CatbirdUIKitBackdropObserver {
    private nonisolated(unsafe) let tokens: [NSObjectProtocol]

    init(onChange: @escaping @MainActor () -> Void) {
      let center = NotificationCenter.default
      let names: [Notification.Name] = [
        UIAccessibility.reduceTransparencyStatusDidChangeNotification,
        Notification.Name("ThemeChanged")
      ]
      tokens = names.map { name in
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated {
            onChange()
          }
        }
      }
    }

    deinit {
      let center = NotificationCenter.default
      for token in tokens {
        center.removeObserver(token)
      }
    }
  }
#endif
