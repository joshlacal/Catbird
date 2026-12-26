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
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
    @State private var draggingId: UUID?
    @State private var dropTargetId: UUID?
    @State private var selectedMediaId: UUID?
    @State private var isInlineAltTextExpanded = false

    private let itemHeight: CGFloat = 160
    private let accessoryTileWidth: CGFloat = 112
    private let spacing: CGFloat = Space.md

    private var effectiveReduceMotion: Bool {
        accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
    }

    private var activeAltTextItem: PostComposerViewModel.MediaItem? {
        if let selectedMediaId,
           let selected = mediaItems.first(where: { $0.id == selectedMediaId }),
           !selected.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return selected
        }
        return mediaItems.first { !$0.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            // Header with count
            HStack {
                Text("Media")
                    .appFont(AppTextRole.headline)
                    .foregroundStyle(theme.text(.primary))

                Spacer(minLength: 0)

                Text(verbatim: "\(mediaItems.count.formatted(.number))/\(maxImagesAllowed.formatted(.number))")
                    .appFont(AppTextRole.subheadline.monospacedDigits())
                    .foregroundStyle(theme.text(.secondary))
            }
            .padding(.horizontal, Space.lg)

            // Aspect-ratio-preserving horizontal photo carousel
            ScrollViewReader { horizontalProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .center, spacing: spacing) {
                        ForEach(Array(mediaItems.enumerated()), id: \.element.id) { index, item in
                            let isHighlighted = (selectedMediaId ?? activeAltTextItem?.id) == item.id && mediaItems.count > 1
                            let isDropTargeted = dropTargetId == item.id && draggingId != item.id

                            MediaItemView(
                                item: item,
                                onRemove: { removeMediaItem(withId: item.id) },
                                onEditAlt: {
                                    selectedMediaId = item.id
                                    beginEditingAltText(for: item.id)
                                },
                                onEditImage: onEditImage.map { edit in { edit(item.id) } },
                                onRetry: onRetry.map { retry in { retry(item.id) } },
                                tileHeight: itemHeight,
                                isSelected: isHighlighted || isDropTargeted,
                                onSelect: {
                                    selectedMediaId = item.id
                                    if item.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                       item.image != nil
                                    {
                                        beginEditingAltText(for: item.id)
                                    }
                                }
                            )
                            .scaleEffect(isDropTargeted ? 0.96 : 1.0)
                            .catbirdAnimation(MotionIntent.gesture, value: isDropTargeted)
                            .draggable(item.id.uuidString) {
                                MediaItemView(
                                    item: item,
                                    onRemove: {},
                                    onEditAlt: {},
                                    tileHeight: itemHeight
                                )
                                .onAppear {
                                    draggingId = item.id
                                    PlatformHaptics.light()
                                }
                            }
                            .dropDestination(for: String.self) { items, _ in
                                defer {
                                    draggingId = nil
                                    dropTargetId = nil
                                }
                                guard let idStr = items.first,
                                      let sourceIndex = mediaItems.firstIndex(where: { $0.id.uuidString == idStr }),
                                      sourceIndex != index
                                else {
                                    return false
                                }
                                Motion.withAnimation(MotionIntent.gesture, reduceMotion: effectiveReduceMotion) {
                                    if let onReorder {
                                        onReorder(sourceIndex, index)
                                    } else {
                                        reorderLocal(from: sourceIndex, to: index)
                                    }
                                }
                                PlatformHaptics.selection()
                                return true
                            } isTargeted: { targeted in
                                Motion.withAnimation(MotionIntent.gesture, reduceMotion: effectiveReduceMotion) {
                                    if targeted {
                                        dropTargetId = item.id
                                    } else if dropTargetId == item.id {
                                        dropTargetId = nil
                                    }
                                }
                            }
                            .modifier(
                                GalleryReorderAccessibilityModifier(
                                    canMoveEarlier: mediaItems.count > 1 && index > 0,
                                    canMoveLater: mediaItems.count > 1 && index < mediaItems.count - 1,
                                    onMoveEarlier: { moveItemEarlier(item: item, index: index) },
                                    onMoveLater: { moveItemLater(item: item, index: index) }
                                )
                            )
                            .id(item.id)
                        }

                        // Paste button (if clipboard has media and we can add more)
                        if canAddMoreMedia && hasClipboardMedia, let onPaste {
                            pasteButton(action: onPaste)
                        }

                        // Add more button
                        if canAddMoreMedia {
                            addMoreButton
                        }
                    }
                    .padding(.horizontal, Space.lg)
                    .padding(.vertical, Space.xs)
                }
                .scrollClipDisabled()
                .onChange(of: mediaItems.count) { oldCount, newCount in
                    guard newCount > oldCount, let latestID = mediaItems.last?.id else { return }
                    selectedMediaId = latestID
                    horizontalProxy.scrollTo(latestID, anchor: .trailing)
                }
            }

            // Inline translucent liquid-glass alt-text preview card beneath active photo
            if let activeItem = activeAltTextItem {
                ExpandableAltTextCaption(
                    text: activeItem.altText,
                    isExpanded: $isInlineAltTextExpanded,
                    collapsedLineLimit: 2,
                    alignment: .leading,
                    horizontalPadding: 0
                )
                .padding(.horizontal, Space.lg)
                .onChange(of: activeItem.id) { _, _ in
                    isInlineAltTextExpanded = false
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
                    .appFont(AppTextRole.caption.weight(.medium))
            }
            .frame(width: accessoryTileWidth, height: itemHeight)
            .foregroundStyle(theme.accentText)
            .catbirdCard(.notice(.accent), radius: .md)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Paste media from clipboard")
    }

    /// Button to add more media
    private var addMoreButton: some View {
        Button(action: onAddMore) {
            VStack(spacing: Space.sm) {
                Image(systemName: "plus.circle")
                    .catbirdSymbol(.toolbar)

                Text("Add Media")
                    .appFont(AppTextRole.caption.weight(.medium))
            }
            .frame(width: accessoryTileWidth, height: itemHeight)
            .foregroundStyle(theme.accentText)
            .catbirdCard(.embed, radius: .md)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add more images")
    }

    // Helper computed property to check if more media can be added
    private var canAddMoreMedia: Bool {
        mediaItems.count < maxImagesAllowed
    }

    /// Removes through the composer when it supplies `onRemove`, so a load in flight for the
    /// attachment is cancelled and the thread entry and recovery draft see the removal at once.
    func removeMediaItem(withId id: UUID) {
        if selectedMediaId == id {
            selectedMediaId = nil
        }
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

    private func moveItemEarlier(item: PostComposerViewModel.MediaItem, index: Int) {
        guard index > 0 else { return }
        Motion.withAnimation(MotionIntent.gesture, reduceMotion: effectiveReduceMotion) {
            if let onMoveLeft {
                onMoveLeft(item.id)
            } else if let onReorder {
                onReorder(index, index - 1)
            } else {
                reorderLocal(from: index, to: index - 1)
            }
        }
        PlatformHaptics.selection()
    }

    private func moveItemLater(item: PostComposerViewModel.MediaItem, index: Int) {
        guard index < mediaItems.count - 1 else { return }
        Motion.withAnimation(MotionIntent.gesture, reduceMotion: effectiveReduceMotion) {
            if let onMoveRight {
                onMoveRight(item.id)
            } else if let onReorder {
                onReorder(index, index + 1)
            } else {
                reorderLocal(from: index, to: index + 1)
            }
        }
        PlatformHaptics.selection()
    }

    private func reorderLocal(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              mediaItems.indices.contains(sourceIndex),
              mediaItems.indices.contains(destinationIndex) else { return }
        let item = mediaItems.remove(at: sourceIndex)
        mediaItems.insert(item, at: destinationIndex)
    }
}

private struct GalleryReorderAccessibilityModifier: ViewModifier {
    let canMoveEarlier: Bool
    let canMoveLater: Bool
    let onMoveEarlier: () -> Void
    let onMoveLater: () -> Void

    func body(content: Content) -> some View {
        content
            .modifier(
                OptionalAccessibilityAction(
                    enabled: canMoveEarlier,
                    name: Text("Move Earlier", comment: "Accessibility action to move an attached photo earlier in the gallery order"),
                    action: onMoveEarlier
                )
            )
            .modifier(
                OptionalAccessibilityAction(
                    enabled: canMoveLater,
                    name: Text("Move Later", comment: "Accessibility action to move an attached photo later in the gallery order"),
                    action: onMoveLater
                )
            )
    }
}

private struct OptionalAccessibilityAction: ViewModifier {
    let enabled: Bool
    let name: Text
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: name, action)
        } else {
            content
        }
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
