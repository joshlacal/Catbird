#if os(iOS)
import UIKit

/// Swipe-to-reply for transcript rows: a pan on the collection view that slides
/// the row inward from its side, scales a reply glyph in behind it, ticks once
/// at the threshold and replies on release past it.
///
/// The row moves through its content view's `sublayerTransform`, so the
/// transcript's row motion (which owns `contentView.transform` and `alpha`) is
/// never disturbed.
@MainActor
final class ChatSwipeToReplyController: NSObject, UIGestureRecognizerDelegate {
  /// A row that may be replied to under the given collection-view point.
  struct Target {
    let messageID: String
    let cell: UICollectionViewCell
    let isOutgoing: Bool
    /// The bubble's frame in the cell, for placing the glyph.
    let bubbleFrame: CGRect
  }

  var resolveTarget: (CGPoint) -> Target? = { _ in nil }
  var onReply: (String) -> Void = { _ in }

  private let pan = UIPanGestureRecognizer()
  private weak var collectionView: UICollectionView?
  private var active: ActiveSwipe?

  private struct ActiveSwipe {
    let target: Target
    let rule: ChatSwipeReplyRule
    let glyph: UIImageView
    var isArmed = false
  }

  func attach(to collectionView: UICollectionView) {
    self.collectionView = collectionView
    pan.addTarget(self, action: #selector(handlePan(_:)))
    pan.delegate = self
    pan.maximumNumberOfTouches = 1
    collectionView.addGestureRecognizer(pan)
    // Scrolling waits only until the swipe declines, which it does as soon
    // as a drag is not clearly horizontal.
    collectionView.panGestureRecognizer.require(toFail: pan)
  }

  /// The navigation content back swipe must also wait for a reply swipe to decline.
  func yieldNavigationGestures(of navigationController: UINavigationController?) {
    guard let navigationController else { return }
    if #available(iOS 26.0, *) {
      navigationController.interactiveContentPopGestureRecognizer?.require(toFail: pan)
    }
  }

  /// Puts a reused or reconfigured cell back at rest.
  func cancel() {
    guard let active else { return }
    finish(active, reply: false, animated: false)
  }

  // MARK: - UIGestureRecognizerDelegate

  func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === pan, active == nil, let collectionView,
          let window = collectionView.window else { return false }
    let location = pan.location(in: collectionView)
    let translation = pan.translation(in: collectionView)
    let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
    guard let target = resolveTarget(start) else { return false }
      let startInCell = collectionView.convert(start, to: target.cell.contentView)
      guard !Self.containsSwipeExclusion(in: target.cell.contentView, at: startInCell) else {
        return false
      }
    let rule = ChatSwipeReplyRule(
      isOutgoing: target.isOutgoing,
      isRightToLeft: collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
    )
    let startInWindow = collectionView.convert(start, to: window)
    guard rule.shouldBegin(
      velocity: pan.velocity(in: collectionView),
      startX: startInWindow.x,
      containerWidth: window.bounds.width
    ) else { return false }
    active = ActiveSwipe(target: target, rule: rule, glyph: makeGlyph(for: target, rule: rule))
    return true
  }

  // MARK: - Pan

  @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
    guard var swipe = active else { return }
    switch recognizer.state {
    case .began, .changed:
      let offset = swipe.rule.offset(forTranslation: recognizer.translation(in: collectionView).x)
      apply(offset: offset, to: swipe)
      let armed = swipe.rule.isArmed(offset: offset)
      if armed && !swipe.isArmed { PlatformHaptics.light() }
      swipe.isArmed = armed
      active = swipe
    case .ended:
      finish(swipe, reply: swipe.isArmed, animated: true)
    default:
      finish(swipe, reply: false, animated: true)
    }
  }

  private func apply(offset: CGFloat, to swipe: ActiveSwipe) {
    swipe.target.cell.contentView.layer.sublayerTransform = CATransform3DMakeTranslation(offset, 0, 0)
    let progress = swipe.rule.glyphProgress(offset: offset)
    let scale = 0.4 + 0.6 * progress
    swipe.glyph.alpha = progress
    swipe.glyph.transform = CGAffineTransform(scaleX: scale, y: scale)
    swipe.glyph.center = glyphCenter(for: swipe.target, rule: swipe.rule, offset: offset)
  }

  private func finish(_ swipe: ActiveSwipe, reply: Bool, animated: Bool) {
    active = nil
    let contentLayer = swipe.target.cell.contentView.layer
    let glyph = swipe.glyph
    if reply { onReply(swipe.target.messageID) }
    CatbirdUIMotion.animate(.enter, animated: animated, changes: {
      contentLayer.sublayerTransform = CATransform3DIdentity
      glyph.alpha = 0
      glyph.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
    }, completion: {
      glyph.removeFromSuperview()
    })
  }

  // MARK: - Glyph

  private func makeGlyph(for target: Target, rule: ChatSwipeReplyRule) -> UIImageView {
    let configuration = UIImage.SymbolConfiguration(pointSize: IconSize.md, weight: .semibold)
    let glyph = UIImageView(image: UIImage(systemName: "arrowshape.turn.up.left.fill", withConfiguration: configuration))
    glyph.tintColor = .secondaryLabel
    glyph.sizeToFit()
    glyph.alpha = 0
    glyph.isAccessibilityElement = false
    glyph.isUserInteractionEnabled = false
    target.cell.insertSubview(glyph, belowSubview: target.cell.contentView)
    glyph.center = glyphCenter(for: target, rule: rule, offset: 0)
    return glyph
  }

  /// The glyph sits in the gap the row opens at the screen side it leaves,
  /// level with the bubble, so an avatar moving with the row never covers it.
  private func glyphCenter(for target: Target, rule: ChatSwipeReplyRule, offset: CGFloat) -> CGPoint {
    let travel = abs(offset) / 2 + Space.xs
    let x = rule.direction > 0 ? travel : target.cell.bounds.width - travel
    return CGPoint(x: x, y: target.bubbleFrame.midY)
  }

    /// Returns true when `point` (in `root`'s coordinate space) lands inside an
    /// interactive horizontal scrub region that owns horizontal drags.
    private static func containsSwipeExclusion(in root: UIView, at point: CGPoint) -> Bool {
      if root is ChatSwipeExclusionUIView {
        return root.bounds.contains(point)
      }
      for subview in root.subviews where !subview.isHidden && subview.alpha > 0.01 {
        let localPoint = subview.convert(point, from: root)
        if containsSwipeExclusion(in: subview, at: localPoint) {
          return true
        }
      }
      return false
    }
  }

  /// Marker view embedded behind horizontally scrubbable controls (such as the
  /// voice waveform track) so `ChatSwipeToReplyController` yields horizontal pans.
  final class ChatSwipeExclusionUIView: UIView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }
  }
#endif
