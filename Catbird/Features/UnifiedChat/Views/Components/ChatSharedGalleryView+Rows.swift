import NukeUI
import SwiftUI

extension ChatSharedGalleryView {
  var mediaGrid: some View {
    let columns = [
      GridItem(.flexible(), spacing: Space.sm),
      GridItem(.flexible(), spacing: Space.sm),
      GridItem(.flexible(), spacing: Space.sm)
    ]
    return LazyVGrid(columns: columns, spacing: Space.sm) {
      ForEach(filteredItems) { item in
        mediaTile(for: item)
      }
    }
  }

  var linksList: some View {
    LazyVStack(spacing: Space.sm) {
      ForEach(filteredItems) { item in
        if case .link(let url, let domain, let title, let subtitle) = item.payload {
          linkRow(item: item, url: url, domain: domain, title: title, subtitle: subtitle)
        }
      }
    }
  }

  var postsList: some View {
    LazyVStack(spacing: Space.sm) {
      ForEach(filteredItems) { item in
        if case .post(let uri, _, let authorHandle, let excerpt) = item.payload {
          postRow(item: item, uri: uri, authorHandle: authorHandle, excerpt: excerpt)
        }
      }
    }
  }

  private func mediaTile(for item: ChatSharedGalleryItem) -> some View {
    Button {
      handlePrimaryTap(for: item)
    } label: {
      mediaTileContent(for: item)
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fill)
        .catbirdClip(.md)
        .overlay(Radius.md.shape.strokeBorder(theme.border(.subtle)))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(item.accessibilityLabel)
    .contextMenu {
      Button {
        dismiss()
        onJumpToMessage(item)
      } label: {
        Label(
          String(localized: "Jump to Message", comment: "Scrolls to message containing shared media"),
          systemImage: "arrow.turn.up.left"
        )
      }
    }
  }

  @ViewBuilder
  private func mediaTileContent(for item: ChatSharedGalleryItem) -> some View {
    switch item.payload {
    case .image(let image):
      imageTile(altText: image.altText, sentAt: item.sentAt)
    case .gif(_, let previewURL, let title):
      gifTile(previewURL: previewURL, title: title)
    case .audio(let durationMs, let transcript):
      audioTile(durationMs: durationMs, transcript: transcript)
    case .link, .post:
      EmptyView()
    }
  }

  private func imageTile(altText: String?, sentAt: Date) -> some View {
    VStack(spacing: Space.xs) {
      Image(systemName: "photo")
        .foregroundStyle(theme.accentText)
      if let altText, !altText.isEmpty {
        Text(altText)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(2)
          .multilineTextAlignment(.center)
      } else {
        Text(sentAt, style: .date)
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .padding(Space.sm)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.grouped))
  }

  @ViewBuilder
  private func gifTile(previewURL: URL?, title: String?) -> some View {
    if let previewURL {
      LazyImage(url: previewURL) { state in
        if let image = state.image {
          image.resizable().scaledToFill()
        } else {
          theme.surface(.grouped)
        }
      }
    } else {
      VStack(spacing: Space.xs) {
        Image(systemName: "play.rectangle")
          .foregroundStyle(theme.accentText)
        Text(title ?? String(localized: "GIF", comment: "GIF label"))
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.surface(.grouped))
    }
  }

  private func audioTile(durationMs: UInt64, transcript: String?) -> some View {
    VStack(spacing: Space.xs) {
      Image(systemName: "waveform")
        .foregroundStyle(theme.accentText)
      Text(ChatSharedGalleryItem.formatDuration(milliseconds: durationMs))
        .appFont(AppTextRole.caption)
        .monospacedDigit()
        .foregroundStyle(theme.text(.primary))
      if let transcript, !transcript.isEmpty {
        Text(transcript)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }
    }
    .padding(Space.sm)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.grouped))
  }

  private func linkRow(
    item: ChatSharedGalleryItem,
    url: URL,
    domain: String,
    title: String,
    subtitle: String?
  ) -> some View {
    HStack(spacing: Space.md) {
      Button {
        openURL(url)
      } label: {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(domain)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
          Text(title)
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
          if let subtitle, !subtitle.isEmpty, subtitle != domain {
            Text(subtitle)
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(2)
          }
          metadataLine(for: item)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      jumpButton(for: item)
    }
    .padding(Space.md)
    .background(theme.surface(.card), in: Radius.md.shape)
    .overlay(Radius.md.shape.strokeBorder(theme.border(.subtle)))
  }

  private func postRow(
    item: ChatSharedGalleryItem,
    uri: String,
    authorHandle: String?,
    excerpt: String?
  ) -> some View {
    HStack(spacing: Space.md) {
      Button {
        if let onOpenPostURI {
          dismiss()
          onOpenPostURI(uri)
        } else {
          dismiss()
          onJumpToMessage(item)
        }
      } label: {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(authorHandle.map { "@\($0)" } ?? String(localized: "Shared Post", comment: "Fallback post title"))
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          if let excerpt, !excerpt.isEmpty {
            Text(excerpt)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(3)
          }
          metadataLine(for: item)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      jumpButton(for: item)
    }
    .padding(Space.md)
    .background(theme.surface(.card), in: Radius.md.shape)
    .overlay(Radius.md.shape.strokeBorder(theme.border(.subtle)))
  }

  private func metadataLine(for item: ChatSharedGalleryItem) -> some View {
    HStack(spacing: Space.xs) {
      Text(item.senderName)
      Text("·")
      Text(item.sentAt, style: .date)
        .monospacedDigit()
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(theme.text(.tertiary))
  }

  private func jumpButton(for item: ChatSharedGalleryItem) -> some View {
    Button {
      dismiss()
      onJumpToMessage(item)
    } label: {
      Image(systemName: "arrow.turn.up.left")
        .foregroundStyle(theme.accentText)
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(String(localized: "Jump to Message", comment: "Jumps to shared item message in transcript"))
  }

  private func handlePrimaryTap(for item: ChatSharedGalleryItem) {
    switch item.payload {
    case .link(let url, _, _, _):
      openURL(url)
    case .gif(let url, _, _):
      openURL(url)
    case .post(let uri, _, _, _):
      if let onOpenPostURI {
        dismiss()
        onOpenPostURI(uri)
      } else {
        dismiss()
        onJumpToMessage(item)
      }
    case .image, .audio:
      dismiss()
      onJumpToMessage(item)
    }
  }
}
