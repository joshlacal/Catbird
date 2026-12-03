import CoreGraphics
#if os(iOS)
import UIKit
#endif

/// Text-editor geometry shared by the chat composer's text view, placeholder and
/// controls, so all three are derived from one set of numbers.
@MainActor
enum ChatComposerEditorMetrics {
  /// The text view's top and bottom `textContainerInset`.
  static let textInset: CGFloat = Space.sm
  /// The editor grows to this many lines, then scrolls.
  static let maximumLines = 5
  /// The composer's never-smaller single-line height.
  static let floorHeight: CGFloat = 36

  /// Bottom offset that centres a control of `controlSize` on a single line of
  /// `singleLineHeight`. The control stays on the last line as text wraps.
  nonisolated static func controlBottomInset(singleLineHeight: CGFloat, controlSize: CGFloat) -> CGFloat {
    max(0, (singleLineHeight - controlSize) / 2)
  }

  /// Height for `lines` lines of `lineHeight` plus the vertical insets.
  nonisolated static func height(lines: Int, lineHeight: CGFloat, inset: CGFloat) -> CGFloat {
    CGFloat(max(1, lines)) * lineHeight + inset * 2
  }

  #if os(iOS)
  private static var minimumHeights: [String: CGFloat] = [:]

  /// One line of `font` as TextKit lays it out in a `UITextView`, plus its insets.
  /// TextKit's line is taller than `UIFont.lineHeight`, so a minimum built from the
  /// font alone lets the editor settle a point short of its text on some layouts.
  static func minimumHeight(for font: UIFont) -> CGFloat {
    // The whole descriptor, not just name and size: two fonts can share both
    // and still lay out at different heights (user font settings vs system body).
    let key = "\(font.fontDescriptor)|\(font.pointSize)|\(font.lineHeight)|\(font.leading)"
    if let height = minimumHeights[key] { return height }
    let sizingView = UITextView()
    sizingView.font = font
    sizingView.textContainerInset = UIEdgeInsets(top: textInset, left: 0, bottom: textInset, right: 0)
    sizingView.textContainer.lineFragmentPadding = 0
    let laidOut = sizingView.sizeThatFits(CGSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude)).height
    let height = max(floorHeight, ceil(laidOut))
    minimumHeights[key] = height
    return height
  }

  /// The height at which the editor stops growing and starts to scroll.
  static func maximumHeight(for font: UIFont) -> CGFloat {
    let single = minimumHeight(for: font)
    let lineHeight = single - textInset * 2
    return ceil(height(lines: maximumLines, lineHeight: lineHeight, inset: textInset))
  }
  #endif
}
