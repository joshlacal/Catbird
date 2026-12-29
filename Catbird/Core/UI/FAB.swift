//
//  FAB.swift
//  Catbird
//
//  Created by Josh LaCalamito on 7/16/24.
//

import Observation
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS) && !targetEnvironment(simulator)
import AVFoundation
#endif
#if os(iOS)
import UIKit
#endif

enum FABQuickAction: CaseIterable, Hashable, Identifiable {
  case newPost
  case browseDrafts
  case takePhoto
  case recordVideo

  static let productionMenuActions = allCases

  var id: Self { self }

  var localizedTitle: LocalizedStringResource {
    switch self {
    case .newPost:
      LocalizedStringResource("New Post", comment: "Floating action button menu item to start a new post.")
    case .browseDrafts:
      LocalizedStringResource("Browse Drafts", comment: "Floating action button menu item to view saved post drafts.")
    case .takePhoto:
      LocalizedStringResource("Take Photo", comment: "Floating action button menu item to capture a photo for a post.")
    case .recordVideo:
      LocalizedStringResource("Record Video", comment: "Floating action button menu item to record a video for a post.")
    }
  }

  var title: String {
    String(localized: localizedTitle)
  }

  var systemImage: String {
    switch self {
    case .newPost: "square.and.pencil"
    case .browseDrafts: "doc.on.doc"
    case .takePhoto: "camera"
    case .recordVideo: "video"
    }
  }
}

/// Visual badge state for compose buttons when the active account has queued or paused outbox posts.
enum ComposeButtonOutboxBadge: Equatable, Sendable {
  case none
  case pending(Int)
  case paused(Int)

  static func resolve(pendingCount: Int, pausedCount: Int) -> ComposeButtonOutboxBadge {
    if pausedCount > 0 {
      return .paused(pausedCount)
    }
    if pendingCount > 0 {
      return .pending(pendingCount)
    }
    return .none
  }
}

struct FAB: View {
  let composeAction: () -> Void
  let feedsAction: () -> Void
  let showFeedsButton: Bool
  let hasMinimizedComposer: Bool
  let outboxPendingCount: Int
  let outboxPausedCount: Int
  let newPostAction: () -> Void
  let showDraftsAction: () -> Void
  let takePhotoAction: () -> Void
  let recordVideoAction: () -> Void
  let isEditingSavedDraft: Bool
  let revertDraftAction: (() -> Void)?
  let clearDraftAction: (() -> Void)?
  let askCatbirdAction: (() -> Void)?
  let dockedThreadTitle: String?
  let restoreDockedThreadAction: (() -> Void)?
  let dismissDockedThreadAction: (() -> Void)?
  let matchedSourceID: String
  let embedsInUIKitHost: Bool

  @Environment(\.colorScheme) var colorScheme
  @Environment(\.catbirdTheme) private var theme
  // Namespace for matched zoom transitions to the composer (provided by SceneNavigationHost)
  @Environment(\.composerTransitionNamespace) private var composerNamespace
  @State private var showingClearDraftConfirmation = false

  static let circleSize: CGFloat = 62
  static let edgeInset: CGFloat = Space.xl

  private var circleSize: CGFloat { Self.circleSize }

  init(
    composeAction: @escaping () -> Void,
    feedsAction: @escaping () -> Void,
    showFeedsButton: Bool,
    hasMinimizedComposer: Bool = false,
    outboxPendingCount: Int = 0,
    outboxPausedCount: Int = 0,
    newPostAction: @escaping () -> Void,
    showDraftsAction: @escaping () -> Void,
    takePhotoAction: @escaping () -> Void,
    recordVideoAction: @escaping () -> Void,
    isEditingSavedDraft: Bool = false,
    revertDraftAction: (() -> Void)? = nil,
    clearDraftAction: (() -> Void)? = nil,
    askCatbirdAction: (() -> Void)? = nil,
    dockedThreadTitle: String? = nil,
    restoreDockedThreadAction: (() -> Void)? = nil,
    dismissDockedThreadAction: (() -> Void)? = nil,
    matchedSourceID: String = "compose",
    embedsInUIKitHost: Bool = false
  ) {
    self.composeAction = composeAction
    self.feedsAction = feedsAction
    self.showFeedsButton = showFeedsButton
    self.hasMinimizedComposer = hasMinimizedComposer
    self.outboxPendingCount = outboxPendingCount
    self.outboxPausedCount = outboxPausedCount
    self.newPostAction = newPostAction
    self.showDraftsAction = showDraftsAction
    self.takePhotoAction = takePhotoAction
    self.recordVideoAction = recordVideoAction
    self.isEditingSavedDraft = isEditingSavedDraft
    self.revertDraftAction = revertDraftAction
    self.clearDraftAction = clearDraftAction
    self.askCatbirdAction = askCatbirdAction
    self.dockedThreadTitle = dockedThreadTitle
    self.restoreDockedThreadAction = restoreDockedThreadAction
    self.dismissDockedThreadAction = dismissDockedThreadAction
    self.matchedSourceID = matchedSourceID
    self.embedsInUIKitHost = embedsInUIKitHost
  }

  static func allowsAskCatbird(
    isAvailable: Bool,
    userDID: String,
    allowsGeneralContent: Bool
  ) -> Bool {
    isAvailable && !userDID.isEmpty && allowsGeneralContent
  }

  var body: some View {
    Group {
      if embedsInUIKitHost {
        HStack(spacing: Space.md) {
          dockedThreadPillIfVisible
          composeMenuControl
        }
        .catbirdAnimation(MotionIntent.enter, value: showsDockedThreadPill)
      } else {
        VStack {
          Spacer()
          HStack(spacing: Space.md) {
            if showFeedsButton {
              feedsButton
                .accessibilityLabel("Feeds")
                .accessibilityHint("Browse and switch feeds")
            }
            Spacer(minLength: 0)
            dockedThreadPillIfVisible
            composeMenuControl
          }
          .padding(buttonInsets)
          .catbirdAnimation(MotionIntent.enter, value: showsDockedThreadPill)
        }
      }
    }
    .task {
      FABCameraCapabilityCache.shared.scheduleProbeIfNeeded()
    }
    .confirmationDialog(
      clearDraftConfirmationTitle,
      isPresented: $showingClearDraftConfirmation,
      titleVisibility: .visible
    ) {
      if isEditingSavedDraft, let revertDraftAction {
        Button("Revert Changes (Keep Saved Draft)") {
          revertDraftAction()
        }
      }
      if let clearDraftAction {
        Button(
          isEditingSavedDraft ? "Delete Saved Draft" : "Clear Draft",
          role: .destructive
        ) {
          clearDraftAction()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(clearDraftConfirmationMessage)
    }
  }

  private var outboxBadge: ComposeButtonOutboxBadge {
    ComposeButtonOutboxBadge.resolve(
      pendingCount: outboxPendingCount,
      pausedCount: outboxPausedCount
    )
  }

  private var composeMenuControl: some View {
    Menu {
      composeMenuItems
    } label: {
      // The zoom source must sit on the rendered label, not on the Menu wrapper,
      // so the composer sheet performs the Liquid Glass zoom transition.
      ComposeButtonSymbol(hasDraft: hasMinimizedComposer)
        .modifier(FABComposerMatchedSourceModifier(namespace: composerNamespace, id: matchedSourceID))
    } primaryAction: {
      Self.triggerTapHaptic()
      self.composeAction()
    }
    .floatingButtonGlass()
    .overlay(alignment: .topTrailing) {
      outboxBadgeView
    }
    .accessibilityLabel(composeAccessibilityLabel)
    .accessibilityHint(composeAccessibilityHint)
    .accessibilityIdentifier("compose.fab")
  }

  @ViewBuilder
  private var outboxBadgeView: some View {
    switch outboxBadge {
    case .none:
      EmptyView()
    case .paused:
      Circle()
        .fill(CatbirdTone.warning.color(in: theme))
        .frame(width: Space.xl, height: Space.xl)
        .overlay {
          Image(systemName: "exclamationmark")
            .appFont(AppTextRole.caption2.weight(.bold))
            .foregroundStyle(theme.onAccent)
        }
        .overlay {
          Circle()
            .stroke(theme.surface(.canvas), lineWidth: Space.hairline)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    case .pending:
      Circle()
        .fill(CatbirdTone.info.color(in: theme))
        .frame(width: Space.md, height: Space.md)
        .overlay {
          Circle()
            .stroke(theme.surface(.canvas), lineWidth: Space.hairline)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  /// Shared with Messages: spacing inside the native tab-content boundary.
  /// Native bars and keyboards supply their own safe area; no extra inset is reserved.
  private var buttonInsets: EdgeInsets {
    #if os(iOS)
    EdgeInsets(top: 0, leading: Self.edgeInset, bottom: Self.edgeInset, trailing: Self.edgeInset)
    #else
    EdgeInsets(top: 0, leading: Space.lg, bottom: Space.x3l, trailing: Space.lg)
    #endif
  }

  private var feedsButton: some View {
    Button {
      Self.triggerTapHaptic()
      self.feedsAction()
    } label: {
      Image(systemName: "square.grid.3x3.square")
        .resizable()
        .scaledToFit()
        .frame(width: 30, height: 30)
        .foregroundStyle(theme.text(.primary))
        .frame(width: circleSize, height: circleSize)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .clipShape(Circle())
    .catbirdGlass(.regular, in: Circle(), interactive: true, tinted: false)
    .catbirdElevation(.floating)
  }

  @ViewBuilder
  private var composeMenuItems: some View {
    ForEach(availableQuickActions) { quickAction in
      Button {
        self.perform(quickAction)
      } label: {
        Label(quickAction.localizedTitle, systemImage: quickAction.systemImage)
      }
    }

    if let askCatbirdAction {
      Divider()
      Button {
        askCatbirdAction()
      } label: {
        Label("Ask Catbird", systemImage: "sparkles")
      }
    }

    // Only offered while a working draft exists. Destructive, so it sits
    // below a divider, away from the creation actions and confirms before deleting.
    if hasMinimizedComposer, clearDraftAction != nil {
      Divider()
      Button(role: .destructive) {
        showingClearDraftConfirmation = true
      } label: {
        Label {
          Text("Clear Draft", comment: "Destructive floating action button menu item to discard current minimized post draft.")
        } icon: {
          Image(systemName: "trash")
        }
      }
    }
  }

  /// Camera capture is iOS-only and unavailable on the Simulator, so those
  /// actions are hidden rather than offered as dead menu items.
  static func quickActions(
    hasCamera: Bool,
    availableCameraMediaTypes: Set<String>
  ) -> [FABQuickAction] {
    FABQuickAction.productionMenuActions.filter { quickAction in
      switch quickAction {
      case .newPost, .browseDrafts:
        return true
      case .takePhoto:
        return hasCamera && availableCameraMediaTypes.contains(UTType.image.identifier)
      case .recordVideo:
        return hasCamera && availableCameraMediaTypes.contains(UTType.movie.identifier)
      }
    }
  }

  private var availableQuickActions: [FABQuickAction] {
    FABCameraCapabilityCache.shared.quickActions
  }

  private func perform(_ quickAction: FABQuickAction) {
    switch quickAction {
    case .newPost: newPostAction()
    case .browseDrafts: showDraftsAction()
    case .takePhoto: takePhotoAction()
    case .recordVideo: recordVideoAction()
    }
  }

  // MARK: - Accessibility

  static func composeAccessibilityLabel(
    hasMinimizedComposer: Bool,
    outboxPendingCount: Int = 0,
    outboxPausedCount: Int = 0
  ) -> String {
    let base =
      hasMinimizedComposer
      ? String(
        localized: "Resume draft",
        comment: "Accessibility label on compose floating button when a minimized draft is waiting."
      )
      : String(localized: "Compose post", comment: "Accessibility label on compose floating button.")
    if outboxPausedCount == 1 {
      return String(
        localized: "\(base), 1 queued post paused",
        comment:
          "Accessibility label on compose button when one queued post is paused; variable is base label."
      )
    }
    if outboxPausedCount > 1 {
      return String(
        localized: "\(base), \(outboxPausedCount) queued posts paused",
        comment:
          "Accessibility label on compose button when multiple queued posts are paused; variables are base label and count."
      )
    }
    if outboxPendingCount == 1 {
      return String(
        localized: "\(base), 1 post waiting to send",
        comment:
          "Accessibility label on compose button when one queued post is waiting to send; variable is base label."
      )
    }
    if outboxPendingCount > 1 {
      return String(
        localized: "\(base), \(outboxPendingCount) posts waiting to send",
        comment:
          "Accessibility label on compose button when multiple queued posts are waiting to send; variables are base label and count."
      )
    }
    return base
  }

  private var composeAccessibilityLabel: String {
    Self.composeAccessibilityLabel(
      hasMinimizedComposer: hasMinimizedComposer,
      outboxPendingCount: outboxPendingCount,
      outboxPausedCount: outboxPausedCount
    )
  }

  private var clearDraftConfirmationTitle: String {
    isEditingSavedDraft
      ? String(localized: "Discard Draft Changes?", comment: "Confirmation dialog title when clearing a minimized draft backed by a saved draft.")
      : String(localized: "Clear Draft?", comment: "Confirmation dialog title when clearing a minimized post draft.")
  }

  private var clearDraftConfirmationMessage: String {
    if isEditingSavedDraft {
      if ExperimentalSettings.shared.draftSyncEnabled {
        return String(
          localized: "You can revert your edits to keep the saved draft, or permanently delete it across your synced devices.",
          comment: "Confirmation dialog message when clearing a synced saved draft from the floating action button."
        )
      }
      return String(
        localized: "You can revert your edits to keep the saved draft, or permanently delete it.",
        comment: "Confirmation dialog message when clearing a saved draft from the floating action button."
      )
    }
    return String(
      localized: "Your unfinished post will be discarded.",
      comment: "Confirmation dialog message when discarding an unsaved minimized draft."
    )
  }

  private var composeAccessibilityHint: String {
    let hasCameraActions = availableQuickActions.contains(.takePhoto) || availableQuickActions.contains(.recordVideo)
    if hasMinimizedComposer {
      if hasCameraActions {
        return String(
          localized: "Opens your saved draft. Touch and hold for New Post, Drafts, Camera, or Clear Draft.",
          comment: "Accessibility hint on compose floating button when a draft exists and camera actions are available."
        )
      }
      return String(
        localized: "Opens your saved draft. Touch and hold for New Post, Drafts, or Clear Draft.",
        comment: "Accessibility hint on compose floating button when a draft exists."
      )
    }
    if hasCameraActions {
      return String(
        localized: "Opens the post composer. Touch and hold for New Post, Drafts, or Camera.",
        comment: "Accessibility hint on compose floating button when camera actions are available."
      )
    }
    return String(
      localized: "Opens the post composer. Touch and hold for New Post or Drafts.",
      comment: "Accessibility hint on compose floating button."
    )
  }

  static func triggerTapHaptic() {
    #if os(iOS)
    PlatformHaptics.light()
    #endif
  }
}

/// Caches compose quick actions without invoking `UIImagePickerController` camera/media
/// availability IPC on `@MainActor`.
@MainActor
@Observable
private final class FABCameraCapabilityCache {
  static let shared = FABCameraCapabilityCache()

  private(set) var quickActions: [FABQuickAction] = {
    #if os(iOS) && !targetEnvironment(simulator)
    FABQuickAction.productionMenuActions
    #else
    [.newPost, .browseDrafts]
    #endif
  }()

  @ObservationIgnored private var hasScheduledProbe = false

  private init() {}

  func scheduleProbeIfNeeded() {
    #if os(iOS) && !targetEnvironment(simulator)
    guard !hasScheduledProbe else { return }
    hasScheduledProbe = true
    Task.detached(priority: .utility) {
      try? await Task.sleep(for: .seconds(1))
      // Query hardware presence & MDM restriction off-main without prompting for camera permission
      // or blocking `@MainActor` with `UIImagePickerController` XPC IPC.
      let isRestricted = AVCaptureDevice.authorizationStatus(for: .video) == .restricted
      let hasCamera = !isRestricted && AVCaptureDevice.default(for: .video) != nil
      let availableCameraMediaTypes: Set<String> = hasCamera
        ? [UTType.image.identifier, UTType.movie.identifier]
        : []
      await MainActor.run {
        let resolved = FAB.quickActions(
          hasCamera: hasCamera,
          availableCameraMediaTypes: availableCameraMediaTypes
        )
        if resolved != FABCameraCapabilityCache.shared.quickActions {
          FABCameraCapabilityCache.shared.quickActions = resolved
        }
      }
    }
    #endif
  }
}

private struct FABComposerMatchedSourceModifier: ViewModifier {
  let namespace: Namespace.ID?
  let id: String

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      content.composerMatchedSource(namespace: namespace, id: id)
    } else {
      content
    }
  }
}

#Preview("FAB") {
  ZStack {
    Color.systemGroupedBackground.ignoresSafeArea()
    FAB(
      composeAction: {},
      feedsAction: {},
      showFeedsButton: true,
      hasMinimizedComposer: false,
      newPostAction: {},
      showDraftsAction: {},
      takePhotoAction: {},
      recordVideoAction: {}
    )
  }
}
