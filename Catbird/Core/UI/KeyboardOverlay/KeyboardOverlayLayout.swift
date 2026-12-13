//
//  KeyboardOverlayLayout.swift
//  Catbird
//
//  Where a panel drawn over the software keyboard sits: it surrounds the button that
//  opened it, and its bottom edge reaches down over the keys.
//

import CoreGraphics

/// Frame of a panel that opens from a button and may cover the top of the keyboard.
///
/// The panel's leading edge sits one margin before the anchor, so the panel surrounds the
/// button it grows out of. With a keyboard on screen the bottom edge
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
  /// The opening button's frame, in the same coordinate space.
  let anchor: CGRect
  /// Spacing the panel keeps around the opening button.
  var margin: CGFloat = 0

  /// Tallest the panel may grow before its content scrolls.
  var maxHeight: CGFloat { max(0, bottomEdge - topLimit) }

  /// Where the bottom edge of a panel of `height` sits.
  ///
  /// A panel tall enough to reach above the button sits on `bottomEdge`, over the keys. A
  /// shorter one is raised so it still surrounds the button it grows out of, its top one
  /// margin above the button, rather than sinking down over the keyboard away from it.
  /// It never rises so far that it stops covering the button.
  func panelBottom(forHeight height: CGFloat) -> CGFloat {
    let surroundsButton = anchor.minY - margin + height
    let coversButton = min(anchor.maxY + margin, bottomEdge)
    return min(max(surroundsButton, coversButton), bottomEdge)
  }

  /// The centre of the opening button as a fraction of the panel's frame (`leading`,
  /// `topLimit`, `width`, `maxHeight`): the point the panel grows out of and shrinks into.
  var morphOrigin: CGPoint {
    guard width > 0, maxHeight > 0 else { return CGPoint(x: 0, y: 1) }
    return CGPoint(
      x: min(max((anchor.midX - leading) / width, 0), 1),
      y: min(max((anchor.midY - topLimit) / maxHeight, 0), 1)
    )
  }

  /// Scale at which the panel is as wide as the opening button.
  var morphScale: CGFloat {
    guard width > 0, anchor.width > 0 else { return 1 }
    return min(1, anchor.width / width)
  }

  /// The transform that shrinks a full-size view holding the panel onto the opening
  /// button: `morphScale` about the `morphOrigin` point, which stays where it is.
  ///
  /// - Parameter bounds: The bounds of the transformed view, in the coordinate space of
  ///   this layout. A view transform scales about the centre of its bounds.
  func closedTransform(in bounds: CGRect) -> CGAffineTransform {
    let scale = morphScale
    let origin = CGPoint(
      x: leading + morphOrigin.x * width,
      y: topLimit + morphOrigin.y * maxHeight
    )
    return CGAffineTransform(
      a: scale,
      b: 0,
      c: 0,
      d: scale,
      tx: (1 - scale) * (origin.x - bounds.midX),
      ty: (1 - scale) * (origin.y - bounds.midY)
    )
  }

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
    let leading = min(max(anchor.minX - margin, minX), max(minX, maxX - width))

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
      bottomEdge: max(topLimit, bottomEdge),
      anchor: anchor,
      margin: margin
    )
  }
}
