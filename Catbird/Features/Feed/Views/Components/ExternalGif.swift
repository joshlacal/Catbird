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
    guard let host = ExternalMediaURLPolicy.validatedHost(for: url) else { return nil }
    if ExternalMediaURLPolicy.hostMatches(host, domain: "tenor.com") {
      guard let video = Self.tenorVideoURL(for: url) else { return nil }
      source = .tenor
      videoURL = video
      key = url.absoluteString
    } else if ExternalMediaURLPolicy.hostMatches(host, domain: "giphy.com") {
      guard let giphyIdentifier = Self.giphyID(in: url, host: host),
        let video = URL(string: "https://media.giphy.com/media/\(giphyIdentifier)/giphy.mp4")
      else { return nil }
      source = .giphy
      videoURL = video
      key = giphyIdentifier
    } else if ExternalMediaURLPolicy.isKlipyMediaHost(host) {
      guard let video = ExternalMediaURLPolicy.klipyVideoURL(for: url) else { return nil }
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
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let rawGifID = components.percentEncodedPath.split(separator: "/").first
    else { return nil }
    let gifID = String(rawGifID)
    guard ExternalMediaURLPolicy.isValidTenorID(gifID) else { return nil }
    let videoID = gifID.replacingOccurrences(of: "AAAAC", with: "AAAPo")
    guard ExternalMediaURLPolicy.isValidTenorID(videoID) else { return nil }
    return URL(string: "https://media.tenor.com/\(videoID)/video.mp4")
  }

  private static func giphyID(in url: URL, host: String) -> String? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    let segments = components.percentEncodedPath.split(separator: "/")
    func segment(after name: Substring) -> Substring? {
      guard let index = segments.firstIndex(of: name), index + 1 < segments.count else { return nil }
      return segments[index + 1]
    }
    // media.giphy.com/media/{id}/giphy.gif, giphy.com/gifs/{name}-{id}, giphy.com/embed/{id}
    let candidate: String?
    if ExternalMediaURLPolicy.hostMatches(host, domain: "media.giphy.com") || segments.first == "media" {
      candidate = segment(after: "media").map(String.init)
    } else if segments.contains("gifs") {
      candidate = segment(after: "gifs")?.split(separator: "-").last.map(String.init)
    } else if segments.contains("embed") {
      candidate = segment(after: "embed").map(String.init)
    } else {
      candidate = nil
    }
    guard let candidate, ExternalMediaURLPolicy.isValidGiphyID(candidate) else { return nil }
    return candidate
  }
}
