import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// An opening menu takes its label along, and glass around the button melts into it. Opaque paint around the button
/// would stay behind as an empty circle, so in True Black the label itself carries the circle.
@MainActor
@Suite("Compose button paint")
struct ComposeButtonPaintTests {
  private static let white = "#FFFFFF"

  @Test("In True Black the circle belongs to the menu’s label", arguments: [false, true])
  func labelCarriesOpaqueCircle(hasDraft: Bool) throws {
    let theme = Self.theme(.black)
    let label = try color(of: ComposeButtonSymbol(hasDraft: hasDraft), in: theme)
    let around = try color(of: emptyButton, in: theme)
    #expect(label == theme.accentChromeSRGB.hexString)
    #expect(around == Self.white)
  }

  @Test("In Dim the label leaves the circle to the glass around it", arguments: [false, true])
  func labelStaysClear(hasDraft: Bool) throws {
    let label = try color(of: ComposeButtonSymbol(hasDraft: hasDraft), in: Self.theme(.dim))
    #expect(label == Self.white)
  }

  /// What the button paints around its menu.
  private var emptyButton: some View {
    Color.clear.frame(width: FAB.circleSize, height: FAB.circleSize).floatingButtonGlass()
  }

  private static func theme(_ mode: ThemeManager.DarkThemeMode) -> CatbirdThemeColors {
    CatbirdThemeColors(colorScheme: .dark, darkThemeMode: mode, accentOption: .catbird, isHighContrast: false)
  }

  /// The color between the symbol and the edge of the circle, drawn over white. The dot in the corner, outside the
  /// circle, shows that the picture was drawn even when the view itself paints nothing.
  private func color(of view: some View, in theme: CatbirdThemeColors) throws -> String {
    let canvas = view.environment(\.catbirdTheme, theme).background(.white)
      .overlay(alignment: .bottomTrailing) { Color.black.frame(width: 2, height: 2) }
    let pixels = try RenderedPixels(image: drawnImage(of: canvas), scale: 1)
    let color = pixels.color(at: CGPoint(x: FAB.circleSize / 2, y: 4))
    return CatbirdSRGBColor(
      red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255
    ).hexString
  }
}
