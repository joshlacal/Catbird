import Foundation
import SwiftUI
import UIKit

struct SharePostTextEditor: View {
  @Binding var text: String
  var isFocused: FocusState<Bool>.Binding

  var body: some View {
    ZStack(alignment: .topLeading) {
      if text.isEmpty {
        Text("Add a caption…")
          .shareFont(.bodyLarge)
          .foregroundStyle(ShareColors.textSecondary)
          .padding(.top, ShareSpacing.sm)
          .padding(.leading, ShareSpacing.xs)
          .allowsHitTesting(false)
      }
      TextEditor(text: $text)
        .shareFont(.bodyLarge)
        .foregroundStyle(ShareColors.textPrimary)
        .scrollContentBackground(.hidden)
        .focused(isFocused)
        .frame(minHeight: ShareControlSize.editorMinHeight)
    }
  }
}

struct ShareWarningBanner: View {
  let message: String

  var body: some View {
    HStack(alignment: .top, spacing: ShareSpacing.sm) {
      Image(systemName: "info.circle")
        .shareFont(.labelMedium)
        .foregroundStyle(ShareColors.warningForeground)
      Text(message)
        .shareFont(.labelSmall)
        .foregroundStyle(ShareColors.warningForeground)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: ShareSpacing.hairline)
    }
    .padding(.horizontal, ShareSpacing.md)
    .padding(.vertical, ShareSpacing.sm)
    .background(ShareColors.warningBackground)
    .shareClip(.md)
  }
}

struct SharePhotoThumbnailStrip: View {
  let images: [ShareComposerViewModel.StagedImageItem]
  let onRemove: (UUID) -> Void

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: ShareSpacing.sm) {
        ForEach(images) { item in
          ZStack(alignment: .topTrailing) {
            Group {
              if let thumbnail = item.thumbnail {
                Image(uiImage: thumbnail)
                  .resizable()
                  .aspectRatio(contentMode: .fill)
              } else {
                ShareColors.surfaceSubtle
                  .overlay(ProgressView())
              }
            }
            .frame(width: ShareControlSize.thumbnail, height: ShareControlSize.thumbnail)
            .shareClip(.md)

            Button {
              onRemove(item.id)
            } label: {
              Image(systemName: "xmark")
                .shareFont(.monogram)
            }
            .buttonStyle(ShareRemoveBadgeButtonStyle())
            .accessibilityLabel("Remove photo")
          }
          .frame(width: ShareControlSize.thumbnail, height: ShareControlSize.thumbnail)
        }
      }
    }
  }
}

struct ShareVideoPreviewCard: View {
  let video: ShareComposerViewModel.StagedVideoItem
  let onRemove: () -> Void

  var body: some View {
    ZStack(alignment: .topTrailing) {
      ZStack(alignment: .bottomLeading) {
        Group {
          if let thumbnail = video.thumbnail {
            Image(uiImage: thumbnail)
              .resizable()
              .aspectRatio(contentMode: .fill)
          } else {
            ShareColors.surfaceSubtle
              .overlay(
                Image(systemName: "video.fill")
                  .shareFont(.headlineSmall)
                  .foregroundStyle(ShareColors.textSecondary)
              )
          }
        }
        .frame(maxWidth: .infinity)
        .frame(height: ShareControlSize.videoPreviewHeight)
        .shareClip(.md)

        HStack(spacing: ShareSpacing.xs) {
          Image(systemName: "play.fill")
            .shareFont(.monogram)
          if let duration = video.formattedDuration {
            Text(duration)
              .shareFont(.counterTabular)
          } else {
            Text("Video")
              .shareFont(.labelSmall)
          }
        }
        .foregroundStyle(ShareColors.badgeForeground)
        .padding(.horizontal, ShareSpacing.sm)
        .padding(.vertical, ShareSpacing.xs)
        .background(ShareColors.badgeScrim)
        .shareClip(.sm)
        .padding(ShareSpacing.sm)
      }

      Button(action: onRemove) {
        Image(systemName: "xmark")
          .shareFont(.monogram)
      }
      .buttonStyle(ShareRemoveBadgeButtonStyle())
      .accessibilityLabel("Remove video")
    }
  }
}

struct ShareLinkPreviewCard: View {
  let url: URL
  let title: String?

  private var displayHost: String {
    url.host() ?? url.absoluteString
  }

  private var displayTitle: String {
    if let title, !title.isEmpty {
      return title
    }
    return url.absoluteString
  }

  var body: some View {
    HStack(spacing: ShareSpacing.md) {
      Image(systemName: "globe")
        .shareFont(.headlineSmall)
        .foregroundStyle(ShareColors.accent)
        .frame(width: ShareControlSize.linkIcon, height: ShareControlSize.linkIcon)
        .background(ShareColors.surface)
        .shareClip(.sm)
        .overlay(
          ShareRadius.sm.shape
            .strokeBorder(ShareColors.border.opacity(0.45), lineWidth: 1)
        )

      VStack(alignment: .leading, spacing: ShareSpacing.hairline) {
        Text(displayHost)
          .shareFont(.bodySmall)
          .foregroundStyle(ShareColors.textSecondary)
          .lineLimit(1)
        Text(displayTitle)
          .shareFont(.labelMedium)
          .foregroundStyle(ShareColors.textPrimary)
          .lineLimit(1)
      }

      Spacer(minLength: ShareSpacing.xs)
    }
    .padding(ShareSpacing.md)
    .background(ShareColors.surfaceSubtle)
    .shareClip(.md)
    .overlay(
      ShareRadius.md.shape
        .strokeBorder(ShareColors.border.opacity(0.45), lineWidth: 1)
    )
  }
}

struct ShareStatusPlaceholder: View {
  let symbol: String
  let title: String
  let message: String

  var body: some View {
    VStack(spacing: ShareSpacing.sm) {
      Image(systemName: symbol)
        .shareFont(.headlineSmall)
        .foregroundStyle(ShareColors.textSecondary)
      Text(title)
        .shareFont(.headlineSmall)
        .foregroundStyle(ShareColors.textPrimary)
      Text(message)
        .shareFont(.bodySmall)
        .foregroundStyle(ShareColors.textSecondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(ShareSpacing.xl)
  }
}
