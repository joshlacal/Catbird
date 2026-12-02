//
//  PostComposerViewUIKit+MediaAttachments.swift
//  Catbird
//

import SwiftUI
import Petrel
import AVFoundation
import os

private let pcMediaLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerMedia")

extension PostComposerViewUIKit {
  
  @ViewBuilder
  func mediaAttachmentsSection(vm: PostComposerViewModel) -> some View {
    let hasMedia = hasActiveAttachments(vm: vm)
    VStack(alignment: .leading, spacing: 12) {
      pendingAudioAttachmentSection(vm: vm)
      if let gif = vm.selectedGif {
        selectedGifView(gif, vm: vm)
      }
      
      if !vm.mediaItems.isEmpty {
        imageAttachmentsView(vm: vm)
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
  private func imageAttachmentsView(vm: PostComposerViewModel) -> some View {
    ScrollViewReader { horizontalProxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(vm.mediaItems) { item in
            MediaItemView(
              item: item,
              onRemove: {
                pcMediaLogger.info("PostComposerMedia: Removing image \(item.id)")
                vm.removeMediaItem(withId: item.id)
              },
              onEditAlt: {
                pcMediaLogger.info("PostComposerMedia: Opening alt text editor for image \(item.id)")
                vm.beginEditingAltText(for: item.id)
              },
              onEditImage: {
                guard let index = vm.mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
                pcMediaLogger.info("PostComposerMedia: Opening photo editor for image \(item.id) at index \(index)")
                vm.beginEditingImage(for: item.id, at: index)
              },
              onRetry: { Task { await vm.retryMediaLoading(withId: item.id) } }
            )
            .id(item.id)
          }
        }
      }
      .scrollClipDisabled()
      .onChange(of: vm.mediaItems.count) { oldCount, newCount in
        guard newCount > oldCount, let latestID = vm.mediaItems.last?.id else { return }
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
          horizontalProxy.scrollTo(latestID, anchor: .trailing)
        }
      }
    }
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

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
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

      // Captions control button
      HStack(spacing: 6) {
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
