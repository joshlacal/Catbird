#if DEBUG
  import Foundation

  enum MessagesViewportMediaFixture {
    /// Link picture and GIFs whose addresses wait for a tap or are refused. `.invalid` never
    /// resolves, so a tap makes no connection.
    static func embeds() -> [UnifiedEmbed] {
      let page = URL(string: "https://media-fixture.invalid/story")!
      return [
        .link(
          LinkEmbedData(
            url: page, title: "A story shared by a local peer",
            description: "The picture above waits for a tap; this text opens the link.",
            thumbnailURL: URL(string: "https://media-fixture.invalid/picture.jpg"))),
        .gif(
          GIFEmbedData(
            url: URL(string: "https://media-fixture.invalid/clip.mp4")!,
            previewURL: nil, width: 320, height: 180)),
        .gif(
          GIFEmbedData(
            url: URL(string: "http://media-fixture.invalid/clip.mp4")!,
            previewURL: nil, width: 320, height: 180))
      ]
    }
  }
#endif
