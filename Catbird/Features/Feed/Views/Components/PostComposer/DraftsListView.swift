import ImageIO
import Observation
import SwiftUI

/// Sheet for browsing, restoring, and deleting saved post drafts.
struct DraftsListView: View {
  let appState: AppState
  var onSelectDraft: ((DraftPostViewModel) -> Void)?

  var body: some View {
    DraftsListContent(appState: appState, onSelectDraft: onSelectDraft)
      .applyTheme(appState.themeManager)
  }
}

private struct DraftsListContent: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  let appState: AppState

  @State private var isLoading = true
  @State private var isSyncing = false
  @State private var draftToDelete: DraftPostViewModel?
  @State private var draftWithUnavailableMedia: DraftPostViewModel?
  @State private var confirmsSync = false
  @State private var draftToCopy: DraftPostViewModel?

  var onSelectDraft: ((DraftPostViewModel) -> Void)?

  private var drafts: [DraftPostViewModel] {
    appState.composerDraftManager.savedDrafts
  }

  private var isSyncEnabled: Bool {
    appState.composerDraftManager.isDraftSyncEnabled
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
        } else if drafts.isEmpty {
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
        if isSyncing {
          ToolbarItem(placement: .confirmationAction) {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel("Syncing drafts")
          }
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
      .task(id: appState.userDID) {
        await loadDrafts()
      }
      .refreshable {
        await loadDrafts()
      }
    }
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

      Section {
        ForEach(drafts) { draft in
          Button {
            selectDraft(draft)
          } label: {
            DraftRow(draft: draft, isSyncEnabled: isSyncEnabled)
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
      } footer: {
        if isSyncEnabled {
          Text("Drafts sync with your Bluesky account. Photos and videos stay in the app and installation where they were added, even on the same phone.")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.tertiary))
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

  @MainActor
  private func loadDrafts() async {
    await appState.composerDraftManager.loadSavedDrafts()
    isLoading = false

    guard appState.composerDraftManager.isDraftSyncEnabled else { return }
    isSyncing = true
    defer { isSyncing = false }
    await appState.composerDraftManager.performRemoteSync()
  }

  private func deleteDraft(_ draft: DraftPostViewModel) {
    appState.composerDraftManager.deleteSavedDraft(draft.id)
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
    draft.circleName != nil || draft.isReply || draft.isQuote || draft.isThread
      || draft.remoteMediaDeviceName != nil
      || (draft.hasMedia && draft.thumbnailURLs.isEmpty)
  }

  private var badgeRow: some View {
    FlowLayout(horizontalSpacing: Space.xs, verticalSpacing: Space.xs) {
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
      } else if isSyncEnabled, draft.isLocalOnly, draft.circleName == nil,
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

#Preview {
  @ObservationIgnored @Previewable @ObservationIgnored @Environment(AppState.self) var appState
  if case .authenticated(let appState) = AppStateManager.shared.lifecycle {
    DraftsListView(appState: appState)
  }
}
