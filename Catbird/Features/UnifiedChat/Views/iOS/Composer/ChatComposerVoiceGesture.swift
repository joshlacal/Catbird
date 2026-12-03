import CoreGraphics

/// Hold-to-record gesture: once the finger has travelled `axisLockDistance` the
/// gesture locks to an axis. Vertical travel slides up to lock hands-free;
/// horizontal travel to the left past `cancelDistance` cancels. Diagonal drift
/// commits to one axis only, so it can never cancel by accident.
struct ChatComposerVoiceGesture: Equatable, Sendable {
  enum Axis: Equatable, Sendable { case undecided, vertical, horizontal }

  enum Outcome: Equatable, Sendable {
    /// Keep recording; `cancelProgress` (0...1) drives the slide-to-cancel hint.
    case tracking(cancelOffset: CGFloat, cancelProgress: CGFloat)
    case lock
    case cancel
  }

  static let axisLockDistance: CGFloat = 12
  static let lockDistance: CGFloat = 60
  static let cancelDistance: CGFloat = 80

  private(set) var axis: Axis = .undecided
  private(set) var isFinished = false

  /// `translation` is the finger's offset from where the press began, in points
  /// (negative x = left, negative y = up).
  mutating func update(translation: CGPoint) -> Outcome {
    guard !isFinished else { return .tracking(cancelOffset: 0, cancelProgress: 0) }
    if axis == .undecided {
      let distance = (translation.x * translation.x + translation.y * translation.y).squareRoot()
      guard distance >= Self.axisLockDistance else {
        return .tracking(cancelOffset: 0, cancelProgress: 0)
      }
      axis = abs(translation.y) > abs(translation.x) ? .vertical : .horizontal
    }
    switch axis {
    case .vertical:
      if -translation.y > Self.lockDistance {
        isFinished = true
        return .lock
      }
      return .tracking(cancelOffset: 0, cancelProgress: 0)
    case .horizontal:
      let leftward = max(0, -translation.x)
      if leftward > Self.cancelDistance {
        isFinished = true
        return .cancel
      }
      return .tracking(cancelOffset: -leftward, cancelProgress: leftward / Self.cancelDistance)
    case .undecided:
      return .tracking(cancelOffset: 0, cancelProgress: 0)
    }
  }
}
