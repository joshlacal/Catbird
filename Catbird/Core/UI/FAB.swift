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

struct FAB: View {
  let composeAction: () -> Void
  let feedsAction: () -> Void
  let showFeedsButton: Bool
  let hasMinimizedComposer: Bool
  let newPostAction: () -> Void
  let showDraftsAction: () -> Void
  let takePhotoAction: () -> Void
  let recordVideoAction: () -> Void
  let isEditingSavedDraft: Bool
  let revertDraftAction: (() -> Void)?
  let clearDraftAction: (() -> Void)?
  let askCatbirdAction: (() -> Void)?
  let askCatbirdFeedAction: (name: String, action: () -> Void)?
  let matchedSourceID: String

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
    newPostAction: @escaping () -> Void,
    showDraftsAction: @escaping () -> Void,
    takePhotoAction: @escaping () -> Void,
    recordVideoAction: @escaping () -> Void,
    isEditingSavedDraft: Bool = false,
    revertDraftAction: (() -> Void)? = nil,
    clearDraftAction: (() -> Void)? = nil,
    askCatbirdAction: (() -> Void)? = nil,
    askCatbirdFeedAction: (name: String, action: () -> Void)? = nil,
    matchedSourceID: String = "compose"
  ) {
    self.composeAction = composeAction
    self.feedsAction = feedsAction
    self.showFeedsButton = showFeedsButton
    self.hasMinimizedComposer = hasMinimizedComposer
    self.newPostAction = newPostAction
    self.showDraftsAction = showDraftsAction
    self.takePhotoAction = takePhotoAction
    self.recordVideoAction = recordVideoAction
    self.isEditingSavedDraft = isEditingSavedDraft
    self.revertDraftAction = revertDraftAction
    self.clearDraftAction = clearDraftAction
    self.askCatbirdAction = askCatbirdAction
    self.askCatbirdFeedAction = askCatbirdFeedAction
    self.matchedSourceID = matchedSourceID
  }

  static func allowsAskCatbird(
    isAvailable: Bool,
    userDID: String,
    allowsGeneralContent: Bool
  ) -> Bool {
    isAvailable && !userDID.isEmpty && allowsGeneralContent
  }

  var body: some View {
    VStack {
      Spacer()
      HStack(spacing: Space.md) {
        if showFeedsButton {
          feedsButton
            .accessibilityLabel("Feeds")
            .accessibilityHint("Browse and switch feeds")
        }
        Spacer()
        Menu {
          composeMenuItems
        } label: {
          // The zoom source must sit on the rendered label, not on the Menu wrapper,
          // so the composer sheet performs the Liquid Glass zoom transition.
          composeButtonLabel
            .modifier(FABComposerMatchedSourceModifier(namespace: composerNamespace, id: matchedSourceID))
        } primaryAction: {
          Self.triggerTapHaptic()
          self.composeAction()
        }
        .clipShape(Circle())
        .catbirdGlass(.clear, in: Circle(), interactive: true, tinted: true)
        .catbirdElevation(.floating)
        .accessibilityLabel(composeAccessibilityLabel)
        .accessibilityHint(composeAccessibilityHint)
        .accessibilityIdentifier("compose.fab")
      }
      .padding(buttonInsets)
    }
    .modifier(FABRestOnTabBarModifier())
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

  private var composeButtonLabel: some View {
    ZStack {
      symbolWithBadge
        .foregroundStyle(theme.onAccent)
    }
    .frame(width: circleSize, height: circleSize)
    .contentShape(Circle())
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

    if askCatbirdAction != nil || askCatbirdFeedAction != nil {
      Divider()
      if let askCatbirdAction {
        Button {
          askCatbirdAction()
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }
      }
      if let feedAction = askCatbirdFeedAction {
        Button {
          feedAction.action()
        } label: {
          Label(
            String(
              localized: "Ask about \(feedAction.name)",
              comment: "Compose FAB long-press menu item to open Ask Catbird for the active custom feed or list."
            ),
            systemImage: "sparkles"
          )
        }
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

  // Builds the symbol and, when needed, a small badge anchored to the
  // symbol's top-right corner so it plays nicely with Liquid Glass.
  private var symbolWithBadge: some View {
    ZStack(alignment: .topTrailing) {
      Image(systemName: hasMinimizedComposer ? "doc.text" : "pencil")
        .resizable()
        .scaledToFit()
        .frame(width: 30, height: 30)

      if hasMinimizedComposer {
        Circle()
          .fill(theme.accentChrome)
          .frame(width: 10, height: 10)
          .overlay(
            Circle()
              .stroke(theme.onAccent, lineWidth: 1.5)
          )
          // Nudge inward slightly to sit over the symbol's corner
          .offset(x: -1.5, y: 1.5)
          .allowsHitTesting(false)
          // Decorative: the draft state is announced via the button's
          // accessibility label, so the dot itself is hidden from VoiceOver.
          .accessibilityHidden(true)
      }
    }
  }

  // MARK: - Accessibility

  private var composeAccessibilityLabel: String {
    hasMinimizedComposer
      ? String(localized: "Resume draft", comment: "Accessibility label on compose floating button when a minimized draft is waiting.")
      : String(localized: "Compose post", comment: "Accessibility label on compose floating button.")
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

  private static func triggerTapHaptic() {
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

private struct FABRestOnTabBarModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    // The button layer spans the tab content down to its bottom safe-area edge,
    // which can settle a tab bar's height too high; rest it on the bar itself.
    content.restsOnTabBar()
    #else
    content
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
