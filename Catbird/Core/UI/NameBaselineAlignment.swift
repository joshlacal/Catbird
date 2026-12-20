import SwiftUI

// MARK: - Name Baseline Alignment

extension VerticalAlignment {
  private enum NameBaseline: AlignmentID {
    static func defaultValue(in context: ViewDimensions) -> CGFloat {
      context[VerticalAlignment.center]
    }
  }

  /// The first text baseline of an author's display name.
  ///
  /// Only views marked with `.nameBaselineAnchor()` set it; every other view falls back to its
  /// center. A row aligned on it puts the pronouns on the name's baseline while badges, which have
  /// no explicit value, stay centered on the name inside their own stack. The built-in
  /// `.firstTextBaseline` cannot do this: an SF Symbol badge carries its own text baseline, and the
  /// stack around the name and badge reports the higher of the two.
  static let nameBaseline = VerticalAlignment(NameBaseline.self)
}

extension View {
  /// Marks this text as the one whose first baseline the surrounding `.nameBaseline` row follows:
  /// the display name, and any text that must sit on its baseline, such as pronouns.
  func nameBaselineAnchor() -> some View {
    alignmentGuide(.nameBaseline) { dimensions in dimensions[.firstTextBaseline] }
  }
}
