//
//  PhotoCropShape.swift
//  Catbird
//

import CoreGraphics
import Foundation

/// A frame shape offered by the photo editor.
enum PhotoCropShape: Hashable, Sendable {
  /// Every edge moves on its own.
  case free
  /// Locked to the photo's own proportions.
  case original
  case ratio(width: Int, height: Int)

  static let square = PhotoCropShape.ratio(width: 1, height: 1)

  private static let landscape: [PhotoCropShape] = [
    .ratio(width: 5, height: 4), .ratio(width: 4, height: 3),
    .ratio(width: 3, height: 2), .ratio(width: 16, height: 9)
  ]

  /// The shapes with a button of their own.
  static let primary: [PhotoCropShape] = [.free, .original, .square]

  /// The other shapes, one row per orientation. The photo's own orientation comes first.
  static func ratios(forImageAspect imageAspect: CGFloat) -> [[PhotoCropShape]] {
    let portrait = landscape.map(\.rotated)
    return imageAspect >= 1 ? [landscape, portrait] : [portrait, landscape]
  }

  /// Width divided by height, or nil when the frame is unlocked.
  func aspect(forImageAspect imageAspect: CGFloat) -> CGFloat? {
    switch self {
    case .free: nil
    case .original: imageAspect
    case .ratio(let width, let height): CGFloat(width) / CGFloat(height)
    }
  }

  /// The same shape after a quarter turn.
  var rotated: PhotoCropShape {
    switch self {
    case .free, .original: self
    case .ratio(let width, let height): .ratio(width: height, height: width)
    }
  }

  var title: String {
    switch self {
    case .free: String(localized: "Free")
    case .original: String(localized: "Original")
    case .square: String(localized: "Square")
    case .ratio(let width, let height): "\(width):\(height)"
    }
  }

  var accessibilityLabel: String {
    switch self {
    case .free: String(localized: "Free, any shape")
    case .original: String(localized: "Original shape")
    case .square: String(localized: "Square")
    case .ratio(let width, let height) where width > height:
      String(localized: "\(width) to \(height), landscape")
    case .ratio(let width, let height):
      String(localized: "\(width) to \(height), portrait")
    }
  }

  /// The largest size with this shape that fits a square of the given side.
  func previewSize(side: CGFloat, imageAspect: CGFloat) -> CGSize {
    // Very long photos would otherwise shrink to a sliver.
    let aspect = min(max(self.aspect(forImageAspect: imageAspect) ?? imageAspect, 0.4), 2.5)
    return aspect >= 1
      ? CGSize(width: side, height: side / aspect)
      : CGSize(width: side * aspect, height: side)
  }
}
