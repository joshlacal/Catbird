import NukeUI
import SwiftUI

// MARK: - TileCardMetrics

/// Shared layout geometry constants keeping `TileCardView` and `PostHeightCalculator` aligned.
enum TileCardMetrics {
  static let bannerHeight: CGFloat = 140
  static let placeholderBannerHeight: CGFloat = 80
  static let metadataBaseHeight: CGFloat = 56
  static let descriptionExtraHeight: CGFloat = 28

  static func estimatedIdleHeight(hasBanner: Bool, hasDescription: Bool) -> CGFloat {
    let banner = hasBanner ? bannerHeight : placeholderBannerHeight
    let description = hasDescription ? descriptionExtraHeight : 0
    return banner + metadataBaseHeight + description
  }
}

// MARK: - TileCardView

/// Renders a DASL Web Tile as a lightweight, zero-WebView metadata card.
/// Tapping invokes `onActivate` (or remains static in read-only previews when `onActivate == nil`).
struct TileCardView: View {
  private struct DisplayModel {
    let title: String
    let subtitle: String?
    let iconURL: URL?
    let bannerURL: URL?
    let copyableLink: String
    let sourceURL: URL?
  }

  private let model: DisplayModel
  private let onActivate: (() -> Void)?
  private let onOpenExternalURL: ((URL) -> Void)?

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  private var iconCornerRadius: Radius {
    ConcentricCornerRadius.inner(outer: embedCornerRadius, inset: Space.md)
  }

  init(
    tile: TileEmbedData,
    onActivate: (() -> Void)? = nil
  ) {
    self.model = DisplayModel(
      title: tile.name,
      subtitle: tile.tileDescription,
      iconURL: tile.iconURL,
      bannerURL: tile.screenshotURL,
      copyableLink: tile.sourceURL?.absoluteString ?? tile.uri,
      sourceURL: tile.sourceURL
    )
    self.onActivate = onActivate
    self.onOpenExternalURL = nil
  }

  init(
    tile: TileEmbedData,
    onActivate: (() -> Void)? = nil,
    onOpenExternalURL: ((URL) -> Void)?
  ) {
    self.model = DisplayModel(
      title: tile.name,
      subtitle: tile.tileDescription,
      iconURL: tile.iconURL,
      bannerURL: tile.screenshotURL,
      copyableLink: tile.sourceURL?.absoluteString ?? tile.uri,
      sourceURL: tile.sourceURL
    )
    self.onActivate = onActivate
    self.onOpenExternalURL = onOpenExternalURL
  }

  init(
    reference: TileReference,
    onActivate: (() -> Void)? = nil
  ) {
    self.model = Self.displayModel(for: reference)
    self.onActivate = onActivate
    self.onOpenExternalURL = nil
  }

  init(
    reference: TileReference,
    onActivate: (() -> Void)? = nil,
    onOpenExternalURL: ((URL) -> Void)?
  ) {
    self.model = Self.displayModel(for: reference)
    self.onActivate = onActivate
    self.onOpenExternalURL = onOpenExternalURL
  }

  var body: some View {
    Button {
      onActivate?()
    } label: {
      VStack(alignment: .leading, spacing: 0) {
        bannerSection
        metadataSection
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
      .catbirdCard(.embed, radius: embedCornerRadius)
    }
    .buttonStyle(.plain)
    .disabled(onActivate == nil)
    .accessibilityLabel(accessibilityCardLabel)
    .accessibilityHint(accessibilityCardHint)
    .contextMenu {
      Button {
        PlatformApplication.copyToClipboard(model.copyableLink)
      } label: {
        Label("Copy Link", systemImage: "doc.on.doc")
      }

      if let sourceURL = model.sourceURL, let onOpenExternalURL {
        Button {
          onOpenExternalURL(sourceURL)
        } label: {
          Label("Open on appmosphe.re", systemImage: "safari")
        }
      }
    }
  }

  // MARK: - Subviews

  private var bannerSection: some View {
    Group {
      if let bannerURL = model.bannerURL {
        LazyImage(url: bannerURL) { state in
          if let image = state.image {
            image
              .resizable()
              .scaledToFill()
          } else if state.isLoading {
            Rectangle()
              .fill(catbirdTheme.surface(.elevated))
              .overlay(ProgressView().tint(catbirdTheme.text(.secondary)))
          } else {
            bannerPlaceholder
          }
        }
        .frame(height: TileCardMetrics.bannerHeight)
        .frame(maxWidth: .infinity)
        .clipped()
      } else {
        bannerPlaceholder
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if onActivate != nil {
        CatbirdBadge("Interactive Tile", systemImage: "play.fill", tone: .accent)
          .catbirdGlass(.regular, in: Radius.capsule)
          .padding(Space.sm)
      }
    }
  }

  private var metadataSection: some View {
    HStack(spacing: Space.sm) {
      if let iconURL = model.iconURL {
        LazyImage(url: iconURL) { state in
          if let image = state.image {
            image
              .resizable()
              .scaledToFill()
          } else {
            tileIconPlaceholder
          }
        }
        .frame(width: AvatarSize.sm, height: AvatarSize.sm)
        .catbirdClip(iconCornerRadius)
      }

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(model.title)
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)

        if let subtitle = model.subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }
      }

      Spacer(minLength: 0)

      Image(systemName: "square.grid.2x2")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .accessibilityHidden(true)
    }
    .padding(Space.md)
  }

  private var bannerPlaceholder: some View {
    ZStack {
      Rectangle()
        .fill(catbirdTheme.surface(.elevated))

      VStack(spacing: Space.xs) {
        Image(systemName: "square.grid.2x2")
          .appFont(AppTextRole.title2)
          .foregroundStyle(catbirdTheme.text(.secondary))
        Text("Web Tile")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
    }
    .frame(height: TileCardMetrics.placeholderBannerHeight)
    .frame(maxWidth: .infinity)
  }

  private var tileIconPlaceholder: some View {
    iconCornerRadius.shape
      .fill(catbirdTheme.surface(.elevated))
      .overlay(
        Image(systemName: "square.grid.2x2")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(catbirdTheme.text(.secondary))
      )
  }

  // MARK: - Accessibility & Helpers

  private var accessibilityCardLabel: String {
    if let subtitle = model.subtitle, !subtitle.isEmpty {
      return "\(model.title), \(subtitle)"
    }
    return model.title
  }

  private var accessibilityCardHint: String {
    guard onActivate != nil else { return "" }
    return String(
      localized: "Double tap to load interactive web tile",
      comment: "Accessibility hint for an interactive web tile embed card"
    )
  }

  private static func displayModel(for reference: TileReference) -> DisplayModel {
    let title = reference.previewTitle
      ?? String(localized: "Interactive Web Tile", comment: "Fallback title for an unresolved web tile card")
    let subtitle: String
    if let description = reference.previewDescription, !description.isEmpty {
      subtitle = description
    } else {
      let tapPrompt = String(localized: "Tap to load", comment: "Subtitle prompt on an unresolved web tile placeholder card")
      subtitle = "\(reference.displayAuthority) · \(tapPrompt)"
    }
    return DisplayModel(
      title: title,
      subtitle: subtitle,
      iconURL: nil,
      bannerURL: reference.previewThumbnailURL,
      copyableLink: reference.sourceURL?.absoluteString ?? reference.canonicalATURI,
      sourceURL: reference.sourceURL
    )
  }
}

// MARK: - Preview

#Preview {
  VStack(spacing: Space.lg) {
    TileCardView(
      tile: TileEmbedData(
        uri: "at://did:plc:example/ing.dasl.masl/abc123",
        recordCID: "bafyreib...",
        tileCID: "bafkreic...",
        name: "Minesweeper",
        tileDescription: "Classic Minesweeper game as a Web Tile",
        iconURL: nil,
        screenshotURL: nil,
        sizing: TileSizing(width: 400, height: 300),
        manifest: nil
      ),
      onActivate: {}
    )

    TileCardView(
      reference: TileReference(
        authority: .handle("rpg.actor"),
        rkey: "3n3kjmiklzk24",
        sourceURL: URL(string: "https://appmosphe.re/@rpg.actor/3n3kjmiklzk24"),
        previewTitle: "Awaken",
        previewDescription: "An interactive visual story as a Web Tile"
      ),
      onActivate: {}
    )
  }
  .padding(Space.lg)
}
