//
//  CatbirdSymbolTile.swift
//  Catbird
//
//  Launcher-style icon tile for things that have no artwork of their own: the
//  system Timeline feed, or a feed or list whose avatar is missing. An accent
//  symbol or monogram sits on a soft accent-washed squircle with a top sheen and
//  a hairline rim, instead of a flat gradient block with a white glyph.
//

import SwiftUI

struct CatbirdSymbolTile: View {
  enum Glyph: Equatable, Sendable {
    case symbol(String)
    case monogram(String)
  }

  @Environment(\.catbirdTheme) private var theme

  let glyph: Glyph
  var radius: Radius = .md

  /// The tile for the system Timeline feed.
  static func timeline(radius: Radius = .md) -> CatbirdSymbolTile {
    CatbirdSymbolTile(glyph: .symbol("clock.fill"), radius: radius)
  }

  /// A tile showing the first letter of `title`.
  static func monogram(for title: String, radius: Radius = .md) -> CatbirdSymbolTile {
    CatbirdSymbolTile(glyph: .monogram(String(title.prefix(1)).uppercased()), radius: radius)
  }

  var body: some View {
    GeometryReader { proxy in
      let side = min(proxy.size.width, proxy.size.height)
      ZStack {
        radius.shape.fill(theme.surface(.elevated))
        radius.shape.fill(theme.accentChrome.opacity(washOpacity))
        radius.shape.fill(
          LinearGradient(
            colors: [theme.surface(.elevated).opacity(sheenOpacity), .clear],
            startPoint: .top,
            endPoint: .center
          )
        )
        glyphView(side: side)
      }
      .overlay {
        radius.shape.strokeBorder(theme.accentChrome.opacity(rimOpacity), lineWidth: 1)
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private func glyphView(side: CGFloat) -> some View {
    switch glyph {
    case .symbol(let name):
      Image(systemName: name)
        .symbolRenderingMode(.hierarchical)
        .appFont(fixedSize: side * 0.46, weight: .semibold)
        .foregroundStyle(theme.accentText)
    case .monogram(let letter):
      Text(letter)
        .appFont(fixedSize: side * 0.44, weight: .bold)
        .foregroundStyle(theme.accentText)
    }
  }

  private var isDark: Bool { theme.colorScheme == .dark }
  private var washOpacity: Double { isDark ? 0.24 : 0.14 }
  private var sheenOpacity: Double { isDark ? 0.18 : 0.7 }
  private var rimOpacity: Double { isDark ? 0.4 : 0.22 }
}
