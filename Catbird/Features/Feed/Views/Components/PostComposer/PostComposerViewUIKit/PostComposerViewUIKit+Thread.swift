//
//  PostComposerViewUIKit+Thread.swift
//  Catbird
//

import SwiftUI
import Petrel
import os

private let pcThreadLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerThread")

extension PostComposerViewUIKit {

  @ViewBuilder
  func threadEntriesSection(vm: PostComposerViewModel) -> some View {
    if vm.isThreadMode && vm.threadEntries.count > 1 {
      VStack(spacing: 0) {
        ForEach(Array(vm.threadEntries.enumerated()), id: \.element.id) { index, entry in
          VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
              VStack(spacing: 4) {
                // Use UIKit avatar view for consistency
                Button(action: {
                  pcThreadLogger.info("PostComposerThread: Avatar tapped in thread entry - opening account switcher")
                  if hasContent(vm: vm) {
                    vm.saveDraftIfNeeded()
                  }
                  accountSwitchSnapshot = vm.captureEditingSnapshot()
                  showingAccountSwitcher = accountSwitchSnapshot != nil
                }) {
                  #if os(iOS)
                  UIKitAvatarView(
                    did: appState.userDID,
                    client: appState.atProtoClient,
                    size: Self.composerAvatarSize,
                    avatarURL: appState.currentUserProfile?.finalAvatarURL()
                  )
                  .frame(width: Self.composerAvatarSize, height: Self.composerAvatarSize)
                  #else
                  if let profile = appState.currentUserProfile, let avatarURL = profile.avatar {
                    AsyncImage(url: URL(string: avatarURL.description)) { image in
                      image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                      Circle().fill(Color.systemGray5)
                    }
                    .frame(width: Self.composerAvatarSize, height: Self.composerAvatarSize)
                    .clipShape(Circle())
                  } else {
                    Circle()
                      .fill(Color.systemGray5)
                      .frame(width: Self.composerAvatarSize, height: Self.composerAvatarSize)
                  }
                  #endif
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch account")
                .disabled(hasPendingMediaIntent)
              }

              if index == vm.currentThreadIndex {
                activeThreadEntry(vm: vm)
              } else {
                inactiveThreadEntry(entry: entry, vm: vm)
              }

              if vm.threadEntries.count > 1 {
                Button(action: {
                  pcThreadLogger.info("PostComposerThread: Removing thread entry at index \(index)")
                  vm.removeThreadEntry(at: index)
                }) {
                  Image(systemName: "xmark.circle.fill")
                    .appFont(size: 20)
                    .foregroundStyle(.white, Color.systemGray3)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, -10)
                .padding(.trailing, -12)
                .accessibilityLabel(Text("Remove Post \(index + 1)", comment: "Accessibility label to remove a numbered post from a thread; variable is 1-based post number"))
                .disabled(hasPendingMediaIntent)
              }
            }
            .padding(.horizontal, 16)
            .padding(.top, index == 0 ? 12 : 4)
            .contentShape(Rectangle())
            .onTapGesture {
              guard !hasPendingMediaIntent else { return }
              pcThreadLogger.info("PostComposerThread: Switching to thread entry at index \(index)")
              withAnimation(.easeInOut(duration: 0.2)) {
                vm.updateCurrentThreadEntry()
                vm.currentThreadIndex = index
                vm.loadEntryState()
              }
            }

            if index == vm.currentThreadIndex {
              let hasMedia = hasActiveAttachments(vm: vm)
              VStack(alignment: .leading, spacing: Space.sm) {
                activeEntryMediaSection(vm: vm)
              }
              .padding(.bottom, hasMedia ? Space.md : .zero)
              .id(ComposerAttachmentScrollPolicy.Anchor.threadEntry(entry.id))
              .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(Self.composerScrollCoordinateSpace))
              } action: { frame in
                attachmentContainerFrame = frame
              }
              activeEntryEmbedSection(vm: vm)
              submitValidationMessageView(vm: vm)
                .padding(.horizontal, 16)
              composerOverflowWritingChips(vm: vm)
                .padding(.horizontal, Space.lg)
            } else {
              inactiveEntryMediaSection(entry: entry)
              inactiveEntryEmbedSummary(entry: entry)
            }
          }
          .background(alignment: .topLeading) {
            if index < vm.threadEntries.count - 1 {
              Rectangle()
                .fill(Color.systemGray4)
                .frame(width: 2)
                .padding(.top, (index == 0 ? 12 : 4) + Self.composerAvatarSize + 4)
                .padding(.leading, 16 + (Self.composerAvatarSize - 2) / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
          }
          .opacity(index == vm.currentThreadIndex ? 1.0 : 0.55)
          .id(entry.id)
        }
      }
      .onAppear {
          pcThreadLogger.debug("PostComposerThread: Rendering thread section with \(vm.threadEntries.count) entries, current index: \(vm.currentThreadIndex)")

      }
    }
  }

  @ViewBuilder
  private func activeThreadEntry(vm: PostComposerViewModel) -> some View {
      let minHeight = editorMinHeight(vm: vm)
      RichEditorContainer(
        attributedText: Binding(
          get: { vm.richAttributedText },
          set: { vm.richAttributedText = $0 }
        ),
        linkFacets: $linkFacets,
        pendingSelectionRange: $pendingSelectionRange,
        placeholder: String(localized: "What’s on your mind?", comment: "Placeholder text in the post composer"),
      onMediaPasted: { attachPastedImages($0, to: vm) },
      onGenmojiDetected: { emojis in
        pcThreadLogger.info("PostComposerThread: Genmoji detected in thread entry: \(emojis)")
      },
      onTextChanged: { attrString, cursorPos in
        vm.updateFromAttributedText(attrString, cursorPosition: cursorPos)
        vm.updateManualLinkFacets(from: linkFacets)
      },
      onLinkCreationRequested: { text, range in
        pcThreadLogger.info("PostComposerThread: Link creation requested in thread entry - text: '\(text)', range: \(range)")
        presentLinkCreation(vm: vm, suggestedRange: range)
      },
      // Avoid auto-focus on every attach to prevent keyboard reloads.
      focusOnAppear: false,
      focusActivationID: activeEditorFocusID,
      onPhotosAction: { presentPhotoPicker(vm: vm) },
      onVideoAction: { videoPickerVisible = true },
      onAudioAction: {
        if vm.pendingAudioURL != nil { showingAudioVisualizerPreview = true }
        else { showingAudioRecorder = true }
      },
      onGifAction: { showingGifPicker = true },
      onLabelsAction: { showingLabelSelector = true },
      onThreadgateAction: { showingThreadgate = true },
      onLanguageAction: { showingLanguagePicker = true },
      onThreadAction: {
        guard vm.allowsThreads, !hasPendingMediaIntent else { return }
        if vm.isThreadMode {
          pcThreadLogger.info("PostComposerThread: Adding new thread entry to existing thread")
          withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            vm.addNewThreadEntry()
            activeEditorFocusID = UUID()
          }
        } else {
          pcThreadLogger.info("PostComposerThread: Entering thread mode from active entry")
          withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            vm.enterThreadMode()
            vm.addNewThreadEntry()
            activeEditorFocusID = UUID()
          }
        }
      },
      onLinkAction: {
        presentLinkCreation(vm: vm)
      },
      		allowTenor: appState.appSettings.externalMediaConsent(for: .klipy) != .hide,
      minEditorHeight: minHeight,
      onTextViewCreated: { textView in
        pcThreadLogger.debug("PostComposerThread: Text view created for active thread entry")
        #if os(iOS)
        vm.activeRichTextView = textView
        #endif
      }
    )
    .id(appState.userDID ?? "composer-unknown-user")
    .frame(minHeight: minHeight, alignment: .topLeading)
    .frame(maxWidth: .infinity)
    .onAppear {
        pcThreadLogger.debug("PostComposerThread: Rendering active thread entry editor")

    }
  }

  @ViewBuilder
  private func inactiveThreadEntry(entry: ThreadEntry, vm: PostComposerViewModel) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let profile = appState.currentUserProfile {
        Text(profile.displayName ?? profile.handle.description)
          .appFont(AppTextRole.subheadline)
          .fontWeight(.semibold)
      }

      Group {
        if entry.text.isEmpty {
          Text("Write post…", comment: "Placeholder for an empty post in a thread")
            .foregroundColor(.secondary)
        } else {
          Text(entry.text)
            .foregroundColor(.primary)
        }
      }
      .appFont(AppTextRole.body)
      .multilineTextAlignment(.leading)
      .lineLimit(6)
      .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)

      if entry.text.count > vm.maxCharacterCount {
        let over = entry.text.count - vm.maxCharacterCount
        Text("\(over) characters over the limit", comment: "Validation message when a thread post exceeds character limit; variable is number of extra characters")
          .appFont(AppTextRole.caption)
          .foregroundStyle(Color.red)
      }
    }
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private func activeEntryMediaSection(vm: PostComposerViewModel) -> some View {
    Group {
      pendingAudioAttachmentSection(vm: vm)
      if let gif = vm.selectedGif {
        selectedGifView(gif, vm: vm)
          .padding(.horizontal, 16)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else if let videoItem = vm.videoItem {
        videoAttachmentView(videoItem: videoItem, vm: vm)
          .padding(.horizontal)
      } else if !vm.mediaItems.isEmpty {
#if os(iOS)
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
          onRemove: { id in vm.removeMediaItem(withId: id) },
          onMoveLeft: { id in vm.moveMediaItemLeft(id: id) },
          onMoveRight: { id in vm.moveMediaItemRight(id: id) },
          onCropSquare: { id in vm.cropMediaItemToSquare(id: id) },
          onPaste: nil,
          hasClipboardMedia: false,
          onReorder: { from, to in vm.moveMediaItem(from: from, to: to) },
          onExternalImageDrop: { datas in
            let providers: [NSItemProvider] = datas.compactMap { data in
#if os(iOS)
              if let image = UIImage(data: data) { return NSItemProvider(object: image) }
#endif
              return nil
            }
            attachPastedImages(providers, to: vm)
          }
        )
        .padding(.top, 8)
#else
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
          onRemove: { id in vm.removeMediaItem(withId: id) },
          onMoveLeft: { id in vm.moveMediaItemLeft(id: id) },
          onMoveRight: { id in vm.moveMediaItemRight(id: id) },
          onCropSquare: { id in vm.cropMediaItemToSquare(id: id) },
          onPaste: nil,
          hasClipboardMedia: false,
          onReorder: { from, to in vm.moveMediaItem(from: from, to: to) }
        )
        .padding(.top, 8)
#endif
      }
    }
  }

  /// The quote and link card for the entry being edited, which thread mode would otherwise hide.
  @ViewBuilder
  private func activeEntryEmbedSection(vm: PostComposerViewModel) -> some View {
    if let quoted = vm.quotedPost {
      quotedPostView(quoted: quoted, vm: vm)
        .padding(.horizontal, 16)
    }
    if let embedURL = vm.selectedEmbedURL, let card = vm.urlCards[embedURL] {
      ComposeURLCardView(
        card: card,
        onRemove: { vm.removeURLCard(for: embedURL) },
        willBeUsedAsEmbed: vm.willBeUsedAsEmbed(for: embedURL),
        onRemoveURLFromText: { vm.removeURLFromText(for: embedURL) }
      )
      .padding(.horizontal, 16)
    }
  }

  /// A compact summary of the quote or link card attached to an entry that isn't being edited.
  @ViewBuilder
  private func inactiveEntryEmbedSummary(entry: ThreadEntry) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let quoted = entry.quotedPost {
        Label {
          Text(
            "Quoting \(Text(verbatim: "@\(quoted.author.handle.description)"))",
            comment: "Compact summary on an inactive thread post indicating which user handle it quotes"
          )
        } icon: {
          Image(systemName: "quote.bubble")
        }
      } else if entry.draftQuotedPostURI != nil {
        Label("Quoting a post", systemImage: "quote.bubble")
      }
      if entry.mediaItems.isEmpty, entry.videoItem == nil, entry.selectedGif == nil,
         let embedURL = entry.selectedEmbedURL, let card = entry.urlCards[embedURL] {
        Label(card.title.isEmpty ? embedURL : card.title, systemImage: "link")
          .lineLimit(1)
      }
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(Color.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, 16 + Self.composerAvatarSize + 12)
    .padding(.trailing, 16)
  }

  @ViewBuilder
  private func inactiveEntryMediaSection(entry: ThreadEntry) -> some View {
    Group {
      if let gif = entry.selectedGif {
        GifVideoView(gif: gif, onTap: {})
          .frame(maxHeight: 200)
          .clipShape(RoundedRectangle(cornerRadius: 12))
          .allowsHitTesting(false)
          .padding(.horizontal)
          .padding(.vertical, 8)
      } else if let videoItem = entry.videoItem, let image = videoItem.image {
        image
          .resizable()
          .scaledToFit()
          .frame(height: 120)
          .cornerRadius(10)
          .padding(.horizontal)
          .padding(.vertical, 8)
          .allowsHitTesting(false)
      } else if !entry.mediaItems.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 6)], spacing: 6) {
          ForEach(entry.mediaItems, id: \.id) { mediaItem in
            if let image = mediaItem.image {
              image
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 80, height: 80)
                .clipped()
                .cornerRadius(8)
            }
          }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
      }
    }
  }

  @ViewBuilder
  private func activeEntryMetadataSection(vm: PostComposerViewModel) -> some View {
    // Outline hashtags, languages, and character counter in horizontal layout
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 12) {
        // Leading: hashtags and languages stacked vertically
        VStack(alignment: .leading, spacing: 4) {
          // Compact inline outline hashtags - always show with add button
          HStack(spacing: 8) {
            Image(systemName: "number")
              .font(.system(size: 12))
              .foregroundColor(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 6) {
                ForEach(vm.outlineTags, id: \.self) { tag in
                  HStack(spacing: 4) {
                    Text(verbatim: "#\(tag)")
                      .font(.system(size: 11, weight: .medium))
                    Button(action: { vm.outlineTags.removeAll { $0 == tag } }) {
                      Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    }
                    .accessibilityLabel(Text("Remove hashtag \(tag)", comment: "Accessibility label to remove a hashtag chip"))
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 4)
                  .background(Color.secondary.opacity(0.1))
                  .foregroundColor(.secondary)
                  .cornerRadius(6)
                }

                if vm.outlineTags.count < 10 {
                  Button(action: {
                    pcThreadLogger.info("PostComposerThread: Add tag button tapped in active entry")
                    showingOutlineTagsEditor = true
                  }) {
                    Image(systemName: "plus.circle")
                      .font(.system(size: 12))
                      .foregroundColor(.secondary)
                  }
                  .accessibilityLabel("Add Hashtag")
                }
              }
              .padding(.horizontal, 1)
            }
          }
          .padding(.vertical, 4)

          // Compact inline language chips
          if !vm.selectedLanguages.isEmpty {
            HStack(spacing: 8) {
              Image(systemName: "globe")
                .font(.system(size: 12))
                .foregroundColor(.secondary)

              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                  ForEach(vm.selectedLanguages, id: \.self) { lang in
                    let langName = locale.localizedString(forLanguageCode: lang.lang.languageCode?.identifier ?? "") ?? lang.lang.minimalIdentifier
                    HStack(spacing: 4) {
                      Text(langName)
                        .font(.system(size: 11, weight: .medium))
                      Button(action: { vm.toggleLanguage(lang) }) {
                        Image(systemName: "xmark.circle.fill")
                          .font(.system(size: 10))
                          .foregroundColor(.secondary)
                      }
                      .accessibilityLabel(Text("Remove language \(langName)", comment: "Accessibility label to remove a selected post language chip"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.1))
                    .foregroundColor(.secondary)
                    .cornerRadius(6)
                  }
                }
              }
            }
            .padding(.vertical, 4)
          }
        }
        .layoutPriority(-1)  // Lower priority so character counter gets space

        Spacer(minLength: 8)

        // Trailing: character counter isolated in leaf view (P175)
        ActiveEntryCharacterCounterLeaf(vm: vm)
      }

      submitValidationMessageView(vm: vm)
    }
    .padding(.horizontal, 16)
  }

  @ViewBuilder
  private func inactiveEntryMetadataSection(entry: ThreadEntry, vm: PostComposerViewModel) -> some View {
    // Horizontal layout matching activeEntryMetadataSection
    HStack(alignment: .top, spacing: 12) {
      // Leading: hashtags and languages stacked vertically
      VStack(alignment: .leading, spacing: 4) {
        // Compact inline outline hashtags - always show
        HStack(spacing: 8) {
          Image(systemName: "number")
            .font(.system(size: 12))
            .foregroundColor(.secondary)

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(entry.outlineTags, id: \.self) { tag in
                Text(verbatim: "#\(tag)")
                  .font(.system(size: 11, weight: .medium))
                  .padding(.horizontal, 8)
                  .padding(.vertical, 4)
                  .background(Color.secondary.opacity(0.1))
                  .foregroundColor(.secondary)
                  .cornerRadius(6)
              }

              if entry.outlineTags.isEmpty {
                Text("No tags")
                  .font(.system(size: 11))
                  .foregroundColor(.secondary.opacity(0.6))
              }
            }
            .padding(.horizontal, 1)
          }
        }
        .padding(.vertical, 4)

        // Compact inline language chips
        if !entry.selectedLanguages.isEmpty {
          HStack(spacing: 8) {
            Image(systemName: "globe")
              .font(.system(size: 12))
              .foregroundColor(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 6) {
                ForEach(entry.selectedLanguages, id: \.self) { lang in
                  Text(locale.localizedString(forLanguageCode: lang.lang.languageCode?.identifier ?? "") ?? lang.lang.minimalIdentifier)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.1))
                    .foregroundColor(.secondary)
                    .cornerRadius(6)
                }
              }
            }
          }
          .padding(.vertical, 4)
        }
      }
      .layoutPriority(-1)  // Lower priority so character counter gets space

      Spacer(minLength: 8)

      // Trailing: character counter for this entry
      CharacterLimitIndicatorWrapper(currentCount: entry.text.count)
        .layoutPriority(1)  // Higher priority to ensure visibility
    }
    .padding(.horizontal, 16)
  }
}
// MARK: - Isolated Counter Leaf View (P175)

private struct ActiveEntryCharacterCounterLeaf: View {
  let vm: PostComposerViewModel

  var body: some View {
    CharacterLimitIndicatorWrapper(currentCount: vm.postText.count)
      .layoutPriority(1)
  }
}
