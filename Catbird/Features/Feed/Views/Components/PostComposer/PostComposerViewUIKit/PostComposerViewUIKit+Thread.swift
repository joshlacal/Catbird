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
              guard !hasPendingMediaIntent else { return }
              pcThreadLogger.info("PostComposerThread: Switching to thread entry at index \(index)")
              Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
                vm.updateCurrentThreadEntry()
                vm.currentThreadIndex = index
                vm.loadEntryState()
              }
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
                .padding(.horizontal, 16)
              composerOverflowWritingChips(vm: vm)
                .padding(.horizontal, Space.lg)
            } else {
              if index == 0, let poll = vm.poll {
                Button {
                  vm.updateCurrentThreadEntry()
                  vm.currentThreadIndex = 0
                  vm.loadEntryState()
                  activeEditorFocusID = UUID()
                } label: {
                  Label("Poll draft · \(poll.options.count) choices", systemImage: "chart.bar")
                }
                .buttonStyle(.catbird(.tonal))
                .disabled(hasPendingMediaIntent)
                .accessibilityIdentifier("composer-thread-poll")
              }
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
      HStack(spacing: Space.sm) {
        if let profile = appState.currentUserProfile {
          Text(profile.displayName ?? profile.handle.description)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(1)
        }
        Text("Post \(index + 1)", comment: "Numbered post indicator on an inactive thread post; variable is 1-based post number")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.tertiary))
      }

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
        FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
          if remaining < 0 {
            let over = -remaining
            CatbirdBadge(
              Text("\(over) over", comment: "Compact status badge showing how many characters over the limit a thread post is"),
              systemImage: "exclamationmark.circle.fill",
              tone: .danger
            )
          } else if showsCharPill {
            CatbirdBadge(
              Text("\(remaining) left", comment: "Compact status badge showing remaining characters on a thread post near the limit"),
              tone: .warning
            )
          }

          if isMissingAltText {
            CatbirdBadge(
              Text("Alt missing", comment: "Compact status badge on an inactive thread post missing required alt text"),
              systemImage: "exclamationmark.triangle",
              tone: .warning
            )
          }

          ForEach(entryTags.prefix(3), id: \.self) { tag in
            CatbirdBadge(Text(verbatim: "#\(tag)"), tone: .neutral)
          }

          ForEach(entry.selectedLanguages, id: \.self) { lang in
            CatbirdBadge(
              Text(ComposerChipsStrip.languageDisplayName(lang, locale: locale)),
              systemImage: "globe",
              tone: .neutral
            )
          }
        }
      }
    }
    .padding(.vertical, Space.md)
    .frame(maxWidth: .infinity, alignment: .topLeading)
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
          .catbirdClip(.md)
          .allowsHitTesting(false)
          .padding(.horizontal)
          .padding(.vertical, 8)
      } else if let videoItem = entry.videoItem, let image = videoItem.image {
        image
          .resizable()
          .scaledToFit()
          .frame(height: 120)
          .catbirdClip(.md)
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
                .catbirdClip(.sm)
            }
          }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
      }
    }
  }
}
