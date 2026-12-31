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
          .padding(.top, ShareSpacing.small)
          .padding(.leading, ShareSpacing.extraSmall)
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
    HStack(alignment: .top, spacing: ShareSpacing.small) {
      Image(systemName: "info.circle")
        .shareFont(.labelMedium)
        .foregroundStyle(ShareColors.warningForeground)
      Text(message)
        .shareFont(.labelSmall)
        .foregroundStyle(ShareColors.warningForeground)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: ShareSpacing.hairline)
    }
    .padding(.horizontal, ShareSpacing.medium)
    .padding(.vertical, ShareSpacing.small)
    .background(ShareColors.warningBackground)
    .shareClip(.medium)
  }
}

struct SharePhotoThumbnailStrip: View {
  let images: [ShareComposerViewModel.StagedImageItem]
  let onRemove: (UUID) -> Void

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: ShareSpacing.small) {
        ForEach(images) { item in
          ZStack(alignment: .topTrailing) {
            Group {
              if let thumbnail = item.thumbnail {
                Image(uiImage: thumbnail)
                  .resizable()
                  .scaledToFill()
              } else {
                ShareColors.surfaceSubtle
                  .overlay(ProgressView())
              }
            }
            .frame(width: ShareControlSize.thumbnail, height: ShareControlSize.thumbnail)
            .shareClip(.medium)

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
              .scaledToFill()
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
        .shareClip(.medium)

        HStack(spacing: ShareSpacing.extraSmall) {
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
        .padding(.horizontal, ShareSpacing.small)
        .padding(.vertical, ShareSpacing.extraSmall)
        .background(ShareColors.badgeScrim)
        .shareClip(.small)
        .padding(ShareSpacing.small)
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
    HStack(spacing: ShareSpacing.medium) {
      Image(systemName: "globe")
        .shareFont(.headlineSmall)
        .foregroundStyle(ShareColors.accent)
        .frame(width: ShareControlSize.linkIcon, height: ShareControlSize.linkIcon)
        .background(ShareColors.surface)
        .shareClip(.small)
        .overlay(
          ShareRadius.small.shape
            .strokeBorder(ShareColors.borderSubtle, lineWidth: 1)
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

      Spacer(minLength: ShareSpacing.extraSmall)
    }
    .padding(ShareSpacing.medium)
    .background(ShareColors.surfaceSubtle)
    .shareClip(.medium)
    .overlay(
      ShareRadius.medium.shape
        .strokeBorder(ShareColors.borderSubtle, lineWidth: 1)
    )
  }
}

struct ShareStatusPlaceholder: View {
  let symbol: String
  let title: String
  let message: String

  var body: some View {
    VStack(spacing: ShareSpacing.small) {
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
    .padding(ShareSpacing.extraLarge)
  }
}
