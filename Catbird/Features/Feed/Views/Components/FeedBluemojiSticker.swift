import BluemojiKit
import ImageIO
import Petrel
import SwiftUI

extension EnvironmentValues {
  /// Inline art cannot be uncovered independently of the surrounding text.
  /// Only the feed and thread can opt into remote media for a known public post.
  @Entry var allowsInlineBluemoji = false
  @Entry var bluemojiRendererOverride: BluemojiRenderer?
}

extension ModerationUI {
  func allowsInlineBluemoji(in visibility: PostVisibilityContext?) -> Bool {
    visibility == .public && !filter && !blur && !noOverride
  }
}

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

  /// A sticker projection can restrict display, but it never supplies artwork
  /// or replaces the record we verify. Keep the post text when a warning is present.
  private static func permitsArtwork(_ projection: ATProtocolUnknown) -> Bool {
    guard
      projection.typeIdentifier == "blue.moji.embed.sticker#view"
        || projection.typeIdentifier == "blue.moji.embed.sticker"
    else { return true }
    guard let fields = try? projection.toData()["sticker"]?.objectValue else { return false }
    if let labels = fields["labels"], labels.arrayValue?.isEmpty != true { return false }
    if let flag = fields["adultOnly"], flag.boolValue != false { return false }
    return true
  }

  /// Only a known public feed context may resolve a quoted sticker. Private chat
  /// and unscoped preview call sites keep their ordinary text fallback.
  init?(quote: AppBskyEmbedRecord.ViewRecord, visibility: PostVisibilityContext?) {
    guard visibility == .public, let post = quote.value.decoded(AppBskyFeedPost.self),
      quote.embeds?.allSatisfy({ embed in
        if case .unexpected(let projection) = embed { return Self.permitsArtwork(projection) }
        return false
      }) != false
    else { return nil }
    self.init(record: post, projected: nil, visibility: .public)
  }

  init?(
    record: AppBskyFeedPost, projected: AppBskyFeedDefs.PostViewEmbedUnion?,
    visibility: PostVisibilityContext
  ) {
    guard case .public = visibility, let raw = Self.claim(in: record) else { return nil }
    switch projected {
    case nil: break
    case .unexpected(let projection):
      guard Self.permitsArtwork(projection) else { return nil }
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
    // A sticker-only post repeats its alias as fallback text. A link or an
    // inline selection (possibly from another collection) is authored content.
    replacesText = alias == record.text && record.facets?.isEmpty != false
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
  private enum Phase {
    case loading
    case ready(CGImage, String)
    case unavailable
    case failed
  }

  @State private var phase = Phase.loading
  @State private var retry = 0
  @Environment(\.bluemojiCatalog) private var catalog
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Group {
      switch phase {
      case .loading:
        ProgressView().accessibilityLabel("Loading sticker")
          .frame(width: Space.x6l * 2)
      case .ready(let image, let description):
        Image(image, scale: 1, label: Text(verbatim: description))
          .resizable()
          .scaledToFit()
          .frame(width: Space.x6l * 2, height: Space.x6l * 2)
          .accessibilityIdentifier("feed-bluemoji-sticker")
      case .unavailable:
        fallback
      case .failed:
        VStack(alignment: .leading, spacing: Space.sm) {
          fallback
          Button("Try Again") {
            phase = .loading
            retry += 1
          }
          .buttonStyle(.catbird(.tonal))
          .accessibilityIdentifier("feed-bluemoji-retry")
        }
      }
    }
    .frame(minHeight: Space.x6l * 2)
    .task(id: retry) {
      guard case .loading = phase else { return }
      do {
        let item = try await catalog.sticker(from: sticker.embed, allowAdult: allowAdult)
        try Task.checkCancellation()
        let data = try await catalog.imageData(for: item, sticker: true)
        let image = try await BluemojiArtwork.shared.decode(data)
        try Task.checkCancellation()
        let alt = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        phase = .ready(image, alt.isEmpty ? item.name : alt)
      } catch BluemojiError.unavailable {
        if !Task.isCancelled { phase = .unavailable }
      } catch {
        if !Task.isCancelled { phase = .failed }
      }
    }
  }

  private var fallback: some View {
    Text(verbatim: sticker.alias ?? String(localized: "Sticker unavailable"))
      .appFont(AppTextRole.body)
      .foregroundStyle(theme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
  }
}
