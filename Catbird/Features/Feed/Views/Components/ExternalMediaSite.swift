import Foundation

/// The sites whose links a feed post can play in place or show as a GIF.
enum ExternalMediaSite {
  /// Whether links to this host show as an inline GIF rather than a link card.
  static func isGifHost(_ url: URL) -> Bool {
    ExternalMediaURLPolicy.isGifHost(url)
  }

  /// The media site a link belongs to, which decides whose consent setting applies. A link can belong
  /// to a site and still have nothing to play, such as a channel page.
  static func provider(for url: URL) -> ExternalMediaProvider? {
    ExternalMediaURLPolicy.provider(for: url)
  }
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
