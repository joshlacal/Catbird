//
//  MediaGalleryView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/24/25.
//

import PhotosUI
import SwiftUI

/// A horizontally scrolling gallery of media items with an option to add more
struct MediaGalleryView: View {
    @Binding var mediaItems: [PostComposerViewModel.MediaItem]
    @Binding var currentEditingMediaId: UUID?
    @Binding var isAltTextEditorPresented: Bool
    let maxImagesAllowed: Int
    let onAddMore: () -> Void
    var onRetry: ((UUID) -> Void)? = nil
    var onEditImage: ((UUID) -> Void)? = nil
    /// The composer's removal (PostComposerViewModel.removeMediaItem). Without it the gallery
    /// only edits its binding.
    var onRemove: ((UUID) -> Void)? = nil
    var onMoveLeft: ((UUID) -> Void)? = nil
    var onMoveRight: ((UUID) -> Void)? = nil
    var onCropSquare: ((UUID) -> Void)? = nil
    var onPaste: (() -> Void)?
    var hasClipboardMedia: Bool = false
    var onReorder: ((Int, Int) -> Void)? = nil

    @Environment(\.catbirdTheme) private var theme
    @State private var draggingId: UUID?
    
  var thumbnail = ComposerThumbnailSize()
    private let spacing: CGFloat = Space.md
    
    var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
            // Header with count
            HStack {
                Text("Media")
                    .appFont(AppTextRole.headline)
                
                Spacer()
                
                Text(verbatim: "\(mediaItems.count.formatted(.number))/\(maxImagesAllowed.formatted(.number))")
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            
            // Image gallery
            ScrollViewReader { horizontalProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: spacing) {
                        // Existing media items
                        ForEach(Array(mediaItems.enumerated()), id: \.element.id) { index, item in
                            VStack(spacing: Space.xs) {
                                MediaItemView(
                                    item: item,
                                    onRemove: { removeMediaItem(withId: item.id) },
                                    onEditAlt: { beginEditingAltText(for: item.id) },
                                    onEditImage: onEditImage.map { edit in { edit(item.id) } },
                                    onRetry: onRetry.map { retry in { retry(item.id) } }
                                )
                                .draggable(item.id.uuidString)
                                .dropDestination(for: String.self) { items, _ in
                                    guard let idStr = items.first,
                                          let sourceIndex = mediaItems.firstIndex(where: { $0.id.uuidString == idStr }) else { return false }
                                    if let onReorder = onReorder {
                                        onReorder(sourceIndex, index)
                                    } else {
                                        reorderLocal(from: sourceIndex, to: index)
                                    }
                                    return true
                                }
                                if mediaItems.count > 1 && (onMoveLeft != nil || onMoveRight != nil) {
                                    HStack(spacing: Space.xs) {
                                        if let onMoveLeft {
                                            Button(action: { onMoveLeft(item.id) }) { galleryControlIcon("arrow.backward") }
                                                .disabled(index == 0)
                                                .accessibilityLabel(Text("Move Earlier", comment: "Accessibility label to move an attached photo earlier in the gallery order"))
                                        }
                                        if let onMoveRight {
                                            Button(action: { onMoveRight(item.id) }) { galleryControlIcon("arrow.forward") }
                                                .disabled(index == mediaItems.count - 1)
                                                .accessibilityLabel(Text("Move Later", comment: "Accessibility label to move an attached photo later in the gallery order"))
                                        }
                                    }
                                    .buttonStyle(.borderless)
                                    .appFont(AppTextRole.caption2)
                                    .foregroundStyle(theme.text(.secondary))
                                }
                            }
                            .id(item.id)
                        }
                        
                        // Paste button (if clipboard has media and we can add more)
                        if canAddMoreMedia && hasClipboardMedia, let onPaste = onPaste {
                            pasteButton(action: onPaste)
                        }
                        
                        // Add more button
                        if canAddMoreMedia {
                            addMoreButton
                        }
                    }
                    .padding(.horizontal, Space.lg)
                }
                .scrollClipDisabled()
                .onChange(of: mediaItems.count) { oldCount, newCount in
                    guard newCount > oldCount, let latestID = mediaItems.last?.id else { return }
                    horizontalProxy.scrollTo(latestID, anchor: .trailing)
                }
            }
        }
    }

    /// Button to paste media from clipboard
    private func pasteButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
      VStack(spacing: Space.sm) {
                Image(systemName: "doc.on.clipboard")
          .catbirdSymbol(.toolbar)
                
                Text("Paste")
                    .appFont(AppTextRole.caption)
            }
      .multilineTextAlignment(.center)
      .padding(.horizontal, Space.xs)
      .frame(width: thumbnail.side)
      .frame(minHeight: thumbnail.side)
      .contentShape(Rectangle())
      .foregroundStyle(theme.accentText)
      .background(theme.accentChrome.opacity(0.1))
      .catbirdClip(.md)
        }
        .accessibilityLabel("Paste media from clipboard")
    }

    /// Button to add more media
    private var addMoreButton: some View {
        Button(action: onAddMore) {
      VStack(spacing: Space.sm) {
                Image(systemName: "plus.circle")
          .catbirdSymbol(.toolbar)
                
                Text("Add Media")
                    .appFont(AppTextRole.caption)
            }
      .multilineTextAlignment(.center)
      .padding(.horizontal, Space.xs)
      .frame(width: thumbnail.side)
      .frame(minHeight: thumbnail.side)
      .contentShape(Rectangle())
      .foregroundStyle(theme.accentText)
      .background(theme.surface(.grouped))
      .catbirdClip(.md)
        }
        .accessibilityLabel("Add more images")
    }
    
    // Helper computed property to check if more media can be added
    private var canAddMoreMedia: Bool {
        return mediaItems.count < maxImagesAllowed
    }
    
    /// Removes through the composer when it supplies `onRemove`, so a load in flight for the
    /// attachment is cancelled and the thread entry and recovery draft see the removal at once.
    func removeMediaItem(withId id: UUID) {
        if let onRemove {
            onRemove(id)
        } else {
            mediaItems.removeAll(where: { $0.id == id })
        }
    }
    
    // Begin editing alt text for a specific item
    private func beginEditingAltText(for id: UUID) {
        currentEditingMediaId = id
        isAltTextEditorPresented = true
    }

    private func galleryControlIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
    }

    private func reorderLocal(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              mediaItems.indices.contains(sourceIndex),
              mediaItems.indices.contains(destinationIndex) else { return }
        let item = mediaItems.remove(at: sourceIndex)
        mediaItems.insert(item, at: destinationIndex)
    }
}

#if DEBUG
#Preview(traits: .catbirdEnvironment) {
    MediaGalleryView(
        mediaItems: .constant([
            {
                var item = PostComposerViewModel.MediaItem()
                item.image = Image(systemName: "photo")
                item.altText = ""
                item.isLoading = false
                return item
            }()
        ]),
        currentEditingMediaId: .constant(nil),
        isAltTextEditorPresented: .constant(false),
        maxImagesAllowed: 4,
        onAddMore: {}
    )
}
#endif
