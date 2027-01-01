#if os(iOS)
import AVFoundation
import Observation
import OSLog
import Petrel
import SwiftUI

private let nativeRowModelsLogger = Logger(subsystem: "blue.catbird", category: "NativeFeedRow")

// MARK: - Native Row Post Models

/// The objects `PostView` owns for one post, created for a native feed row the first time the
/// row's options menu or action bar needs them: the state the menu's items and the presentations
/// read, the context menu's actions, the post's interaction view model, and the action bar's view
/// model. They are wired exactly as `PostView.setupPost` wires them, so the menu and the bar
  /// behave as on the SwiftUI row.
@MainActor
final class NativeRowPostModels {
  let postState: PostState
  let contextMenuViewModel: PostContextMenuViewModel
  let postViewModel: PostViewModel
  let actionViewModel: ActionButtonViewModel
  /// Reconciles the interaction view model with the shadow state, as `PostView` does when a row
  /// appears. Actions that toggle state wait for it, so a like or repost never starts from stale state.
  private var reconciliation: Task<Void, Never>?
  private var sourcePost: AppBskyFeedDefs.PostView?
  private var revision = 0
  private var isCancelled = false

  var uri: String { postState.currentPostBox.value.uri.uriString() }
  var cid: CIDString { postState.currentPostBox.value.cid }

  private(set) var allowsThreadSummary: Bool

  /// - Parameters:
  ///   - post: The feed payload the row was configured with. The view models and their
  ///     reconciliation with the shadow start from it, as `PostView.setupPost` does: reconciling
  ///     against a shadow-merged copy would read the shadow's own like or repost decision as the
  ///     server having caught up, retire it, and bring back a like or repost undone elsewhere.
  ///   - displayed: The shadow-merged copy the row shows; the menu's state starts from it.
  init(
    post: AppBskyFeedDefs.PostView,
    displayed: AppBskyFeedDefs.PostView,
    appState: AppState,
    allowsThreadSummary: Bool = false
  ) {
    self.allowsThreadSummary = allowsThreadSummary
    let state = PostState(postBox: EquatableBox(displayed), currentUserDid: appState.userDID)
    let viewModel = PostViewModel(post: post, appState: appState, visibilityContext: .public)
    let menuViewModel = PostContextMenuViewModel(
      appState: appState, post: post,
      allowsThreadSummary: allowsThreadSummary && (post.replyCount ?? 0) > 0,
      visibilityContext: .public)
    postState = state
    postViewModel = viewModel
    contextMenuViewModel = menuViewModel
    actionViewModel = ActionButtonViewModel(
      postId: post.uri.uriString(), postViewModel: viewModel, appState: appState)

    menuViewModel.onReportPost = { state.showingReportView = true }
    menuViewModel.onAddAuthorToList = { state.showingAddToListSheet = true }
    menuViewModel.onToggleBookmark = { [weak self] in
      Task { [weak self] in
        guard let self else { return }
        await self.reconciled()
        do {
          try await viewModel.toggleBookmark()
        } catch {
          nativeRowModelsLogger.error("Failed to toggle bookmark: \(error.localizedDescription, privacy: .public)")
          if let message = UserFacingError.message(
            for: error,
            action: String(localized: "update your bookmarks", comment: "Action phrase for error message when bookmarking or unbookmarking fails")
          ) {
            appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
          }
        }
      }
    }
    refresh(post: post, displayed: displayed, appState: appState)
  }

  /// Keeps presentation objects, but replaces their payload when the server refreshes viewer state.
  /// Each raw payload reconciles after the previous one, so an old actor hop cannot run after a
  /// newer reconciliation and acknowledge a fresh optimistic decision against stale server state.
  func refresh(
    post: AppBskyFeedDefs.PostView,
    displayed: AppBskyFeedDefs.PostView,
    appState: AppState,
    allowsThreadSummary: Bool = false
  ) {
    guard !isCancelled else { return }
    let summaryUpgraded = allowsThreadSummary && !self.allowsThreadSummary
    if summaryUpgraded {
      self.allowsThreadSummary = true
    }
    guard sourcePost != post else {
      if summaryUpgraded {
        contextMenuViewModel.configure(
          appState: appState, post: postState.currentPost,
          allowsThreadSummary: (postState.currentPost.replyCount ?? 0) > 0,
          visibilityContext: .public)
      }
      return
    }
    let isRefresh = sourcePost != nil
    sourcePost = post
    revision += 1
    let requestedRevision = revision
    if isRefresh {
      postState.currentPost = displayed
      contextMenuViewModel.configure(
        appState: appState, post: displayed,
        allowsThreadSummary: self.allowsThreadSummary && (displayed.replyCount ?? 0) > 0,
        visibilityContext: .public)
      postViewModel.configure(post: displayed, appState: appState, visibilityContext: .public)
    }
    let previous = reconciliation
    reconciliation = Task { [weak self] in
      await previous?.value
      guard let self, !self.isCancelled, !Task.isCancelled, self.revision == requestedRevision else { return }
      let merged = await appState.postShadowManager.reconcileAndMergeShadow(post: post, authoritative: isRefresh)
      guard !self.isCancelled, !Task.isCancelled, self.revision == requestedRevision else { return }
      self.postViewModel.configure(post: merged, appState: appState, visibilityContext: .public)
      self.postState.currentPost = merged
      self.contextMenuViewModel.configure(
        appState: appState, post: merged,
        allowsThreadSummary: self.allowsThreadSummary && (merged.replyCount ?? 0) > 0,
        visibilityContext: .public)
    }
  }

  /// Waits through any refresh that arrived while the previous reconciliation suspended.
  func reconciled() async {
    while !isCancelled {
      let waitingFor = revision
      await reconciliation?.value
      if waitingFor == revision { return }
    }
  }

  /// Stops the reconciliation.
  func cancel() {
    isCancelled = true
    reconciliation?.cancel()
  }
}

// MARK: - Presentation Model

/// Fullscreen image viewer request presented by `NativeRowPresentationHost` when a native image
/// grid (in a post or quoted post) is tapped.
struct NativeRowImageViewerRequest: Identifiable {
  let id = UUID()
  let images: [AppBskyEmbedImages.ViewImage]
  var currentIndex: Int
}

/// Alt text sheet payload presented when a native image's `ALT` badge is tapped.
struct NativeRowAltTextItem: Identifiable {
  let id = UUID()
  let altText: String
}

/// Fullscreen video player request presented by `NativeRowPresentationHost` when a native video
/// embed is tapped.
struct NativeRowFullscreenVideoRequest: Identifiable {
  let id = UUID()
  let player: AVPlayer
  let model: VideoModel
}

  /// Asks whether a media site may load in posts.
  struct ExternalMediaConsentRequest: Identifiable {
    let id = UUID()
    let provider: ExternalMediaProvider
    /// Runs once the choice is saved.
    let onAllow: () -> Void
  }

/// What the native rows of one feed are presenting: the options-menu presentations of the post
/// whose menu was opened last, a share sheet, the fullscreen image viewer, alt text previews,
/// and the fullscreen video player.
@MainActor
@Observable
final class NativeRowPresentationModel {
  /// The post whose menu opened last. Its `PostState` flags drive the sheets and alerts.
  private(set) var active: NativeRowPostModels?
  /// The post a share destination was chosen for.
  private(set) var sharePost: EquatableBox<AppBskyFeedDefs.PostView>?
  var shareDestination: PostShareDestination?
  /// The image viewer currently presented from a native image grid.
  var imageViewer: NativeRowImageViewerRequest?
  /// The alt text preview sheet currently presented from a native `ALT` badge.
  var altTextItem: NativeRowAltTextItem?
    /// Fullscreen video player currently presented from a native video embed.
  var fullscreenVideo: NativeRowFullscreenVideoRequest?
    /// Post revision history sheet presented from a stale-quote integrity chip.
    var revisionHistoryRequest: PostRevisionHistoryRequest?
    /// Cross-account Like / Repost sheet triggered by long-pressing Like or choosing Repost as…
    var crossAccountAction: CrossAccountPostActionRequest?
    /// The question whether a media site may load in posts, asked by a tap on its link.
    var externalMediaRequest: ExternalMediaConsentRequest?
    var externalMediaChoiceWasNotSaved = false

    func askForExternalMedia(_ provider: ExternalMediaProvider, onAllow: @escaping () -> Void) {
      externalMediaRequest = ExternalMediaConsentRequest(provider: provider, onAllow: onAllow)
    }

  /// Makes `models` the post whose presentations are shown. Ignored while another post's sheet or
  /// alert is up, which a menu cannot open over anyway.
  func activate(_ models: NativeRowPostModels) {
    guard active !== models else { return }
    if let active, active.postState.hasPresentation { return }
    active = models
  }

  /// Shows the chat or system share sheet for `post`.
  func share(_ post: AppBskyFeedDefs.PostView, destination: PostShareDestination) {
    sharePost = EquatableBox(post)
    shareDestination = destination
  }

  /// Presents `EnhancedImageViewer` on `images` starting at `initialIndex`.
  func presentImages(_ images: [AppBskyEmbedImages.ViewImage], initialIndex: Int) {
    guard !images.isEmpty else { return }
    let clamped = min(max(0, initialIndex), images.count - 1)
    imageViewer = NativeRowImageViewerRequest(images: images, currentIndex: clamped)
  }

  /// Presents `AltTextPreviewView` for `altText`.
  func presentAltText(_ altText: String) {
    guard !altText.isEmpty else { return }
    altTextItem = NativeRowAltTextItem(altText: altText)
  }

  /// Presents `FullscreenVideoPlayerView` for a native video embed's active player.
  func presentFullscreenVideo(player: AVPlayer, model: VideoModel) {
    VideoCoordinator.shared.setFullscreenActive(true, for: model.id)
    fullscreenVideo = NativeRowFullscreenVideoRequest(player: player, model: model)
  }

    /// Presents `PostRevisionHistory` for a quoted post whose live CID changed since quoting.
    func presentRevisionHistory(uri: ATProtocolURI) {
      revisionHistoryRequest = PostRevisionHistoryRequest(uri: uri)
    }

    /// Presents the cross-account Like / Repost sheet for `post`.
    func presentCrossAccountAction(for post: AppBskyFeedDefs.PostView, kind: CrossAccountPostActionKind) {
      crossAccountAction = CrossAccountPostActionRequest(post: post, kind: kind)
    }

  /// Forgets the active post if it is not presenting anything, for example after it left the feed.
  func deactivate(unless keep: (NativeRowPostModels) -> Bool) {
    guard let active, !active.postState.hasPresentation, !keep(active) else { return }
    self.active = nil
  }
}

// MARK: - Presentation Host

/// The invisible SwiftUI view that presents native rows' sheets, fullscreen image viewer, and
/// alerts. A feed controller hosts it once, at zero size and hidden from accessibility, so the
  /// options menu, share menu, image viewer, and alt-text sheet present exactly what the SwiftUI row
/// presents.
///
/// The environment must provide `AppState` and `SceneNavigationContext`.
struct NativeRowPresentationHost: View {
  @Environment(AppState.self) private var appState
  @Bindable var model: NativeRowPresentationModel
    let translator: FeedPostTranslator

  var body: some View {
    ZStack {
        FeedPostTranslationHost(translator: translator)
      if let active = model.active {
        Color.clear
          .modifier(PostPresentationsModifier(
            postState: active.postState, contextMenuViewModel: active.contextMenuViewModel,
            viewModel: active.postViewModel, visibilityContext: .public))
          .id(ObjectIdentifier(active))
      }
      if let sharePost = model.sharePost {
        Color.clear
          .postShareSheet(destination: $model.shareDestination, post: sharePost, appState: appState)
      }
    }
    .onChange(of: model.imageViewer?.id) { _, _ in
      guard let request = model.imageViewer else { return }
      let items = MediaViewerItem.makeItems(from: request.images, scopeID: "fallback-\(request.id.uuidString)")
      let viewerTheme = MediaZoomCoordinator.defaultDarkViewerTheme(
        accent: appState.themeManager.currentAccentColor
      )
      let presented = appState.mediaZoomCoordinator.presentViewer(
        items: items,
        initialIndex: request.currentIndex,
        fontManager: appState.fontManager,
        theme: viewerTheme,
        onDidDismiss: {
          if model.imageViewer?.id == request.id {
            model.imageViewer = nil
          }
        }
      )
      if presented == nil {
        model.imageViewer = nil
      }
    }
    .sheet(item: $model.altTextItem) { item in
        AltTextPreviewView(altText: item.altText, presentationMode: .sheet)
        .presentationDetents([.medium, .large])
    }
      .sheet(item: $model.revisionHistoryRequest) { request in
        PostRevisionHistory(uri: request.uri)
      }
      .modifier(ExternalMediaConsentAlerts(model: model))
      .sheet(item: $model.crossAccountAction) { request in
        MultiAccountPostActionSheet(request: request, primaryAppState: appState)
      }
    .fullScreenCover(item: $model.fullscreenVideo) { request in
      FullscreenVideoPlayerView(originalPlayer: request.player, model: request.model)
        .onDisappear {
          VideoCoordinator.shared.setFullscreenActive(false, for: request.model.id)
        }
    }
    .frame(width: 0, height: 0)
    .accessibilityHidden(true)
    .allowsHitTesting(false)
  }
}

  /// The question a tap on a media site's link asks the first time, in the words of `ExternalEmbedView`.
  private struct ExternalMediaConsentAlerts: ViewModifier {
    @Bindable var model: NativeRowPresentationModel
    @Environment(AppState.self) private var appState

    private var isAsking: Binding<Bool> {
      Binding(
        get: { model.externalMediaRequest != nil },
        set: { if !$0 { model.externalMediaRequest = nil } })
    }

    func body(content: Content) -> some View {
      content
        .alert(
          "Enable \(model.externalMediaRequest?.provider.displayName ?? "")?", isPresented: isAsking,
          presenting: model.externalMediaRequest
        ) { request in
          Button("Allow \(request.provider.displayName)") {
            guard appState.appSettings.applyExternalMediaConsent(.allow, providers: [request.provider]) else {
              model.externalMediaChoiceWasNotSaved = true
              return
            }
            request.onAllow()
          }
          Button("Cancel", role: .cancel) {}
        } message: { request in
          Text(
            "Playing embeds connects directly to third-party servers and may share your IP address or tracking data with \(request.provider.displayName)."
          )
        }
        .alert("Permission Wasn’t Saved", isPresented: $model.externalMediaChoiceWasNotSaved) {
          Button("OK", role: .cancel) {}
        } message: {
          Text(
            "The player remains blocked. Open External Media Permissions in Settings to retry saving this choice.")
        }
    }
  }
#endif
