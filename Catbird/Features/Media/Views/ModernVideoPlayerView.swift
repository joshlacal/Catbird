//
//  ModernVideoPlayerView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 10/24/24.
//

import AVKit
import Foundation
import Petrel
import NukeUI
import SwiftUI
import os.log

extension EnvironmentValues {
  @Entry var videoAutoplayPostDate: Date? = nil
}

// MARK: - Playback Position Provider

/// Registry for current playback positions of active videos (WS-J -> WS-E handoff)
public final class VideoPlaybackPositionProvider: @unchecked Sendable {
    public static let shared = VideoPlaybackPositionProvider()
    
    private let lock = NSLock()
    private var positions: [String: Double] = [:]
    
    public func setPosition(_ seconds: Double, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        positions[key] = seconds
    }
    
    public func getPosition(for key: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return positions[key]
    }
    
    public func removePosition(for key: String) {
        lock.lock()
        defer { lock.unlock() }
        positions.removeValue(forKey: key)
    }
    
    /// Look up position for any key matching postID, post URI, or CID
    public func getPosition(forSubject subjectKey: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        if let exact = positions[subjectKey] {
            return exact
        }
        for (k, v) in positions {
            if k.contains(subjectKey) || subjectKey.contains(k) {
                return v
            }
        }
        return nil
    }
}

// MARK: - Main Player View

struct ModernVideoPlayerView: View {
  private static let positionObserverQueue = DispatchQueue(
    label: "blue.catbird.video.position-observer",
    qos: .utility
  )
  private let logger = Logger(subsystem: "blue.catbird", category: "ModernVideoPlayerView")

  // MARK: - Properties
  let model: VideoModel
  @State private var player: AVPlayer?
  @State private var timeObserverToken: Any?
  @State private var currentTime: Double = 0
  @State private var duration: Double = 0
  @State private var bufferedTime: Double = 0
  @State private var inlineScrub = InlineVideoScrubState()
  @State private var setupFlight = PlayerSetupFlight()
  @State private var isVisible = false
  @State private var showControls = false
  @State private var isScrubbing = false
  @State private var controlsAutoHideTimer = InlineVideoControlsAutoHideTimer()
  @State private var showFullscreen = false
  @State private var loadFailed = false
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.videoAutoplayPostDate) private var autoplayPostDate
  @Environment(\.displayScale) private var displayScale
  @Environment(\.embedCornerRadius) private var embedCornerRadius
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
  @Environment(AppState.self) private var appState
  let postID: String
  private var preparePlayer: (@MainActor (VideoModel) async throws -> AVPlayer)?
  private var registerPlayer: (@MainActor (VideoModel, AVPlayer) -> Void)?

  // For iOS 18+ transitions
  @Namespace private var videoTransitionNamespace

  // Improved tap gesture tracking
  @GestureState private var isTapped = false

  // MARK: - Initializers

  // Primary initializer that takes a VideoModel directly
  init(
    model: VideoModel, postID: String,
    preparePlayer: (@MainActor (VideoModel) async throws -> AVPlayer)? = nil,
    registerPlayer: (@MainActor (VideoModel, AVPlayer) -> Void)? = nil
  ) {
    self.model = model
    self.postID = postID
    self.preparePlayer = preparePlayer
    self.registerPlayer = registerPlayer
  }

  // Convenience initializer for AppBskyEmbedVideo.View
  // Avoid copying large structs by extracting only needed fields
  init?(bskyVideo: AppBskyEmbedVideo.View, postID: String) {
    // Safely unwrap URL first
    guard let playlistURL = bskyVideo.playlist.url else {
      return nil
    }

    // Clamp to 3:4...2:1 (as PostVideoEmbedContent does) so tall videos letterbox
    // instead of filling the screen.
    let ar: CGFloat
    if let arIn = bskyVideo.aspectRatio, arIn.width > 0, arIn.height > 0 {
      ar = min(max(CGFloat(arIn.width) / CGFloat(arIn.height), 0.75), 2)
    } else {
      ar = 16.0 / 9.0
    }

    let aspectRatioStruct: VideoModel.AspectRatio? = bskyVideo.aspectRatio.map {
      VideoModel.AspectRatio(width: $0.width, height: $0.height)
    }

    // Build a stable ID without embedding large payloads
    let id = "\(postID)-\(bskyVideo.cid)"

    let videoType: VideoModel.VideoType
    if bskyVideo.presentation == "gif" {
      videoType = .bskyGif(
        playlistURL: playlistURL, cid: bskyVideo.cid, aspectRatio: aspectRatioStruct)
    } else {
      videoType = .hlsStream(
        playlistURL: playlistURL, cid: bskyVideo.cid, aspectRatio: aspectRatioStruct)
    }

    self.model = VideoModel(
      id: id,
      url: playlistURL,
      type: videoType,
      aspectRatio: ar,
      thumbnailURL: bskyVideo.thumbnail?.url,
      alt: bskyVideo.alt
    )
    self.postID = postID
  }

  // Convenience initializer for Tenor GIFs
  init?(tenorURL: URL, aspectRatio: CGFloat? = nil, postID: String) {
    let gifId = tenorURL.absoluteString
    guard let uri = URI(tenorURL.absoluteString) else {
      return nil
    }

    self.model = VideoModel(
      id: "\(postID)-tenor-\(gifId)",
      url: tenorURL,
      type: .tenorGif(uri),
      aspectRatio: aspectRatio ?? 1,
      thumbnailURL: nil  // Thumbnail will be set by ExternalEmbedView if available
    )
    self.postID = postID
  }

  // MARK: - Body
  var body: some View {
    let playerContainer = ZStack(alignment: .bottomTrailing) {
      // Video Player Layer
      ZStack {
        playerLayerView()

        // Show play glyph overlay only when no prepared player is showing the transport bar
        if shouldShowCenteredPlayOverlay {
          Image(systemName: "play.fill")
            .appFont(AppTextRole.title2)
            .foregroundStyle(CatbirdScrim.inkPrimary)
            .frame(width: 52, height: 52)
            .catbirdGlass(.clear, in: Circle())
            .catbirdForcedDarkTheme()
            .accessibilityHidden(true)
            .allowsHitTesting(false)  // Let taps pass through to the player
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { handleTap() }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(videoAccessibilityLabel)
      .accessibilityAddTraits(.startsMediaSession)
      .accessibilityAction {
        handleAccessibilityActivate()
      }

      // Inline HLS transport bar and scrub hairline
      if let player = player, case .hlsStream = model.type {
        videoControls(player: player)
      }

      if model.type.isGif {
        gifBadge
      }
    }

    let finalView = playerContainer
      .aspectRatio(model.aspectRatio, contentMode: .fit)
      #if os(macOS)
      .frame(minHeight: 300, maxHeight: 600)
      .frame(maxWidth: 800)
      #endif
      .task {
        if appState.appSettings.autoplayVideos || model.type.isGif {
          await setupPlayer()
        }
      }
      .onAppear {
        // The visible player belongs to the active account, so its settings decide autoplay.
        VideoCoordinator.shared.appSettings = appState.appSettings
        if let player = player {
          VideoCoordinator.shared.register(model, player: player)
        } else if appState.appSettings.autoplayVideos || model.type.isGif {
          Task { await setupPlayer() }
        }
      }
      .onDisappear {
        cancelControlsAutoHide()
        isScrubbing = false
        // Fullscreen presents over this view, firing onDisappear while the same
        // AVPlayer is still playing in the cover. Skipping cleanup keeps the
        // coordinator from muting/pausing the shared player.
        if !showFullscreen {
          cleanupPlayer()
        }
      }
#if os(iOS)
      .fullScreenCover(isPresented: $showFullscreen) {
        if let player = player {
          fullscreenPlayerView(player: player)
        }
      }
#elseif os(macOS)
      .sheet(isPresented: $showFullscreen) {
        if let player = player {
          fullscreenPlayerView(player: player)
        }
      }
#endif
      .onChange(of: scenePhase) { oldPhase, newPhase in
        handleScenePhaseChange(from: oldPhase, to: newPhase)
      }
      .onChange(of: appState.appSettings.autoplayVideos) { _, _ in
        VideoCoordinator.shared.autoplayPreferenceDidChange()
      }
      .onChange(of: showFullscreen) { _, isFullscreen in
        VideoCoordinator.shared.setFullscreenActive(isFullscreen, for: model.id)
        if isFullscreen {
          cancelControlsAutoHide()
          stopTimeObserver()
        } else {
          refreshControlsAutoHide()
          if let player, isVisible {
            syncPlaybackMetrics(from: player)
            startTimeObserver(for: player)
          }
        }
      }
      .onChange(of: model.isPlaying) { _, _ in
        refreshControlsAutoHide()
      }
      .onChange(of: voiceOverEnabled) { _, _ in
        refreshControlsAutoHide()
      }

    finalView
      .onScrollVisibilityChange(threshold: 0.5) { visible in
        isVisible = visible
        handleVisibilityChange(visible)
      }
  }

  // MARK: - View Components

  @ViewBuilder
  private func playerLayerView() -> some View {
    if let player = player {
      let playerView = PlayerLayerView(
        player: player,
        gravity: .resizeAspect,
        // Loop in-feed so videos don’t freeze on the last frame
        // For GIFs, VideoCoordinator handles looping manually to ensure it works even if the view is recycled
        // For HLS, we let the layer handle it
        shouldLoop: !model.type.isGif,
        pausesOnDismantle: false,
        onLayerReady: nil
      )
      // The layer is transparent until its first frame, so the poster shows instead of black.
      .background { videoPoster }

      playerView
        .matchedTransitionSource(id: model.id, in: videoTransitionNamespace) { source in
          source
            .clipShape(embedCornerRadius.shape)
        }

    } else if loadFailed {
      loadFailedView
    } else {
      videoPoster
        .overlay {
          if appState.appSettings.autoplayVideos || model.type.isGif {
            ProgressView().tint(CatbirdScrim.inkPrimary)
          }
        }
        .catbirdClip(embedCornerRadius)
    }
  }

  private var loadFailedView: some View {
    ZStack {
      if let thumbnailURL = model.thumbnailURL {
        VideoThumbnailView(thumbnailURL: thumbnailURL, aspectRatio: model.aspectRatio)
      } else {
        Rectangle()
          .fill(CatbirdScrim.statusBackdrop)
      }
      VStack(spacing: Space.sm) {
        Label(model.type.isGif ? "GIF Unavailable" : "Video Unavailable", systemImage: "exclamationmark.triangle")
          .appFont(AppTextRole.subheadline)
        Button("Try Again") {
          Task { await self.setupPlayer() }
        }
        .buttonStyle(.catbird(.glass, size: .sm))
      }
      .padding(Space.lg)
      .catbirdGlass(.regular, in: Radius.md.shape)
    }
    .catbirdClip(embedCornerRadius)
  }

  /// Fit on black matches `.resizeAspect`, so the first frame replaces the poster without a jump.
  private var videoPoster: some View {
    CatbirdScrim.backdrop.overlay {
      if let thumbnailURL = model.thumbnailURL {
        let clampedRatio = min(max(model.aspectRatio, 0.75), 2.0)
        let posterSize = CGSize(width: 380, height: 380 / clampedRatio)
        let request = ImageLoadingManager.thumbnailRequest(
          for: thumbnailURL,
          targetSize: posterSize,
          contentMode: .aspectFit
        )
        if let cached = ImageLoadingManager.cachedImage(for: request) {
          Image(platformImage: cached)
            .resizable()
            .scaledToFit()
        } else {
          LazyImage(request: request) { state in
            if let image = state.image {
              image.resizable().scaledToFit()
            }
          }
          .pipeline(ImageLoadingManager.shared.pipeline)
        }
      }
    }
  }

  private var videoAccessibilityLabel: Text {
    if loadFailed {
      if model.type.isGif {
        return Text("GIF unavailable", comment: "Accessibility label when an animated GIF fails to load")
      } else {
        return Text("Video unavailable", comment: "Accessibility label when a video fails to load")
      }
    }
    if let alt = model.alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
      if model.type.isGif {
        return Text("GIF: \(alt)", comment: "Accessibility label for an animated GIF with author-provided alt text")
      } else {
        return Text("Video: \(alt)", comment: "Accessibility label for a video with author-provided alt text")
      }
    }
    if model.type.isGif {
      return Text("GIF", comment: "Accessibility label for an animated GIF")
    } else {
      return Text("Video", comment: "Accessibility label for a video")
    }
  }

  /// Visual only: the player element's label (`videoAccessibilityLabel`)
  /// already tells VoiceOver this is a GIF.
  private var gifBadge: some View {
    MediaBadgeLabel(
      text: String(localized: "GIF", comment: "Badge label indicating an animated GIF"),
      isLarge: appState.appSettings.largerAltTextBadges
    )
    .padding(Space.sm)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var effectiveControlsVisible: Bool {
    InlineVideoControlsPolicy.shouldRevealControls(
      showControls: showControls,
      isPlaying: model.isPlaying,
      isScrubbing: isScrubbing,
      voiceOverEnabled: voiceOverEnabled
    )
  }

  private var shouldShowCenteredPlayOverlay: Bool {
    InlineVideoControlsPolicy.shouldShowCenteredPlayOverlay(
      hasPlayer: player != nil,
      isPlaying: model.isPlaying,
      autoplayVideos: appState.appSettings.autoplayVideos,
      loadFailed: loadFailed,
      isGif: model.type.isGif
    )
  }

  @ViewBuilder
  private func videoControls(player: AVPlayer) -> some View {
    InlineVideoTransportBar(
      isPlaying: model.isPlaying,
      isMuted: model.isMuted,
      currentTime: currentTime,
      duration: duration,
      bufferedTime: bufferedTime,
      isControlsVisible: effectiveControlsVisible,
      onTogglePlayPause: {
        toggleInlinePlayback()
        revealControlsAndScheduleAutoHide()
      },
      onToggleMute: {
        VideoCoordinator.shared.setUnmuted(model.id, unmuted: model.isMuted)
        revealControlsAndScheduleAutoHide()
      },
      onExpandFullscreen: {
        cancelControlsAutoHide()
        showFullscreen = true
      },
      onScrubBegin: {
        isScrubbing = true
        showControls = true
        cancelControlsAutoHide()
        inlineScrub.beginScrub(model: model, player: player)
      },
      onSeek: { seconds in
        cancelControlsAutoHide()
        seekInline(player: player, to: seconds)
      },
      onScrubEnd: { seconds in
        isScrubbing = false
        let clamped = inlineScrub.endScrub(
          at: seconds,
          duration: duration,
          model: model,
          player: player,
          coordinator: VideoCoordinator.shared
        )
        currentTime = clamped
        recordPlaybackPosition(clamped)
        revealControlsAndScheduleAutoHide()
      }
    )
    .catbirdClip(embedCornerRadius)
    .allowsHitTesting(effectiveControlsVisible)
    .zIndex(5)
  }

  private func toggleInlinePlayback() {
    inlineScrub.togglePlayback(model: model, coordinator: VideoCoordinator.shared)
  }

  private func seekInline(player: AVPlayer, to seconds: Double) {
    let clamped = inlineScrub.seek(
      to: seconds,
      duration: duration,
      model: model,
      player: player,
      coordinator: VideoCoordinator.shared
    )
    currentTime = clamped
    recordPlaybackPosition(clamped)
  }

  @ViewBuilder
  private func fullscreenPlayerView(player: AVPlayer) -> some View {
    let fullscreenView = FullscreenVideoPlayerView(originalPlayer: player, model: model)
    #if os(iOS)
    fullscreenView
      .navigationTransition(.zoom(sourceID: model.id, in: videoTransitionNamespace))
    #else
    fullscreenView
    #endif
  }

  // MARK: - Gesture Handling

  private func handleAccessibilityActivate() {
    if loadFailed || player == nil || player?.currentItem == nil || !VideoCoordinator.shared.isRegistered(model.id) {
      Task {
        await setupPlayer()
        VideoCoordinator.shared.forcePlayVideo(model.id)
      }
    } else if !model.isPlaying && !appState.appSettings.autoplayVideos {
      VideoCoordinator.shared.forcePlayVideo(model.id)
    } else if case .hlsStream = model.type, player != nil {
      showFullscreen = true
    }
  }

  private func handleTap() {
    if player == nil || player?.currentItem == nil || !VideoCoordinator.shared.isRegistered(model.id) {
      Task {
        await setupPlayer()
        VideoCoordinator.shared.forcePlayVideo(model.id)
      }
      return
    }

    if model.type.isGif {
      if !model.isPlaying {
        VideoCoordinator.shared.forcePlayVideo(model.id)
      }
      return
    }

    if case .hlsStream = model.type {
      if !model.isPlaying {
        VideoCoordinator.shared.forcePlayVideo(model.id)
        revealControlsAndScheduleAutoHide()
      } else {
        toggleControlsVisibility()
      }
    }
  }

  private func toggleControlsVisibility() {
    if showControls {
      showControls = false
      cancelControlsAutoHide()
    } else {
      revealControlsAndScheduleAutoHide()
    }
  }

  private func revealControlsAndScheduleAutoHide() {
    showControls = true
    refreshControlsAutoHide()
  }

  private func refreshControlsAutoHide() {
    let shouldSchedule = InlineVideoControlsPolicy.shouldScheduleAutoHide(
      showControls: showControls,
      isPlaying: model.isPlaying,
      isScrubbing: isScrubbing,
      voiceOverEnabled: voiceOverEnabled,
      isFullscreen: showFullscreen
    )
    if shouldSchedule {
      controlsAutoHideTimer.schedule {
        showControls = false
      }
    } else {
      controlsAutoHideTimer.cancel()
    }
  }

  private func cancelControlsAutoHide() {
    controlsAutoHideTimer.cancel()
  }

  // MARK: - Private Methods


  /// Appearance (`.task` and `.onAppear`), visibility, taps and Try Again can each ask for a
  /// player while preparation is suspended on asset loading. They share one setup, so one
  /// AVPlayer is prepared, and every caller resumes after that setup has finished, by which
  /// point its player is registered or `loadFailed` is set.
  private func setupPlayer() async {
    await setupFlight.run { await prepareAndRegisterPlayer() }
  }

  private func prepareAndRegisterPlayer() async {
    // Check if we already have a working, registered player
    if let player {
      let isReady = player.currentItem != nil || preparePlayer != nil
      if isReady && (registerPlayer != nil || VideoCoordinator.shared.isRegistered(model.id)) {
        logger.debug("📺 Player already exists and is registered for \(model.id), skipping setup")
        return
      }

      if isReady {
        logger.debug("📺 Player exists with item but unregistered for \(model.id), re-registering")
        registerPreparedPlayer(player)
        return
      }
    }
    loadFailed = false

    // Create player
    do {
      let newPlayer = try await makePlayer()
      await MainActor.run {
        self.player = newPlayer
        registerPreparedPlayer(newPlayer)
        syncPlaybackMetrics(from: newPlayer)
        if isVisible && !showFullscreen {
          startTimeObserver(for: newPlayer)
        }
      }
    } catch {
      logger.debug("Failed to setup player: \(error)")
      if !Task.isCancelled {
        loadFailed = true
      }
    }
  }

  private func makePlayer() async throws -> AVPlayer {
    if let preparePlayer {
      return try await preparePlayer(model)
    }
    if let pictureInPicturePlayer = adoptPictureInPicturePlayer() {
      return pictureInPicturePlayer
    }
    return try await VideoAssetManager.shared.preparePlayer(for: model)
  }

  /// Reuses the player Picture in Picture is already showing for this video, copying its playback
  /// state onto `model`, so returning to the post doesn't restart playback. `nil` when there is none.
  private func adoptPictureInPicturePlayer() -> AVPlayer? {
    guard registerPlayer == nil,
      VideoCoordinator.shared.isPictureInPictureActive(model.id),
      let existing = VideoCoordinator.shared.activeVideos[model.id],
      existing.player.currentItem != nil,
      existing.player.status != .failed
    else { return nil }
    model.isMuted = existing.model.isMuted
    model.volume = existing.model.volume
    model.isPlaying = existing.model.isPlaying
    return existing.player
  }

  private func registerPreparedPlayer(_ player: AVPlayer) {
    if registerPlayer == nil, VideoCoordinator.shared.isPictureInPictureActive(model.id) {
      VideoCoordinator.shared.appSettings = appState.appSettings
      VideoCoordinator.shared.adoptModelDuringPictureInPicture(model)
      return
    }
    // A new model supplies the muted default. Recreating a player for an
    // existing model must retain the user's current mute and volume choices.
    player.isMuted = model.isMuted
    player.volume = model.isMuted ? 0 : model.volume
    if let registerPlayer {
      registerPlayer(model, player)
    } else {
      VideoCoordinator.shared.appSettings = appState.appSettings
      if model.isMuted { AudioSessionManager.shared.configureForSilentPlayback() }
      VideoCoordinator.shared.register(model, player: player)
    }
  }

  private func cleanupPlayer() {
    if let player = player {
      let seconds = player.currentTime().seconds
      if seconds.isFinite && seconds >= 0 {
        recordPlaybackPosition(seconds)
      }
    }
    stopTimeObserver()
    
    if VideoCoordinator.shared.isPictureInPictureActive(model.id) {
      logger.debug("📺 PiP active for \(model.id), keeping player alive")
      VideoCoordinator.shared.updateVisibility(false, for: model.id)
      return
    }

    if VideoCoordinator.shared.shouldPreserveStream(for: model.id) {
      logger.debug("💾 Preserving video stream for \(model.id) during scroll")
      VideoCoordinator.shared.updateVisibility(false, for: model.id)
      return
    }

    logger.debug("🧹 Fully cleaning up video \(model.id)")
    if case .hlsStream = model.type {
    }
    player?.pause()
    model.isPlaying = false
    VideoCoordinator.shared.markForCleanup(model.id)
    player = nil
  }

  private func handleScenePhaseChange(from oldPhase: ScenePhase, to newPhase: ScenePhase) {
    switch newPhase {
    case .active:
      if !VideoCoordinator.shared.isPictureInPictureActive(model.id) {
        handleVisibilityChange(isVisible)
      }
    case .background, .inactive:
      // Pausing here would end an active PiP session when the app backgrounds
      if !VideoCoordinator.shared.isPictureInPictureActive(model.id) {
        VideoCoordinator.shared.updateVisibility(false, for: model.id)
      }
    @unknown default:
      break
    }
  }


  private func handleVisibilityChange(_ visible: Bool) {
    VideoCoordinator.shared.updateVisibility(visible, for: model.id, postDate: autoplayPostDate)
    if visible {
      if appState.appSettings.autoplayVideos || model.type.isGif,
        player == nil || player?.currentItem == nil || !VideoCoordinator.shared.isRegistered(model.id)
      {
        Task { await setupPlayer() }
      } else if let player, !showFullscreen {
        syncPlaybackMetrics(from: player)
        startTimeObserver(for: player)
      }
    } else {
      cancelControlsAutoHide()
      stopTimeObserver()
    }
  }

  private func positionKeys() -> [String] {
    var keys = [postID, model.id]
    switch model.type {
    case .hlsStream(_, let cid, _), .bskyGif(_, let cid, _):
      keys.append(cid.string)
    default:
      break
    }
    return keys
  }

  private func recordPlaybackPosition(_ seconds: Double) {
    for key in positionKeys() {
      VideoPlaybackPositionProvider.shared.setPosition(seconds, for: key)
    }
  }

  private func syncPlaybackMetrics(from targetPlayer: AVPlayer) {
    let seconds = targetPlayer.currentTime().seconds
    if seconds.isFinite && seconds >= 0 {
      currentTime = seconds
    }
    if let itemDuration = targetPlayer.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
      duration = itemDuration
    }
    bufferedTime = InlineVideoTransportHelpers.bufferedSeconds(for: targetPlayer.currentItem)
  }

  private func startTimeObserver(for targetPlayer: AVPlayer) {
    guard timeObserverToken == nil else { return }
    let isHLS: Bool
    if case .hlsStream = model.type {
      isHLS = true
    } else {
      isHLS = false
    }
    let interval = CMTime(seconds: isHLS ? 0.25 : 0.5, preferredTimescale: 600)
    let keys = positionKeys()
    let token = targetPlayer.addPeriodicTimeObserver(
      forInterval: interval,
      queue: Self.positionObserverQueue
    ) { [weak targetPlayer] time in
      let seconds = time.seconds
      guard seconds.isFinite, seconds >= 0 else { return }
      for key in keys {
        VideoPlaybackPositionProvider.shared.setPosition(seconds, for: key)
      }
      guard isHLS else { return }
      let itemDuration = targetPlayer?.currentItem?.duration.seconds ?? 0
      let buffered = InlineVideoTransportHelpers.bufferedSeconds(for: targetPlayer?.currentItem)
      Task { @MainActor in
        self.currentTime = seconds
        if itemDuration.isFinite && itemDuration > 0 {
          self.duration = itemDuration
        }
        self.bufferedTime = buffered
      }
    }
    timeObserverToken = token
  }

  private func stopTimeObserver() {
    if let token = timeObserverToken {
      player?.removeTimeObserver(token)
      timeObserverToken = nil
    }
  }
}

// MARK: - Player Setup Flight

/// Runs one player setup at a time for a `ModernVideoPlayerView`. A caller that arrives while a
/// setup is running waits for it instead of starting another.
@MainActor
private final class PlayerSetupFlight {
  private var inFlight: Task<Void, Never>?

  /// Runs `setup`, or joins the setup already running, and returns when that setup finishes.
  func run(_ setup: @escaping @MainActor () async -> Void) async {
    if let inFlight {
      await inFlight.value
      return
    }
    let flight = Task { @MainActor in
      await setup()
      // The body starts only after `inFlight` is assigned below, because this caller holds the
      // main actor until it awaits. Clearing here, not after the await, means a caller arriving
      // once the setup has finished starts a new one rather than joining a finished run.
      self.inFlight = nil
    }
    inFlight = flight
    await flight.value
  }
}

// MARK: - Helper Components

/// Video thumbnail view for showing previews
struct VideoThumbnailView: View {
  let thumbnailURL: URL
  let aspectRatio: CGFloat

  var body: some View {
    let clampedRatio = min(max(aspectRatio, 0.75), 2.0)
    let thumbSize = CGSize(width: 380, height: 380 / clampedRatio)
    let request = ImageLoadingManager.thumbnailRequest(
      for: thumbnailURL,
      targetSize: thumbSize,
      contentMode: .aspectFill
    )
    if let cached = ImageLoadingManager.cachedImage(for: request) {
      Image(platformImage: cached)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipped()
    } else {
      LazyImage(request: request) { state in
        if let image = state.image {
          image
            .resizable()
            .aspectRatio(contentMode: .fill)
        } else {
          Rectangle()
            .fill(CatbirdScrim.statusBackdrop)
        }
      }
      .pipeline(ImageLoadingManager.shared.pipeline)
      .aspectRatio(aspectRatio, contentMode: .fit)
      .clipped()
    }
  }
}
