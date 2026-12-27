import ImageIO
import Observation
import OSLog
import SwiftUI

/// Sheet for browsing, restoring, and deleting saved post drafts.
struct DraftsListView: View {
  let appState: AppState
  var editingSession: SceneComposerEditingSession? = nil
  var outbox: ComposerOutbox = .shared
  var onResumeMinimized: (() -> Void)? = nil
  var onSelectDraft: ((DraftPostViewModel) -> Void)?

  init(
    appState: AppState,
    editingSession: SceneComposerEditingSession? = nil,
    outbox: ComposerOutbox = .shared,
    onResumeMinimized: (() -> Void)? = nil,
    onSelectDraft: ((DraftPostViewModel) -> Void)? = nil
  ) {
    self.appState = appState
    self.editingSession = editingSession
    self.outbox = outbox
    self.onResumeMinimized = onResumeMinimized
    self.onSelectDraft = onSelectDraft
  }

  static func shouldShowEmptyState(
    savedDraftsCount: Int,
    hasMinimizedDraft: Bool,
    hasPendingOutboxItems: Bool
  ) -> Bool {
    savedDraftsCount == 0 && !hasMinimizedDraft && !hasPendingOutboxItems
  }

  var body: some View {
    DraftsListContent(
      appState: appState,
      editingSession: editingSession,
      outbox: outbox,
      onResumeMinimized: onResumeMinimized,
      onSelectDraft: onSelectDraft
    )
    .applyTheme(appState.themeManager)
  }
}

/// Presentation state derived from a `ComposerOutboxItem` for `OutboxItemRow`.
struct OutboxItemPresentation: Equatable, Sendable {
  let statusTitle: String
  let statusSystemImage: String
  let statusTone: CatbirdTone
  let areControlsDisabled: Bool
  let pausedErrorMessage: String?
  let photoCount: Int
  let hasVideo: Bool
  let hasGif: Bool

  init(item: ComposerOutboxItem) {
    switch item.status {
    case .pending:
      self.statusTitle = String(
        localized: "Waiting to send",
        comment: "Status badge on a queued outbox item waiting for network or retry."
      )
      self.statusSystemImage = "clock"
      self.statusTone = .info
    case .sending:
      self.statusTitle = String(
        localized: "Sending…",
        comment: "Status badge on a queued outbox item currently being published."
      )
      self.statusSystemImage = "arrow.up.circle"
      self.statusTone = .accent
    case .paused:
      self.statusTitle = String(
        localized: "Paused",
        comment: "Status badge on a queued outbox item paused after errors."
      )
      self.statusSystemImage = "pause.circle"
      self.statusTone = .warning
    }

    self.areControlsDisabled = item.status == .sending
    if item.status == .paused, let error = item.lastErrorMessage, !error.isEmpty {
      self.pausedErrorMessage = error
    } else {
      self.pausedErrorMessage = nil
    }

    self.photoCount =
      item.draft.mediaItems.count
      + item.draft.threadEntries.reduce(0) { $0 + $1.mediaItems.count }
    self.hasVideo =
      item.draft.videoItem != nil
      || item.draft.threadEntries.contains(where: { $0.videoItem != nil })
    self.hasGif =
      item.draft.selectedGif != nil
      || item.draft.threadEntries.contains(where: { $0.selectedGif != nil })
  }

  static func showsRetryAll(for itemCount: Int) -> Bool {
    itemCount >= 2
  }
}

private struct DraftsListContent: SettingsFormContent {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  let appState: AppState
  let editingSession: SceneComposerEditingSession?
  let outbox: ComposerOutbox
  let onResumeMinimized: (() -> Void)?

  @State private var isLoading = true
  @State private var isSyncing = false
  @State private var syncEnabled = false
  @State private var draftToDelete: DraftPostViewModel?
  @State private var draftWithUnavailableMedia: DraftPostViewModel?
  @State private var confirmsSync = false
  @State private var confirmsDiscardMinimized = false
  @State private var draftToCopy: DraftPostViewModel?
  @State private var outboxItemToDiscard: ComposerOutboxItem?

  var onSelectDraft: ((DraftPostViewModel) -> Void)?

  private var activeSession: SceneComposerEditingSession? {
    editingSession ?? sceneContext?.composerEditingSession
  }

  private var minimizedDraft: PostComposerDraft? {
    guard let session = activeSession, session.hasMinimizedDraft else { return nil }
    return session.currentDraft
  }

  private var minimizedSavedDraftID: UUID? {
    guard let session = activeSession, session.hasMinimizedDraft else { return nil }
    return session.savedDraftID
  }

  private var drafts: [DraftPostViewModel] {
    appState.composerDraftManager.savedDrafts
  }

  private var displayedSavedDrafts: [DraftPostViewModel] {
    if let minimizedSavedDraftID {
      return drafts.filter { $0.id != minimizedSavedDraftID }
    }
    return drafts
  }

  private var outboxItems: [ComposerOutboxItem] {
    outbox.items(for: appState.userDID)
  }

  private var isSyncEnabled: Bool {
    syncEnabled || appState.composerDraftManager.isDraftSyncEnabled
  }

  private var syncIssue: String? {
    appState.composerDraftManager.draftSyncIssue
  }

  var body: some View {
    NavigationStack {
      Group {
        if isLoading {
          ProgressView()
            .controlSize(.large)
        } else if DraftsListView.shouldShowEmptyState(
          savedDraftsCount: displayedSavedDrafts.count,
          hasMinimizedDraft: minimizedDraft != nil,
          hasPendingOutboxItems: outbox.hasPendingItems(for: appState.userDID)
        ) {
          emptyState
        } else {
          draftsList
        }
      }
      .navigationTitle("Drafts")
      .modifier(DraftsNavigationChromeModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close") {
            dismiss()
          }
        }
        ToolbarItem(placement: .primaryAction) {
          syncToolbarControl
        }
      }
      .confirmationDialog(
        "Delete Draft?",
        isPresented: Binding(
          get: { draftToDelete != nil },
          set: { if !$0 { draftToDelete = nil } }
        ),
        titleVisibility: .visible,
        presenting: draftToDelete
      ) { draft in
        Button("Delete Draft", role: .destructive) {
          deleteDraft(draft)
        }
        Button("Cancel", role: .cancel) {}
      } message: { draft in
        if draft.remoteId != nil {
          Text("This draft will be removed from all your devices.")
        } else {
          Text("This draft will be removed from this device.")
        }
      }
      .confirmationDialog(
        minimizedSavedDraftID != nil ? "Delete Saved Draft?" : "Discard Minimized Draft?",
        isPresented: $confirmsDiscardMinimized,
        titleVisibility: .visible
      ) {
        if minimizedSavedDraftID != nil {
          Button("Revert Changes") {
            revertMinimizedDraft()
          }
          Button("Delete Saved Draft", role: .destructive) {
            discardMinimizedDraft()
          }
        } else {
          Button("Save to Drafts") {
            saveMinimizedToDrafts()
          }
          Button("Discard Draft", role: .destructive) {
            discardMinimizedDraft()
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        if minimizedSavedDraftID != nil {
          if isSyncEnabled {
            Text("Deleting removes this saved draft from this device and all synced devices. Revert Changes keeps the saved draft intact.")
          } else {
            Text("Deleting removes this saved draft from this device. Revert Changes keeps the saved draft intact.")
          }
        } else {
          Text("This minimized post hasn’t been saved to Drafts yet.")
        }
      }
      .confirmationDialog(
        "Save a new copy to Bluesky?",
        isPresented: Binding(get: { draftToCopy != nil }, set: { if !$0 { draftToCopy = nil } }),
        titleVisibility: .visible,
        presenting: draftToCopy
      ) { draft in
        Button("Save New Copy") {
          Task { await appState.composerDraftManager.saveRecoveryCopyToBluesky(draft) }
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("The original will stay on this device. If a previous save reached Bluesky, this may create a duplicate. Media from another app cannot be included in the new copy.")
      }
      .confirmationDialog("Sync saved drafts with Bluesky?", isPresented: $confirmsSync, titleVisibility: .visible) {
        Button("Sync with Bluesky") {
          Task {
            isSyncing = true
            await appState.composerDraftManager.enableDraftSync()
            syncEnabled = appState.composerDraftManager.isDraftSyncEnabled
            isSyncing = false
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Catbird will first download your Bluesky drafts, then sync supported saved drafts for the active account. Existing drafts stay recoverable on this device. Photos and videos remain in the app where they were added.")
      }
      .confirmationDialog(
        "Media Unavailable in Catbird",
        isPresented: Binding(get: { draftWithUnavailableMedia != nil }, set: { if !$0 { draftWithUnavailableMedia = nil } }),
        titleVisibility: .visible,
        presenting: draftWithUnavailableMedia
      ) { draft in
        Button("Open Without Media") { onSelectDraft?(draft) }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("You can edit the text here. The original photos and videos stay attached to the Bluesky draft, but cannot be included if you publish from Catbird. Open the originating app to publish with that media.")
      }
      .confirmationDialog(
        ComposerOutboxDiscardCopy.title,
        isPresented: Binding(
          get: { outboxItemToDiscard != nil },
          set: { if !$0 { outboxItemToDiscard = nil } }
        ),
        titleVisibility: .visible,
        presenting: outboxItemToDiscard
      ) { item in
        Button(ComposerOutboxDiscardCopy.confirmButtonTitle, role: .destructive) {
          outbox.discard(id: item.id, appState: appState)
          outboxItemToDiscard = nil
        }
        Button(ComposerOutboxDiscardCopy.cancelButtonTitle, role: .cancel) {}
      } message: { item in
        Text(ComposerOutboxDiscardCopy.message(for: item))
      }
      .task(id: appState.userDID) {
        syncEnabled = appState.composerDraftManager.isDraftSyncEnabled
        await loadDrafts()
      }
      .refreshable {
        await loadDrafts()
      }
    }
  }

  @ViewBuilder
  private var syncToolbarControl: some View {
    if isSyncing {
      ProgressView()
        .controlSize(.small)
        .accessibilityLabel("Syncing drafts")
    } else {
      Menu {
        Section {
          Text(
            isSyncEnabled
              ? (syncIssue ?? String(localized: "Bluesky draft sync is on", comment: "Menu status label when draft sync is active"))
              : String(localized: "Bluesky draft sync is off", comment: "Menu status label when draft sync is disabled")
          )
        }
        if isSyncEnabled {
          Button {
            Task { await syncNow() }
          } label: {
            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
          }
          Button(role: .destructive) {
            ExperimentalSettings.shared.draftSyncEnabled = false
            syncEnabled = false
          } label: {
            Label("Turn Off Draft Sync", systemImage: "icloud.slash")
          }
        } else {
          Button {
            confirmsSync = true
          } label: {
            Label("Turn On Draft Sync…", systemImage: "icloud.and.arrow.up")
          }
        }
      } label: {
        Image(systemName: syncMenuIcon)
      }
      .accessibilityLabel(
        isSyncEnabled
          ? Text("Draft sync settings, sync on", comment: "Accessibility label for draft sync toolbar menu when sync is enabled")
          : Text("Draft sync settings, sync off", comment: "Accessibility label for draft sync toolbar menu when sync is disabled")
      )
    }
  }

  private var syncMenuIcon: String {
    if !isSyncEnabled {
      return "icloud.slash"
    }
    return syncIssue != nil ? "exclamationmark.icloud" : "checkmark.icloud"
  }

  @ViewBuilder
  private var emptyState: some View {
    if isSyncEnabled && syncIssue != nil {
      VStack(spacing: Space.lg) {
        ContentUnavailableView {
          Label("No Drafts", systemImage: "square.and.pencil")
        } description: {
          Text("When you save a post for later, it will appear here.")
        }
        emptySyncStatus
          .padding(.horizontal, Space.screenMargin)
      }
    } else {
      CatbirdEmptyState(
        "Nothing Drafted Yet",
        message: "Save a post for later and it will wait for you here.",
        mood: .neutral
      ) {
        emptySyncStatus
      }
    }
  }

  private var draftsList: some View {
    List {
      if let minimizedDraft {
        Section {
          Button {
            resumeMinimizedDraft()
          } label: {
            MinimizedDraftRow(
              draft: minimizedDraft,
              isEditingSavedDraft: minimizedSavedDraftID != nil
            )
          }
          .buttonStyle(.plain)
          .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
              confirmsDiscardMinimized = true
            } label: {
              Label(
                minimizedSavedDraftID != nil ? "Remove" : "Discard",
                systemImage: "trash"
              )
            }
            if minimizedSavedDraftID == nil {
              Button {
                saveMinimizedToDrafts()
              } label: {
                Label("Save", systemImage: "tray.and.arrow.down")
              }
              .tint(theme.accentChrome)
            }
          }
          .contextMenu {
            Button {
              resumeMinimizedDraft()
            } label: {
              Label("Resume Editing", systemImage: "square.and.pencil")
            }
            Button {
              saveMinimizedToDrafts()
            } label: {
              Label(
                minimizedSavedDraftID != nil ? "Save Changes" : "Save to Drafts",
                systemImage: "tray.and.arrow.down"
              )
            }
            if minimizedSavedDraftID != nil {
              Button {
                revertMinimizedDraft()
              } label: {
                Label("Revert Changes", systemImage: "arrow.uturn.backward")
              }
            }
            Button(role: .destructive) {
              confirmsDiscardMinimized = true
            } label: {
              Label(
                minimizedSavedDraftID != nil ? "Delete Saved Draft" : "Discard Draft",
                systemImage: "trash"
              )
            }
          }
        } header: {
          Text("In Progress")
        } footer: {
          Text(
            minimizedSavedDraftID != nil
              ? "Minimized in the composer. Tap to resume, or swipe to save, revert, or delete."
              : "Minimized in the composer on this device. Save it to keep it in your Drafts library."
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.tertiary))
        }
      }

      if !outboxItems.isEmpty {
        Section {
          ForEach(outboxItems) { item in
            OutboxItemRow(
              item: item,
              onRetry: { retryOutboxItem(item) },
              onEdit: { editOutboxItem(item) },
              onDiscard: { outboxItemToDiscard = item }
            )
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
              dimensions[.leading]
            }
          }
        } header: {
          HStack(spacing: Space.sm) {
            Text("Outbox")
            Spacer(minLength: 0)
            if OutboxItemPresentation.showsRetryAll(for: outboxItems.count) {
              Button {
                retryAllOutboxItems()
              } label: {
                Text(
                  String(
                    localized: "Retry All",
                    comment: "Button in the Drafts Outbox header to retry all queued posts."
                  )
                )
                .appFont(AppTextRole.subheadline.weight(.semibold))
              }
              .buttonStyle(.plain)
              .foregroundStyle(theme.accentText)
              .frame(minHeight: ControlHeight.minHitTarget)
              .disabled(outboxItems.allSatisfy { $0.status == .sending })
              .textCase(nil)
              .accessibilityLabel(
                String(
                  localized: "Retry all queued posts",
                  comment: "Accessibility label for the Drafts Outbox Retry All button."
                )
              )
              .accessibilityHint(
                String(
                  localized: "Retries sending every queued post in the outbox.",
                  comment: "Accessibility hint for the Drafts Outbox Retry All button."
                )
              )
            }
          }
        } footer: {
          Text("Queued posts send automatically when your connection returns.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.tertiary))
        }
      }

      if !isSyncEnabled {
        Section {
          Button {
            confirmsSync = true
          } label: {
            HStack(spacing: Space.sm) {
              Image(systemName: "icloud.and.arrow.up")
                .catbirdSymbol(.compact)
              Text("Sync with Bluesky")
                .appFont(AppTextRole.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
              Spacer(minLength: 0)
            }
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.minHitTarget)
          }
        }
      } else if let issue = syncIssue {
        Section {
          CatbirdNotice(
            tone: .warning,
            message: Text(issue),
            actionTitle: Text("Retry"),
            action: {
              Task { await loadDrafts() }
            }
          )
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
        }
      }

      if !displayedSavedDrafts.isEmpty {
        Section {
          ForEach(displayedSavedDrafts) { draft in
            Button {
              selectDraft(draft)
            } label: {
              DraftRow(
                draft: draft,
                isSyncEnabled: isSyncEnabled,
                isCurrentlyOpen: activeSession?.savedDraftID == draft.id && activeSession?.isMinimized == false
              )
            }
            .buttonStyle(.plain)
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
              dimensions[.leading]
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              Button(role: .destructive) {
                draftToDelete = draft
              } label: {
                Label("Delete", systemImage: "trash")
              }
            }
            .contextMenu {
              if draft.canSyncToBluesky,
                 draft.recoveryReason != nil || draft.syncIssue != nil || draft.isLocalOnly {
                Button("Save New Copy to Bluesky", systemImage: "icloud.and.arrow.up") {
                  draftToCopy = draft
                }
                .disabled(!isSyncEnabled)
              }
              Button {
                selectDraft(draft)
              } label: {
                Label("Open in Composer", systemImage: "square.and.pencil")
              }
              Button(role: .destructive) {
                draftToDelete = draft
              } label: {
                Label("Delete", systemImage: "trash")
              }
            }
          }
        } header: {
          if minimizedDraft != nil || !outboxItems.isEmpty {
            Text("Saved Drafts")
          }
        } footer: {
          if isSyncEnabled {
            Text("Drafts sync with your Bluesky account. Photos and videos stay in the app and installation where they were added, even on the same phone.")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.tertiary))
          }
        }
      }
    }
    .modifier(DraftsListStyleModifier())
  }

  @ViewBuilder
  private var emptySyncStatus: some View {
    if isSyncEnabled {
      if let issue = syncIssue {
        CatbirdNotice(
          tone: .warning,
          message: Text(issue),
          actionTitle: Text("Retry"),
          action: {
            Task { await loadDrafts() }
          }
        )
      } else {
        HStack(spacing: Space.xs) {
          Image(systemName: "icloud")
            .catbirdSymbol(.inline)
          Text("Bluesky draft sync is on")
            .appFont(AppTextRole.footnote)
        }
        .foregroundStyle(theme.text(.secondary))
      }
    } else {
      Button {
        confirmsSync = true
      } label: {
        Label("Sync with Bluesky", systemImage: "icloud.and.arrow.up")
      }
      .buttonStyle(.catbird(.tonal, size: .md))
    }
  }

  private func selectDraft(_ draft: DraftPostViewModel) {
    if draft.remoteMediaDeviceName != nil {
      draftWithUnavailableMedia = draft
    } else {
      onSelectDraft?(draft)
    }
  }

  private func resumeMinimizedDraft() {
    if let onResumeMinimized {
      onResumeMinimized()
      dismiss()
      return
    }
    guard let session = activeSession, let claim = session.activeClaim, let sceneContext else {
      dismiss()
      return
    }
    dismiss()
    Task { @MainActor in
      // Allow the Drafts sheet dismissal to finish before presenting the composer.
      try? await Task.sleep(for: .milliseconds(250))
      guard session.isCurrent(claim) else { return }
      sceneContext.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
    }
  }

  private func saveMinimizedToDrafts() {
    guard let session = activeSession, let snapshot = session.snapshot() else { return }
    do {
      _ = try session.stash(snapshot)
    } catch {
      Logger(subsystem: "blue.catbird", category: "DraftsList")
        .error("Failed to save minimized draft: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "save this draft", comment: "Action phrase when saving a minimized draft fails")
      ) {
        appState.toastManager.show(
          ToastItem(message: message, icon: "exclamationmark.triangle.fill")
        )
      }
    }
  }

  private func revertMinimizedDraft() {
    guard let session = activeSession, let claim = session.activeClaim else { return }
    _ = session.revert(claim: claim)
  }

  private func discardMinimizedDraft() {
    guard let session = activeSession, let claim = session.activeClaim else { return }
    _ = session.discard(claim: claim)
  }

  @MainActor
  private func syncNow() async {
    guard appState.composerDraftManager.isDraftSyncEnabled else { return }
    isSyncing = true
    defer { isSyncing = false }
    await appState.composerDraftManager.performRemoteSync()
  }

  @MainActor
  private func loadDrafts() async {
    await appState.composerDraftManager.loadSavedDrafts()
    syncEnabled = appState.composerDraftManager.isDraftSyncEnabled
    isLoading = false

    guard appState.composerDraftManager.isDraftSyncEnabled else { return }
    isSyncing = true
    defer { isSyncing = false }
    await appState.composerDraftManager.performRemoteSync()
  }

  private func deleteDraft(_ draft: DraftPostViewModel) {
    appState.composerDraftManager.deleteSavedDraft(draft.id)
  }

  private func retryOutboxItem(_ item: ComposerOutboxItem) {
    let capturedAppState = appState
    Task { @MainActor in
      await outbox.retryNow(id: item.id, appState: capturedAppState)
    }
  }

  private func retryAllOutboxItems() {
    let capturedAppState = appState
    Task { @MainActor in
      await outbox.retryAll(for: capturedAppState.userDID, appState: capturedAppState)
    }
  }

  private func editOutboxItem(_ item: ComposerOutboxItem) {
    guard !appState.isAccountSwitchSuspended, let session = activeSession,
      let sceneContext, !sceneContext.isInvalidated, sceneContext.accountDID == appState.userDID,
      session.accountDID == appState.userDID,
      let item = outbox.actionableItem(id: item.id, for: appState.userDID)
    else { return }
    do {
      // Install into the live editing session first so LiveDraftMediaReferences keeps
      // protecting the draft's photos before removing the item from the outbox.
      let claim = try session.beginNew(draft: item.draft)
      _ = outbox.takeForEditing(id: item.id)
      dismiss()
      Task { @MainActor in
        // Allow the Drafts sheet dismissal to finish before presenting the composer.
        try? await Task.sleep(for: .milliseconds(250))
        guard !sceneContext.isInvalidated, session.isCurrent(claim) else { return }
        sceneContext.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
      }
    } catch {
      let message =
        UserFacingError.message(
          for: error,
          action: String(
            localized: "reopen your queued post",
            comment: "Action phrase when reopening a queued outbox post fails."
          )
        )
        ?? String(
          localized: "Couldn’t reopen this queued post right now. Please try again.",
          comment: "Fallback error when reopening a queued outbox post fails."
        )
      appState.toastManager.show(
        ToastItem(
          message: message,
          icon: "exclamationmark.triangle.fill"
        )
      )
    }
  }
}

// MARK: - Outbox Item Row

private struct OutboxItemRow: View {
  @Environment(\.catbirdTheme) private var theme
  let item: ComposerOutboxItem
  let onRetry: () -> Void
  let onEdit: () -> Void
  let onDiscard: () -> Void

  private var presentation: OutboxItemPresentation {
    OutboxItemPresentation(item: item)
  }

  private var hasBodyText: Bool {
    !item.draft.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || item.draft.threadEntries.contains {
        !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
  }

  private var thumbnailURL: URL? {
    let images = item.draft.mediaItems + item.draft.threadEntries.flatMap(\.mediaItems)
    return images.compactMap { $0.rawImageURLString.flatMap(URL.init(string:)) }.first
  }

  private var mediaCount: Int {
    presentation.photoCount + (presentation.hasVideo ? 1 : 0) + (presentation.hasGif ? 1 : 0)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.sm) {
          Text(item.previewText)
            .appFont(AppTextRole.body)
            .lineLimit(3)
            .foregroundStyle(hasBodyText ? theme.text(.primary) : theme.text(.secondary))
            .multilineTextAlignment(.leading)

          badgesRow

          if let errorMessage = presentation.pausedErrorMessage {
            Text(errorMessage)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.semantic(.warning))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if let thumbnailURL {
          DraftThumbnail(
            url: thumbnailURL,
            extraCount: max(0, mediaCount - 1),
            showsVideoGlyph: presentation.hasVideo
          )
        }
      }

      actionButtonsRow
    }
    .padding(.vertical, Space.xs)
  }

  private var badgesRow: some View {
    FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
      CatbirdBadge(
        Text(presentation.statusTitle),
        systemImage: presentation.statusSystemImage,
        tone: presentation.statusTone
      )
      if let circleName = item.draft.circleDestination?.name {
        CatbirdBadge(Text(verbatim: circleName), systemImage: "person.2.fill", tone: .accent)
      }
      if item.draft.parentPostURI != nil || item.draft.threadEntries.first?.parentPostURI != nil {
        CatbirdBadge(
          Text(
            LocalizedStringResource(
              "Reply",
              comment: "Badge on a queued outbox item indicating it is a reply"
            )
          ),
          systemImage: "arrowshape.turn.up.left",
          tone: .neutral
        )
      }
      if item.draft.quotedPostURI != nil || item.draft.threadEntries.first?.quotedPostURI != nil {
        CatbirdBadge(
          Text(
            LocalizedStringResource(
              "Quote",
              comment: "Badge on a queued outbox item indicating it quotes another post"
            )
          ),
          systemImage: "quote.opening",
          tone: .neutral
        )
      }
      if item.isThread {
        CatbirdBadge(
          Text(
            LocalizedStringResource(
              "Thread · \(item.draft.threadEntries.count) posts",
              comment: "Badge on a queued outbox item indicating a multi-post thread"
            )
          ),
          systemImage: "text.line.first.and.arrowtriangle.forward",
          tone: .neutral
        )
      }
      if presentation.photoCount > 0 {
        CatbirdBadge(
          Text(photoBadgeText(count: presentation.photoCount)),
          systemImage: "photo",
          tone: .neutral
        )
      }
      if presentation.hasVideo {
        CatbirdBadge(
          Text(
            LocalizedStringResource(
              "Video",
              comment: "Badge on a queued outbox item indicating attached video"
            )
          ),
          systemImage: "video",
          tone: .neutral
        )
      }
      if presentation.hasGif {
        CatbirdBadge(
          Text(
            LocalizedStringResource(
              "GIF",
              comment: "Badge on a queued outbox item indicating an attached GIF"
            )
          ),
          systemImage: "photo.on.rectangle",
          tone: .neutral
        )
      }
    }
  }

  private func photoBadgeText(count: Int) -> String {
    if count == 1 {
      return String(
        localized: "1 photo",
        comment: "Badge on a queued outbox item with 1 attached photo."
      )
    }
    return String(
      localized: "\(count) photos",
      comment: "Badge on a queued outbox item with multiple attached photos; variable is photo count."
    )
  }

  @ViewBuilder
  private var actionButtonsRow: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        retryButton
        editButton
        discardButton
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        retryButton
        editButton
        discardButton
      }
    }
  }

  private var retryButton: some View {
    Button(action: onRetry) {
      Label(
        String(localized: "Retry", comment: "Button to immediately retry sending a queued outbox post."),
        systemImage: "arrow.clockwise"
      )
    }
    .buttonStyle(.catbird(.tonal, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(presentation.areControlsDisabled)
    .accessibilityLabel(
      String(localized: "Retry queued post", comment: "Accessibility label for the outbox item Retry button.")
    )
    .accessibilityHint(
      String(
        localized: "Attempts to send this queued post right away.",
        comment: "Accessibility hint for the outbox item Retry button."
      )
    )
  }

  private var editButton: some View {
    Button(action: onEdit) {
      Label(
        String(localized: "Edit", comment: "Button to reopen a queued outbox post in the composer."),
        systemImage: "square.and.pencil"
      )
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(presentation.areControlsDisabled)
    .accessibilityLabel(
      String(localized: "Edit queued post", comment: "Accessibility label for the outbox item Edit button.")
    )
    .accessibilityHint(
      String(
        localized: "Reopens this queued post in the composer so you can edit it.",
        comment: "Accessibility hint for the outbox item Edit button."
      )
    )
  }

  private var discardButton: some View {
    Button(role: .destructive, action: onDiscard) {
      Label(
        String(localized: "Discard", comment: "Button to permanently discard a queued outbox post."),
        systemImage: "trash"
      )
    }
    .buttonStyle(.catbird(.destructive, size: .sm))
    .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
    .disabled(presentation.areControlsDisabled)
    .accessibilityLabel(
      String(localized: "Discard queued post", comment: "Accessibility label for the outbox item Discard button.")
    )
    .accessibilityHint(
      String(
        localized: "Asks for confirmation before removing this queued post and its attached media from this device.",
        comment: "Accessibility hint for the outbox item Discard button."
      )
    )
  }
}

// MARK: - Minimized Draft Row

private struct MinimizedDraftRow: View {
  @Environment(\.catbirdTheme) private var theme
  let draft: PostComposerDraft
  let isEditingSavedDraft: Bool

  private var previewText: String {
    DraftPost.previewText(for: draft).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var hasBodyText: Bool {
    !draft.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || draft.threadEntries.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  private var thumbnailURL: URL? {
    let images = draft.mediaItems + draft.threadEntries.flatMap(\.mediaItems)
    return images.compactMap { $0.rawImageURLString.flatMap(URL.init(string:)) }.first
  }

  private var mediaCount: Int {
    let images = draft.mediaItems + draft.threadEntries.flatMap(\.mediaItems)
    let videos = ([draft.videoItem] + draft.threadEntries.map(\.videoItem)).compactMap { $0 }
    let gifs = ([draft.selectedGif] + draft.threadEntries.map(\.selectedGif)).compactMap { $0 }
    return images.count + videos.count + gifs.count
  }

  private var hasVideo: Bool {
    draft.videoItem != nil || draft.threadEntries.contains(where: { $0.videoItem != nil })
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.sm) {
        if !previewText.isEmpty {
          Text(previewText)
            .appFont(AppTextRole.body)
            .lineLimit(3)
            .foregroundStyle(hasBodyText ? theme.text(.primary) : theme.text(.secondary))
            .multilineTextAlignment(.leading)
        }

        FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
          CatbirdBadge(
            Text(LocalizedStringResource("Minimized", comment: "Badge on an active minimized draft pinned at the top of Drafts")),
            systemImage: "square.and.pencil",
            tone: .accent
          )
          if isEditingSavedDraft {
            CatbirdBadge(
              Text(LocalizedStringResource("Saved Draft", comment: "Badge showing a minimized draft is editing a saved draft")),
              systemImage: "doc.text",
              tone: .info
            )
          }
          if draft.poll != nil {
            CatbirdBadge(Text("Poll · On this device"), systemImage: "chart.bar", tone: .info)
          }
          if let circleName = draft.circleDestination?.name {
            CatbirdBadge(Text(verbatim: circleName), systemImage: "person.2.fill", tone: .accent)
          }
          if draft.parentPostURI != nil || draft.threadEntries.first?.parentPostURI != nil {
            CatbirdBadge(
              Text(LocalizedStringResource("Reply", comment: "Badge on a draft indicating it is a reply")),
              systemImage: "arrowshape.turn.up.left",
              tone: .neutral
            )
          }
          if draft.quotedPostURI != nil || draft.threadEntries.first?.quotedPostURI != nil {
            CatbirdBadge(
              Text(LocalizedStringResource("Quote", comment: "Badge on a draft indicating it quotes another post")),
              systemImage: "quote.opening",
              tone: .neutral
            )
          }
          if draft.isThreadMode && draft.threadEntries.count > 1 {
            CatbirdBadge(
              Text(LocalizedStringResource("Thread · \(draft.threadEntries.count) posts", comment: "Badge on a draft indicating a multi-post thread")),
              systemImage: "text.line.first.and.arrowtriangle.forward",
              tone: .neutral
            )
          }
        }

        Text("Tap to resume editing")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.accentText)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if let thumbnailURL {
        DraftThumbnail(
          url: thumbnailURL,
          extraCount: max(0, mediaCount - 1),
          showsVideoGlyph: hasVideo
        )
      }
    }
    .padding(.vertical, Space.xs)
    .contentShape(Rectangle())
  }
}

// MARK: - Platform Chrome Modifiers

private struct DraftsNavigationChromeModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

private struct DraftsListStyleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.listStyle(.insetGrouped)
    #else
      content.listStyle(.inset)
    #endif
  }
}

// MARK: - Draft Row

private struct DraftRow: View {
  @Environment(\.catbirdTheme) private var theme
  let draft: DraftPostViewModel
  let isSyncEnabled: Bool
  var isCurrentlyOpen: Bool = false

  private var displayPreview: String {
    draft.previewText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.sm) {
        if !displayPreview.isEmpty {
          Text(displayPreview)
            .appFont(AppTextRole.body)
            .lineLimit(3)
            .foregroundStyle(draft.hasBodyText ? theme.text(.primary) : theme.text(.secondary))
            .multilineTextAlignment(.leading)
        }

        if hasBadges {
          badgeRow
        }

        if let reason = draft.recoveryReason {
          rowNotice(reason, systemImage: "exclamationmark.circle", isWarning: true)
        } else if let issue = draft.syncIssue {
          rowNotice(issue, systemImage: "icloud.slash", isWarning: true)
        }

        footerRow
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if let thumbnailURL = draft.thumbnailURLs.first {
        DraftThumbnail(
          url: thumbnailURL,
          extraCount: max(0, draft.mediaCount - 1),
          showsVideoGlyph: draft.hasVideo
        )
      }
    }
    .padding(.vertical, Space.xs)
    .contentShape(Rectangle())
  }

  private func rowNotice(_ text: String, systemImage: String, isWarning: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
      Image(systemName: systemImage)
        .catbirdSymbol(.inline)
        .foregroundStyle(isWarning ? theme.semantic(.warning) : theme.text(.secondary))
        .accessibilityHidden(true)
      Text(text)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var hasBadges: Bool {
    isCurrentlyOpen || draft.hasPoll || draft.circleName != nil || draft.isReply || draft.isQuote || draft.isThread
      || draft.remoteMediaDeviceName != nil
      || (draft.hasMedia && draft.thumbnailURLs.isEmpty)
  }

  private var badgeRow: some View {
    FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
      if isCurrentlyOpen {
        CatbirdBadge(
          Text(LocalizedStringResource("Open Now", comment: "Badge indicating a saved draft is currently open in the composer")),
          systemImage: "pencil",
          tone: .accent
        )
      }
      if draft.hasPoll {
        CatbirdBadge(Text("Poll · On this device"), systemImage: "chart.bar", tone: .info)
      }
      if let circleName = draft.circleName {
        CatbirdBadge(Text(verbatim: circleName), systemImage: "person.2.fill", tone: .accent)
      }
      if draft.isReply {
        CatbirdBadge(
          Text(LocalizedStringResource("Reply", comment: "Badge on a saved draft indicating it is a reply")),
          systemImage: "arrowshape.turn.up.left",
          tone: .neutral
        )
      }
      if draft.isQuote {
        CatbirdBadge(
          Text(LocalizedStringResource("Quote", comment: "Badge on a saved draft indicating it quotes another post")),
          systemImage: "quote.opening",
          tone: .neutral
        )
      }
      if draft.isThread {
        CatbirdBadge(
          Text(LocalizedStringResource("Thread · \(draft.postCount) posts", comment: "Badge on a saved draft indicating a multi-post thread; variable is number of posts")),
          systemImage: "text.line.first.and.arrowtriangle.forward",
          tone: .neutral
        )
      }
      if draft.hasMedia && draft.thumbnailURLs.isEmpty && draft.remoteMediaDeviceName == nil {
        CatbirdBadge(
          Text(
            draft.hasVideo
              ? LocalizedStringResource("Video", comment: "Badge on a saved draft indicating attached video")
              : LocalizedStringResource("Media", comment: "Badge on a saved draft indicating attached photos")
          ),
          systemImage: draft.hasVideo ? "video" : "photo",
          tone: .neutral
        )
      }
      if let deviceName = draft.remoteMediaDeviceName {
        CatbirdBadge(
          Text(LocalizedStringResource("Media on \(deviceName)", comment: "Badge on a synced draft whose media lives on another device; variable is device name")),
          systemImage: "iphone.and.arrow.forward",
          tone: .warning
        )
      }
    }
  }

  private var footerRow: some View {
    HStack(spacing: Space.xs) {
      Text(draft.modifiedDate, format: .relative(presentation: .named))
      if draft.isSynced {
        Image(systemName: "checkmark.icloud")
          .catbirdSymbol(.inline)
          .accessibilityLabel("Synced")
      } else if isSyncEnabled, draft.isLocalOnly, draft.circleName == nil, !draft.hasPoll,
                draft.recoveryReason == nil, draft.syncIssue == nil {
        Text(verbatim: "·")
          .accessibilityHidden(true)
        Text("On this device")
      }
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(theme.text(.tertiary))
  }
}

// MARK: - Thumbnail

private struct DraftThumbnail: View {
  @Environment(\.catbirdTheme) private var theme
  let url: URL
  let extraCount: Int
  let showsVideoGlyph: Bool

  @State private var image: CGImage?

  private static let side: CGFloat = 56

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Group {
        if let image {
          Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fill)
        } else {
          Rectangle()
            .fill(theme.surface(.elevated))
            .overlay {
              Image(systemName: showsVideoGlyph ? "video" : "photo")
                .catbirdSymbol(.row)
                .foregroundStyle(theme.text(.secondary))
            }
        }
      }
      .frame(width: Self.side, height: Self.side)
      .catbirdClip(.md)

      if extraCount > 0 {
        Text(verbatim: "+\(extraCount.formatted(.number))")
          .appFont(AppTextRole.caption2.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .padding(.horizontal, Space.sm)
          .padding(.vertical, Space.hairline)
          .catbirdGlass(.regular, in: Capsule())
          .padding(Space.xs)
      } else if showsVideoGlyph, image != nil {
        Image(systemName: "video.fill")
          .catbirdSymbol(.inline, weight: .semibold)
          .foregroundStyle(theme.text(.primary))
          .padding(Space.xs)
          .catbirdGlass(.regular, in: Circle())
          .padding(Space.xs)
      }
    }
    .task(id: url) {
      image = await Self.loadThumbnail(from: url, pixelSize: Self.side * 3)
    }
    .accessibilityHidden(true)
  }

  private static func loadThumbnail(from url: URL, pixelSize: CGFloat) async -> CGImage? {
    await Task.detached(priority: .utility) {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: pixelSize
      ]
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }.value
  }
}

#if DEBUG
#Preview(traits: .catbirdEnvironment) {
  @Previewable @Environment(AppState.self) var appState
  DraftsListView(appState: appState)
}
#endif
