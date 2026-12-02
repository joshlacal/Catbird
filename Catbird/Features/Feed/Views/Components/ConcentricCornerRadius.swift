//
//  ConcentricCornerRadius.swift
//  Catbird
//
//  Concentric `.continuous` corner radius math and SwiftUI environment propagation
//  for nested feed/thread embed and quote cards (`outer = inner + inset`), strictly
//  on Catbird's allowed `Radius` scale (4 / 8 / 12 / 16 / 24pt).
//

import SwiftUI

// MARK: - Concentric Corner Radius Math

/// Computes on-scale concentric `.continuous` corner radii (`outer = inner + inset`)
/// across nested card and media surfaces while staying strictly on Catbird's
/// `Radius` token scale (`xs=4`, `sm=8`, `md=12`, `lg=16`, `xl=24`).
enum ConcentricCornerRadius {
  /// Default corner radius for top-level standalone embeds (link cards, image grids,
  /// galleries, videos, site cards, web tiles).
  static let standaloneEmbed: Radius = .md

  /// Corner radius for a quoted post container (`RecordEmbedView`).
  /// Paired with `quoteCardPadding` (`Space.sm` = 8pt), any nested embed receives
  /// `Radius.sm` (`8pt`) so `16 = 8 + 8` is exact.
  static let quoteCard: Radius = .lg

  /// Uniform inset padding inside a quoted post card (`Space.sm` = 8pt).
  static let quoteCardPadding: CGFloat = Space.sm

  /// Uniform inset padding around an external link card's thumbnail (`Space.xs` = 4pt).
  static let externalCardPadding: CGFloat = Space.xs

  /// Inset padding for corner overlays (e.g. domain authority pill) inside media (`Space.xs` = 4pt).
  static let mediaOverlayInset: CGFloat = Space.xs

  /// Minimum corner radius floor when nesting reaches deep levels (`Radius.xs` = 4pt).
  static let minimumNested: Radius = .xs

  /// Zero corner radius for interior grid tiles clipped by an enclosing concentric container.
  static let flushInnerCorner: CGFloat = .zero

  /// Computes the largest on-scale `Radius` token satisfying `inner <= outer - inset`,
  /// clamped to `[min(minimum, outer), outer]` so every resolved corner stays strictly
  /// on Catbird's allowed `Radius` scale (`4 / 8 / 12 / 16 / 24pt`) and `.continuous`.
  ///
  /// Key exact concentric pairs on Catbird's scale:
  /// - Quote card (`16pt`) + `Space.sm` (`8pt`) -> nested embed **`Radius.sm` (`8pt`)**
  /// - Standalone link card (`12pt`) + `Space.xs` (`4pt`) -> thumbnail **`Radius.sm` (`8pt`)**
  /// - Nested link card (`8pt`) + `Space.xs` (`4pt`) -> thumbnail **`Radius.xs` (`4pt`)**
  /// - Standalone thumbnail (`8pt`) + `Space.xs` (`4pt`) -> authority badge **`Radius.xs` (`4pt`)**
  /// - Deeper nesting (`4pt - 4pt`) -> clamped to **`Radius.xs` (`4pt`)**
  static func inner(
    outer: Radius,
    inset: CGFloat,
    minimum: Radius = minimumNested
  ) -> Radius {
    let clampedInset = max(0, inset)
    let target = outer.value - clampedInset
    let floorValue = min(minimum.value, outer.value)
    let candidates = Radius.allCases.filter { $0.value <= outer.value }

    if let match = candidates
      .filter({ $0.value <= target + 0.001 })
      .max(by: { $0.value < $1.value }),
      match.value >= floorValue
    {
      return match
    }

    return candidates
      .filter { $0.value >= floorValue }
      .min(by: { $0.value < $1.value })
      ?? minimum
  }

  /// Resolves the corner radius for a quote container given the enclosing
  /// `embedCornerRadius` environment value:
  /// - Top-level quote (`enclosing >= standaloneEmbed`): `Radius.lg` (`16pt`),
  ///   so nested embeds inset by `Space.sm` (`8pt`) land cleanly on `Radius.sm` (`8pt`).
  /// - Already-nested quote (`enclosing < standaloneEmbed`): respects `enclosing`
  ///   directly so it never exceeds its parent's concentric radius.
  static func quoteContainerRadius(enclosing: Radius) -> Radius {
    enclosing.value >= standaloneEmbed.value ? quoteCard : enclosing
  }

  /// Returns the continuous squircle shape for `radius`.
  static func shape(for radius: Radius) -> RoundedRectangle {
    radius.shape
  }
}

// MARK: - SwiftUI Environment & Card Chrome

private struct EmbedCornerRadiusKey: EnvironmentKey {
  static let defaultValue: Radius = ConcentricCornerRadius.standaloneEmbed
}

extension EnvironmentValues {
  /// Concentric `.continuous` corner radius for the current embed card or media surface.
  /// Top-level embeds inherit `Radius.md` (`12pt`); quote containers (`Radius.lg`, `16pt`)
  /// propagate `Radius.sm` (`8pt`) to every nested embed inside them.
  var embedCornerRadius: Radius {
    get { self[EmbedCornerRadiusKey.self] }
    set { self[EmbedCornerRadiusKey.self] = newValue }
  }
}

private struct ConcentricEmbedCardModifier: ViewModifier {
  @Environment(\.embedCornerRadius) private var inheritedRadius
  let style: CatbirdCardStyle
  let explicitRadius: Radius?
  let contentInset: CGFloat

  private var resolvedOuterRadius: Radius {
    explicitRadius ?? inheritedRadius
  }

  private var resolvedInnerRadius: Radius {
    ConcentricCornerRadius.inner(outer: resolvedOuterRadius, inset: contentInset)
  }

  func body(content: Content) -> some View {
    content
      .environment(\.embedCornerRadius, resolvedInnerRadius)
      .catbirdCard(style, radius: resolvedOuterRadius)
  }
}

private struct ConcentricEmbedClipModifier: ViewModifier {
  @Environment(\.embedCornerRadius) private var inheritedRadius
  let explicitRadius: Radius?

  func body(content: Content) -> some View {
    content.catbirdClip(explicitRadius ?? inheritedRadius)
  }
}

extension View {
  /// Applies Catbird embed card chrome at `radius` (defaulting to `@Environment(\.embedCornerRadius)`)
  /// with matching `.continuous` clip and `strokeBorder`, and propagates the concentric inner
  /// radius (`outer - contentInset`) to descendant embeds.
  func concentricEmbedCard(
    _ style: CatbirdCardStyle = .embed,
    radius: Radius? = nil,
    contentInset: CGFloat = 0
  ) -> some View {
    modifier(
      ConcentricEmbedCardModifier(
        style: style,
        explicitRadius: radius,
        contentInset: contentInset
      )
    )
  }

  /// Clips to the active `@Environment(\.embedCornerRadius)` (or an explicit `Radius`)
  /// using a `.continuous` squircle.
  func concentricEmbedClip(_ radius: Radius? = nil) -> some View {
    modifier(ConcentricEmbedClipModifier(explicitRadius: radius))
  }
}
