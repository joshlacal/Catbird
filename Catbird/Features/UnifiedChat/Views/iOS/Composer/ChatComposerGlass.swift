#if os(iOS)
import UIKit

/// The composer's glass surface: Liquid Glass on iOS 26, an opaque themed
/// surface with a hairline border under Reduce Transparency or on earlier systems.
@MainActor
enum ChatComposerGlass {
  static func makeView() -> UIVisualEffectView {
    let view = UIVisualEffectView(effect: nil)
    view.translatesAutoresizingMaskIntoConstraints = false
    view.clipsToBounds = true
    view.layer.cornerCurve = .continuous
    applyEffect(to: view, tint: nil)
    return view
  }

  /// `tint` colours the glass (the recording state); `nil` is the plain surface.
  static func applyEffect(to view: UIVisualEffectView, tint: UIColor?) {
    if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
      // Not interactive: interactive glass is for buttons, and its press
      // response takes the tap that should focus the text view.
      let glass = UIGlassEffect()
      glass.tintColor = tint
      view.effect = glass
      view.contentView.backgroundColor = nil
      view.layer.borderWidth = 0
    } else {
      view.effect = nil
      view.contentView.backgroundColor = tint ?? .secondarySystemBackground
      view.layer.borderWidth = 1 / max(1, view.traitCollection.displayScale)
      view.layer.borderColor = UIColor.separator.cgColor
    }
  }

  /// Centres `glass` in `container` with the thread reply prompt's side margins
  /// and width cap (`FloatingBarMetrics`), so the chat's bar and the thread's
  /// "Write your reply" bar are the same width on every screen.
  static func horizontalConstraints(for glass: UIView, in container: UIView) -> [NSLayoutConstraint] {
    let margin = FloatingBarMetrics.sideMargin
    let fill = glass.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -(margin + margin))
    fill.priority = .required - 1
    return [
      glass.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      glass.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: margin),
      glass.widthAnchor.constraint(lessThanOrEqualToConstant: FloatingBarMetrics.maximumWidth),
      fill
    ]
  }

  /// Spans `glass` across `container` with `Space.md` side margins and no width
  /// cap: the composer's width while someone is typing, so the field grows
  /// toward the keyboard's edges.
  static func expandedHorizontalConstraints(for glass: UIView, in container: UIView) -> [NSLayoutConstraint] {
    [
      glass.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Space.md),
      glass.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Space.md)
    ]
  }

  /// A capsule while the composer is one line tall; a continuous rounded
  /// rectangle (`Radius.xl`) once it grows.
  static func applyCornerRadius(to view: UIView) {
    view.applyCatbirdCapsuleRadius(maximum: .xl)
  }

  /// Contrast-safe ink for a glyph on `view`'s accent fill (its live tint, the
  /// account accent), using the theme's `onAccent` rule: white unless the accent
  /// is a bright pastel. `.systemBackground` would turn near-black in dark mode.
  ///
  /// Create it once per control and reuse it: a configuration update handler
  /// that builds a fresh dynamic colour each pass never compares equal and
  /// re-enters itself. Never resolve `.tintColor` inside the provider, which
  /// resolves against the colour being resolved and recurses without end.
  static func onAccent(tintOf view: UIView) -> UIColor {
    UIColor { [weak view] traits in
      guard let tint = MainActor.assumeIsolated({ view?.tintColor }) else {
        return UIColor(CatbirdSRGBColor.pureWhite.swiftUIColor)
      }
      return ink(on: tint.resolvedColor(with: traits))
    }
  }

  private nonisolated static func ink(on resolved: UIColor) -> UIColor {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    let background = CatbirdSRGBColor(red: Double(red), green: Double(green), blue: Double(blue))
    return UIColor(CatbirdSRGBColor.onAccent(for: background).swiftUIColor)
  }
}
#endif
