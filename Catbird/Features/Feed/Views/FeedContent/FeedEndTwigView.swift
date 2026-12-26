//
//  FeedEndTwigView.swift
//  Catbird
//

#if os(iOS)
  import UIKit

  /// The twig that closes a feed, drawn above its last line of text. It is a small sign that the
  /// feed really ends here and nothing failed to load. Decoration only: VoiceOver reads the text.
  final class FeedEndTwigView: UIView {
    static let size = CGSize(width: 96, height: 28)

    override init(frame: CGRect) {
      super.init(frame: frame)
      isOpaque = false
      contentMode = .redraw
      isUserInteractionEnabled = false
      isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Reads the colors while drawing, so the system redraws the twig when the appearance changes.
    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      context.scaleBy(x: bounds.width / Self.size.width, y: bounds.height / Self.size.height)
      CatbirdHue.bark.uiInk.setFill()
      Self.stem.fill()
      CatbirdHue.laurel.uiInk.setFill()
      for leaf in Self.leaves { leaf.fill() }
    }

    /// A tapered, slightly bowed stem, thickest where it left the branch.
    private static let stem: UIBezierPath = {
      let path = UIBezierPath()
      path.move(to: CGPoint(x: 2, y: 15.4))
      path.addCurve(
        to: CGPoint(x: 94, y: 14.2),
        controlPoint1: CGPoint(x: 30, y: 9.6), controlPoint2: CGPoint(x: 60, y: 24.6))
      path.addCurve(
        to: CGPoint(x: 2.4, y: 19.6),
        controlPoint1: CGPoint(x: 62, y: 28.2), controlPoint2: CGPoint(x: 32, y: 14.8))
      path.addQuadCurve(to: CGPoint(x: 2, y: 15.4), controlPoint: CGPoint(x: -0.6, y: 17.6))
      path.close()
      return path
    }()

    private static let leaves = [
      leaf(from: CGPoint(x: 70, y: 20.4), to: CGPoint(x: 73.5, y: 4), fullness: 0.42),
      leaf(from: CGPoint(x: 71, y: 20.2), to: CGPoint(x: 88, y: 9.6), fullness: 0.36)
    ]

    /// Two mirrored curves from the stem to the tip and back.
    private static func leaf(from base: CGPoint, to tip: CGPoint, fullness: CGFloat) -> UIBezierPath {
      let middle = CGPoint(x: (base.x + tip.x) / 2, y: (base.y + tip.y) / 2)
      let sideways = CGPoint(x: -(tip.y - base.y) * fullness, y: (tip.x - base.x) * fullness)
      let path = UIBezierPath()
      path.move(to: base)
      path.addQuadCurve(to: tip, controlPoint: CGPoint(x: middle.x + sideways.x, y: middle.y + sideways.y))
      path.addQuadCurve(to: base, controlPoint: CGPoint(x: middle.x - sideways.x, y: middle.y - sideways.y))
      path.close()
      return path
    }
  }
#endif
