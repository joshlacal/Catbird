//
//  ImageRequestFactory.swift
//  Catbird
//
//  Central image request builder enforcing a unified display-size decoding policy
//  and URL rewriting across all image loading surfaces.
//

import CoreGraphics
import Foundation
import Nuke

public enum ImageRequestFactory: Sendable {

  // MARK: - Pre-boxed Processor Tables (Zero Existential Array Allocation on Hot Path)

  private static let maxCachedPixelDimension = 384

  private static let cachedAspectFillProcessors: [[any ImageProcessing]] = (0...maxCachedPixelDimension).map { px in
    let dim = CGFloat(max(1, px))
    return [
      ImageProcessors.Resize(
        size: CGSize(width: dim, height: dim),
        unit: .pixels,
        contentMode: .aspectFill,
        crop: false,
        upscale: false
      )
    ]
  }

  private static let cachedAspectFitProcessors: [[any ImageProcessing]] = (0...maxCachedPixelDimension).map { px in
    let dim = CGFloat(max(1, px))
    return [
      ImageProcessors.Resize(
        size: CGSize(width: dim, height: dim),
        unit: .pixels,
        contentMode: .aspectFit,
        crop: false,
        upscale: false
      )
    ]
  }

  /// Returns a pre-allocated `[any ImageProcessing]` resize array for standard square pixel sizes,
  /// avoiding existential array heap allocation on every avatar/icon cell configuration.
  public static func squareProcessors(
    pixelDimension: CGFloat,
    contentMode: ImageProcessingOptions.ContentMode = .aspectFill
  ) -> [any ImageProcessing] {
    let clamped = max(1, pixelDimension.rounded(.toNearestOrAwayFromZero))
    if clamped <= CGFloat(maxCachedPixelDimension) {
      let intPx = Int(clamped)
      switch contentMode {
      case .aspectFill:
        return cachedAspectFillProcessors[intPx]
      case .aspectFit:
        return cachedAspectFitProcessors[intPx]
      }
    }
    return [
      ImageProcessors.Resize(
        size: CGSize(width: clamped, height: clamped),
        unit: .pixels,
        contentMode: contentMode,
        crop: false,
        upscale: false
      )
    ]
  }

  // MARK: - Avatar Requests

  /// Rewrites `/img/avatar/plain/` → `/img/avatar_thumbnail/plain/` for Bluesky CDN URLs
  /// and downsamples at decode to `pointSize * scale` pixels.
  public static func avatar(
    _ url: URL?,
    pointSize: CGFloat,
    scale: CGFloat,
    contentMode: ImageProcessingOptions.ContentMode = .aspectFill,
    priority: ImageRequest.Priority = .high
  ) -> ImageRequest? {
    guard let url else { return nil }

    let effectiveScale = scale > 0 ? scale : 1.0
    let pixelDimension = max(1, (pointSize * effectiveScale).rounded(.toNearestOrAwayFromZero))
    let processors = squareProcessors(pixelDimension: pixelDimension, contentMode: contentMode)
    let finalURL = rewriteAvatarURL(url)
    return ImageRequest(url: finalURL, processors: processors, priority: priority)
  }

  // MARK: - Generic Image Requests

  /// Generic downsample-at-decode for banners, embed thumbnails, posters, and icons.
  /// Fits within `pointSize * scale` pixels.
  public static func image(
    _ url: URL?,
    pointSize: CGSize,
    scale: CGFloat,
    contentMode: ImageProcessingOptions.ContentMode = .aspectFit,
    priority: ImageRequest.Priority = .normal
  ) -> ImageRequest? {
    guard let url else { return nil }

    let effectiveScale = scale > 0 ? scale : 1.0
    let pixelWidth = max(1, (pointSize.width * effectiveScale).rounded(.toNearestOrAwayFromZero))
    let pixelHeight = max(1, (pointSize.height * effectiveScale).rounded(.toNearestOrAwayFromZero))

    if pixelWidth == pixelHeight {
      let processors = squareProcessors(pixelDimension: pixelWidth, contentMode: contentMode)
      return ImageRequest(url: url, processors: processors, priority: priority)
    }

    let pixelSize = CGSize(width: pixelWidth, height: pixelHeight)
    let processor = ImageProcessors.Resize(
      size: pixelSize,
      unit: .pixels,
      contentMode: contentMode,
      crop: false,
      upscale: false
    )

    return ImageRequest(url: url, processors: [processor], priority: priority)
  }

  /// Convenience square overload for icons and square embed thumbnails.
  public static func image(
    _ url: URL?,
    pointSize: CGFloat,
    scale: CGFloat,
    contentMode: ImageProcessingOptions.ContentMode = .aspectFit,
    priority: ImageRequest.Priority = .normal
  ) -> ImageRequest? {
    guard let url else { return nil }
    let effectiveScale = scale > 0 ? scale : 1.0
    let pixelDimension = max(1, (pointSize * effectiveScale).rounded(.toNearestOrAwayFromZero))
    let processors = squareProcessors(pixelDimension: pixelDimension, contentMode: contentMode)
    return ImageRequest(url: url, processors: processors, priority: priority)
  }

  // MARK: - URL Rewriting Helpers

  private static let bskyAvatarHTTPSPrefix = "https://cdn.bsky.app/img/avatar/plain/"
  private static let bskyAvatarThumbnailHTTPSPrefix = "https://cdn.bsky.app/img/avatar_thumbnail/plain/"

  /// Rewrites Bluesky CDN avatar URLs from full-size `/img/avatar/plain/` to `/img/avatar_thumbnail/plain/`.
  /// Preserves non-Bluesky-CDN URLs, non-avatar URLs, query parameters, and fragments.
  public static func rewriteAvatarURL(_ url: URL) -> URL {
    let raw = url.absoluteString
    if raw.hasPrefix(bskyAvatarHTTPSPrefix) {
      let suffix = raw.dropFirst(bskyAvatarHTTPSPrefix.count)
      return URL(string: bskyAvatarThumbnailHTTPSPrefix + suffix) ?? url
    }
    if raw.hasPrefix(bskyAvatarThumbnailHTTPSPrefix) {
      return url
    }
    if url.host == "cdn.bsky.app" && url.path.contains("/img/avatar/plain/") {
      let finalURLString = raw.replacingOccurrences(
        of: "/img/avatar/plain/",
        with: "/img/avatar_thumbnail/plain/"
      )
      return URL(string: finalURLString) ?? url
    }
    return url
  }

  /// Optional-tolerant overload of avatar URL rewriting.
  public static func rewriteAvatarURL(_ url: URL?) -> URL? {
    guard let url else { return nil }
    return rewriteAvatarURL(url)
  }
}
