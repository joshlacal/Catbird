import BluemojiKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
  @Entry var bluemojiCatalog = BluemojiCatalog()
}

struct BluemojiResults: View {
  let items: [BluemojiItem]
  let cursor: String?
  let query: String
  let repo: String?
  let allowAdult: Bool
  let selection: BluemojiItem?
  @Binding var stickersOnly: Bool
  @Environment(\.dynamicTypeSize) private var typeSize
  let pick: (BluemojiItem, Bool) -> Void
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.bluemojiCatalog) private var catalog
  @State private var extra: [BluemojiItem] = []
  @State private var fetched: Set<String> = []
  @State private var next: String?
  @State private var requestedPage: String?
  @State private var failed = false

  private var all: [BluemojiItem] {
    var seen = Set<String>()
    return (items + extra).filter { (allowAdult || !$0.adultOnly) && seen.insert($0.id).inserted }
  }

  private var nextPage: String? {
    guard let token = fetched.isEmpty ? cursor : next, !fetched.contains(token) else { return nil }
    return token
  }

  var body: some View {
    let available = all
    let items = stickersOnly ? available.filter { $0.stickerURL != nil } : available
    let minimum = typeSize.isAccessibilitySize ? AvatarSize.xl * 2 : AvatarSize.xl
    let counts = Dictionary(grouping: available, by: \.name).mapValues(\.count)
    ScrollView {
      VStack(alignment: .leading, spacing: Space.md) {
        if !available.isEmpty || stickersOnly {
          CatbirdChip(title: "Stickers only", systemImage: "rectangle.on.rectangle", isSelected: stickersOnly) {
            stickersOnly.toggle()
          }
          .accessibilityIdentifier("bluemoji-filter-stickers")
        }
        if items.isEmpty {
          if nextPage != nil {
            Text("No matches on this page. Load more to keep looking.")
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.secondary))
          } else if stickersOnly {
            CatbirdEmptyState("No stickers here", message: "Turn off the filter to include emoji.")
          } else if !query.isEmpty {
            ContentUnavailableView.search(text: query)
          } else if repo != nil {
            CatbirdEmptyState("No Bluemoji yet", message: "Use the plus button to create your first one.")
          } else {
            CatbirdEmptyState("No trending emoji yet", message: "Try searching for a favorite.")
          }
        } else {
          if query.isEmpty && repo == nil {
            Text("Trending this week")
              .appFont(AppTextRole.sectionHeading)
              .accessibilityAddTraits(.isHeader)
          }
          LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: Space.md)], spacing: Space.lg) {
            ForEach(items) { item in
              let duplicate = (counts[item.name] ?? 0) > 1
              BluemojiCell(
                item: item, isSelected: selection?.id == item.id, duplicate: duplicate, stickersOnly: stickersOnly
              ) {
                pick(item, duplicate)
              }
            }
          }
        }
        if let token = nextPage {
          Button {
            requestedPage = token
          } label: {
            if requestedPage != nil {
              ProgressView()
            } else if failed {
              Text("Retry loading more")
            } else {
              Text("Show more")
            }
          }
          .buttonStyle(.catbird(.tonal))
          .accessibilityIdentifier("bluemoji-next-page")
          .disabled(requestedPage != nil)
          .frame(maxWidth: .infinity)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.md)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(theme.surface(.canvas))
    .task(id: requestedPage) { [requestedPage] in
      if let requestedPage { await more(requestedPage) }
    }
  }

  private func more(_ token: String) async {
    defer { if requestedPage == token { requestedPage = nil } }
    do {
      let page = try await catalog.search(query: query, repo: repo, cursor: token, allowAdult: allowAdult)
      try Task.checkCancellation()
      fetched.insert(token)
      next = page.cursor
      extra.append(contentsOf: page.items)
      failed = false
    } catch {
      if !Task.isCancelled { failed = true }
    }
  }
}

private struct BluemojiCell: View {
  let item: BluemojiItem
  let isSelected: Bool
  let duplicate: Bool
  let stickersOnly: Bool
  let action: () -> Void
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let alt = item.alt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let label = [item.name, alt, duplicate ? item.did : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    Button(action: action) {
      VStack(spacing: Space.xs) {
        BluemojiThumbnail(item: item, large: stickersOnly)
          .id(stickersOnly ? item.stickerURL : item.imageURL)
          .frame(width: AvatarSize.lg, height: AvatarSize.lg)
          .padding(Space.sm)
          .background(isSelected ? theme.hue(.mulberry).wash : theme.surface(.grouped))
          .catbirdClip(.lg)
          .overlay {
            if isSelected {
              Radius.lg.shape.stroke(theme.accentChrome, lineWidth: Space.hairline)
            }
          }
          .overlay(alignment: .bottomTrailing) {
            if item.stickerURL != nil {
              Image(systemName: "rectangle.on.rectangle")
                .catbirdSymbol(.inline)
                .foregroundStyle(theme.hue(.mulberry).ink)
                .accessibilityHidden(true)
            }
          }
        Text(verbatim: String(item.name.dropFirst().dropLast()))
          .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
        if duplicate {
          Text(verbatim: "…" + item.did.suffix(6)).appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary)).lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: label))
    .accessibilityValue(rendition)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("bluemoji-item-\(item.name)")
  }

  private var rendition: Text {
    if stickersOnly { return Text("Sticker") }
    return item.stickerURL == nil ? Text("Emoji") : Text("Emoji and sticker")
  }
}

/// Catalog bytes are cached by URL in the SDK. Finish decoding the first frame
/// off the main actor before handing it to the scrolling grid or feed.
actor BluemojiArtwork {
  static let shared = BluemojiArtwork()

  struct Frame: Sendable {
    let image: CGImage
    let animated: Bool
  }

  func decode(_ data: Data) throws -> CGImage {
    try preview(data).image
  }

  func preview(_ data: Data) throws -> Frame {
    try Task.checkCancellation()
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, options)
    else { throw BluemojiError.invalidImage }
    return Frame(image: image, animated: CGImageSourceGetCount(source) > 1)
  }

  /// Encode the pixels shown in the picker. Never pass along unpreviewed frames
  /// or source metadata from the public catalog to a private conversation.
  func attachment(_ frame: Frame) throws -> Data {
    try Task.checkCancellation()
    let bytes = NSMutableData()
    guard let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
    else { throw BluemojiError.invalidImage }
    CGImageDestinationAddImage(output, frame.image, nil)
    guard CGImageDestinationFinalize(output) else { throw BluemojiError.invalidImage }
    return bytes as Data
  }
}

struct BluemojiThumbnail: View {
  let item: BluemojiItem
  var large = false
  var onPreview: ((BluemojiArtwork.Frame?) -> Void)?
  @Environment(\.bluemojiCatalog) private var catalog
  @State private var image: CGImage?
  @State private var failed = false

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
      } else if failed {
        Image(systemName: "photo.badge.exclamationmark").catbirdSymbol(.row)
      } else {
        ProgressView()
      }
    }
    .accessibilityHidden(true)
    .task(id: item) {
      image = nil
      failed = false
      do {
        let data = try await catalog.imageData(for: item, sticker: large && item.stickerURL != nil)
        try Task.checkCancellation()
        let result = try await BluemojiArtwork.shared.preview(data)
        try Task.checkCancellation()
        image = result.image
        onPreview?(result)
      } catch {
        if !Task.isCancelled {
          failed = true
          onPreview?(nil)
        }
      }
    }
  }
}

struct BluemojiStickerPreview {
  let ready: Bool
  let failed: Bool
  let retry: () -> Void
  let receive: (BluemojiArtwork.Frame?) -> Void
}

/// The full-size sticker may depict something entirely different from the inline emoji.
struct BluemojiPostOptions: View {
  let item: BluemojiItem
  let allowsSticker: Bool
  let preview: BluemojiStickerPreview
  let select: (Bool) -> Void
  @Environment(\.catbirdTheme) private var theme

  var comparesArtwork: Bool {
    guard allowsSticker, let sticker = item.stickerURL else { return false }
    return sticker != item.imageURL
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) { choices }
        VStack(spacing: Space.sm) { choices }
      }
      if !allowsSticker && item.stickerURL != nil {
        Text("Remove the current attachment to add a sticker.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
      }
    }
    .padding(.horizontal, Space.screenMargin)
  }

  @ViewBuilder private var choices: some View {
    VStack(spacing: Space.xs) {
      if comparesArtwork { example(sticker: false) }
      Button("Insert Emoji") { select(false) }
        .buttonStyle(.catbird(.primary))
        .accessibilityIdentifier("bluemoji-insert")
    }
    if allowsSticker && item.stickerURL != nil {
      VStack(spacing: Space.xs) {
        if comparesArtwork { example(sticker: true) }
        if preview.failed {
          Button("Retry Sticker", action: preview.retry)
            .buttonStyle(.catbird(.tonal))
            .accessibilityHint("The sticker preview couldn’t load.")
            .accessibilityIdentifier("bluemoji-retry-sticker")
        } else {
          Button("Add Sticker") { select(true) }
            .buttonStyle(.catbird(.tonal))
            .disabled(!preview.ready)
            .accessibilityIdentifier("bluemoji-add-sticker")
        }
      }
    }
  }

  private func example(sticker: Bool) -> some View {
    BluemojiThumbnail(item: item, large: sticker, onPreview: sticker ? preview.receive : nil)
      .frame(width: AvatarSize.xl, height: AvatarSize.xl)
  }
}

struct BluemojiImageAction: View {
  let title: LocalizedStringKey
  let frame: BluemojiArtwork.Frame?
  let failed: Bool
  let fetching: Bool
  let retry: () -> Void
  let attach: (BluemojiArtwork.Frame) -> Void
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.sm) {
      if failed {
        CatbirdNotice(tone: .warning, message: "Couldn’t load this image. Try again or choose another.")
        Button("Try Again", action: retry)
          .buttonStyle(.catbird(.primary))
          .accessibilityIdentifier("bluemoji-retry-image")
      } else if let frame {
        if frame.animated {
          Text("Only the first frame will be added.")
            .appFont(AppTextRole.footnote).foregroundStyle(theme.text(.secondary))
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("bluemoji-still-notice")
        }
        Button {
          attach(frame)
        } label: {
          if fetching { ProgressView() } else { Text(title) }
        }
        .buttonStyle(.catbird(.primary))
        .accessibilityIdentifier("bluemoji-add-image")
      } else {
        ProgressView("Loading preview…")
      }
    }
    .padding(.horizontal, Space.screenMargin)
  }
}

struct BluemojiAttachment: View {
  let item: BluemojiItem
  var remove: (() -> Void)?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.adultContentEnabled) private var allowAdult

  var body: some View {
    HStack(spacing: Space.md) {
      if !item.adultOnly || allowAdult {
        BluemojiThumbnail(item: item, large: true)
          .frame(width: AvatarSize.xxl, height: AvatarSize.xxl)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: item.name).appFont(AppTextRole.headline)
        Text(verbatim: item.alt ?? String(localized: "Sticker"))
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(3)
      }
      Spacer(minLength: 0)
      if let remove {
        CatbirdIconButton(systemImage: "xmark", label: "Remove sticker", style: .muted, action: remove)
          .accessibilityIdentifier("bluemoji-remove-sticker")
      }
    }
    .padding(Space.md)
    .catbirdCard(.embed)
  }
}
