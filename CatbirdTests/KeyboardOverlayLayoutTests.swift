import CoreGraphics
import Testing

@testable import Catbird

@Suite("Keyboard overlay layout")
struct KeyboardOverlayLayoutTests {
  private let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
  private let safeArea = KeyboardOverlayLayout.Insets(top: 62, leading: 0, bottom: 34, trailing: 0)
  private let keyboard = CGRect(x: 0, y: 538, width: 402, height: 336)
  private let barButton = CGRect(x: 16, y: 470, width: 48, height: 48)

  @Test("With the keyboard up, the panel reaches down over the keys")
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
    #expect(layout.topLimit == 78)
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

    #expect(layout.width == 370)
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

  @Test("The panel starts one margin before its button, so it surrounds the button")
  func surroundsAnchor() {
    let anchor = CGRect(x: 40, y: 470, width: 48, height: 48)
    let layout = KeyboardOverlayLayout.resolve(
      anchor: anchor,
      keyboard: keyboard,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    #expect(layout.leading == 24)
    #expect(layout.anchor == anchor)
  }

  @Test("The panel grows out of the centre of its button, starting at the button's width")
  func morphsFromAnchor() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton,
      keyboard: keyboard,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )

    let expectedScale: CGFloat = 48.0 / 280.0
    let expectedX: CGFloat = (40.0 - 16.0) / 280.0
    let expectedY: CGFloat = (494.0 - 78.0) / layout.maxHeight
    #expect(layout.morphScale == expectedScale)
    #expect(layout.morphOrigin.x == expectedX)
    #expect(layout.morphOrigin.y == expectedY)
  }

  @Test("The closing transform shrinks the panel onto its button and leaves the button where it is")
  func closedTransformKeepsAnchorInPlace() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton,
      keyboard: keyboard,
      bounds: bounds,
      safeArea: safeArea,
      preferredWidth: 280,
      margin: 16
    )
    let transform = layout.closedTransform(in: bounds)

    // A view transform is applied about the centre of the bounds.
    func transformed(_ point: CGPoint) -> CGPoint {
      let centred = CGPoint(x: point.x - bounds.midX, y: point.y - bounds.midY)
      let moved = centred.applying(transform)
      return CGPoint(x: moved.x + bounds.midX, y: moved.y + bounds.midY)
    }

    let button = CGPoint(x: barButton.midX, y: barButton.midY)
    let movedButton = transformed(button)
    #expect(abs(movedButton.x - button.x) < 0.001)
    #expect(abs(movedButton.y - button.y) < 0.001)

    let panelLeading = transformed(CGPoint(x: layout.leading, y: layout.bottomEdge))
    let panelTrailing = transformed(CGPoint(x: layout.leading + layout.width, y: layout.bottomEdge))
    #expect(abs((panelTrailing.x - panelLeading.x) - barButton.width) < 0.001)
  }

  @Test("A panel with no size morphs from its bottom-leading corner at full scale")
  func morphOfEmptyLayout() {
    let layout = KeyboardOverlayLayout(leading: 0, width: 0, topLimit: 0, bottomEdge: 0, anchor: .zero)

    #expect(layout.morphScale == 1)
    #expect(layout.morphOrigin == CGPoint(x: 0, y: 1))
  }

  @Test("A panel taller than the space above the button sits on the bottom edge, over the keys")
  func tallPanelSitsOverKeys() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton, keyboard: keyboard, bounds: bounds, safeArea: safeArea, preferredWidth: 280, margin: 8
    )
    let tall = layout.bottomEdge - (barButton.minY - 8) + 40
    #expect(layout.panelBottom(forHeight: tall) == layout.bottomEdge)
  }

  @Test("A one-row panel rises to surround its button instead of sinking over the keys")
  func shortPanelSurroundsButton() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton, keyboard: keyboard, bounds: bounds, safeArea: safeArea, preferredWidth: 280, margin: 8
    )
    let height: CGFloat = 76
    let bottom = layout.panelBottom(forHeight: height)
    #expect(bottom < layout.bottomEdge)
    #expect(bottom - height == barButton.minY - 8)
    #expect(bottom >= barButton.maxY)
  }

  @Test("A panel shorter than its button still covers the button")
  func tinyPanelCoversButton() {
    let layout = KeyboardOverlayLayout.resolve(
      anchor: barButton, keyboard: keyboard, bounds: bounds, safeArea: safeArea, preferredWidth: 280, margin: 8
    )
    #expect(layout.panelBottom(forHeight: 20) == barButton.maxY + 8)
  }

  @Test("With no keyboard every panel sits above its button")
  func noKeyboardKeepsBottomEdge() {
    let anchor = CGRect(x: 16, y: 800, width: 48, height: 48)
    let layout = KeyboardOverlayLayout.resolve(
      anchor: anchor, keyboard: nil, bounds: bounds, safeArea: safeArea, preferredWidth: 280, margin: 8
    )
    #expect(layout.panelBottom(forHeight: 76) == layout.bottomEdge)
  }
}
