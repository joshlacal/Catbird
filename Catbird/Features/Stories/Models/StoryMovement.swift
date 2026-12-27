import Foundation
import simd

/// What one or two fingers did since they came down, in canvas units.
struct StoryMovement: Equatable, Sendable {
  var anchor: SIMD2<Double>
  var translation: SIMD2<Double> = .zero
  var magnification = 1.0
  var rotation = 0.0
  var isPinch = false
}

extension StoryMovement {
  /// Compares where the fingers are with where they started. Uses the first
  /// two when there are more.
  init?(from start: [SIMD2<Double>], to current: [SIMD2<Double>]) {
    guard let first = start.first, let firstNow = current.first, start.count == current.count else { return nil }
    guard start.count > 1 else {
      anchor = first
      translation = firstNow - first
      return
    }
    anchor = (first + start[1]) / 2
    translation = (firstNow + current[1]) / 2 - anchor
    let before = start[1] - first
    let after = current[1] - firstNow
    let lengths = (before: simd_length(before), after: simd_length(after))
    // Two fingers at one spot have no angle or distance to compare.
    guard lengths.before > 1, lengths.after > 1 else { return }
    magnification = lengths.after / lengths.before
    rotation = remainder(atan2(after.y, after.x) - atan2(before.y, before.x), 2 * .pi)
    isPinch = true
  }
}
