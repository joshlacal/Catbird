//
//  PostComposerViewUIKit+MediaAttachments.swift
//  Catbird
//

import AVFoundation
import Petrel
import SwiftUI
import os

private let pcMediaLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerMedia")

extension PostComposerViewUIKit {
  func attachPastedImages(_ providers: [NSItemProvider], to editor: PostComposerViewModel) {
    guard revision == nil, !editor.isEditingPollPost, editor.bluemoji.sticker == nil, !providers.isEmpty, !isSubmitting
    else { return }
    pendingPasteCount += 1
    Task { @MainActor in
      defer { pendingPasteCount -= 1 }
      await editor.handleMediaPaste(providers)
    }
  }

  func handleDroppedImageProviders(_ providers: [NSItemProvider], to editor: PostComposerViewModel) -> Bool {
    guard revision == nil, !isSubmitting, editor.canAddMoreMedia else { return false }
    let accepted = providers.filter(ComposerImageInput.canAcceptDrop)
    guard !accepted.isEmpty else { return false }
    attachPastedImages(accepted, to: editor)
    return true
  }

  enum PendingMediaReplacement: Equatable {
    case video
    case gif
    case audio
    case recordVideo

    var replacementTitle: LocalizedStringResource {
      switch self {
      case .video, .recordVideo:
        return LocalizedStringResource(
          "Replace Existing Media with Video?",
          comment: "Confirmation title when attaching video would replace existing media")
      case .gif:
        return LocalizedStringResource(
          "Replace Existing Media with GIF?",
          comment: "Confirmation title when attaching a GIF would replace existing media")
      case .audio:
        return LocalizedStringResource(
          "Replace Existing Media with Audio?",
          comment: "Confirmation title when recording audio would replace existing media")
      }
    }
  }

  @ViewBuilder
  func mediaAttachmentsSection(vm: PostComposerViewModel) -> some View {
    let hasMedia = hasActiveAttachments(vm: vm)
    VStack(alignment: .leading, spacing: 12) {
      pendingAudioAttachmentSection(vm: vm)
      if let item = vm.bluemoji.sticker {
        BluemojiAttachment(item: item, remove: vm.removeSticker)
      }
      if let gif = vm.selectedGif {
        selectedGifView(gif, vm: vm)
      }
      
      if !vm.mediaItems.isEmpty {
        unifiedMediaGalleryView(vm: vm)
      }
      
      if let videoItem = vm.videoItem {
        videoAttachmentView(videoItem: videoItem, vm: vm)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.bottom, hasMedia ? Space.md : .zero)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(ComposerAttachmentScrollPolicy.Anchor.singlePost)
    .onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named(Self.composerScrollCoordinateSpace))
    } action: { frame in
      attachmentContainerFrame = frame
    }
    .onAppear {
        pcMediaLogger.debug("PostComposerMedia: Rendering media attachments - images: \(vm.mediaItems.count), video: \(vm.videoItem != nil), gif: \(vm.selectedGif != nil)")

    }
  }

  @ViewBuilder
  func pendingAudioAttachmentSection(vm: PostComposerViewModel) -> some View {
    if vm.pendingAudioURL != nil {
      HStack {
        Button {
          showingAudioVisualizerPreview = true
        } label: {
          Label("Finish Audio Attachment", systemImage: "waveform")
            .multilineTextAlignment(.leading)
        }
        .accessibilityHint("Opens your saved recording to create a video attachment.")
        Spacer(minLength: 8)
        Button {
          vm.removePendingAudio()
        } label: {
          Image(systemName: "xmark.circle.fill")
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Remove Audio Attachment")
      }
      .disabled(vm.isPreparingPendingAudio)
    }
  }
  
  @ViewBuilder
  func unifiedMediaGalleryView(vm: PostComposerViewModel) -> some View {
    MediaGalleryView(
      mediaItems: Binding(
        get: { vm.mediaItems },
        set: { vm.mediaItems = $0 }
      ),
      currentEditingMediaId: Binding(
        get: { vm.currentEditingMediaId },
        set: { vm.currentEditingMediaId = $0 }
      ),
      isAltTextEditorPresented: Binding(
        get: { vm.isAltTextEditorPresented },
        set: { vm.isAltTextEditorPresented = $0 }
      ),
      maxImagesAllowed: vm.maxImagesAllowed,
      onAddMore: { presentPhotoPicker(vm: vm) },
      onRetry: { id in Task { await vm.retryMediaLoading(withId: id) } },
      onEditImage: { id in
        guard let index = vm.mediaItems.firstIndex(where: { $0.id == id }) else { return }
        pcMediaLogger.info("PostComposerMedia: Opening photo editor for image \(id) at index \(index)")
        vm.beginEditingImage(for: id, at: index)
      },
      onRemove: { id in
        pcMediaLogger.info("PostComposerMedia: Removing image \(id)")
        vm.removeMediaItem(withId: id)
      },
      onMoveLeft: { id in vm.moveMediaItemLeft(id: id) },
      onMoveRight: { id in vm.moveMediaItemRight(id: id) },
      onPaste: nil,
      hasClipboardMedia: false,
      onReorder: { from, to in vm.moveMediaItem(from: from, to: to) }
    )
  }
  
  @ViewBuilder
  func videoAttachmentView(videoItem: PostComposerViewModel.MediaItem, vm: PostComposerViewModel) -> some View {
    PostComposerUIKitVideoAttachmentView(videoItem: videoItem, vm: vm)
  }
  
  @ViewBuilder
  func selectedGifView(_ gif: TenorGif, vm: PostComposerViewModel) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topTrailing) {
        GifVideoView(gif: gif, onTap: {})
          .frame(maxHeight: 200)
          .clipShape(RoundedRectangle(cornerRadius: 12))

        Button(action: {
          pcMediaLogger.info("PostComposerMedia: Removing GIF attachment")
          vm.removeSelectedGif()
        }) {
          ComposerAttachmentRemoveLabel()
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel("Remove GIF")
      }
    }
  }
}

/// The composer's video tile. Internal rather than private so ComposerAttachmentTileRefreshTests
/// can host the real view.
struct PostComposerUIKitVideoAttachmentView: View {
  let videoItem: PostComposerViewModel.MediaItem
  let vm: PostComposerViewModel
  @State private var showingCaptionEditor = false
  @Environment(\.locale) private var locale
  @Environment(\.catbirdTheme) private var theme

  private var activeUploadProgress: (label: LocalizedStringResource, fraction: Double)? {
    guard let status = vm.mediaUploadManager?.uploadStatus else {
      return vm.isVideoUploading
        ? (LocalizedStringResource("Uploading video…", comment: "Status label while a composer video is uploading"), 0)
        : nil
    }
    switch status {
    case .uploading(let progress):
      let percent = Int((max(0, min(1, progress)) * 100).rounded())
      return (
        LocalizedStringResource("Uploading video… \(percent)%", comment: "Status label showing video upload percentage"),
        max(0, min(1, progress))
      )
    case .processing(let progress):
      let percent = Int((max(0, min(1, progress)) * 100).rounded())
      return (
        LocalizedStringResource("Processing video… \(percent)%", comment: "Status label showing server video processing percentage"),
        max(0, min(1, progress))
      )
    default:
      if vm.isVideoUploading {
        return (LocalizedStringResource("Preparing video upload…", comment: "Status label while video upload starts"), 0)
      }
      return nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      MediaItemView(
        item: videoItem,
        onRemove: {
          pcMediaLogger.info("PostComposerMedia: Removing video attachment")
          vm.removeMediaItem(withId: videoItem.id)
        },
        onEditAlt: {
          pcMediaLogger.info("PostComposerMedia: Opening alt text editor for video \(videoItem.id)")
          vm.beginEditingAltText(for: videoItem.id)
        },
        isVideo: true,
        onRetry: { Task { await vm.retryMediaLoading(withId: videoItem.id) } }
      )

      if let upload = activeUploadProgress {
        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.sm) {
            Text(upload.label)
              .appFont(AppTextRole.caption.weight(.medium))
              .foregroundStyle(theme.text(.secondary))
            Spacer(minLength: 0)
          }
          if upload.fraction > 0 {
            ProgressView(value: upload.fraction, total: 1.0)
              .tint(theme.accentChrome)
          } else {
            ProgressView()
              .progressViewStyle(.linear)
              .tint(theme.accentChrome)
          }
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
      }

      // Captions control button
      HStack(spacing: Space.sm) {
        if let caption = videoItem.caption {
          let langCode = caption.lang.lang.languageCode?.identifier ?? caption.lang.lang.minimalIdentifier
          let langName = locale.localizedString(forLanguageCode: langCode) ?? caption.lang.lang.minimalIdentifier

          CatbirdChip(
            title: Text(langName),
            systemImage: "captions.bubble.fill",
            size: .sm
          ) {
            showingCaptionEditor = true
          }

          CatbirdIconButton(
            systemImage: "xmark.circle.fill",
            label: "Remove Captions",
            kind: .quiet,
            size: .sm
          ) {
            vm.updateVideoCaption(nil)
          }
        } else {
          CatbirdChip(
            title: Text("Add Captions"),
            systemImage: "captions.bubble",
            size: .sm
          ) {
            showingCaptionEditor = true
          }
        }
      }
    }
    .sheet(isPresented: $showingCaptionEditor) {
      VideoCaptionEditorView(
        caption: videoItem.caption,
        onSave: { newCaption in
          vm.updateVideoCaption(newCaption)
        },
        onRemove: {
          vm.updateVideoCaption(nil)
        }
      )
    }
  }
}
