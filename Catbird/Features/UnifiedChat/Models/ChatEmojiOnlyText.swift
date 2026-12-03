import Foundation

/// Decides whether a message is only a few emoji, which the transcript draws
/// large and without a bubble.
///
/// The rule: one to three extended grapheme clusters, each an emoji by
/// presentation, and nothing else. `Character.isEmoji` alone is not enough:
/// digits, `#` and `*` report true, and "123" must stay a normal bubble.
enum ChatEmojiOnlyText {
  static let maximumCount = 3

  static func isEmojiOnly(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= maximumCount else { return false }
    return trimmed.allSatisfy(isEmojiPresentation)
  }

  /// True when the cluster renders as an emoji: default emoji presentation, an
  /// FE0F variation selector, or a skin-tone, flag, keycap, tag or ZWJ sequence.
  static func isEmojiPresentation(_ character: Character) -> Bool {
    let scalars = Array(character.unicodeScalars)
    guard let first = scalars.first else { return false }
    if scalars.count == 1 {
      return first.properties.isEmojiPresentation
    }
    if scalars.allSatisfy(isRegionalIndicator) {
      return scalars.count == 2
    }
    if scalars.last == keycapCombiner {
      return isKeycapBase(first)
    }
    guard first.properties.isEmoji else { return false }
    if scalars.contains(variationSelector16) || scalars.contains(zeroWidthJoiner) {
      return true
    }
    if scalars.dropFirst().contains(where: { $0.properties.isEmojiModifier }) {
      return first.properties.isEmojiModifierBase
    }
    if scalars.dropFirst().allSatisfy(isTag) {
      return first.properties.isEmojiPresentation
    }
    return false
  }

  private static let variationSelector16: Unicode.Scalar = "\u{FE0F}"
  private static let zeroWidthJoiner: Unicode.Scalar = "\u{200D}"
  private static let keycapCombiner: Unicode.Scalar = "\u{20E3}"

  private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool {
    (0x1F1E6...0x1F1FF).contains(scalar.value)
  }

  private static func isTag(_ scalar: Unicode.Scalar) -> Bool {
    (0xE0020...0xE007F).contains(scalar.value)
  }

  private static func isKeycapBase(_ scalar: Unicode.Scalar) -> Bool {
    ("0"..."9").contains(scalar) || scalar == "#" || scalar == "*"
  }
}
