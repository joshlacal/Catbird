/// A block of text. Sizes are in canvas units, so the layout is the same on
/// every device and in the exported picture.
public struct StoryText: Equatable, Hashable, Sendable {
  /// Faces that ship with the system, so the app doesn't carry font files.
  public enum Typeface: CaseIterable, Hashable, Sendable {
    case standard, rounded, serif, monospaced
  }

  public enum Alignment: CaseIterable, Hashable, Sendable {
    case left, center, right
  }

  public static let maximumLength = 500
  public static let fontSizes = 24.0...400.0
  /// Longer lines wrap here.
  public static let maximumWidth = StoryDocument.canvasSize.x - 2 * StoryDocument.margin

  public let string: String
  public var typeface: Typeface
  public var isBold: Bool
  public var color: StoryColor
  /// A rounded box behind each line, or nil for text alone.
  public var highlight: StoryColor?
  public var alignment: Alignment
  public let fontSize: Double

  /// Text beyond ``maximumLength`` characters is dropped.
  public init(
    _ string: String,
    typeface: Typeface = .standard,
    isBold: Bool = true,
    color: StoryColor = .white,
    highlight: StoryColor? = nil,
    alignment: Alignment = .center,
    fontSize: Double = 88
  ) {
    self.string = String(string.prefix(Self.maximumLength))
    self.typeface = typeface
    self.isBold = isBold
    self.color = color
    self.highlight = highlight
    self.alignment = alignment
    self.fontSize = fontSize.isNaN ? 88 : min(Self.fontSizes.upperBound, max(Self.fontSizes.lowerBound, fontSize))
  }

  /// An editor should remove a layer whose text has nothing to see.
  public var isBlank: Bool { string.allSatisfy(\.isWhitespace) }
}
