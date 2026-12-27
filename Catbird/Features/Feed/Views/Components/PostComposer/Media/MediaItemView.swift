//
//  MediaItemView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/24/25.
//

import SwiftUI
import PhotosUI

/// A view representing a single media item in the composer
struct MediaItemView: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  let item: PostComposerViewModel.MediaItem
  let onRemove: () -> Void
  let onEditAlt: () -> Void
  let onEditImage: (() -> Void)?
  let isVideo: Bool
  let onRetry: (() -> Void)?
  let tileHeight: CGFloat
  let isSelected: Bool
  let onSelect: (() -> Void)?

  private static let minAspectRatio: CGFloat = 0.65
  private static let maxAspectRatio: CGFloat = 1.8

  init(
    item: PostComposerViewModel.MediaItem,
    onRemove: @escaping () -> Void,
    onEditAlt: @escaping () -> Void,
    onEditImage: (() -> Void)? = nil,
    isVideo: Bool = false,
    onRetry: (() -> Void)? = nil,
    tileHeight: CGFloat = 160,
    isSelected: Bool = false,
    onSelect: (() -> Void)? = nil
  ) {
    self.item = item
    self.onRemove = onRemove
    self.onEditAlt = onEditAlt
    self.onEditImage = onEditImage
    self.isVideo = isVideo
    self.onRetry = onRetry
    self.tileHeight = tileHeight
    self.isSelected = isSelected
    self.onSelect = onSelect
  }

  private var tileWidth: CGFloat {
    guard let aspect = item.aspectRatio, aspect.width > 0, aspect.height > 0 else {
      return tileHeight
    }
    let ratio = aspect.width / aspect.height
    let clamped = min(max(ratio, Self.minAspectRatio), Self.maxAspectRatio)
    return (tileHeight * clamped).rounded()
  }

  var body: some View {
    ZStack {
      // Image or loading state
      Group {
        if let image = item.image {
          ZStack {
            image
              .resizable()
              .aspectRatio(contentMode: .fill)

            // Video play indicator if this is a video
            if isVideo {
              Image(systemName: "play.circle.fill")
                .catbirdSymbol(.prominent)
                .foregroundStyle(catbirdTheme.onAccent)
                .catbirdElevation(.raised)
            }
          }
        } else if item.isLoading {
          ProgressView()
            .accessibilityLabel("Loading media")
        } else {
          VStack(spacing: Space.xs) {
            Image(systemName: "exclamationmark.triangle")
              .foregroundStyle(catbirdTheme.text(.secondary))
            Text("Preview unavailable")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .multilineTextAlignment(.center)
            if item.canRetryLoading, let onRetry {
              Button("Retry", action: onRetry)
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(catbirdTheme.accentText)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
          }
          .padding(.horizontal, Space.sm)
        }
      }
      .frame(width: tileWidth, height: tileHeight)
      .background(catbirdTheme.surface(.card))
      .catbirdClip(.md)
      .overlay {
        Radius.md.shape.strokeBorder(
          catbirdTheme.border(isSelected ? .prominent : .subtle),
          lineWidth: isSelected ? 1.5 : 1
        )
      }

      // Top-left: Edit image button (only for images, not videos)
      if !isVideo, item.image != nil, !item.isLoading, let onEditImage {
        VStack {
          HStack {
            Button(action: onEditImage) {
              Image(systemName: "slider.horizontal.3")
                .catbirdSymbol(.inline, weight: .semibold)
                .foregroundStyle(catbirdTheme.text(.primary))
                .frame(width: ControlHeight.sm, height: ControlHeight.sm)
                .catbirdGlass(.regular, in: Circle(), interactive: true)
                .frame(
                  minWidth: ControlHeight.minHitTarget,
                  minHeight: ControlHeight.minHitTarget
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit Image")
            Spacer(minLength: 0)
          }
          Spacer(minLength: 0)
        }
      }

      // Top-right: Remove button
      VStack {
        HStack {
          Spacer(minLength: 0)
          Button(action: onRemove) {
            ComposerAttachmentRemoveLabel()
              .frame(
                minWidth: ControlHeight.minHitTarget,
                minHeight: ControlHeight.minHitTarget
              )
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(isVideo ? Text("Remove Video") : Text("Remove Image"))
        }
        Spacer(minLength: 0)
      }

      // Bottom-right: Alt text status pill in a 44pt touch zone
      if item.image != nil {
        VStack {
          Spacer(minLength: 0)
          HStack {
            Spacer(minLength: 0)
            Button(action: onEditAlt) {
              HStack(spacing: Space.xs) {
                Image(systemName: item.altText.isEmpty ? "plus" : "checkmark")
                  .appFont(AppTextRole.caption2.weight(.semibold))

                if item.altText.isEmpty {
                  Text("Add alt", comment: "Badge button on attached media to add alt text description")
                    .appFont(AppTextRole.caption.weight(.medium))
                } else {
                  Text("Edit alt", comment: "Badge button on attached media to edit alt text description")
                    .appFont(AppTextRole.caption.weight(.medium))
                }
              }
              .padding(.horizontal, Space.sm)
              .padding(.vertical, Space.xs)
              .modifier(MediaAltBadgeBackground())
              .padding(.trailing, Space.sm)
              .padding(.bottom, Space.sm)
              .frame(
                minWidth: ControlHeight.minHitTarget,
                minHeight: ControlHeight.minHitTarget,
                alignment: .bottomTrailing
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.altText.isEmpty ? Text("Add description") : Text("Edit description"))
          }
        }
      }
    }
    .frame(width: tileWidth, height: tileHeight)
    .contentShape(Radius.md.shape)
    .onTapGesture {
      if let onSelect {
        onSelect()
      } else if item.image != nil {
        onEditAlt()
      }
    }
  }
}

/// The remove control drawn over composer media, matching the glass edit button on iOS 26.
struct ComposerAttachmentRemoveLabel: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    Image(systemName: "xmark")
      .catbirdSymbol(.inline, weight: .bold)
      .foregroundStyle(catbirdTheme.text(.primary))
      .frame(width: ControlHeight.sm, height: ControlHeight.sm)
      .contentShape(Circle())
      .catbirdGlass(.regular, in: Circle(), interactive: true)
  }
}

private struct MediaAltBadgeBackground: ViewModifier {
  @Environment(\.catbirdTheme) private var catbirdTheme

  func body(content: Content) -> some View {
    content
      .foregroundStyle(catbirdTheme.text(.primary))
      .catbirdGlass(.regular, in: Radius.capsule, interactive: true)
  }
}

#if DEBUG
#Preview(traits: .catbirdEnvironment, .sizeThatFitsLayout) {
    HStack {
        MediaItemView(
            item: {
                var item = PostComposerViewModel.MediaItem()
                item.image = Image(systemName: "photo")
                item.altText = ""
                item.isLoading = false
                return item
            }(),
            onRemove: {},
            onEditAlt: {}
        )
        
        MediaItemView(
            item: {
                var item = PostComposerViewModel.MediaItem()
                item.image = Image(systemName: "photo")
                item.altText = "A sample video"
                item.isLoading = false
                return item
            }(),
            onRemove: {},
            onEditAlt: {},
            isVideo: true
        )
    }
    .padding()
}
#endif
