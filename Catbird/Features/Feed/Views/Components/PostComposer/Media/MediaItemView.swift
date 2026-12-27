//
//  MediaItemView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/24/25.
//

import SwiftUI
import PhotosUI

/// Keep the familiar 100-point thumbnail, growing with captions up to the
/// same scaling limit as the Kit's circular controls.
struct ComposerThumbnailSize: DynamicProperty {
  private static let base: CGFloat = 100
  @ScaledMetric(relativeTo: .caption) private var scaled: CGFloat = ComposerThumbnailSize.base

  init() {}

  var side: CGFloat { min(max(scaled, Self.base), Self.base * 1.5) }
}

/// A view representing a single media item in the composer
struct MediaItemView: View {
    @Environment(\.catbirdTheme) private var catbirdTheme

    let item: PostComposerViewModel.MediaItem
    let onRemove: () -> Void
    let onEditAlt: () -> Void
    let onEditImage: (() -> Void)?
    let isVideo: Bool
    let onRetry: (() -> Void)?

  private var thumbnail = ComposerThumbnailSize()

    init(
      item: PostComposerViewModel.MediaItem,
      onRemove: @escaping () -> Void,
      onEditAlt: @escaping () -> Void,
      onEditImage: (() -> Void)? = nil,
      isVideo: Bool = false,
      onRetry: (() -> Void)? = nil
    ) {
        self.item = item
        self.onRemove = onRemove
        self.onEditAlt = onEditAlt
        self.onEditImage = onEditImage
        self.isVideo = isVideo
        self.onRetry = onRetry
    }
    
    var body: some View {
    Group {
      if let image = item.image {
        ZStack {
          image
            .resizable()
            .scaledToFill()
            .frame(width: thumbnail.side, height: thumbnail.side)
            .catbirdClip(.md)
            .contentShape(Rectangle())
            .onTapGesture(perform: onEditAlt)
            .accessibilityHidden(true)
          if isVideo {
            Image(systemName: "play.circle.fill")
              .catbirdSymbol(.prominent)
              .foregroundStyle(catbirdTheme.text(.primary))
              .catbirdGlass(.regular, in: Circle())
              .allowsHitTesting(false)
              .accessibilityHidden(true)
            }
          // Keep the entire lower part of the photo tappable without
          // extending the description button under either corner button.
          VStack(spacing: .zero) {
            topControls
            altButton
            }
        }
        .frame(width: thumbnail.side, height: thumbnail.side)
      } else if item.isLoading {
        ZStack(alignment: .top) {
          ProgressView()
            .accessibilityLabel("Loading media")
            .frame(width: thumbnail.side, height: thumbnail.side)
          topControls
        }
        .frame(width: thumbnail.side)
      } else {
        VStack(spacing: Space.xs) {
          topControls
          Text("Preview unavailable")
            .appFont(AppTextRole.caption2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.sm)
          if item.canRetryLoading, let onRetry {
            Button("Retry", action: onRetry)
              .buttonStyle(.catbird(.quiet, size: .sm, fullWidth: true, haptic: false))
            }
        }
        .padding(.bottom, Space.xs)
        .frame(width: thumbnail.side)
        .frame(minHeight: thumbnail.side, alignment: .top)
        }
    }
    .background(catbirdTheme.surface(.grouped), in: Radius.md.shape)
  }

  private var topControls: some View {
    HStack(spacing: .zero) {
      if !isVideo, item.image != nil, !item.isLoading, let onEditImage {
        CatbirdIconButton(
          systemImage: "slider.horizontal.3", label: "Edit Image",
          size: .sm, style: .glass, haptic: false, action: onEditImage
        )
      } else if item.image == nil, !item.isLoading {
        Image(systemName: "exclamationmark.triangle")
          .catbirdSymbol(.compact)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .padding(.leading, Space.md)
          .accessibilityHidden(true)
        }
      Spacer(minLength: Space.xs)
      CatbirdIconButton(
        systemImage: "xmark", label: isVideo ? Text("Remove Video") : Text("Remove Image"),
        size: .sm, style: .glass, haptic: false, action: onRemove
      )
    }
  }

  private var altButton: some View {
    Button(action: onEditAlt) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.xs) {
          altIcon
          altTitle
        }
        .fixedSize()
        altTitle.fixedSize()
        altIcon
      }
      .appFont(AppTextRole.caption)
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .modifier(MediaAltBadgeBackground())
      .padding([.horizontal, .bottom], Space.sm)
      .frame(
        minWidth: ControlHeight.minHitTarget, maxWidth: .infinity,
        minHeight: ControlHeight.minHitTarget, maxHeight: .infinity,
        alignment: .bottomTrailing
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(item.altText.isEmpty ? Text("Add description") : Text("Edit description"))
  }

  private var altTitle: Text {
    item.altText.isEmpty
      ? Text("Add alt", comment: "Badge button on attached media to add alt text description")
      : Text("Edit alt", comment: "Badge button on attached media to edit alt text description")
  }

  private var altIcon: some View {
    Image(systemName: item.altText.isEmpty ? "text.badge.plus" : "text.badge.checkmark")
    }
}

/// The remove control drawn over composer media, matching the glass edit button on iOS 26.
struct ComposerAttachmentRemoveLabel: View {
    @Environment(\.catbirdTheme) private var catbirdTheme

    var body: some View {
        Image(systemName: "xmark")
            .appFont(size: 11, weight: .bold)
            .foregroundStyle(catbirdTheme.text(.primary))
            .frame(width: 26, height: 26)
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

// Helper for conditional modifiers
private extension View {
  @ViewBuilder
  func `if`<Content: View>(
    _ condition: Bool,
    transform: (Self) -> Content,
    else elseTransform: (Self) -> Content
  ) -> some View {
    if condition {
      transform(self)
    } else {
      elseTransform(self)
    }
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
