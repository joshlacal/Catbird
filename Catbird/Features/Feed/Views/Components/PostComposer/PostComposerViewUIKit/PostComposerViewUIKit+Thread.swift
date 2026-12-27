//
//  PostComposerViewUIKit+Thread.swift
//  Catbird
//

import SwiftUI
import Petrel
import os

private let pcThreadLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerThread")

extension PostComposerViewUIKit {

  func addToThread(_ model: PostComposerViewModel) {
    guard model.allowsThreads, !hasPendingMediaIntent else { return }
    model.enterThreadMode()
    model.addNewThreadEntry()
    activeEditorFocusID = UUID()
  }

  @ViewBuilder
  func threadEntriesSection(vm: PostComposerViewModel) -> some View {
    if vm.isThreadMode && vm.threadEntries.count > 1 {
      VStack(spacing: 0) {
        ForEach(Array(vm.threadEntries.enumerated()), id: \.element.id) { index, entry in
          VStack(spacing: Space.sm) {
            HStack(alignment: .top, spacing: Space.md) {
              VStack(spacing: Space.xs) {
                composerAvatarButton(vm: vm, size: Self.composerAvatarSize)
              }

              if index == vm.currentThreadIndex {
                activeThreadEntry(vm: vm)
              } else {
                inactiveThreadEntry(entry: entry, index: index, vm: vm)
              }

              if vm.threadEntries.count > 1 {
                threadEntryControls(entry: entry, index: index, vm: vm)
              }
            }
            .padding(.horizontal, Space.lg)
            .padding(.top, index == 0 ? Space.md : Space.xs)
            .contentShape(Rectangle())
            .onTapGesture {
              guard !hasPendingMediaIntent, index != vm.currentThreadIndex else { return }
              // Both editors read the same binding. An animated transition would
              // briefly draw the new text in the outgoing editor.
              vm.switchToThreadPost(at: index)
              activeEditorFocusID = UUID()
            }

            if index == vm.currentThreadIndex {
              if vm.isEditingPollPost { ComposerPollEditor(editor: vm) }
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
              ComposerTopicControl(editor: vm)
                .padding(.horizontal, Space.lg)
              submitValidationMessageView(vm: vm)
                .padding(.horizontal, Space.lg)
              composerOverflowWritingChips(vm: vm)
                .padding(.horizontal, Space.lg)
            } else {
              if index == 0, let poll = vm.poll {
                Button {
                  vm.switchToThreadPost(at: 0)
                  activeEditorFocusID = UUID()
                } label: {
                  Label("Poll draft · \(poll.options.count) choices", systemImage: "chart.bar")
                }
                .buttonStyle(.catbird(.tonal))
                .disabled(hasPendingMediaIntent)
                .accessibilityIdentifier("composer-thread-poll")
              }
              inactiveEntryMediaSection(entry: entry, index: index, viewModel: vm)
              inactiveEntryEmbedSummary(entry: entry)
            }
          }
          .background(alignment: .topLeading) {
            if index < vm.threadEntries.count - 1 {
              Rectangle()
                .fill(catbirdTheme.border(.prominent))
                .frame(width: Space.hairline)
                .padding(.top, (index == 0 ? Space.md : Space.xs) + Self.composerAvatarSize + Space.xs)
                .padding(.leading, Space.lg + (Self.composerAvatarSize - Space.hairline) / 2)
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
  private func threadEntryControls(entry: ThreadEntry, index: Int, vm: PostComposerViewModel) -> some View {
    let pinned = vm.poll != nil && index == 0
    let canMoveUp = index > (vm.poll == nil ? 0 : 1)
    let canMoveDown = !pinned && index < vm.threadEntries.count - 1
    HStack(spacing: 0) {
      if vm.threadEntries.count > 1 {
        Button {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            vm.moveThreadEntry(from: index, direction: -1)
          }
        } label: {
          Image(systemName: "chevron.up")
            .catbirdSymbol(.compact)
            .foregroundStyle(canMoveUp ? catbirdTheme.text(.secondary) : catbirdTheme.text(.disabled))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canMoveUp || hasPendingMediaIntent)
        .accessibilityLabel(Text("Move Post \(index + 1) Up", comment: "Accessibility label to move a numbered thread post earlier"))

        Button {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            vm.moveThreadEntry(from: index, direction: 1)
          }
        } label: {
          Image(systemName: "chevron.down")
            .catbirdSymbol(.compact)
            .foregroundStyle(canMoveDown ? catbirdTheme.text(.secondary) : catbirdTheme.text(.disabled))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canMoveDown || hasPendingMediaIntent)
        .accessibilityLabel(Text("Move Post \(index + 1) Down", comment: "Accessibility label to move a numbered thread post later"))
      }

      Button(action: {
        pcThreadLogger.info("PostComposerThread: Remove tapped for thread entry at index \(index)")
        if isThreadEntryNonEmpty(entry, at: index, vm: vm) {
          pendingRemoveThreadIndex = index
        } else {
          vm.removeThreadEntry(at: index)
        }
      }) {
        Image(systemName: "xmark.circle.fill")
          .catbirdSymbol(.row)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Remove Post \(index + 1)", comment: "Accessibility label to remove a numbered post from a thread; variable is 1-based post number"))
      .disabled(pinned || hasPendingMediaIntent)
    }
    .padding(.top, -Space.sm)
    .padding(.trailing, -Space.md)
  }

  @ViewBuilder
  private func activeThreadEntry(vm: PostComposerViewModel) -> some View {
      let minHeight = editorMinHeight(vm: vm)
      RichEditorContainer(
        attributedText: Binding(
          get: { vm.richAttributedText },
          set: { vm.richAttributedText = $0 }
        ),
        linkFacets: Binding(
          get: { vm.activeLinkFacets },
          set: { vm.activeLinkFacets = $0 }
        ),
        pendingSelectionRange: $pendingSelectionRange,
        placeholder: String(localized: "What’s on your mind?", comment: "Placeholder text in the post composer"),
      onMediaPasted: { attachPastedImages($0, to: vm) },
      onGenmojiDetected: { emojis in
        pcThreadLogger.info("PostComposerThread: Genmoji detected in thread entry: \(emojis)")
      },
      onTextChanged: { attrString, cursorPos in
        vm.updateFromAttributedText(attrString, cursorPosition: cursorPos)
        vm.updateManualLinkFacets(from: vm.activeLinkFacets)
      },
      onLinkCreationRequested: { text, range in
        pcThreadLogger.info("PostComposerThread: Link creation requested in thread entry - text: '\(text)', range: \(range)")
        presentLinkCreation(vm: vm, suggestedRange: range)
      },
      // Avoid auto-focus on every attach to prevent keyboard reloads.
      focusOnAppear: false,
      focusActivationID: activeEditorFocusID,
      onPhotosAction: { presentPhotoPicker(vm: vm) },
      onVideoAction: { requestSingleMediaAction(.video, vm: vm) },
      onAudioAction: { requestSingleMediaAction(.audio, vm: vm) },
      onGifAction: { requestSingleMediaAction(.gif, vm: vm) },
      onLabelsAction: { showingLabelSelector = true },
      onThreadgateAction: { showingThreadgate = true },
      onLanguageAction: { showingLanguagePicker = true },
      onThreadAction: { addToThread(vm) },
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
  private func inactiveThreadEntry(entry: ThreadEntry, index: Int, vm: PostComposerViewModel) -> some View {
    let remaining = vm.maxCharacterCount - entry.text.count
    let isMissingAltText = appState.appSettings.requireAltText
      && PostComposerAltTextRequirement.hasMissingAltText(
        imageAltTexts: entry.mediaItems.map(\.altText),
        videoAltText: entry.videoItem?.altText
      )
    let entryTags = entry.outlineTags.isEmpty ? entry.hashtags : entry.outlineTags
    let showsCharPill = remaining <= 40

    VStack(alignment: .leading, spacing: Space.sm) {
      inactiveThreadEntryHeader(index: index)

      Group {
        if entry.text.isEmpty {
          Text("Write post…", comment: "Placeholder for an empty post in a thread")
            .foregroundStyle(catbirdTheme.text(.secondary))
        } else {
          Text(entry.text)
            .foregroundStyle(catbirdTheme.text(.primary))
        }
      }
      .appFont(AppTextRole.body)
      .multilineTextAlignment(.leading)
      .lineLimit(6)
      .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)

      if let topic = entry.topic {
        CatbirdBadge(Text(verbatim: topic.value), systemImage: "tag", tone: .info)
      }
      if showsCharPill || isMissingAltText || !entryTags.isEmpty || !entry.selectedLanguages.isEmpty {
        inactiveThreadBadges(
          InactiveThreadBadgeContext(
            entry: entry,
            index: index,
            viewModel: vm,
            remaining: remaining,
            showsCharPill: showsCharPill,
            isMissingAltText: isMissingAltText,
            entryTags: entryTags
          )
        )
      }
    }
    .padding(.vertical, Space.md)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private func inactiveThreadEntryHeader(index: Int) -> some View {
    HStack(spacing: Space.sm) {
      if let profile = appState.currentUserProfile {
        Text(profile.displayName ?? profile.handle.description)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .lineLimit(1)
      }
      Text(
        "Post \(index + 1)",
        comment: "Numbered post indicator on an inactive thread post; variable is 1-based post number"
      )
      .appFont(AppTextRole.caption)
      .foregroundStyle(catbirdTheme.text(.tertiary))
    }
  }

  private struct InactiveThreadBadgeContext {
    let entry: ThreadEntry
    let index: Int
    let viewModel: PostComposerViewModel
    let remaining: Int
    let showsCharPill: Bool
    let isMissingAltText: Bool
    let entryTags: [String]
  }

  @ViewBuilder
  private func inactiveThreadBadges(_ context: InactiveThreadBadgeContext) -> some View {
    FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
      inactiveThreadCharacterBadge(
        index: context.index,
        viewModel: context.viewModel,
        remaining: context.remaining,
        showsCharPill: context.showsCharPill
      )

      if context.isMissingAltText {
        Button {
          activateThreadEntryForMissingAlt(
            entry: context.entry,
            index: context.index,
            viewModel: context.viewModel
          )
        } label: {
          CatbirdBadge(
            Text(
              "Alt missing",
              comment: "Compact status badge on an inactive thread post missing required alt text"
            ),
            systemImage: "exclamationmark.triangle",
            tone: .warning
          )
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(hasPendingMediaIntent)
        .accessibilityHint("Switches to this post and opens the alt text editor.")
      }

      ForEach(context.entryTags.prefix(3), id: \.self) { tag in
        CatbirdBadge(Text(verbatim: "#\(tag)"), tone: .neutral)
      }

      ForEach(context.entry.selectedLanguages, id: \.self) { lang in
        CatbirdBadge(
          Text(ComposerChipsStrip.languageDisplayName(lang, locale: locale)),
          systemImage: "globe",
          tone: .neutral
        )
      }
    }
  }

  @ViewBuilder
  private func inactiveThreadCharacterBadge(
    index: Int,
    viewModel: PostComposerViewModel,
    remaining: Int,
    showsCharPill: Bool
  ) -> some View {
    if remaining < 0 {
      let over = -remaining
      Button {
        guard !hasPendingMediaIntent else { return }
        viewModel.switchToThreadPost(at: index)
        activeEditorFocusID = UUID()
      } label: {
        CatbirdBadge(
          Text(
            "\(over) over",
            comment: "Compact status badge showing how many characters over the limit a thread post is"
          ),
          systemImage: "exclamationmark.circle.fill",
          tone: .danger
        )
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(hasPendingMediaIntent)
      .accessibilityHint("Switches to this post and focuses the text editor.")
    } else if showsCharPill {
      CatbirdBadge(
        Text(
          "\(remaining) left",
          comment: "Compact status badge showing remaining characters on a thread post near the limit"
        ),
        tone: .warning
      )
    }
  }

  @ViewBuilder
  private func activeEntryMediaSection(vm: PostComposerViewModel) -> some View {
    Group {
      pendingAudioAttachmentSection(vm: vm)
      if let gif = vm.selectedGif {
        selectedGifView(gif, vm: vm)
          .padding(.horizontal, Space.lg)
          .padding(.vertical, Space.sm)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else if let videoItem = vm.videoItem {
        videoAttachmentView(videoItem: videoItem, vm: vm)
          .padding(.horizontal, Space.lg)
      } else if !vm.mediaItems.isEmpty {
        unifiedMediaGalleryView(vm: vm)
          .padding(.top, Space.sm)
      }
    }
  }

  /// The quote and link card for the entry being edited, which thread mode would otherwise hide.
  @ViewBuilder
  private func activeEntryEmbedSection(vm: PostComposerViewModel) -> some View {
    if let quoted = vm.quotedPost {
      quotedPostView(quoted: quoted, vm: vm)
        .padding(.horizontal, Space.lg)
    }
    if let embedURL = vm.selectedEmbedURL, let card = vm.urlCards[embedURL] {
      ComposeURLCardView(
        card: card,
        onRemove: { vm.removeURLCard(for: embedURL) },
        willBeUsedAsEmbed: vm.willBeUsedAsEmbed(for: embedURL),
        onRemoveURLFromText: { vm.removeURLFromText(for: embedURL) },
        urlPresentInText: !vm.urlsKeptForEmbed.contains(embedURL)
      )
      .padding(.horizontal, Space.lg)
    }
  }

  /// A compact summary of the quote or link card attached to an entry that isn't being edited.
  @ViewBuilder
  private func inactiveEntryEmbedSummary(entry: ThreadEntry) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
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
    .foregroundStyle(catbirdTheme.text(.secondary))
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, Space.lg + Self.composerAvatarSize + Space.md)
    .padding(.trailing, Space.lg)
  }

  private func activateThreadEntryForMissingAlt(
    entry: ThreadEntry,
    index: Int,
    viewModel: PostComposerViewModel
  ) {
    guard !hasPendingMediaIntent else { return }
    let missingImageId = entry.mediaItems.first {
      $0.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }?.id
    let missingVideoId: UUID? = {
      guard let video = entry.videoItem,
        video.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        return nil
      }
      return video.id
    }()
    viewModel.switchToThreadPost(at: index)
    if let targetId = missingImageId ?? missingVideoId {
      viewModel.beginEditingAltText(for: targetId)
    } else {
      activeEditorFocusID = UUID()
    }
  }

  @ViewBuilder
  private func inactiveEntryMediaSection(
    entry: ThreadEntry,
    index: Int,
    viewModel: PostComposerViewModel
  ) -> some View {
    if let gif = entry.selectedGif {
      inactiveEntryGifButton(gif: gif, index: index, viewModel: viewModel)
    } else if let videoItem = entry.videoItem, let image = videoItem.image {
      inactiveEntryVideoButton(videoItem: videoItem, image: image, index: index, viewModel: viewModel)
    } else if !entry.mediaItems.isEmpty {
      inactiveEntryPhotoGrid(mediaItems: entry.mediaItems, index: index, viewModel: viewModel)
    }
  }

  @ViewBuilder
  private func inactiveEntryGifButton(
    gif: TenorGif,
    index: Int,
    viewModel: PostComposerViewModel
  ) -> some View {
    Button {
      guard !hasPendingMediaIntent else { return }
      viewModel.switchToThreadPost(at: index)
      activeEditorFocusID = UUID()
    } label: {
      GifVideoView(gif: gif, onTap: {})
        .frame(maxHeight: 200)
        .catbirdClip(.md)
    }
    .buttonStyle(.plain)
    .disabled(hasPendingMediaIntent)
    .accessibilityLabel("Focus Post \(index + 1) GIF attachment")
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  @ViewBuilder
  private func inactiveEntryVideoButton(
    videoItem: PostComposerViewModel.MediaItem,
    image: Image,
    index: Int,
    viewModel: PostComposerViewModel
  ) -> some View {
    Button {
      guard !hasPendingMediaIntent else { return }
      viewModel.switchToThreadPost(at: index)
      if videoItem.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        viewModel.beginEditingAltText(for: videoItem.id)
      } else {
        activeEditorFocusID = UUID()
      }
    } label: {
      image
        .resizable()
        .scaledToFit()
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: 120, maxHeight: 120)
        .catbirdClip(.md)
    }
    .buttonStyle(.plain)
    .disabled(hasPendingMediaIntent)
    .accessibilityLabel("Focus Post \(index + 1) video attachment")
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }

  @ViewBuilder
  private func inactiveEntryPhotoGrid(
    mediaItems: [PostComposerViewModel.MediaItem],
    index: Int,
    viewModel: PostComposerViewModel
  ) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: Space.sm)], spacing: Space.sm) {
      ForEach(mediaItems, id: \.id) { mediaItem in
        if let image = mediaItem.image {
          Button {
            guard !hasPendingMediaIntent else { return }
            viewModel.switchToThreadPost(at: index)
            if mediaItem.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              viewModel.beginEditingAltText(for: mediaItem.id)
            } else {
              activeEditorFocusID = UUID()
            }
          } label: {
            image
              .resizable()
              .scaledToFill()
              .frame(width: 80, height: 80)
              .clipped()
              .catbirdClip(.sm)
          }
          .buttonStyle(.plain)
          .disabled(hasPendingMediaIntent)
          .accessibilityLabel("Focus Post \(index + 1) photo attachment")
        }
      }
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.sm)
  }
}
