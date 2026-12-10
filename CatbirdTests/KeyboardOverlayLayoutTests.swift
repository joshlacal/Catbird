import CoreGraphics
import Testing

@testable import Catbird

@Suite("Keyboard overlay layout")
struct KeyboardOverlayLayoutTests {
  private let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
  private let safeArea = KeyboardOverlayLayout.Insets(top: 62, leading: 0, bottom: 34, trailing: 0)
  private let keyboard = CGRect(x: 0, y: 538, width: 402, height: 336)
  private let barButton = CGRect(x: 16, y: 470, width: 48, height: 48)

  @Test("With the keyboard up, the panel covers the top quarter of the keys")
  func coversTopOfKeyboard() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton,
      keyboard: keyboard,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    #expect(layout.bottomEdge == 538 + 336 * KeyboardOverlayLayout.keyboardOverlapFraction)
    #expect(layout.bottomEdge > keyboard.minY)
    #expect(layout.topLimit == 62 + 16)
    #expect(layout.maxHeight == layout.bottomEdge - layout.topLimit)
    #expect(layout.leading == 16)
    #expect(layout.width == 280)
  }

  @Test("With no keyboard, the panel opens upward from above the button")
  func opensAboveAnchorWithoutKeyboard() {
    let anchor = CGRect(x: 16, y: 800, width: 48, height: 48)
    let layout = KeyboardOverlayLayout.resolve(
      anchor: anchor,
      keyboard: nil,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    #expect(layout.bottomEdge == anchor.minY - 16)
  }

  @Test("A keyboard with no height counts as no keyboard")
  func zeroHeightKeyboardIgnored() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton,
      keyboard: CGRect(x: 0, y: 874, width: 402, height: 0),
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    #expect(layout.bottomEdge == barButton.minY - 16)
  }

  @Test("The panel stays inside the margins when the button is near the trailing edge")
  func clampsToTrailingMargin() {
    let anchor = CGRect(x: 340, y: 470, width: 48, height: 48)
    let layout = KeyboardOverlayLayout.resolve(
      anchor: anchor,
      keyboard: keyboard,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    #expect(layout.leading + layout.width == bounds.maxX - 16)
  }

  @Test("A preferred width wider than the screen shrinks to fit")
  func shrinksToAvailableWidth() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton,
      keyboard: keyboard,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 600,
      margin: 16
    )

    #expect(layout.width == 402 - 32)
    #expect(layout.leading == 16)
  }

  @Test("The panel never grows taller than the space below the top safe area")
  func neverNegativeHeight() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: CGRect(x: 16, y: 40, width: 48, height: 48),
      keyboard: nil,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    #expect(layout.maxHeight == 0)
  }
}
