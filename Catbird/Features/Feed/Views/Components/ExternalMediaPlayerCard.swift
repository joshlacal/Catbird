import SwiftUI

// MARK: - External Media Player Card

/// A media site's player inside a post: a bar that opens the page or goes back to the link's card, and
/// the player below it. Its height depends only on the site and the width.
struct ExternalMediaPlayerCard: View {
  let url: URL
  let embedType: ExternalMediaType
  let title: String
  var shouldBlur = false
  let onOpen: () -> Void
  let onCollapse: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  var body: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        heading
        controls
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .catbirdGlass(.regular, in: embedCornerRadius.shape)

      EmbeddedMediaWebView(url: url, embedType: embedType, shouldBlur: shouldBlur)
        .catbirdClip(embedCornerRadius)
    }
  }

  private var heading: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: "play.circle.fill")
        .foregroundStyle(theme.accentChrome)
        .appFont(AppTextRole.subheadline)
      Text(title.isEmpty ? embedType.siteName : title)
        .appFont(AppTextRole.footnote.weight(.medium))
        .foregroundStyle(theme.text(.primary))
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var controls: some View {
    HStack(spacing: Space.xs) {
      Button("Open", action: onOpen)
        .buttonStyle(.catbird(.muted, size: .sm))
        .frame(minHeight: ControlHeight.minHitTarget)
        .accessibilityLabel("Open \(embedType.siteName) in browser")

      Button("Collapse", action: onCollapse)
        .buttonStyle(.catbird(.outline, size: .sm))
        .frame(minHeight: ControlHeight.minHitTarget)
        .accessibilityIdentifier("externalEmbed.hide")
        .accessibilityLabel("Collapse \(embedType.siteName) player")
    }
  }
}

// MARK: - GIF Load Failed Card

/// Says that a GIF from a link could not be loaded, and offers another try or the link itself.
struct GifLoadFailedCard: View {
  let error: String
  let onRetry: () -> Void
  let onOpenLink: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.embedCornerRadius) private var embedCornerRadius

  var body: some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(theme.semantic(.warning))
          .imageScale(.medium)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("GIF Loading Failed")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.primary))

          Text(error)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }

        Spacer()
      }

      HStack(spacing: Space.md) {
        Button("Try Again", action: onRetry)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.accentText)

        Spacer()

        Button("Open Link", action: onOpenLink)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.accentText)
      }
    }
    .padding(Space.md)
    .catbirdCard(.notice(.warning), radius: embedCornerRadius)
  }
}
