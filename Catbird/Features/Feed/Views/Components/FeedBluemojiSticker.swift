import BluemojiKit
import ImageIO
import Petrel
import SwiftUI

/// A public post's unverified sticker claim. The AppView can omit this embed
/// or return an unknown view. Never use that projection to obtain the artwork.
struct FeedBluemojiSticker: Hashable, Sendable {
  let embed: ATProtocolUnknown
  let alias: String?
  let replacesText: Bool

  static func claim(in record: AppBskyFeedPost) -> ATProtocolUnknown? {
    guard case .unexpected(let raw) = record.embed,
      raw.typeIdentifier == "blue.moji.embed.sticker"
    else { return nil }
    return raw
  }

  init?(
    record: AppBskyFeedPost, projected: AppBskyFeedDefs.PostViewEmbedUnion?,
    visibility: PostVisibilityContext
  ) {
    guard case .public = visibility, let raw = Self.claim(in: record) else { return nil }
    switch projected {
    case nil, .unexpected: break
    default: return nil  // A supported embed already has its own renderer.
    }

    embed = raw
    // The only unverified field we show is a bounded, plain-text alias.
    let name = try? raw.toData()["sticker"]?["name"]?.stringValue
    if let name, name.utf8.count <= 258, name.count > 2, name.first == ":", name.last == ":",
      !name.dropFirst().dropLast().contains(":"),
      !name.contains(where: { $0.isWhitespace || $0.isNewline })
    {
      alias = name
    } else {
      alias = nil
    }
    replacesText = alias == record.text
  }
}

struct FeedBluemojiStickerView: View {
  let sticker: FeedBluemojiSticker
  let mediaModeration: ModerationUI
  @Environment(\.adultContentEnabled) private var allowAdult

  var body: some View {
    ModerationMediaGate(ui: mediaModeration) {
      StickerArtwork(sticker: sticker, allowAdult: allowAdult)
        // Discard the old image immediately on reuse or when adult content is disabled.
        .id(sticker)
        .id(allowAdult)
    }
  }
}

private struct StickerArtwork: View {
  let sticker: FeedBluemojiSticker
  let allowAdult: Bool
  @State private var artwork: (image: CGImage, description: String)?
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    // Reserve the same footprint during verification and on failure.
    Group {
      if let artwork {
        Image(artwork.image, scale: 1, label: Text(verbatim: artwork.description))
          .resizable()
          .scaledToFit()
          .frame(height: Space.x6l * 2)
      } else {
        Text(verbatim: sticker.alias ?? String(localized: "Sticker unavailable"))
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: Space.x6l * 2, minHeight: Space.x6l * 2)
    .task {
      guard artwork == nil else { return }
      let catalog = BluemojiCatalog()
      guard let item = try? await catalog.sticker(from: sticker.embed, allowAdult: allowAdult),
        !Task.isCancelled,
        let data = try? await catalog.imageData(for: item, sticker: true),
        !Task.isCancelled,
        let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
      else { return }
      let alt = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines)
      artwork = (image, alt.flatMap { $0.isEmpty ? nil : $0 } ?? item.name)
    }
  }
}
