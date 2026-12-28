import Foundation

/// The sites whose links a feed post can play in place or show as a GIF.
enum ExternalMediaSite {
  /// Whether links to this host show as an inline GIF rather than a link card.
  static func isGifHost(_ url: URL) -> Bool {
    let host = url.host?.lowercased() ?? ""
    return host.contains("tenor.com") || host.contains("giphy.com") || host.contains("klipy.com")
  }

  /// The media site a link belongs to, which decides whose consent setting applies. A link can belong
  /// to a site and still have nothing to play, such as a channel page.
  static func provider(for url: URL) -> ExternalMediaProvider? {
    if let mediaType = ExternalMediaType.detect(from: url) {
      return mediaType.provider
    }
    let host = url.host?.lowercased() ?? ""
    if host.contains("youtube.com") || host.contains("youtu.be") {
      return .youTubeProvider(for: url)
    }
    return providersByHost.first { host.contains($0.host) }?.provider
  }

  private static let providersByHost: [(host: String, provider: ExternalMediaProvider)] = [
    ("tenor.com", .tenor),
    ("giphy.com", .giphy),
    ("klipy.com", .klipy),
    ("vimeo.com", .vimeo),
    ("twitch.tv", .twitch),
    ("spotify.com", .spotify),
    ("music.apple.com", .appleMusic),
    ("soundcloud.com", .soundcloud),
    ("flickr.com", .flickr),
    ("flic.kr", .flickr),
    ("bandcamp.com", .bandcamp)
  ]
}

extension ExternalMediaType {
  /// The site's own name, for "Play on YouTube".
  var siteName: String {
    switch self {
    case .youtube, .youtubeShorts: "YouTube"
    case .vimeo: "Vimeo"
    case .twitch: "Twitch"
    case .spotify: "Spotify"
    case .appleMusic: "Apple Music"
    case .soundcloud: "SoundCloud"
    case .giphy: "GIPHY"
    case .tenor: "Tenor"
    case .flickr: "Flickr"
    case .bandcamp: "Bandcamp"
    }
  }
}
