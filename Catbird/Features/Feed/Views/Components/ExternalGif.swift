import CoreGraphics
import Foundation
import Petrel

/// The looping video behind a Tenor, Giphy or Klipy link. The SwiftUI and UIKit rows both build their
/// player from it, so a post keeps its player when it moves between them.
struct ExternalGif: Equatable, Sendable {
  enum Source: Sendable {
    case tenor
    case giphy
    case klipy
  }

  let source: Source
  let videoURL: URL
  /// Width over height, from the link when it says, else square.
  let aspectRatio: CGFloat
  private let key: String

  /// `nil` when the link is not one of those sites', or names no video.
  init?(url: URL) {
    let host = url.host ?? ""
    if host.contains("tenor.com") {
      guard let video = Self.tenorVideoURL(for: url) else { return nil }
      source = .tenor
      videoURL = video
      key = url.absoluteString
    } else if host.contains("giphy.com") {
      guard let id = Self.giphyID(in: url),
        let video = URL(string: "https://media.giphy.com/media/\(id)/giphy.mp4")
      else { return nil }
      source = .giphy
      videoURL = video
      key = id
    } else if host.contains("klipy.com") {
      guard let video = Self.klipyVideoURL(for: url) else { return nil }
      source = .klipy
      videoURL = video
      key = video.absoluteString
    } else {
      return nil
    }
    aspectRatio = source == .giphy ? 1 : Self.aspectRatioHint(in: url) ?? 1
  }

  /// Whether `videoURL` was worked out from the site's naming, so it may not exist.
  var videoURLIsGuessed: Bool { source != .klipy }

  /// The player's identity in the feed.
  func videoID(postID: String) -> String {
    switch source {
    case .tenor: "\(postID)-tenor-\(key)"
    case .giphy: "\(postID)-giphy-\(key)"
    case .klipy: "\(postID)-klipy-\(key)"
    }
  }

  func videoType(uri: URI) -> VideoModel.VideoType {
    source == .giphy ? .giphyGif(uri) : .tenorGif(uri)
  }

  /// The ratio of the size the composer adds to a Tenor or Klipy link.
  static func aspectRatioHint(in url: URL) -> CGFloat? {
    guard let query = url.queryParameters,
      let width = query["ww"].flatMap(Double.init), let height = query["hh"].flatMap(Double.init),
      width > 0, height > 0
    else { return nil }
    let ratio = CGFloat(width / height)
    return ratio.isFinite && ratio > 0 ? ratio : nil
  }

  private static func tenorVideoURL(for url: URL) -> URL? {
    guard let gifID = url.path.split(separator: "/").first else { return nil }
    let videoID = gifID.replacingOccurrences(of: "AAAAC", with: "AAAPo")
    return URL(string: "https://media.tenor.com/\(videoID)/video.mp4")
  }

  private static func giphyID(in url: URL) -> String? {
    let components = url.path.split(separator: "/")
    func component(after name: Substring) -> Substring? {
      guard let index = components.firstIndex(of: name), index + 1 < components.count else { return nil }
      return components[index + 1]
    }
    // media.giphy.com/media/{id}/giphy.gif, giphy.com/gifs/{name}-{id}, giphy.com/embed/{id}
    if url.host?.contains("media.giphy.com") == true {
      return component(after: "media").map(String.init)
    }
    if url.path.contains("/gifs/") {
      return component(after: "gifs")?.split(separator: "-").last.map(String.init)
    }
    return url.path.contains("/embed/") ? components.last.map(String.init) : nil
  }

  /// Klipy's `.gif` and `.mp4` files share a directory but not a name, so the composer stores the
  /// `.gif` address, which other clients can draw, with the video's name in `mp4=`. Older posts link
  /// the `.mp4` itself.
  private static func klipyVideoURL(for url: URL) -> URL? {
    if let name = url.queryParameters?["mp4"], !name.isEmpty {
      return url.deletingLastPathComponent().appendingPathComponent("\(name).mp4")
    }
    let file = url.lastPathComponent.lowercased()
    return file.hasSuffix(".mp4") || file.hasSuffix(".m4v") ? url : nil
  }
}
