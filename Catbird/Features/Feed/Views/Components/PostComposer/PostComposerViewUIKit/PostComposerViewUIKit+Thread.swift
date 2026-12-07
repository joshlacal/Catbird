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
  private func threadEntryControls(entry: ThreadEntry, index: Int, vm: PostComposerViewModel) -> some View {
    HStack(spacing: 0) {
      if vm.threadEntries.count > 1 {
        Button {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            vm.moveThreadEntry(from: index, direction: -1)
          }
        } label: {
          Image(systemName: "chevron.up")
            .catbirdSymbol(.compact)
            .foregroundStyle(index > 0 ? catbirdTheme.text(.secondary) : catbirdTheme.text(.disabled))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(index == 0 || hasPendingMediaIntent)
        .accessibilityLabel(Text("Move Post \(index + 1) Up", comment: "Accessibility label to move a numbered thread post earlier"))

        Button {
          Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
            vm.moveThreadEntry(from: index, direction: 1)
          }
        } label: {
          Image(systemName: "chevron.down")
            .catbirdSymbol(.compact)
            .foregroundStyle(index < vm.threadEntries.count - 1 ? catbirdTheme.text(.secondary) : catbirdTheme.text(.disabled))
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(index >= vm.threadEntries.count - 1 || hasPendingMediaIntent)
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
      .disabled(hasPendingMediaIntent)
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
