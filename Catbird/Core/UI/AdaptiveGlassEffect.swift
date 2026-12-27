//
//  AdaptiveGlassEffect.swift
//  Catbird
//
//  Unified Liquid Glass + material + accessibility + True-Black opaque surface modifier.
//  Honors iOS/macOS 26 Liquid Glass, pre-26 material fallback, `accessibilityReduceTransparency`,
//  True-Black opaque panels (`docs/brand/06-materials.md`), and the active `CatbirdThemeColors`
//  accent without hardcoded `.blue` or static `Color.accentColor`.
//

import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Unified Glass Style

public enum CatbirdGlassStyle: CaseIterable, Sendable, Hashable {
  case regular
  case clear
  case prominent
}

// MARK: - Unified Catbird Glass Modifier

public extension View {
  /// Apply Catbird's unified Liquid Glass surface inside a continuous capsule.
  func catbirdGlass(
    _ style: CatbirdGlassStyle = .regular,
    interactive: Bool = false,
    tinted: Bool = false,
    tint: Color? = nil,
    glassEffectUnion: (id: String, namespace: Namespace.ID)? = nil,
    glassEffectID: (id: String, namespace: Namespace.ID)? = nil
  ) -> some View {
    modifier(
      CatbirdInsettableGlassModifier(
        style: style,
        shape: Capsule(style: .continuous),
        interactive: interactive,
        tinted: tinted,
        tint: tint,
        glassEffectUnion: glassEffectUnion,
        glassEffectID: glassEffectID
      )
    )
  }

  /// Apply Catbird's unified Liquid Glass surface inside an insettable shape (`Capsule`, `Circle`, `RoundedRectangle`),
  /// using `strokeBorder` to avoid offscreen `CALayer.mask` clip passes on opaque / fallback surfaces.
  func catbirdGlass<S: InsettableShape>(
    _ style: CatbirdGlassStyle = .regular,
    in shape: S,
    interactive: Bool = false,
    tinted: Bool = false,
    tint: Color? = nil,
    glassEffectUnion: (id: String, namespace: Namespace.ID)? = nil,
    glassEffectID: (id: String, namespace: Namespace.ID)? = nil
  ) -> some View {
    modifier(
      CatbirdInsettableGlassModifier(
        style: style,
        shape: shape,
        interactive: interactive,
        tinted: tinted,
        tint: tint,
        glassEffectUnion: glassEffectUnion,
        glassEffectID: glassEffectID
      )
    )
  }

  /// Apply Catbird's unified Liquid Glass surface inside an explicit non-insettable shape.
  func catbirdGlass<S: Shape>(
    _ style: CatbirdGlassStyle = .regular,
    in shape: S,
    interactive: Bool = false,
    tinted: Bool = false,
    tint: Color? = nil,
    glassEffectUnion: (id: String, namespace: Namespace.ID)? = nil,
    glassEffectID: (id: String, namespace: Namespace.ID)? = nil
  ) -> some View {
    modifier(
      CatbirdGlassModifier(
        style: style,
        shape: shape,
        interactive: interactive,
        tinted: tinted,
        tint: tint,
        glassEffectUnion: glassEffectUnion,
        glassEffectID: glassEffectID
      )
    )
  }

  /// Apply Catbird's unified presentation background for SwiftUI sheets:
  /// opaque `theme.surface(.elevated)` under Reduce Transparency or True Black,
  /// and translucent material only in standard mode.
  func catbirdPresentationBackground(_ style: CatbirdGlassStyle = .regular) -> some View {
    modifier(CatbirdPresentationBackgroundModifier(style: style))
  }
}

private enum CatbirdGlassResolution {
  static func legacyMaterial(for style: CatbirdGlassStyle) -> Material {
    style == .clear ? .ultraThinMaterial : .regularMaterial
  }

  static func legacyTintColor(for theme: CatbirdThemeColors, tint: Color? = nil) -> Color {
    (tint ?? theme.accentChrome).opacity(0.28)
  }

  @available(iOS 26.0, macOS 26.0, *)
  static func nativeGlass(
    style: CatbirdGlassStyle,
    tint: Color?,
    interactive: Bool
  ) -> Glass {
    let base: Glass
    switch style {
    case .regular:
      base = tint.map { Glass.regular.tint($0) } ?? Glass.regular
    case .clear:
      base = tint.map { Glass.clear.tint($0) } ?? Glass.clear
    case .prominent:
      base = tint.map { Glass.regular.tint($0) } ?? Glass.regular
    }
    return interactive ? base.interactive() : base
  }
}

private struct CatbirdPresentationBackgroundModifier: ViewModifier {
  let style: CatbirdGlassStyle

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  @ViewBuilder
  func body(content: Content) -> some View {
    if reduceTransparency || theme.isTrueBlack {
      content.presentationBackground(theme.surface(.elevated))
    } else {
      content.presentationBackground(CatbirdGlassResolution.legacyMaterial(for: style))
    }
  }
}

@available(iOS 26.0, macOS 26.0, *)
private struct CatbirdNativeGlassCompositingModifier: ViewModifier {
  let glassEffectUnion: (id: String, namespace: Namespace.ID)?
  let glassEffectID: (id: String, namespace: Namespace.ID)?

  @ViewBuilder
  func body(content: Content) -> some View {
    if let union = glassEffectUnion, let effectID = glassEffectID {
      content
        .glassEffectUnion(id: union.id, namespace: union.namespace)
        .glassEffectID(effectID.id, in: effectID.namespace)
    } else if let union = glassEffectUnion {
      content.glassEffectUnion(id: union.id, namespace: union.namespace)
    } else if let effectID = glassEffectID {
      content.glassEffectID(effectID.id, in: effectID.namespace)
    } else {
      content
    }
  }
}

private struct CatbirdInsettableGlassModifier<S: InsettableShape>: ViewModifier {
  let style: CatbirdGlassStyle
  let shape: S
  let interactive: Bool
  let tinted: Bool
  let tint: Color?
  let glassEffectUnion: (id: String, namespace: Namespace.ID)?
  let glassEffectID: (id: String, namespace: Namespace.ID)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var usesAccentFill: Bool {
    tinted || style == .prominent
  }

  private var resolvedTint: Color? {
    tint ?? (usesAccentFill ? theme.accentChrome : nil)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if reduceTransparency || theme.isTrueBlack {
      opaqueSurface(content)
    } else {
      translucentSurface(content)
    }
  }

  @ViewBuilder
  private func opaqueSurface(_ content: Content) -> some View {
    if usesAccentFill {
      content
        .background {
          shape.fill(tint ?? theme.accentChrome)
        }
        .overlay {
          if theme.isHighContrast {
            shape.strokeBorder(theme.border(.prominent), lineWidth: 1.5)
          }
        }
    } else {
      content
        .background {
          shape.fill(theme.surface(.elevated))
        }
        .overlay {
          shape.strokeBorder(
            tint ?? theme.border(.prominent),
            lineWidth: theme.isHighContrast ? 1.5 : 1
          )
        }
    }
  }

  @ViewBuilder
  private func translucentSurface(_ content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      let resolved = CatbirdGlassResolution.nativeGlass(
        style: style,
          tint: resolvedTint,
        interactive: interactive
      )
        content
          .glassEffect(resolved, in: shape)
          .modifier(
            CatbirdNativeGlassCompositingModifier(
              glassEffectUnion: glassEffectUnion,
              glassEffectID: glassEffectID
            )
          )
    } else {
      legacyMaterialSurface(content)
    }
  }

  @ViewBuilder
  private func legacyMaterialSurface(_ content: Content) -> some View {
    if style == .prominent {
      content
        .background {
          shape.fill(tint ?? theme.accentChrome)
        }
    } else {
      let material = CatbirdGlassResolution.legacyMaterial(for: style)
      content
        .background {
          shape
            .fill(material)
            .overlay {
              if resolvedTint != nil {
                shape.fill(CatbirdGlassResolution.legacyTintColor(for: theme, tint: tint))
              }
            }
        }
        .overlay {
          shape.strokeBorder(theme.border(.subtle), lineWidth: 1)
        }
    }
  }
}

private struct CatbirdGlassModifier<S: Shape>: ViewModifier {
  let style: CatbirdGlassStyle
  let shape: S
  let interactive: Bool
  let tinted: Bool
  let tint: Color?
  let glassEffectUnion: (id: String, namespace: Namespace.ID)?
  let glassEffectID: (id: String, namespace: Namespace.ID)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var usesAccentFill: Bool {
    tinted || style == .prominent
  }

  private var resolvedTint: Color? {
    tint ?? (usesAccentFill ? theme.accentChrome : nil)
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if reduceTransparency || theme.isTrueBlack {
      opaqueSurface(content)
    } else {
      translucentSurface(content)
    }
  }

  @ViewBuilder
  private func opaqueSurface(_ content: Content) -> some View {
    if usesAccentFill {
      content
        .background {
          shape.fill(tint ?? theme.accentChrome)
        }
        .overlay {
          if theme.isHighContrast {
            shape
              .stroke(theme.border(.prominent), lineWidth: 3)
              .clipShape(shape)
          }
        }
    } else {
      content
        .background {
          shape.fill(theme.surface(.elevated))
        }
        .overlay {
          shape
            .stroke(
              tint ?? theme.border(.prominent),
              lineWidth: theme.isHighContrast ? 3 : 2
            )
            .clipShape(shape)
        }
    }
  }

  @ViewBuilder
  private func translucentSurface(_ content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      let resolved = CatbirdGlassResolution.nativeGlass(
        style: style,
          tint: resolvedTint,
        interactive: interactive
      )
        content
          .glassEffect(resolved, in: shape)
          .modifier(
            CatbirdNativeGlassCompositingModifier(
              glassEffectUnion: glassEffectUnion,
              glassEffectID: glassEffectID
            )
          )
    } else {
      legacyMaterialSurface(content)
    }
  }

  @ViewBuilder
  private func legacyMaterialSurface(_ content: Content) -> some View {
    if style == .prominent {
      content
        .background {
          shape.fill(tint ?? theme.accentChrome)
        }
    } else {
      let material = CatbirdGlassResolution.legacyMaterial(for: style)
      content
        .background {
          shape
            .fill(material)
            .overlay {
              if resolvedTint != nil {
                shape.fill(CatbirdGlassResolution.legacyTintColor(for: theme, tint: tint))
              }
            }
        }
        .overlay {
          shape
            .stroke(theme.border(.subtle), lineWidth: 2)
            .clipShape(shape)
        }
    }
  }
}
