//
//  KeyboardOverlayLayout.swift
//  Catbird
//
//  Where a panel drawn over the software keyboard sits: its leading edge follows the
//  button that opened it, and its bottom edge reaches down over the top rows of keys.
//

import CoreGraphics

/// Frame of a panel that opens from a button and may cover the top of the keyboard.
///
/// The panel's leading edge follows the anchor. With a keyboard on screen the bottom edge
/// sits `keyboardOverlapFraction` of the keyboard's height below its top edge, so the
/// panel covers the button and the letter rows of keys the way the system attachment
/// menus in iOS 26 messaging apps do. With no keyboard the panel opens upward from just
/// above the anchor.
struct KeyboardOverlayLayout: Equatable, Sendable {
  /// Insets the panel must stay inside, in the container's coordinate space.
  struct Insets: Equatable, Sendable {
    var top: CGFloat
    var leading: CGFloat
    var bottom: CGFloat
    var trailing: CGFloat

    static let zero = Insets(top: 0, leading: 0, bottom: 0, trailing: 0)
  }

  /// Share of the keyboard height the panel covers, measured down from the top edge of the
  /// keyboard. On the standard letter keyboard 0.62 covers the prediction bar and the three
  /// letter rows and stops above the space bar row.
  static let keyboardOverlapFraction: CGFloat = 0.62

  /// The panel's leading x position.
  let leading: CGFloat
  /// The panel's width.
  let width: CGFloat
  /// The highest y the panel's top edge may reach.
  let topLimit: CGFloat
  /// The y of the panel's bottom edge.
  let bottomEdge: CGFloat

  /// Tallest the panel may grow before its content scrolls.
  var maxHeight: CGFloat { max(0, bottomEdge - topLimit) }

  /// Resolves the panel frame.
  ///
  /// - Parameters:
  ///   - anchor: The opening button's frame.
  ///   - keyboard: The keyboard's frame, or `nil` when no software keyboard is on screen.
  ///   - bounds: The container's bounds.
  ///   - safeArea: Insets the panel must keep clear of.
  ///   - preferredWidth: The panel's natural width.
  ///   - margin: Spacing kept from the container's edges and from the anchor.
  /// All rectangles share one coordinate space.
  static func resolve(
    anchor: CGRect,
    keyboard: CGRect?,
    bounds: CGRect,
    safeArea: Insets,
    preferredWidth: CGFloat,
    margin: CGFloat
  ) -> KeyboardOverlayLayout {
    let minX = bounds.minX + safeArea.leading + margin
    let maxX = bounds.maxX - safeArea.trailing - margin
    let width = max(0, min(preferredWidth, maxX - minX))
    let leading = min(max(anchor.minX, minX), max(minX, maxX - width))

    let topLimit = bounds.minY + safeArea.top + margin
    let lowestBottom = bounds.maxY - safeArea.bottom

    let bottomEdge: CGFloat
    if let keyboard, keyboard.height > 0, keyboard.minY < bounds.maxY {
      let overKeys = keyboard.minY + keyboard.height * keyboardOverlapFraction
      bottomEdge = min(max(overKeys, anchor.maxY), keyboard.maxY - margin)
    } else {
      bottomEdge = min(anchor.minY - margin, lowestBottom)
    }

    return KeyboardOverlayLayout(
      leading: leading,
      width: width,
      topLimit: topLimit,
      bottomEdge: max(topLimit, bottomEdge)
    )
  }
}
