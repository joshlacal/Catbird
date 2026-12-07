//
//  PostComposerViewUIKit.swift
//  Catbird
//
//  A SwiftUI composer that embeds a UIKit-based text editor (UITextView)
//  for rich text editing and link creation, while reusing the existing
//  PostComposerViewModel and infrastructure.
//

import SwiftUI
import PhotosUI
import os
import Petrel
import AVFoundation
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

private let pcUIKitLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerUIKit")

struct PostComposerViewUIKit: View {
  static let composerAvatarSize = DesignTokens.Size.avatarXL
  static let composerScrollCoordinateSpace = "reply-composer-scroll-space"

  @Environment(\.dismiss) var dismiss
  @Environment(\.locale) var locale
  @Environment(\.undoManager) var undoManager
  @Environment(\.horizontalSizeClass) private var hSize
  @Environment(\.verticalSizeClass) private var vSize
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  
  // Store AppState reference locally to avoid global observation
  let appState: AppState
  let editingSession: SceneComposerEditingSession
  private let initialEditingClaim: ComposerDraftClaim?
  
  @State var viewModel: PostComposerViewModel?
  private let initialParentPost: AppBskyFeedDefs.PostView?
  private let initialQuotedPost: AppBskyFeedDefs.PostView?
  private let initialDestination: CircleDestination
  private let initialTextParam: String?
  private let restoringDraftParam: PostComposerDraft?
  private let initialCapturedMediaParam: CapturedMedia?
  // Link creation state
  @State var showingLinkCreation = false
  @State var linkSelection: ComposerLinkEdit.Selection?
  @State var linkFacets: [RichTextFacetUtils.LinkFacet] = []
  @State var pendingSelectionRange: NSRange? = nil

  // Submission
  @State var isSubmitting = false

  // Media pickers & sheets
  @State var photoPickerVisible = false
  @State var videoPickerVisible = false
  @State var photoPickerItems: [PhotosPickerItem] = []
  @State var videoPickerItems: [PhotosPickerItem] = []
  @State var pendingPasteCount = 0
  @State var showingEmojiPicker = false
  @State var showingAudioRecorder = false
  @State var showingAudioVisualizerPreview = false
  @State var showingAccountSwitcher = false
  @State var accountSwitchSnapshot: ComposerEditingSnapshot?
  @State private var initializationError: String?
  @State var showingLanguagePicker = false
  @State var showingDismissAlert = false
  @State var showingDrafts = false
  @State var showingGifPicker = false
  @State var showingThreadgate = false
  @State var showingLabelSelector = false
  @State var showingOutlineTagsEditor = false
  @State var showingPlusMenu = false
  @State var activeWritingToolsRequest: ComposerWritingToolsRequest?
  @State var suppressAutoSaveOnDismiss = false
  @State var activeEditorFocusID = UUID()
  @State var didSetInitialFocusID = false
  private struct ReplyEditorPosition: Hashable {
    let claim: ComposerDraftClaim?
    let sourceURI: String?
  }
  @State private var positionedReply: ReplyEditorPosition?
  @State private var userScrolledReplyClaim: ComposerDraftClaim?
  /// The scroll view's unobscured height (after navigation, keyboard and footer
  /// insets). The reply area fills exactly this so the editor can sit at the top
  /// without leaving scrollable blank space below it.
  @State private var replyVisibleHeight: CGFloat = 0
  @State private var scrollVisibleMinY: CGFloat = 0
  @State private var scrollVisibleMaxY: CGFloat = 0
  @State var attachmentContainerFrame: CGRect = .zero
  @State private var replySourcePath = NavigationPath()
  @State private var replySourceSelectedTab = 0
  @State var mentionOverlayCooldownUntil: Date = .distantPast
  @State private var attachmentScrollRevision = 0
  @State private var pendingAttachmentScroll: ComposerAttachmentScrollPolicy.ScrollRequest?

  @State var autoSaveTask: Task<Void, Never>?
  @State var dismissReason: DismissReason = .none
  
  init(parentPost: AppBskyFeedDefs.PostView? = nil,
       quotedPost: AppBskyFeedDefs.PostView? = nil,
       destination: CircleDestination = .public,
       initialText: String? = nil,
       appState: AppState,
       editingSession: SceneComposerEditingSession,
       editingClaim: ComposerDraftClaim? = nil) {
    self.appState = appState
    self.editingSession = editingSession
    self.initialEditingClaim = editingClaim
    self.initialParentPost = parentPost
    self.initialQuotedPost = quotedPost
    self.initialDestination = destination
    self.initialTextParam = initialText
    self.restoringDraftParam = nil
    self.initialCapturedMediaParam = nil
  }
  
  init(restoringFromDraft draft: PostComposerDraft,
       appState: AppState,
       editingSession: SceneComposerEditingSession,
       editingClaim: ComposerDraftClaim? = nil) {
    self.appState = appState
    self.editingSession = editingSession
    self.initialEditingClaim = editingClaim
    self.initialParentPost = nil
    self.initialQuotedPost = nil
    self.initialDestination = .public
    self.initialTextParam = nil
    self.restoringDraftParam = draft
    self.initialCapturedMediaParam = nil
  }

  init(initialCapturedMedia: CapturedMedia,
       appState: AppState,
       editingSession: SceneComposerEditingSession,
       editingClaim: ComposerDraftClaim? = nil) {
    self.appState = appState
    self.editingSession = editingSession
    self.initialEditingClaim = editingClaim
    self.initialParentPost = nil
    self.initialQuotedPost = nil
    self.initialDestination = .public
    self.initialTextParam = nil
    self.restoringDraftParam = nil
    self.initialCapturedMediaParam = initialCapturedMedia
  }

  var body: some View {
    Group {
      if let vm = viewModel {
        GeometryReader { _ in
          navigationContainer(vm: vm)
            .disabled(isSubmitting || vm.isPreparingPendingAudio)
            .onAppear {
              pcUIKitLogger.info("PostComposerViewUIKit: View appeared")
            }
            // A restored Circle draft's checks wait until Circles are known for this account.
            .task(id: vm.appState.circleCapability) {
              vm.circleAvailabilityChanged()
            }
            // A probe that ends without an answer stops a Circle reply from loading indefinitely.
            .onChange(of: vm.appState.circleCapabilityProbeState) {
              vm.circleAvailabilityChanged()
            }
        }
      } else if let initializationError {
        ContentUnavailableView {
          Label("Draft Unavailable", systemImage: "doc.text")
        } description: {
          Text(initializationError)
        } actions: {
          Button("Close") { dismiss() }
            .buttonStyle(.catbird(.primary))
        }
      } else {
          ProgressView().progressViewStyle(.circular)
              .onAppear {
          pcUIKitLogger.debug("PostComposerViewUIKit: Showing progress view, viewModel not ready")
      }
      }
    }
    // Identity belongs to the injected origin scene.
    .id(editingSession.sceneID)
    .interactiveDismissDisabled(hasPendingMediaIntent || isSubmitting)
    .task {
      guard viewModel == nil else { 
        pcUIKitLogger.debug("PostComposerViewUIKit: Task skipped, viewModel already exists")
        return 
      }
      let vm = PostComposerViewModel(
        parentPost: initialParentPost,
        quotedPost: initialQuotedPost,
        destination: initialDestination,
        appState: appState,
        editingSession: editingSession
      )
      if let initialText = initialTextParam, !initialText.isEmpty {
        vm.postText = initialText
      }
      do {
        try vm.startEditing(restoring: restoringDraftParam, claim: initialEditingClaim)
      } catch {
        initializationError = error.localizedDescription
        return
      }
      #if DEBUG
      let arguments = ProcessInfo.processInfo.arguments
      if arguments.contains("--e2e-mode"),
        arguments.contains("--e2e-auto-photo"),
        let transport = appState.e2eCircleTransport
      {
        vm.ingestCapturedPhoto(transport.fixtureImageData)
      }
      #endif

      viewModel = vm

      // Request focus before any asynchronous media or preference load can
      // finish after the user has already started reading the source post.
      if !didSetInitialFocusID {
        activeEditorFocusID = UUID()
        didSetInitialFocusID = true
      }

      if let capturedMedia = initialCapturedMediaParam {
        switch capturedMedia {
        case .photo(let data):
          vm.ingestCapturedPhoto(data)
        case .video(let url):
          await vm.ingestCapturedVideo(url)
        }
      }
      
      guard !Task.isCancelled, vm.ownsEditingDraft else { return }
      if restoringDraftParam == nil && initialEditingClaim == nil && vm.selectedLanguages.isEmpty {
        await vm.loadUserLanguagePreference()
      }
      guard !Task.isCancelled, vm.ownsEditingDraft else { return }
      
      startAutoSave()
    }
    .onDisappear {
      pcUIKitLogger.info("PostComposerViewUIKit: View disappearing - reason: \(String(describing: dismissReason))")
      autoSaveTask?.cancel()
      if let vm = viewModel,
         dismissReason != .submit && dismissReason != .discard,
         !suppressAutoSaveOnDismiss, vm.ownsEditingDraft {
        // Swiping away an empty composer ends it too (minimize releases an empty
        // composition), so it cannot come back as a phantom draft after relaunch.
        if hasPendingMediaIntent {
          vm.saveDraftIfNeeded()
        } else {
          _ = vm.minimizeEditingDraft()
        }
      }
    }
  }
  
  @ViewBuilder
  private func navigationContainer(vm: PostComposerViewModel) -> some View {
    #if os(iOS)
    NavigationStack(path: $replySourcePath) {
      mainContent(vm: vm)
        .navigationTitle(getNavigationTitle(vm: vm))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          // Leading: X button with confirmation dialog
          ToolbarItem(placement: .topBarLeading) {
            Button(action: {
              closePlusMenu()
              if hasContent(vm: vm) {
                showingDismissAlert = true
              } else {
                let ended = vm.isReply ? vm.minimizeEditingDraft() : vm.discardEditingDraft()
                guard ended else { return }
                dismissReason = .discard
                dismiss()
              }
            }) {
              Image(systemName: "xmark")
            }
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("composer-close")
            .confirmationDialog(
              "Discard Post?",
              isPresented: $showingDismissAlert,
              titleVisibility: .visible
            ) {
              Button("Save Draft") {
                guard let snapshot = vm.captureEditingSnapshot() else { return }
                do {
                  _ = try editingSession.stash(snapshot)
                  suppressAutoSaveOnDismiss = true
                  vm.clearAll()
                  dismissReason = .discard
                  dismiss()
                } catch {
                  appState.toastManager.show(
                    ToastItem(message: error.localizedDescription, icon: "exclamationmark.triangle.fill")
                  )
                }
              }
              .disabled(hasPendingMediaIntent)
              Button("Discard", role: .destructive) {
                guard vm.discardEditingDraft() else { return }
                suppressAutoSaveOnDismiss = true
                dismissReason = .discard
                dismiss()
              }
              Button("Keep Editing", role: .cancel) { }
            } message: {
              Text("You’ll lose your post if you discard now.")
            }
          }

          if !appState.composerDraftManager.savedDrafts.isEmpty {
            #if compiler(>=6.2)
            if #available(iOS 26.0, macOS 26.0, *) {
              ToolbarSpacer(.fixed, placement: .topBarLeading)
            }
            #endif
            ToolbarItem(placement: .topBarLeading) {
              Button(action: {
                closePlusMenu()
                showingDrafts = true
              }) {
                Image(systemName: "doc.text")
              }
              .accessibilityLabel("Open Drafts")
              .accessibilityIdentifier("composer-drafts")
              .disabled(hasPendingMediaIntent)
              .help("Open saved drafts")
              .nuxNudge(id: .draftsAnnouncement)
            }
          }

          // Trailing: Post button with glass effect
          ToolbarItem(placement: .primaryAction) {
            ComposerPostToolbarButton(
              vm: vm,
              isSubmitting: isSubmitting,
              hasPendingMediaIntent: hasPendingMediaIntent,
              action: {
                closePlusMenu()
                submitAction(vm: vm)
              }
            )
          }
        }
        .navigationDestination(for: NavigationDestination.self) { destination in
          NavigationHandler.viewForDestination(destination, path: $replySourcePath,
                                               appState: appState, selectedTab: $replySourceSelectedTab)
        }
    }
    #else
    NavigationStack(path: $replySourcePath) {
      mainContent(vm: vm)
        .navigationTitle(getNavigationTitle(vm: vm))
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
              if hasContent(vm: vm) {
                showingDismissAlert = true
              } else {
                let ended = vm.isReply ? vm.minimizeEditingDraft() : vm.discardEditingDraft()
                guard ended else { return }
                dismissReason = .discard
                dismiss()
              }
            }
            .confirmationDialog(
              "Discard Post?",
              isPresented: $showingDismissAlert,
              titleVisibility: .visible
            ) {
              Button("Discard", role: .destructive) {
                suppressAutoSaveOnDismiss = true
                guard vm.discardEditingDraft() else { return }
                dismissReason = .discard
                dismiss()
              }
              Button("Keep Editing", role: .cancel) { }
            } message: {
              Text("You’ll lose your post if you discard now.")
            }
          }
          ToolbarItem(placement: .primaryAction) {
            ComposerPostToolbarButton(
              vm: vm,
              isSubmitting: isSubmitting,
              hasPendingMediaIntent: hasPendingMediaIntent,
              action: { submitAction(vm: vm) }
            )
          }
        }
        .navigationDestination(for: NavigationDestination.self) { destination in
          NavigationHandler.viewForDestination(destination, path: $replySourcePath,
                                               appState: appState, selectedTab: $replySourceSelectedTab)
        }
    }
    #endif
  }
  
  private func getNavigationTitle(vm: PostComposerViewModel) -> LocalizedStringResource {
    if vm.isReply {
      return LocalizedStringResource("Reply", comment: "Navigation bar title when composing a reply to a post")
    } else if vm.isThreadMode {
      return LocalizedStringResource("Thread", comment: "Navigation bar title when composing a multi-post thread")
    } else {
      return LocalizedStringResource("Post", comment: "Navigation bar title when composing a new post")
    }
  }
  
  @ViewBuilder
  private func mainContent(vm: PostComposerViewModel) -> some View {
    let compactReply = usesCompactReplyLayout(vm: vm)
    let initialPosition = ReplyEditorPosition(claim: vm.editingClaim, sourceURI: vm.parentPost?.uri.uriString())
    sheetModifiers(vm: vm,
      GeometryReader { geometry in
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 0) {
              if let parent = vm.parentPost {
                let avatarSize = compactReply && !vm.isThreadMode
                  ? DesignTokens.Size.avatarMD : Self.composerAvatarSize
                ReplySourcePostView(post: parent, avatarSize: avatarSize, path: $replySourcePath)
                  .padding(.horizontal, 16)
                  .padding(.bottom, 16)
                  .background(alignment: .topLeading) {
                    Rectangle()
                      .fill(Color.systemGray4)
                      .frame(width: 2)
                      .padding(.top, avatarSize + 4)
                      // Match the gap below the source avatar so the line stops short of the reply avatar.
                      .padding(.bottom, 4)
                      .padding(.leading, 16 + (avatarSize - 2) / 2)
                      .allowsHitTesting(false)
                      .accessibilityHidden(true)
                  }
              } else if vm.isReply {
                ReplySourceUnavailableView(vm: vm)
              }
              if vm.offersNewPostForUnresolvedCircleReply {
                UnresolvedCircleReplyPrompt(vm: vm)
              }

              VStack(spacing: 16) {
                if !vm.isThreadMode {
                  if appState.circlesEnabled || vm.destination != .public || vm.unresolvedCircleAudience != nil {
                    CircleAudiencePicker(
                      selectedDestination: Binding(
                        get: { vm.destination },
                        set: { vm.selectDestination($0) }
                      ),
                      needsChoice: vm.unresolvedCircleAudience != nil,
                      isReplyLocked: vm.isReplyLockedToCircle,
                      isSubmitting: isSubmitting || vm.activeSubmission != nil || vm.mediaItems.contains { $0.isLoading },
                      rowState: { vm.audienceRowState(for: $0) },
                      evaluate: { await vm.evaluateEncryptedPostingReadiness(for: $0) },
                      refresh: { await vm.refreshEncryptedKeys(circle: $0) }
                    )
                    .padding(.horizontal, 16)
                  } else if appState.circleSetupOffered {
                    EnableCirclesButton()
                      .padding(.horizontal, Space.lg)
                  }
                  composerEditorSection(vm: vm)
                    .id("reply-editor")
                  mediaAttachmentsSection(vm: vm)
                    .id(ComposerAttachmentScrollPolicy.Anchor.singlePost)
                  metadataSection(vm: vm)
                  if let notice = vm.droppedLinkCardNotice {
                    Label(notice, systemImage: "link.badge.plus")
                      .font(.footnote)
                      .foregroundStyle(.secondary)
                      .frame(maxWidth: .infinity, alignment: .leading)
                      .padding(.horizontal, 16)
                      .onAppear { vm.markDroppedLinkCardNoticeShown() }
                  }
                  submitValidationMessageView(vm: vm)
                    .padding(.horizontal, 16)
                  composerOverflowWritingChips(vm: vm)
                    .padding(.horizontal, Space.lg)
                }
                threadEntriesSection(vm: vm)
              }
              .frame(minHeight: vm.isReply ? replyMinimumHeight(fallback: geometry.size.height) : nil,
                     alignment: .top)
            }
            .padding(.top, compactReply ? 0 : 8)
          }
          .coordinateSpace(name: Self.composerScrollCoordinateSpace)
          .accessibilityIdentifier("reply-composer-scroll")
          .onScrollGeometryChange(for: ComposerScrollViewportMetrics.self) { scrollGeometry in
            let top = scrollGeometry.contentInsets.top
            let bottom = scrollGeometry.containerSize.height - scrollGeometry.contentInsets.bottom
            return ComposerScrollViewportMetrics(
              visibleMinY: top,
              visibleMaxY: bottom,
              visibleHeight: max(0, bottom - top)
            )
          } action: { _, metrics in
            replyVisibleHeight = metrics.visibleHeight
            scrollVisibleMinY = metrics.visibleMinY
            scrollVisibleMaxY = metrics.visibleMaxY
          }
          .onScrollPhaseChange { _, phase in
            if phase == .tracking || phase == .interacting || phase == .decelerating {
              userScrolledReplyClaim = vm.editingClaim
            }
          }
          .task(id: initialPosition) {
            guard let uri = initialPosition.sourceURI, positionedReply != initialPosition,
                  userScrolledReplyClaim != vm.editingClaim else { return }
            await Task.yield()
            guard !Task.isCancelled, vm.parentPost?.uri.uriString() == uri,
                  initialPosition.claim == vm.editingClaim,
                  userScrolledReplyClaim != vm.editingClaim else { return }
            scrollToReplyEditor(proxy, vm: vm)
            positionedReply = initialPosition
          }
          .onChange(of: vm.currentThreadIndex) { _, _ in
            if vm.isThreadMode { scrollToReplyEditor(proxy, vm: vm) }
          }
          .onChange(of: attachmentSnapshot(vm: vm)) { previous, current in
            if let request = ComposerAttachmentScrollPolicy.scrollRequest(
              from: previous,
              to: current,
              nextRevision: attachmentScrollRevision + 1
            ) {
              attachmentScrollRevision = request.revision
              pendingAttachmentScroll = request
            }
          }
          .task(id: pendingAttachmentScroll) {
            guard let request = pendingAttachmentScroll else { return }
            // Let SwiftUI + UIKit commit the new media row height before scrolling it into view
            // above the software keyboard and composer accessory bar.
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, pendingAttachmentScroll == request else { return }
            let reveal = ComposerAttachmentScrollPolicy.revealAnchor(
              targetMinY: attachmentContainerFrame.minY,
              targetMaxY: attachmentContainerFrame.maxY,
              visibleMinY: scrollVisibleMinY,
              visibleMaxY: scrollVisibleMaxY
            )
            guard let reveal else { return }
            let anchor: UnitPoint = reveal == .top ? .top : .bottom
            Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
              proxy.scrollTo(request.verticalAnchor, anchor: anchor)
            }
          }
        }
      }
      .background(Color.systemBackground)
      .overlay {
        if showingPlusMenu {
          Button(action: closePlusMenu) {
            Color.black.opacity(0.12)
              .ignoresSafeArea()
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Dismiss menu")
        }
      }
      .safeAreaInset(edge: .bottom) {
        composerAccessoryStack(vm: vm)
      }
      .onChange(of: showingPlusMenu) { _, isOpen in
        #if os(iOS)
        if isOpen {
          vm.activeRichTextView?.resignFirstResponder()
        } else if !isPresentingFromPlusMenu {
          activeEditorFocusID = UUID()
        }
        #endif
      }
    )
  }

  private func usesCompactReplyLayout(vm: PostComposerViewModel) -> Bool {
    #if os(iOS)
    return vm.parentPost != nil && vSize == .compact
    #else
    return false
    #endif
  }

  private func replyMinimumHeight(fallback: CGFloat) -> CGFloat {
    replyVisibleHeight > 1 ? min(replyVisibleHeight, fallback) : fallback
  }

  private func scrollToReplyEditor(_ proxy: ScrollViewProxy, vm: PostComposerViewModel) {
    if vm.isThreadMode, vm.threadEntries.indices.contains(vm.currentThreadIndex) {
      proxy.scrollTo(vm.threadEntries[vm.currentThreadIndex].id, anchor: .top)
    } else {
      proxy.scrollTo("reply-editor", anchor: .top)
    }
  }

  func hasActiveAttachments(vm: PostComposerViewModel) -> Bool {
    !vm.mediaItems.isEmpty || vm.videoItem != nil || vm.selectedGif != nil || vm.pendingAudioURL != nil
  }

  func editorMinHeight(vm: PostComposerViewModel) -> CGFloat {
    ComposerAttachmentScrollPolicy.editorMinHeight(
      hasAttachments: hasActiveAttachments(vm: vm),
      isCompactReply: usesCompactReplyLayout(vm: vm)
    )
  }

  private func attachmentSnapshot(vm: PostComposerViewModel) -> ComposerAttachmentScrollPolicy.Snapshot {
    let activeEntryID = vm.isThreadMode && vm.threadEntries.indices.contains(vm.currentThreadIndex)
      ? vm.threadEntries[vm.currentThreadIndex].id
      : nil
    return ComposerAttachmentScrollPolicy.Snapshot(
      claimToken: vm.editingClaim?.token,
      isThreadMode: vm.isThreadMode,
      activeThreadEntryID: activeEntryID,
      imageCount: vm.mediaItems.count,
      latestImageID: vm.mediaItems.last?.id,
      videoItemID: vm.videoItem?.id,
      selectedGifID: vm.selectedGif?.id,
      pendingAudioURL: vm.pendingAudioURL
    )
  }

  /// @ mention suggestions sit on top of the accessory bar, so they stay just above the keyboard
  /// however long the text is or wherever the editor has scrolled.
  private func composerAccessoryStack(vm: PostComposerViewModel) -> some View {
    VStack(spacing: 0) {
      mentionSuggestionsSection(vm: vm)
      composerAccessoryControls(vm: vm)
    }
  }

  private func composerAccessoryControls(vm: PostComposerViewModel) -> some View {
    let compactReply = usesCompactReplyLayout(vm: vm)
    let layout = compactReply
      ? AnyLayout(HStackLayout(spacing: 8))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
    return layout {
      ComposerChipsStripLeaf(
        vm: vm,
        onRemoveTag: { tag in
          closePlusMenu()
          vm.outlineTags.removeAll { $0 == tag }
        },
        onToggleLanguage: { language in
          closePlusMenu()
          vm.toggleLanguage(language)
        },
        onApplySuggestedLanguage: {
          closePlusMenu()
          vm.applySuggestedLanguage()
        },
        onEditInteractionSettings: {
          closePlusMenu()
          showingThreadgate = true
        },
        onEditLabels: {
          closePlusMenu()
          showingLabelSelector = true
        }
      )
      .frame(maxWidth: compactReply ? .infinity : nil, alignment: .leading)

      ComposerAccessoryBarLeaf(
        vm: vm,
        isPlusMenuOpen: $showingPlusMenu,
        allowTenor: appState.appSettings.externalMediaConsent(for: .klipy) != .hide,
        isAddToThreadDisabled: hasPendingMediaIntent,
        languageValue: languageSummary(vm: vm),
        writingToolsEnabled: writingToolsEnabled(for: vm),
        onWritingTools: { mode in presentWritingTools(mode, vm: vm) },
        actions: ComposerBarActions(
          onPhotos: { presentPhotoPicker(vm: vm) },
          onVideo: { if vm.destination == .public { videoPickerVisible = true } },
          onGif: { if vm.destination == .public { showingGifPicker = true } },
          onAudio: {
            guard vm.destination == .public else { return }
            if vm.pendingAudioURL != nil { showingAudioVisualizerPreview = true }
            else { showingAudioRecorder = true }
          },
          onLink: { presentLinkCreation(vm: vm) },
          onThreadgate: { showingThreadgate = true },
          onLanguage: { showingLanguagePicker = true },
          onTags: { showingOutlineTagsEditor = true },
          onLabels: { showingLabelSelector = true },
          onAddToThread: {
            guard vm.allowsThreads else { return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
              if vm.isThreadMode {
                vm.addNewThreadEntry()
              } else {
                vm.enterThreadMode()
                vm.addNewThreadEntry()
              }
              activeEditorFocusID = UUID()
            }
          }
        )
      )
      .disabled(hasPendingMediaIntent)
      .fixedSize(horizontal: compactReply, vertical: compactReply)
    }
    .padding(.horizontal, 16)
    .padding(.top, compactReply ? 0 : 4)
    .padding(.bottom, compactReply ? 0 : 8)
  }

  private func languageSummary(vm: PostComposerViewModel) -> String {
    if vm.selectedLanguages.isEmpty {
      let code = locale.language.languageCode?.identifier ?? "en"
      return locale.localizedString(forLanguageCode: code) ?? code
    }

    return vm.selectedLanguages
      .map { ComposerChipsStrip.languageDisplayName($0, locale: locale) }
      .joined(separator: ", ")
  }

  private var isPresentingFromPlusMenu: Bool {
    photoPickerVisible || videoPickerVisible || showingGifPicker
      || showingAudioRecorder || showingLinkCreation || showingThreadgate
      || showingLanguagePicker || showingOutlineTagsEditor
      || showingLabelSelector || showingDrafts || showingAccountSwitcher
      || showingDismissAlert || activeWritingToolsRequest != nil
  }

  func writingToolsEnabled(for vm: PostComposerViewModel) -> Bool {
    ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: CopilotAvailability.isAvailable,
      isSettingEnabled: AskCatbirdSettings.shared.showComposerWritingTools,
      destination: vm.destination,
      accountDID: appState.userDID,
      isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent)
    )
  }

  func presentWritingTools(_ mode: ComposerWritingMode, vm: PostComposerViewModel) {
    guard writingToolsEnabled(for: vm) else { return }
    closePlusMenu()
    activeWritingToolsRequest = ComposerWritingToolsRequest(
      mode: mode,
      originalDraft: vm.postText,
      isPublicDestination: vm.destination == .public,
      expectedAccountDID: appState.userDID
    )
  }

  @ViewBuilder
  func composerOverflowWritingChips(vm: PostComposerViewModel) -> some View {
    ComposerOverflowWritingChipsLeaf(
      vm: vm,
      writingToolsEnabled: writingToolsEnabled(for: vm),
      onWritingTools: { mode in presentWritingTools(mode, vm: vm) }
    )
  }

  var hasPendingMediaIntent: Bool {
    photoPickerVisible || videoPickerVisible || showingGifPicker || showingAudioRecorder
      || showingAudioVisualizerPreview || !photoPickerItems.isEmpty || !videoPickerItems.isEmpty
      || pendingPasteCount > 0 || viewModel?.isPreparingPendingAudio == true
  }

  private func closePlusMenu() {
    guard showingPlusMenu else { return }
    withAnimation(ComposerAccessoryBar.menuAnimation(reduceMotion: reduceMotion)) {
      showingPlusMenu = false
    }
  }
  
  @ViewBuilder
  private func composerEditorSection(vm: PostComposerViewModel) -> some View {
    let avatarSize = usesCompactReplyLayout(vm: vm) ? DesignTokens.Size.avatarMD : Self.composerAvatarSize
    let minHeight = editorMinHeight(vm: vm)
    HStack(alignment: .top, spacing: 12) {
      // Tappable avatar that opens account switcher
      Button(action: {
        pcUIKitLogger.info("PostComposerViewUIKit: Avatar tapped - opening account switcher")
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
          size: avatarSize,
          avatarURL: appState.currentUserProfile?.finalAvatarURL()
        )
        .frame(width: avatarSize, height: avatarSize)
        .contentShape(Circle())
        .clipShape(Circle())
        .clipped()
        #else
        if let profile = appState.currentUserProfile, let avatarURL = profile.avatar {
          AsyncImage(url: URL(string: avatarURL.description)) { image in
            image.resizable().aspectRatio(contentMode: .fill)
          } placeholder: {
            Circle().fill(Color.systemGray5)
          }
          .frame(width: avatarSize, height: avatarSize)
          .clipShape(Circle())
        } else {
          Circle().fill(Color.systemGray5)
            .frame(width: avatarSize, height: avatarSize)
        }
        #endif
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Switch account")
      .accessibilityHint("Tap to switch between accounts")
      .disabled(hasPendingMediaIntent)
      
      RichEditorContainer(
        attributedText: Binding(
          get: { vm.richAttributedText },
          set: { vm.richAttributedText = $0 }
        ),
        linkFacets: $linkFacets,
        pendingSelectionRange: $pendingSelectionRange,
        placeholder: vm.isReply
          ? String(localized: "Write your reply…", comment: "Placeholder text when composing a reply")
          : String(localized: "What’s on your mind?", comment: "Placeholder text in the post composer"),
        onMediaPasted: { attachPastedImages($0, to: vm) },
        onGenmojiDetected: { emojis in
          pcUIKitLogger.info("PostComposerViewUIKit: Detected genmoji: \(emojis)")
        },
        onTextChanged: { attrString, cursorPos in
          vm.updateFromAttributedText(attrString, cursorPosition: cursorPos)
          vm.updateManualLinkFacets(from: linkFacets)
        },
        onLinkCreationRequested: { selectedText, range in
          pcUIKitLogger.info("PostComposerViewUIKit: Link creation requested - text: '\(selectedText)', range: \(range)")
          presentLinkCreation(vm: vm, suggestedRange: range)
        },
        // Avoid auto-focus on every attach to prevent keyboard reloads.
        focusOnAppear: false,
        focusActivationID: activeEditorFocusID,
        onPhotosAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Photos action triggered")
          presentPhotoPicker(vm: vm)
        },
        onVideoAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Video action triggered")
          videoPickerVisible = true 
        },
        onAudioAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Audio action triggered")
          if vm.pendingAudioURL != nil { showingAudioVisualizerPreview = true }
          else { showingAudioRecorder = true } 
        },
        onGifAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: GIF action triggered")
          showingGifPicker = true
        },
        onLabelsAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Labels action triggered")
          showingLabelSelector = true
        },
        onThreadgateAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Threadgate action triggered")
          showingThreadgate = true
        },
        onLanguageAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Language action triggered")
          showingLanguagePicker = true 
        },
        onThreadAction: { 
          guard !hasPendingMediaIntent else { return }
          pcUIKitLogger.info("PostComposerViewUIKit: Thread action triggered - isThreadMode: \(viewModel?.isThreadMode ?? false)")
          guard let vm = viewModel, vm.allowsThreads else { return }
          withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
            // Properly enter thread mode and add a new entry,
            // mirroring the legacy behavior.
            if vm.isThreadMode {
              pcUIKitLogger.debug("PostComposerViewUIKit: Adding new thread entry to existing thread")
              vm.addNewThreadEntry()
              activeEditorFocusID = UUID()
            } else {
              pcUIKitLogger.debug("PostComposerViewUIKit: Entering thread mode and adding first entry")
              vm.enterThreadMode()
              if vm.isThreadMode {
                vm.addNewThreadEntry()
                activeEditorFocusID = UUID()
              }
            }
          }
        },
        onLinkAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Link action triggered")
          presentLinkCreation(vm: vm)
        },
        		allowTenor: appState.appSettings.externalMediaConsent(for: .klipy) != .hide,
        minEditorHeight: minHeight,
        onTextViewCreated: { textView in
          pcUIKitLogger.debug("PostComposerViewUIKit: Text view created")
          #if os(iOS)
          vm.activeRichTextView = textView
          #endif
        }
      )
      .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
    }
    .padding(.horizontal, 16)
    .onAppear {
        pcUIKitLogger.debug("PostComposerViewUIKit: Rendering composer editor section")
    }
  }
  
  func startAutoSave() {
    autoSaveTask?.cancel()
    guard let vm = viewModel, let claim = vm.editingClaim else { return }
    autoSaveTask = Task { @MainActor in
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: 30_000_000_000)
        } catch {
          return
        }
        guard !Task.isCancelled, vm.ownsEditingDraft, vm.editingClaim == claim else { return }
        vm.saveDraftIfNeeded(claim: claim)
      }
    }
  }

  func hasContent(vm: PostComposerViewModel) -> Bool {
    return vm.hasMeaningfulDraftContent || hasPendingMediaIntent
  }
}
// MARK: - Isolated Keystroke Leaf Views (P175)

private struct ComposerScrollViewportMetrics: Equatable {
  let visibleMinY: CGFloat
  let visibleMaxY: CGFloat
  let visibleHeight: CGFloat
}

private struct ComposerPostToolbarButton: View {
  let vm: PostComposerViewModel
  let isSubmitting: Bool
  let hasPendingMediaIntent: Bool
  let action: () -> Void

  private var canSubmitPost: Bool {
    guard vm.canPostToDestination else { return false }
    return vm.submitValidationState.canSubmit && !isSubmitting && !hasPendingMediaIntent
  }

  var body: some View {
    #if compiler(>=6.2)
    if #available(iOS 26.0, macOS 26.0, *) {
      Button(action: action) {
        if isSubmitting {
          ProgressView()
            .progressViewStyle(.circular)
            .tint(.white)
        } else {
          Image(systemName: "arrow.up")
        }
      }
      .disabled(!canSubmitPost || isSubmitting)
      .opacity(isSubmitting ? 0.7 : 1)
      .buttonStyle(.glassProminent)
      .keyboardShortcut(.return, modifiers: .command)
      .accessibilityLabel(
        vm.isThreadMode
          ? Text("Post All", comment: "Accessibility label for button that publishes all posts in a thread")
          : Text(LocalizedStringResource("composer.publish.button", defaultValue: "Post", comment: "Button to publish a post (a verb, not the noun)."))
      )
    } else {
      Button(action: action) {
        if isSubmitting {
          ProgressView()
            .progressViewStyle(.circular)
            .tint(.white)
        } else {
          Image(systemName: "arrow.up")
        }
      }
      .disabled(!canSubmitPost || isSubmitting)
      .opacity(isSubmitting ? 0.7 : 1)
      .buttonStyle(.catbird(.primary, size: .md))
      .keyboardShortcut(.return, modifiers: .command)
      .accessibilityLabel(
        vm.isThreadMode
          ? Text("Post All", comment: "Accessibility label for button that publishes all posts in a thread")
          : Text(LocalizedStringResource("composer.publish.button", defaultValue: "Post", comment: "Button to publish a post (a verb, not the noun)."))
      )
    }
    #else
    Button(action: action) {
      if isSubmitting {
        ProgressView()
          .progressViewStyle(.circular)
          .tint(.white)
      } else {
        Image(systemName: "arrow.up")
      }
    }
    .disabled(!canSubmitPost || isSubmitting)
    .opacity(isSubmitting ? 0.7 : 1)
    .buttonStyle(.catbird(.primary, size: .md))
    .keyboardShortcut(.return, modifiers: .command)
    .accessibilityLabel(
      vm.isThreadMode
        ? Text("Post All", comment: "Accessibility label for button that publishes all posts in a thread")
        : Text(LocalizedStringResource("composer.publish.button", defaultValue: "Post", comment: "Button to publish a post (a verb, not the noun)."))
    )
    #endif
  }
}

private struct ComposerChipsStripLeaf: View {
  let vm: PostComposerViewModel
  let onRemoveTag: (String) -> Void
  let onToggleLanguage: (LanguageCodeContainer) -> Void
  let onApplySuggestedLanguage: () -> Void
  let onEditInteractionSettings: () -> Void
  let onEditLabels: () -> Void

  var body: some View {
    ComposerChipsStrip(
      outlineTags: vm.outlineTags,
      selectedLanguages: vm.selectedLanguages,
      selectedLabels: vm.selectedLabels,
      interactionSettings: vm.interactionSettings,
      suggestedLanguage: vm.suggestedLanguage,
      hasText: !vm.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      onRemoveTag: onRemoveTag,
      onToggleLanguage: onToggleLanguage,
      onApplySuggestedLanguage: onApplySuggestedLanguage,
      onEditInteractionSettings: onEditInteractionSettings,
      onEditLabels: onEditLabels,
      showsInteractionSettings: !vm.isReply
    )
  }
}

private struct ComposerOverflowWritingChipsLeaf: View {
  let vm: PostComposerViewModel
  let writingToolsEnabled: Bool
  let onWritingTools: (ComposerWritingMode) -> Void

  var body: some View {
    if ComposerWritingToolsEligibility.showsOverflowRescueChips(
      canUseTools: writingToolsEnabled,
      characterCount: vm.postText.count
    ) {
      FlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.xs) {
        CatbirdChip(title: "Tighten to 300", size: .sm) {
          onWritingTools(.tightenTo300)
        }
        if vm.allowsThreads {
          CatbirdChip(title: "Split into thread", size: .sm) {
            onWritingTools(.splitIntoThread)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("composer-writing-tools-overflow-chips")
    }
  }
}

private struct ComposerAccessoryBarLeaf: View {
  let vm: PostComposerViewModel
  @Binding var isPlusMenuOpen: Bool
  let allowTenor: Bool
  let isAddToThreadDisabled: Bool
  let languageValue: String
  let writingToolsEnabled: Bool
  let onWritingTools: (ComposerWritingMode) -> Void
  let actions: ComposerBarActions

  private var resolvedActions: ComposerBarActions {
    var enriched = actions
    guard writingToolsEnabled else { return enriched }
    let count = vm.postText.count
    if ComposerWritingToolsEligibility.canTighten(characterCount: count) {
      enriched.onTightenDraft = { onWritingTools(.tightenTo300) }
    }
    if ComposerWritingToolsEligibility.canSplitIntoThread(
      characterCount: count,
      allowsThreads: vm.allowsThreads
    ) {
      enriched.onSplitIntoThread = { onWritingTools(.splitIntoThread) }
    }
    if let selectedURL = vm.selectedEmbedURL,
       vm.urlCards[selectedURL] != nil,
       let parsed = URL(string: selectedURL),
       let validated = try? WebFetchURLPolicy.validate(parsed) {
      enriched.onSummarizeLink = { onWritingTools(.summarizeURL(validated)) }
    }
    return enriched
  }

  var body: some View {
    ComposerAccessoryBar(
      isPlusMenuOpen: $isPlusMenuOpen,
      characterCount: vm.postText.count,
      allowTenor: allowTenor,
      isAddToThreadDisabled: isAddToThreadDisabled || !vm.allowsThreads,
      arePhotosDisabled: !vm.canAddMoreMedia,
      isPublicMediaDisabled: vm.destination != .public,
      showsThreadgate: !vm.isReply,
      threadgateValue: vm.interactionSettings.summary,
      languageValue: languageValue,
      actions: resolvedActions
    )
  }
}
