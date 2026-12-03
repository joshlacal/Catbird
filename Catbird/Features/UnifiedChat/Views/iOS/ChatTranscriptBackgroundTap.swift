#if os(iOS)
import UIKit

/// Watches taps anywhere in the transcript without taking them from the rows,
/// so a tap outside the bubble whose time is showing can close it. Bubble
/// taps still reach SwiftUI; the handler decides what a tap point means.
@MainActor
final class ChatTranscriptBackgroundTap: NSObject, UIGestureRecognizerDelegate {
  private let recognizer = UITapGestureRecognizer()
  private let onTap: (CGPoint, UIView) -> Void

  init(onTap: @escaping (CGPoint, UIView) -> Void) {
    self.onTap = onTap
    super.init()
    recognizer.cancelsTouchesInView = false
    recognizer.delaysTouchesEnded = false
    recognizer.delegate = self
    recognizer.addTarget(self, action: #selector(handleTap(_:)))
  }

  func attach(to view: UIView) {
    view.addGestureRecognizer(recognizer)
  }

  @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
    guard recognizer.state == .ended, let view = recognizer.view else { return }
    onTap(recognizer.location(in: view), view)
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    true
  }
}
#endif
