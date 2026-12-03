import CoreGraphics

/// One aspect ratio for a chat image from placeholder to loaded image, so the
/// row does not change height when the picture arrives.
enum ChatMediaAspect {
  /// Ratios outside this range are clamped (and the picture cropped to fill),
  /// so wrong metadata cannot reserve an absurdly tall or flat row.
  static let range: ClosedRange<CGFloat> = 0.5...2.5

  static func clamped(_ ratio: CGFloat) -> CGFloat {
    guard ratio.isFinite, ratio > 0 else { return 1 }
    return min(max(ratio, range.lowerBound), range.upperBound)
  }

  /// The placeholder's ratio, from the message's width and height metadata.
  static func placeholder(width: Int, height: Int) -> CGFloat {
    guard width > 0, height > 0 else { return 1 }
    return clamped(CGFloat(width) / CGFloat(height))
  }

  /// The loaded picture keeps the placeholder's ratio unless the metadata
  /// was missing or plainly wrong: a decoded image whose orientation
  /// disagrees with it (EXIF rotation not applied at upload time) uses its
  /// own ratio instead.
  static func loaded(width: Int, height: Int, decoded: CGSize) -> CGFloat {
    let decodedRatio = clamped(decoded.height > 0 ? decoded.width / decoded.height : 1)
    guard width > 0, height > 0 else { return decodedRatio }
    let metadataRatio = placeholder(width: width, height: height)
    // Only a landscape/portrait contradiction overrides the metadata.
    let contradicts = orientation(of: metadataRatio) * orientation(of: decodedRatio) < 0
    return contradicts ? decodedRatio : metadataRatio
  }

  /// Landscape, portrait, or near enough square to count as either.
  private static func orientation(of ratio: CGFloat) -> Int {
    if ratio > 1.15 { return 1 }
    if ratio < 1 / 1.15 { return -1 }
    return 0
  }
}
