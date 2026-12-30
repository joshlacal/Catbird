//
//  PostComposerViewUIKit.swift
//  Catbird
//
//  A SwiftUI composer that embeds a UIKit-based text editor (UITextView)
//  for rich text editing and link creation, while reusing the existing
//  PostComposerViewModel and infrastructure.
//

import AVFoundation
import Petrel
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import os
#if os(iOS)
  import UIKit
#endif

private let pcUIKitLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerUIKit")

struct PostComposerViewUIKit: View {
  static let composerAvatarSize = AvatarSize.xl
  static let composerScrollCoordinateSpace = "reply-composer-scroll-space"

  @Environment(\.dismiss) var dismiss
  @Environment(\.locale) var locale
  @Environment(\.undoManager) var undoManager
  @Environment(\.verticalSizeClass) private var vSize
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.catbirdTheme) var catbirdTheme
  
  // Store AppState reference locally to avoid global observation
  let appState: AppState
  let editingSession: SceneComposerEditingSession
  private let initialEditingClaim: ComposerDraftClaim?
  
  @State var viewModel: PostComposerViewModel?
  @State var revision: ComposerRevision?

  init(
    editing post: AppBskyFeedDefs.PostView, appState: AppState, editingSession: SceneComposerEditingSession,
    onSaved: @escaping (AppBskyFeedDefs.PostView) -> Void
  ) {
    self.init(appState: appState, editingSession: editingSession)
    _revision = State(initialValue: ComposerRevision(post: post, onSaved: onSaved))
  }

  private var hasRevisionChanges: Bool {
    guard let revision, let viewModel else { return false }
    return revision.hasChanges(in: viewModel)
  }

  private let initialParentPost: AppBskyFeedDefs.PostView?
  private let initialQuotedPost: AppBskyFeedDefs.PostView?
  private let initialDestination: CircleDestination
  private let initialTextParam: String?
  private let restoringDraftParam: PostComposerDraft?
  private let initialCapturedMediaParam: CapturedMedia?
  // Link creation state
  @State var linkSelection: ComposerLinkEdit.Selection?
  @State var pendingSelectionRange: NSRange? = nil

  // Submission
  @State var isSubmitting = false

  // Media pickers & sheets
  @State var photoPickerVisible = false
  @State var videoPickerVisible = false
  @State var activeCameraCaptureMode: CameraCaptureMode? = nil
  @State var pendingMediaReplacement: PendingMediaReplacement? = nil
  @State var pendingRemoveThreadIndex: Int? = nil
  @State var photoPickerItems: [PhotosPickerItem] = []
  @State var videoPickerItems: [PhotosPickerItem] = []
  @State var pendingPasteCount = 0
  @State var isImageDropTargeted = false
  @State var showingAudioRecorder = false
  @State var showingAudioVisualizerPreview = false
  @State var showingAccountSwitcher = false
  @State var inlineAccountPickerRequest: ComposerInlineAccountPickerRequest?
  @State var accountSwitchSnapshot: ComposerEditingSnapshot?
  @State private var initializationError: String?
  @State var showingLanguagePicker = false
  @State var showingDismissAlert = false
  @State var showingDrafts = false
  @State var showingGifPicker = false
  @State var showingThreadgate = false
  @State var showingLabelSelector = false
  @State var showingOutlineTagsEditor = false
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
  @State private var scrollVisibleHeight: CGFloat = 0
  @State var attachmentContainerFrame: CGRect = .zero
  // periphery:ignore - passed by binding to the reply source preview.
  @State private var replySourcePath = CatbirdNavigationPath()
  // periphery:ignore - passed by binding to the reply source preview.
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
            .onChange(of: vm.poll) {
              vm.saveDraftIfNeeded()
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
    .interactiveDismissDisabled(hasPendingMediaIntent || isSubmitting || hasRevisionChanges)
    .task {
      if let revision {
        guard viewModel == nil else { return }
        viewModel = revision.makeEditor(appState: appState)
        activeEditorFocusID = UUID()
        return
      }
      appState.composerDraftManager.ensureDraftsLoaded()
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
        pcUIKitLogger.error("Failed to start composer editing session: \(error.localizedDescription, privacy: .public)")
        initializationError = UserFacingError.message(
          for: error,
          action: String(localized: "open the composer", comment: "Action phrase when initializing the post composer fails")
        )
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

      if vm.isReply && vm.destination == .public {
        vm.runReplyPermissionPreflight()
      }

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
      guard revision == nil else { return }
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
  
  private var shouldShowDraftsButton: Bool {
    resolvedShouldShowDraftsButton
  }

  private var isEditingSavedDraft: Bool {
    editingSession.savedDraftID != nil
  }

  private var dismissDialogTitle: LocalizedStringResource {
    if revision != nil { return "Discard changes?" }
    return isEditingSavedDraft
      ? LocalizedStringResource("Close Saved Draft?", comment: "Confirmation dialog title when closing an open saved draft")
      : LocalizedStringResource("Discard Post?", comment: "Confirmation dialog title when discarding an unsaved post")
  }

  private var dismissDialogMessage: LocalizedStringResource {
    if revision != nil { return "The published post will stay as it is." }
    if isEditingSavedDraft {
      if appState.composerDraftManager.isDraftSyncEnabled {
        return LocalizedStringResource(
          "Saving updates this draft across your synced devices. Reverting keeps the previously saved draft. Deleting permanently removes it from this device and all synced devices.",
          comment: "Confirmation dialog message when closing a reopened saved draft with sync enabled"
        )
      }
      return LocalizedStringResource(
        "Saving updates this draft on this device. Reverting keeps the previously saved draft. Deleting permanently removes it from this device.",
        comment: "Confirmation dialog message when closing a reopened saved draft with sync disabled"
      )
    }
    return LocalizedStringResource(
      "You’ll lose your post if you discard now.",
      comment: "Confirmation dialog message when discarding an unsaved post"
    )
  }

  @ViewBuilder
  private func dismissDialogActions(vm: PostComposerViewModel) -> some View {
    if revision != nil {
      Button("Discard Changes", role: .destructive) {
        dismissReason = .discard
        dismiss()
      }
      Button("Keep Editing", role: .cancel) {}
    } else if isEditingSavedDraft {
      Button("Save Changes") {
        saveDraftAndDismiss(vm: vm)
      }
      .disabled(hasPendingMediaIntent || !hasContent(vm: vm))

      Button("Revert Changes") {
        revertSavedDraftAndDismiss(vm: vm)
      }

      Button("Delete Saved Draft", role: .destructive) {
        discardDraftAndDismiss(vm: vm)
      }

      Button("Keep Editing", role: .cancel) { }
    } else {
      Button("Save Draft") {
        saveDraftAndDismiss(vm: vm)
      }
      .disabled(hasPendingMediaIntent)

      Button("Discard", role: .destructive) {
        discardDraftAndDismiss(vm: vm)
      }

      Button("Keep Editing", role: .cancel) { }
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
              cancelAction(vm: vm)
            }) {
              Image(systemName: "xmark")
            }
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("composer-close")
            .confirmationDialog(
              dismissDialogTitle,
              isPresented: $showingDismissAlert,
              titleVisibility: .visible
            ) {
              dismissDialogActions(vm: vm)
            } message: {
              Text(dismissDialogMessage)
            }
          }

          if shouldShowDraftsButton {
            if #available(iOS 26.0, macOS 26.0, *) {
              ToolbarSpacer(.fixed, placement: .topBarLeading)
            }
            ToolbarItem(placement: .topBarLeading) {
              Button(action: {
                showingDrafts = true
              }) {
                Image(systemName: "doc.text")
              }
              .accessibilityLabel("Open Drafts")
              .accessibilityIdentifier("composer-drafts")
              .disabled(hasPendingMediaIntent)
              .help("Open saved drafts and queued posts")
              .nuxNudge(id: .draftsAnnouncement)
            }
          }

          // Trailing: Post button with glass effect
          ToolbarItem(placement: .primaryAction) {
              composerSubmitButton(vm: vm)
          }
        }
          .modifier(
            CatbirdRouteDestinationModifier(
              appState: appState,
              path: $replySourcePath,
              selectedTab: $replySourceSelectedTab
            )
          )
    }
    #else
    NavigationStack(path: $replySourcePath) {
      mainContent(vm: vm)
        .navigationTitle(getNavigationTitle(vm: vm))
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
              cancelAction(vm: vm)
            }
            .confirmationDialog(
              dismissDialogTitle,
              isPresented: $showingDismissAlert,
              titleVisibility: .visible
            ) {
              dismissDialogActions(vm: vm)
            } message: {
              Text(dismissDialogMessage)
            }
          }
          if shouldShowDraftsButton {
            ToolbarItem(placement: .automatic) {
              Button {
                showingDrafts = true
              } label: {
                Label("Drafts", systemImage: "doc.text")
              }
              .accessibilityLabel("Open Drafts")
              .accessibilityIdentifier("composer-drafts")
              .disabled(hasPendingMediaIntent)
              .help("Open saved drafts and queued posts")
            }
          }
          ToolbarItem(placement: .primaryAction) {
              composerSubmitButton(vm: vm)
          }
        }
          .modifier(
            CatbirdRouteDestinationModifier(
              appState: appState,
              path: $replySourcePath,
              selectedTab: $replySourceSelectedTab
            )
          )
    }
    #endif
  }
  
  private func getNavigationTitle(vm: PostComposerViewModel) -> LocalizedStringResource {
    if revision != nil { return "Edit post" }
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
                  ? AvatarSize.md : Self.composerAvatarSize
                ReplySourcePostView(post: parent, avatarSize: avatarSize, path: $replySourcePath)
                  .padding(.horizontal, Space.lg)
                  .padding(.bottom, Space.lg)
                  .background(alignment: .topLeading) {
                    Rectangle()
                      .fill(catbirdTheme.border(.prominent))
                      .frame(width: Space.hairline)
                      .padding(.top, avatarSize + Space.xs)
                      // Match the gap below the source avatar so the line stops short of the reply avatar.
                      .padding(.bottom, Space.xs)
                      .padding(.leading, Space.lg + (avatarSize - Space.hairline) / 2)
                      .allowsHitTesting(false)
                      .accessibilityHidden(true)
                  }
              } else if vm.isReply {
                ReplySourceUnavailableView(vm: vm)
              }
              if vm.offersNewPostForUnresolvedCircleReply {
                UnresolvedCircleReplyPrompt(vm: vm)
              }

              VStack(spacing: Space.lg) {
                if let revision {
                  composerEditorSection(vm: vm)
                    .id("reply-editor")
                    .disabled(!revision.readable || revision.unconfirmed)
                  revisionDetails(revision)
                    .disabled(!revision.readable || revision.unconfirmed)
                } else if !vm.isThreadMode {
                  if vm.poll == nil && vm.selectedTopic == nil
                    && (appState.circlesEnabled || vm.destination != .public || vm.unresolvedCircleAudience != nil)
                  {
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
                    .padding(.horizontal, Space.lg)
                  } else if vm.poll == nil && vm.selectedTopic == nil && appState.circleSetupOffered {
                    EnableCirclesButton()
                      .padding(.horizontal, Space.lg)
                  }
                  composerEditorSection(vm: vm)
                    .id("reply-editor")
                  if vm.isReply {
                    ComposerReplyPermissionBanner(
                      state: vm.replyPermissionState,
                      canSwitchAccount: vm.destination == .public
                        && MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts(),
                      onSwitchAccount: { openComposerAccountSwitcher(viewModel: vm) }
                    )
                    .padding(.horizontal, Space.screenMargin)
                  }
                  if vm.isEditingPollPost { ComposerPollEditor(editor: vm) }
                  mediaAttachmentsSection(vm: vm)
                    .id(ComposerAttachmentScrollPolicy.Anchor.singlePost)
                  metadataSection(vm: vm)
                  if let notice = vm.droppedLinkCardNotice {
                    Label(notice, systemImage: "link.badge.plus")
                      .appFont(AppTextRole.footnote)
                      .foregroundStyle(catbirdTheme.text(.secondary))
                      .frame(maxWidth: .infinity, alignment: .leading)
                      .padding(.horizontal, Space.lg)
                      .onAppear { vm.markDroppedLinkCardNoticeShown() }
                  }
                  submitValidationMessageView(vm: vm)
                    .padding(.horizontal, Space.lg)
                  composerOverflowWritingChips(vm: vm)
                    .padding(.horizontal, Space.lg)
                }
                if revision == nil { threadEntriesSection(vm: vm) }
              }
              .frame(minHeight: vm.isReply ? replyMinimumHeight(fallback: geometry.size.height) : nil,
                     alignment: .top)
            }
            .padding(.top, compactReply ? 0 : Space.sm)
          }
          .coordinateSpace(name: Self.composerScrollCoordinateSpace)
          .accessibilityIdentifier("reply-composer-scroll")
          .scrollDismissesKeyboard(vm.isEditingPollPost ? .interactively : .automatic)
          .onScrollGeometryChange(for: CGFloat.self) { scrollGeometry in
            // The named space starts below the toolbar. The container already excludes
            // the keyboard and accessory stack, so subtracting the insets here counts them twice.
            scrollGeometry.containerSize.height
          } action: { _, height in
            scrollVisibleHeight = height
          }
          .onScrollPhaseChange { _, phase in
            if phase == .tracking || phase == .interacting || phase == .decelerating {
              userScrolledReplyClaim = vm.editingClaim
              pendingAttachmentScroll = nil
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
          .onChange(of: attachmentSnapshot(vm: vm), updateAttachmentScroll)
          .task(id: measuredAttachmentReveal) {
            await scrollToAttachmentIfNeeded(proxy)
          }
          .task(id: pendingAttachmentScroll) {
            await expireAttachmentScroll()
          }
        }
      }
      .background(catbirdTheme.surface(.canvas))
      .overlay {
        if isImageDropTargeted {
          ComposerImageDropOverlay(
            canAddMoreMedia: vm.canAddMoreMedia,
            remainingSlots: max(0, vm.maxImagesAllowed - vm.mediaItems.count),
            maxImagesAllowed: vm.maxImagesAllowed,
            disabledReason: vm.photosDisabledReason
          )
        }
      }
      .catbirdAnimation(Motion.enter, value: isImageDropTargeted)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        composerAccessoryStack(vm: vm)
          .padding(.top, Space.xs)
          .background(
            vm.isEditingPollPost ? catbirdTheme.surface(.elevated) : catbirdTheme.surface(.canvas)
          )
          .overlay(alignment: .top) {
            Divider()
          }
      }
      .onDrop(
        of: revision == nil && !vm.isEditingPollPost ? [UTType.image, UTType.fileURL] : [],
        isTargeted: $isImageDropTargeted
      ) { providers in
        handleDroppedImageProviders(providers, to: vm)
      }
    )
  }

  private func updateAttachmentScroll(
    from previous: ComposerAttachmentScrollPolicy.Snapshot, to current: ComposerAttachmentScrollPolicy.Snapshot
  ) {
    // A removal or a change of draft or thread entry cancels the old request.
    pendingAttachmentScroll = ComposerAttachmentScrollPolicy.scrollRequest(
      from: previous, to: current, nextRevision: attachmentScrollRevision + 1)
    if let request = pendingAttachmentScroll { attachmentScrollRevision = request.revision }
    if !current.hasAttachments { attachmentContainerFrame = .zero }
  }

  private func expireAttachmentScroll() async {
    // Let the row and keyboard settle without pulling a later edit back to the preview.
    guard let request = pendingAttachmentScroll else { return }
    try? await Task.sleep(for: .seconds(2))
    guard !Task.isCancelled, pendingAttachmentScroll == request else { return }
    pendingAttachmentScroll = nil
  }

  private var measuredAttachmentReveal: ComposerAttachmentScrollPolicy.MeasuredReveal? {
    guard let request = pendingAttachmentScroll else { return nil }
    return .init(request: request, preview: attachmentContainerFrame, containerHeight: scrollVisibleHeight)
  }

  private func scrollToAttachmentIfNeeded(_ proxy: ScrollViewProxy) async {
    guard let reveal = measuredAttachmentReveal else { return }
    await Task.yield()
    guard !Task.isCancelled, measuredAttachmentReveal == reveal else { return }
    let anchor: UnitPoint = reveal.anchor == .top ? .top : .bottom
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion, reducedFallback: nil) {
      proxy.scrollTo(reveal.request.verticalAnchor, anchor: anchor)
    }
  }

  private func usesCompactReplyLayout(vm: PostComposerViewModel) -> Bool {
    #if os(iOS)
    return vm.parentPost != nil && vSize == .compact
    #else
    return false
    #endif
  }

  private func replyMinimumHeight(fallback: CGFloat) -> CGFloat {
    scrollVisibleHeight > 1 ? min(scrollVisibleHeight, fallback) : fallback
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
    let hasAttachments = vm.isEditingPollPost || hasActiveAttachments(vm: vm)
    let isCompactReply = usesCompactReplyLayout(vm: vm)
    return ComposerAttachmentScrollPolicy.editorMinHeight(
      hasAttachments: hasAttachments || dynamicTypeSize.isAccessibilitySize,
      isCompactReply: isCompactReply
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
      if let revision {
        revisionAccessory(revision, vm: vm)
          .disabled(!revision.readable || revision.unconfirmed)
      } else {
        if let undoState = vm.cleanedTrackingLinkUndo {
          CleanedTrackingLinkChipBar(
            undoState: undoState,
            onUndo: {
              if let restoredRange = vm.undoCleanedTrackingLink() {
                pendingSelectionRange = restoredRange
              }
            },
            onDismiss: {
              vm.dismissCleanedTrackingLinkUndo()
            }
          )
          .catbirdTransition(.move(edge: .bottom).combined(with: .opacity))
        }
        mentionSuggestionsSection(vm: vm)
        composerAccessoryControls(vm: vm)
      }
    }
    .catbirdAnimation(Motion.enter, value: vm.cleanedTrackingLinkUndo?.id)
  }

  private func composerAccessoryControls(vm: PostComposerViewModel) -> some View {
    let compactReply = usesCompactReplyLayout(vm: vm)
    let layout = compactReply
      ? AnyLayout(HStackLayout(spacing: Space.sm))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: Space.sm))
    return layout {
      ComposerChipsStripLeaf(
        vm: vm,
        onRemoveTag: { tag in
          vm.outlineTags.removeAll { $0 == tag }
        },
        onToggleLanguage: { language in
          vm.toggleLanguage(language)
        },
        onApplySuggestedLanguage: {
          vm.applySuggestedLanguage()
        },
        onEditInteractionSettings: {
          showingThreadgate = true
        },
        onEditLabels: {
          showingLabelSelector = true
        }
      )
      .frame(maxWidth: compactReply ? .infinity : nil, alignment: .leading)

      ComposerAccessoryBarLeaf(
        vm: vm,
        allowTenor: appState.appSettings.externalMediaConsent(for: .klipy) != .hide,
        isAddToThreadDisabled: hasPendingMediaIntent,
        isCompact: compactReply,
        languageValue: languageSummary(vm: vm),
        writingToolsEnabled: writingToolsEnabled(for: vm),
        onWritingTools: { mode in presentWritingTools(mode, vm: vm) },
        actions: ComposerBarActions(
          onPhotos: { presentPhotoPicker(vm: vm) },
          onTakePhoto: isCameraAvailable ? { presentCameraCapture(.photo, vm: vm) } : nil,
          onRecordVideo: isCameraAvailable ? { presentCameraCapture(.video, vm: vm) } : nil,
          onCamera: isCameraAvailable ? { mode in presentCameraCapture(mode, vm: vm) } : nil,
          onVideo: { requestSingleMediaAction(.video, vm: vm) },
          onGif: { requestSingleMediaAction(.gif, vm: vm) },
          onAudio: { requestSingleMediaAction(.audio, vm: vm) },
          onLink: { presentLinkCreation(vm: vm) },
          onThreadgate: { showingThreadgate = true },
          onLanguage: { showingLanguagePicker = true },
          onTags: { showingOutlineTagsEditor = true },
          onLabels: { showingLabelSelector = true },
          onAddToThread: { addToThread(vm) }
        )
      )
      .disabled(hasPendingMediaIntent)
      .fixedSize(horizontal: compactReply, vertical: compactReply)
    }
    .padding(.horizontal, Space.lg)
    .padding(.top, compactReply ? 0 : Space.xs)
    .padding(.bottom, compactReply ? 0 : Space.sm)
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

  private var isCameraAvailable: Bool {
    #if os(iOS)
    UIImagePickerController.isSourceTypeAvailable(.camera)
    #else
    false
    #endif
  }

  func writingToolsEnabled(for vm: PostComposerViewModel) -> Bool {
    ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: CopilotAvailability.isAvailable,
      isSettingEnabled: AskCatbirdSettings.shared.showComposerWritingTools(for: appState.userDID),
      destination: vm.destination,
      accountDID: appState.userDID,
      isAccountSwitchSuspended: appState.isAccountSwitchSuspended,
      allowsGeneralContent: appState.ageAccess.allows(.generalContent)
    )
  }

  func presentWritingTools(_ mode: ComposerWritingMode, vm: PostComposerViewModel) {
    guard writingToolsEnabled(for: vm) else { return }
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
    photoPickerVisible || videoPickerVisible || activeCameraCaptureMode != nil || showingGifPicker
      || showingAudioRecorder || showingAudioVisualizerPreview
      || !photoPickerItems.isEmpty || !videoPickerItems.isEmpty
      || pendingPasteCount > 0 || viewModel?.isPreparingPendingAudio == true
  }
  
  @ViewBuilder
  func composerAvatarButton(vm: PostComposerViewModel, size: CGFloat) -> some View {
    let activeAccount = vm.activePostingAccount
    Button(action: {
      pcUIKitLogger.info("PostComposerViewUIKit: Avatar tapped - opening account switcher")
      openComposerAccountSwitcher(viewModel: vm)
    }) {
      ZStack(alignment: .bottomTrailing) {
        CatbirdAvatar(
          url: activeAccount.avatarURL,
          displayName: activeAccount.displayName,
          handle: activeAccount.handle,
          size: size,
          shape: .circle,
          did: activeAccount.did,
          labels: vm.isPostingAsAlternateAccount ? nil : appState.currentUserProfile?.labels
        )
        .contentShape(Circle())

        Image(systemName: "arrow.up.arrow.down.circle.fill")
          .symbolRenderingMode(.palette)
          .foregroundStyle(catbirdTheme.text(.primary), catbirdTheme.surface(.elevated))
          .catbirdSymbol(.inline, weight: .semibold)
          .offset(x: Space.hairline, y: Space.hairline)
          .accessibilityHidden(true)
      }
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Switch account")
    .accessibilityHint("Tap to switch between accounts")
    .disabled(hasPendingMediaIntent)
  }

  @ViewBuilder
  private func composerEditorSection(vm: PostComposerViewModel) -> some View {
    let avatarSize = usesCompactReplyLayout(vm: vm) ? AvatarSize.md : Self.composerAvatarSize
    let minHeight = editorMinHeight(vm: vm)
    let canSwitchAccount =
      revision == nil && vm.destination == .public
      && MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts()
    VStack(alignment: .leading, spacing: Space.sm) {
      if revision == nil && (vm.isReply || canSwitchAccount) {
        ComposerPostingAccountPill(
          account: vm.activePostingAccount,
          isReply: vm.isReply,
          canSwitchInPlace: canSwitchAccount,
          isDisabled: hasPendingMediaIntent || isSubmitting
        ) {
          openComposerAccountSwitcher(viewModel: vm)
        }
      }

      HStack(alignment: .top, spacing: Space.md) {
        if let revision {
          CatbirdAvatar(
            url: revision.post.author.finalAvatarURL(), displayName: revision.post.author.displayName,
            handle: revision.post.author.handle.description, size: avatarSize, shape: .circle,
            did: appState.userDID, labels: revision.post.author.labels)
        } else {
          composerAvatarButton(vm: vm, size: avatarSize)
        }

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
          placeholder: vm.isReply
            ? String(localized: "Write your reply…", comment: "Placeholder text when composing a reply")
            : String(localized: "What’s on your mind?", comment: "Placeholder text in the post composer"),
          onMediaPasted: { if revision == nil { attachPastedImages($0, to: vm) } },
          onGenmojiDetected: { emojis in
            pcUIKitLogger.info("PostComposerViewUIKit: Detected genmoji: \(emojis)")
          },
          onTextChanged: { attrString, cursorPos in
            if let revision {
              revision.updateText(attrString, in: vm)
              return
            }
            vm.updateFromAttributedText(attrString, cursorPosition: cursorPos)
            vm.updateManualLinkFacets(from: vm.activeLinkFacets)
          },
          onLinkCreationRequested: { selectedText, range in
            pcUIKitLogger.info(
              "PostComposerViewUIKit: Link creation requested - text: '\(selectedText)', range: \(range)"
            )
            presentLinkCreation(vm: vm, suggestedRange: range)
          },
          onTrackingLinkStripped: trackingLinkStrippedHandler(for: vm),
        // Avoid auto-focus on every attach to prevent keyboard reloads.
        focusOnAppear: false,
        focusActivationID: vm.isEditingPollPost ? nil : activeEditorFocusID,
        onPhotosAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Photos action triggered")
          presentPhotoPicker(vm: vm)
        },
        onVideoAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Video action triggered")
          requestSingleMediaAction(.video, vm: vm)
        },
        onAudioAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Audio action triggered")
          requestSingleMediaAction(.audio, vm: vm)
        },
        onGifAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: GIF action triggered")
          requestSingleMediaAction(.gif, vm: vm)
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
          if let vm = viewModel { addToThread(vm) }
        },
        onLinkAction: { 
          pcUIKitLogger.info("PostComposerViewUIKit: Link action triggered")
          presentLinkCreation(vm: vm)
        },
        		allowTenor: appState.appSettings.externalMediaConsent(for: .klipy) != .hide,
        textOnly: revision != nil,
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
    }
    .padding(.horizontal, Space.screenMargin)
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
struct ComposerPostToolbarButton: View {
  @Environment(\.catbirdTheme) private var theme
  let vm: PostComposerViewModel
  let isSubmitting: Bool
  let hasPendingMediaIntent: Bool
  let action: () -> Void

  private var canSubmitPost: Bool {
    guard vm.canPostToDestination else { return false }
    return vm.canSubmitPost && !isSubmitting && !hasPendingMediaIntent
  }

  var body: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      Button(action: action) {
        if isSubmitting {
          ProgressView()
            .progressViewStyle(.circular)
            .tint(theme.onAccent)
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
            .tint(theme.onAccent)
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
      showsInteractionSettings: true,
      canEditThreadgate: !vm.isReply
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
  let allowTenor: Bool
  let isAddToThreadDisabled: Bool
  let isCompact: Bool
  let languageValue: String
  let writingToolsEnabled: Bool
  let onWritingTools: (ComposerWritingMode) -> Void
  let actions: ComposerBarActions

  private var interactionSummaryValue: String {
    if vm.isReply {
      return vm.interactionSettings.allowQuotes
        ? String(localized: "Quotes allowed", comment: "Summary value on reply composer when quoting is allowed")
        : String(localized: "No quotes", comment: "Summary value on reply composer when quoting is disabled")
    }
    return vm.interactionSettings.summary
  }

  private var resolvedActions: ComposerBarActions {
    var enriched = actions
    if vm.canAttachPoll && !isAddToThreadDisabled {
      enriched.onPoll = {
        guard vm.canAttachPoll, !isAddToThreadDisabled else { return }
        vm.poll = CatbirdPollDraft()
      }
    }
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
      characterCount: vm.postText.count,
      allowTenor: allowTenor,
      isAddToThreadDisabled: isAddToThreadDisabled || !vm.allowsThreads,
      arePhotosDisabled: !vm.canAddMoreMedia,
      isPublicMediaDisabled: vm.destination != .public,
      showsThreadgate: true,
      isThreadMode: vm.isThreadMode,
      isReply: vm.isReply,
      isCompact: isCompact,
      photosDisabledReason: vm.photosDisabledReason,
      videoDisabledReason: vm.incompatibleSingleMediaReason(
        for: String(localized: "video", comment: "Media noun used in disabled composer menu reason")
      ),
      gifDisabledReason: vm.incompatibleSingleMediaReason(
        for: String(localized: "GIF", comment: "Media noun used in disabled composer menu reason")
      ),
      audioDisabledReason: vm.pendingAudioURL != nil
        ? nil
        : vm.incompatibleSingleMediaReason(
          for: String(localized: "audio", comment: "Media noun used in disabled composer menu reason")
        ),
      threadgateValue: interactionSummaryValue,
      languageValue: languageValue,
      actions: resolvedActions
    )
  }
}
