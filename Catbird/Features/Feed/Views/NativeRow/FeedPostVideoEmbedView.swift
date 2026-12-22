#if os(iOS)
import AVFoundation
import Nuke
import OSLog
  import os
import Petrel
import UIKit

private let nativeVideoLogger = Logger(subsystem: "blue.catbird", category: "NativeFeedVideo")

// MARK: - Feed Post Video Embed View

/// Pure UIKit inline video & Bluesky-GIF embed for native feed rows (`app.bsky.embed.video#view`).
///
/// Renders a frame-0 Nuke memory-cached poster sized to the exact embed frame (`aspectFit` over
/// dark video canvas), then lazily attaches a reused `PlayerContainer` (`AVPlayerLayer`) only
/// after the cell settles in the viewport (`viewportSettleDelay`). Fast scrolls and flings cancel
/// before creating or registering any `AVPlayer`, eliminating `UIHostingConfiguration` layout and
/// `AVPlayer` churn during 120Hz scrolling.
@MainActor
final class FeedPostVideoEmbedView: UIView, UIGestureRecognizerDelegate {
  private static let viewportSettleDelay: Duration = .milliseconds(120)
  private static let positionObserverQueue = DispatchQueue(
    label: "blue.catbird.native-video.position-observer",
    qos: .utility
  )

  private let posterImageView = UIImageView()
  private var playerContainer: PlayerContainer?
  private var muteButton: UIButton?
  private var playOverlayView: UIView?
  private var playGlyphView: UIImageView?
  private var gifBadgeLabel: UILabel?

  private var content: NativeFeedRowEmbedContent.VideoContent?
  private var videoModel: VideoModel?
  private var activePlayer: AVPlayer?
  private var timeObserverToken: Any?
    private var observedPlaybackTime: OSAllocatedUnfairLock<Double?>?
  private var settleTask: Task<Void, Never>?
  private var setupTask: Task<Void, Never>?
  private var posterTask: ImageTask?
  private var posterToken = 0
  private var isInViewport = false
  private var autoplayEnabled = true
  private var largerBadges = false
  private var currentColors: NativeFeedRowCardColors = .fallback
  private var lastAltFont: UIFont?
  private var lastLaidOutBounds: CGSize = .zero
  private var appSettingsRef: AppSettings?

  var onOpenFullscreenVideo: ((AVPlayer, VideoModel) -> Void)?

  var posterImageForTesting: UIImage? { posterImageView.image }
  var isGifBadgeVisibleForTesting: Bool { gifBadgeLabel?.isHidden == false }
  var isPlayOverlayVisibleForTesting: Bool { playOverlayView?.isHidden == false }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    applyCatbirdCornerRadius(.md)

    posterImageView.contentMode = .scaleAspectFit
    posterImageView.clipsToBounds = true
    addSubview(posterImageView)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    tap.delegate = self
    addGestureRecognizer(tap)

    isAccessibilityElement = true
    accessibilityTraits = [.button, .startsMediaSession]
  }

  isolated deinit {
    settleTask?.cancel()
    setupTask?.cancel()
    posterTask?.cancel()
    if let token = timeObserverToken, let player = activePlayer {
      player.removeTimeObserver(token)
      timeObserverToken = nil
    }
      observedPlaybackTime = nil
    playerContainer?.player = nil
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func setCornerRadius(_ radius: Radius) {
    applyCatbirdCornerRadius(radius)
  }

  // MARK: - Configuration

  func configure(
    _ video: NativeFeedRowEmbedContent.VideoContent,
    targetSize: CGSize,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    autoplayVideos: Bool,
    largerAltTextBadges: Bool
  ) {
    let sameVideo = content?.modelID == video.modelID
    let previousAutoplay = autoplayEnabled
    let previousLargerBadges = largerBadges
    if !sameVideo {
        detachPlayer(preserveIfEngaged: true)
      videoModel = nil
    }

    content = video
    autoplayEnabled = autoplayVideos
    largerBadges = largerAltTextBadges
    currentColors = colors
    var needsOverlayLayout = false

    if backgroundColor !== colors.videoCanvasBackground {
      backgroundColor = colors.videoCanvasBackground
    }

    // Poster image: synchronous Nuke memory-cache hit on frame 0 matching off-main prefetch key.
    if let posterTask {
      posterTask.cancel()
      self.posterTask = nil
    }
    posterToken &+= 1
    let token = posterToken
    if let thumbURL = video.thumbnailURL, targetSize.width > 0, targetSize.height > 0 {
      let safeSize = CGSize(width: max(1, targetSize.width), height: max(1, targetSize.height))
      let request = ImageLoadingManager.thumbnailRequest(
        for: thumbURL, targetSize: safeSize, contentMode: .aspectFit)
      if let cached = ImageLoadingManager.cachedImage(for: request) {
        if posterImageView.image !== cached { posterImageView.image = cached }
      } else {
        if !sameVideo, posterImageView.image != nil { posterImageView.image = nil }
        posterTask = ImageLoadingManager.shared.pipeline.loadImage(with: request) { [weak self] result in
          guard let self, self.posterToken == token else { return }
          if case .success(let response) = result {
            self.posterImageView.image = response.image
          }
        }
      }
    } else if posterImageView.image != nil {
      posterImageView.image = nil
    }

    // GIF badge (lazy — only created for `presentation == "gif"`).
    if video.isGif {
      let badge = ensureGifBadgeLabel()
      let font = largerAltTextBadges ? typography.altBadgeLarge : typography.altBadgeRegular
      if lastAltFont !== font {
        lastAltFont = font
        badge.font = font
        needsOverlayLayout = true
      }
      if previousLargerBadges != largerAltTextBadges {
        needsOverlayLayout = true
      }
      if badge.textColor !== colors.mediaBadgeForeground {
        badge.textColor = colors.mediaBadgeForeground
      }
      if badge.backgroundColor !== colors.mediaBadgeBackground {
        badge.backgroundColor = colors.mediaBadgeBackground
      }
      if badge.isHidden {
        badge.isHidden = false
        needsOverlayLayout = true
      }
    } else if let badge = gifBadgeLabel, !badge.isHidden {
      badge.isHidden = true
    }

    // Play glyph overlay (lazy — mirrors `ModernVideoPlayerView`: shown when autoplay is disabled
    // and the non-GIF HLS video is not currently playing).
    let showPlayGlyph = !autoplayVideos && !video.isGif && (activePlayer == nil || videoModel?.isPlaying != true)
    if showPlayGlyph {
      let overlay = ensurePlayOverlay()
      if overlay.backgroundColor !== colors.mediaBadgeBackground {
        overlay.backgroundColor = colors.mediaBadgeBackground
      }
      if playGlyphView?.tintColor !== colors.mediaBadgeForeground {
        playGlyphView?.tintColor = colors.mediaBadgeForeground
      }
      if overlay.isHidden {
        overlay.isHidden = false
        needsOverlayLayout = true
      }
    } else if let overlay = playOverlayView, !overlay.isHidden {
      overlay.isHidden = true
    }

    // Hide mute button until an HLS player is active.
    if video.isGif || activePlayer == nil {
      if let muteButton, !muteButton.isHidden { muteButton.isHidden = true }
      accessibilityCustomActions = nil
    } else {
      updateMuteButtonAppearance()
    }

    // Respond to live Autoplay Videos preference toggles while visible (`NativeFeedRowCoordinator`
    // notifies `VideoCoordinator.shared.autoplayPreferenceDidChange()` once globally).
    if isInViewport, sameVideo, previousAutoplay != autoplayVideos, !video.isGif {
      if autoplayVideos {
        if activePlayer == nil {
          schedulePlayerAttachment(for: video)
        }
      } else {
        settleTask?.cancel()
        settleTask = nil
      }
    }

    accessibilityLabel = Self.buildAccessibilityLabel(for: video)
    if needsOverlayLayout || bounds.size != lastLaidOutBounds {
      setNeedsLayout()
    }
  }

  // MARK: - Viewport Lifecycle

  /// Called from `UICollectionViewDelegate.willDisplay`. Debounces `AVPlayer` attachment so
  /// rapid scrolls and flings paint only the cached poster without spinning up CoreMedia players.
  func didEnterViewport(appSettings: AppSettings) {
    appSettingsRef = appSettings
    isInViewport = true
    guard let video = content else { return }
    VideoCoordinator.shared.appSettings = appSettings

    if let model = videoModel, activePlayer != nil {
      VideoCoordinator.shared.updateVisibility(true, for: model.id, postDate: video.postDate, anchor: self)
      return
    }
    guard autoplayEnabled || video.isGif else { return }
    schedulePlayerAttachment(for: video)
  }

  /// Called from `UICollectionViewDelegate.didEndDisplaying`.
  func didLeaveViewport() {
    isInViewport = false
    settleTask?.cancel()
    settleTask = nil
    setupTask?.cancel()
    setupTask = nil
    detachPlayer(preserveIfEngaged: true)
    if let video = content, !autoplayEnabled, !video.isGif {
      let overlay = ensurePlayOverlay()
      if overlay.backgroundColor !== currentColors.mediaBadgeBackground {
        overlay.backgroundColor = currentColors.mediaBadgeBackground
      }
      if playGlyphView?.tintColor !== currentColors.mediaBadgeForeground {
        playGlyphView?.tintColor = currentColors.mediaBadgeForeground
      }
      if overlay.isHidden {
        overlay.isHidden = false
        setNeedsLayout()
      }
    }
  }

  func prepareForReuse() {
    isInViewport = false
    settleTask?.cancel()
    settleTask = nil
    setupTask?.cancel()
    setupTask = nil
    if let posterTask {
      posterTask.cancel()
      self.posterTask = nil
    }
    posterToken &+= 1
    detachPlayer(preserveIfEngaged: true)
    if let muteButton, !muteButton.isHidden { muteButton.isHidden = true }
    if let playOverlayView, !playOverlayView.isHidden { playOverlayView.isHidden = true }
    if let gifBadgeLabel, !gifBadgeLabel.isHidden { gifBadgeLabel.isHidden = true }
    accessibilityCustomActions = nil
    content = nil
    videoModel = nil
    onOpenFullscreenVideo = nil
    appSettingsRef = nil
  }

  /// Releases decoded poster references for an unconfigured reused cell (`clearContent()`).
  func clearImages() {
    if posterImageView.image != nil { posterImageView.image = nil }
  }

  /// Resolves this video view as the UIKit zoom source when it still hosts `expectedModelID`.
  func zoomSourceView(expectedModelID: String) -> UIView? {
    guard !isHidden, window != nil,
          content?.modelID == expectedModelID else {
      return nil
    }
    return self
  }

  func makeZoomSource(for modelID: String) -> NativeRowMediaZoomSource {
    NativeRowMediaZoomSource { [weak self] _ in
      self?.zoomSourceView(expectedModelID: modelID)
    }
  }

  // MARK: - Layout

  override func layoutSubviews() {
    super.layoutSubviews()
    lastLaidOutBounds = bounds.size
    if posterImageView.frame != bounds {
      posterImageView.frame = bounds
    }
    if let playerContainer, playerContainer.frame != bounds {
      playerContainer.frame = bounds
    }
    if let overlay = playOverlayView, !overlay.isHidden {
      let side: CGFloat = 52
      let target = CGRect(
        x: (bounds.width - side) / 2,
        y: (bounds.height - side) / 2,
        width: side,
        height: side
      )
      if overlay.frame != target {
        overlay.frame = target
        overlay.applyCatbirdCapsuleRadius()
      }
      if let glyph = playGlyphView {
        let glyphSide: CGFloat = 22
        let glyphFrame = CGRect(
          x: (side - glyphSide) / 2 + 1.5,
          y: (side - glyphSide) / 2,
          width: glyphSide,
          height: glyphSide
        )
        if glyph.frame != glyphFrame { glyph.frame = glyphFrame }
      }
    }
    if let muteButton, !muteButton.isHidden {
      let buttonSide = ControlHeight.minHitTarget
      let inset = Space.sm
      let target = CGRect(
        x: max(inset, bounds.width - inset - buttonSide),
        y: max(inset, bounds.height - inset - buttonSide),
        width: buttonSide,
        height: buttonSide
      )
      if muteButton.frame != target {
        muteButton.frame = target
        muteButton.applyCatbirdCapsuleRadius()
      }
    }
    if let badge = gifBadgeLabel, !badge.isHidden {
      let padH: CGFloat = largerBadges ? Space.sm : Space.xs
      let padV: CGFloat = largerBadges ? Space.xs : Space.hairline
      let minSide = AltTextBadgeMetrics.side(isLarge: largerBadges)
      let intrinsic = badge.intrinsicContentSize
      let w = max(minSide, ceil(intrinsic.width) + padH * 2)
      let h = ceil(intrinsic.height) + padV * 2
      let inset = Space.sm
      let target = CGRect(
        x: max(inset, bounds.width - inset - w),
        y: max(inset, bounds.height - inset - h),
        width: w,
        height: h
      )
      if badge.frame != target {
        badge.frame = target
        badge.applyCatbirdCapsuleRadius()
      }
    }
  }

  // MARK: - Player Setup & Teardown

  private func schedulePlayerAttachment(for video: NativeFeedRowEmbedContent.VideoContent) {
    settleTask?.cancel()
    let expectedID = video.modelID
    settleTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: Self.viewportSettleDelay)
      guard !Task.isCancelled, let self, self.isInViewport, self.content?.modelID == expectedID else {
        return
      }
      await self.prepareAndAttachPlayer(for: video, forcePlay: false)
    }
  }

  private func makeVideoModel(from video: NativeFeedRowEmbedContent.VideoContent) -> VideoModel {
    if let existing = videoModel, existing.id == video.modelID {
      return existing
    }
    let videoType: VideoModel.VideoType = video.isGif
      ? .bskyGif(playlistURL: video.playlistURL, cid: video.cid, aspectRatio: video.rawAspectRatio)
      : .hlsStream(playlistURL: video.playlistURL, cid: video.cid, aspectRatio: video.rawAspectRatio)
    let created = VideoModel(
      id: video.modelID,
      url: video.playlistURL,
      type: videoType,
      aspectRatio: video.aspectRatio,
      thumbnailURL: video.thumbnailURL,
      alt: video.alt
    )
    videoModel = created
    return created
  }

  private func prepareAndAttachPlayer(
    for video: NativeFeedRowEmbedContent.VideoContent,
    forcePlay: Bool
  ) async {
    let expectedID = video.modelID
    let model = makeVideoModel(from: video)

    if let player = activePlayer, player.currentItem != nil {
      if let appSettingsRef { VideoCoordinator.shared.appSettings = appSettingsRef }
      if !VideoCoordinator.shared.isRegistered(model.id) {
        VideoCoordinator.shared.register(model, player: player)
      }
      VideoCoordinator.shared.updateVisibility(true, for: model.id, postDate: video.postDate, anchor: self)
      if forcePlay {
        VideoCoordinator.shared.forcePlayVideo(model.id)
      }
      if !video.isGif { updateMuteButtonAppearance() }
      return
    }

    // Reuse a preserved or engaged player already held by `VideoCoordinator` (3s offscreen window,
    // PiP, or returning from fullscreen) instead of allocating a duplicate `AVPlayer`.
    if let existing = VideoCoordinator.shared.activeVideos[expectedID],
       existing.player.currentItem != nil,
       existing.player.status != .failed {
      videoModel = existing.model
      attachPreparedPlayer(existing.player, model: existing.model, video: video, forcePlay: forcePlay)
      return
    }

    setupTask?.cancel()
    let task = Task { @MainActor [weak self] in
      do {
        let player = try await VideoAssetManager.shared.preparePlayer(for: model)
        guard !Task.isCancelled, let self, self.content?.modelID == expectedID else {
          Self.disposeUnusedPlayerOffMain(player)
          return
        }
        guard self.isInViewport || forcePlay else {
          Self.disposeUnusedPlayerOffMain(player)
          return
        }
        self.attachPreparedPlayer(player, model: model, video: video, forcePlay: forcePlay)
      } catch {
        if !Task.isCancelled {
          nativeVideoLogger.debug("Failed to prepare native feed video \(expectedID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }
    }
    setupTask = task
    await task.value
  }

  private func attachPreparedPlayer(
    _ player: AVPlayer,
    model: VideoModel,
    video: NativeFeedRowEmbedContent.VideoContent,
    forcePlay: Bool
  ) {
    if let token = timeObserverToken, let existingPlayer = activePlayer {
      existingPlayer.removeTimeObserver(token)
      timeObserverToken = nil
    }
      observedPlaybackTime = nil
    player.currentItem?.preferredForwardBufferDuration = 2
    player.actionAtItemEnd = .none

    let container = ensurePlayerContainer()
    container.pausesOnDismantle = false
    container.shouldLoop = !video.isGif
    container.playerLayer.videoGravity = .resizeAspect
    if container.frame != bounds { container.frame = bounds }
    container.player = player
    if container.isHidden { container.isHidden = false }

    activePlayer = player
    player.isMuted = model.isMuted
    player.volume = model.isMuted ? 0 : model.volume
    if let appSettingsRef { VideoCoordinator.shared.appSettings = appSettingsRef }
    if model.isMuted { AudioSessionManager.shared.configureForSilentPlayback() }
    VideoCoordinator.shared.register(model, player: player)
    VideoCoordinator.shared.updateVisibility(true, for: model.id, postDate: video.postDate, anchor: self)
    if forcePlay {
      VideoCoordinator.shared.forcePlayVideo(model.id)
    }

    let positionKeys = [video.postID, model.id, video.cid.string]
      let observedTime = OSAllocatedUnfairLock<Double?>(initialState: nil)
      observedPlaybackTime = observedTime
    let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
    timeObserverToken = player.addPeriodicTimeObserver(
      forInterval: interval, queue: Self.positionObserverQueue
      ) { [positionKeys, observedTime] time in
      let seconds = time.seconds
      guard seconds.isFinite, seconds >= 0 else { return }
        observedTime.withLock { $0 = seconds }
      for key in positionKeys {
        VideoPlaybackPositionProvider.shared.setPosition(seconds, for: key)
      }
    }

    if let playOverlayView, !playOverlayView.isHidden {
      playOverlayView.isHidden = true
    }
    if !video.isGif {
      let button = ensureMuteButton()
      if button.isHidden {
        button.isHidden = false
        setNeedsLayout()
      }
      updateMuteButtonAppearance()
    }
  }

  private func detachPlayer(preserveIfEngaged: Bool) {
    guard let player = activePlayer else { return }
      if let video = content,
        let seconds = observedPlaybackTime?.withLock({ $0 }),
        seconds.isFinite, seconds >= 0
      {
        VideoPlaybackPositionProvider.shared.setPosition(seconds, for: video.postID)
        VideoPlaybackPositionProvider.shared.setPosition(seconds, for: video.modelID)
        VideoPlaybackPositionProvider.shared.setPosition(seconds, for: video.cid.string)
      }
    if let token = timeObserverToken {
      player.removeTimeObserver(token)
      timeObserverToken = nil
    }
      observedPlaybackTime = nil
    if let model = videoModel {
      if preserveIfEngaged && (
        VideoCoordinator.shared.isPictureInPictureActive(model.id)
        || VideoCoordinator.shared.shouldPreserveStream(for: model.id)
      ) {
        VideoCoordinator.shared.updateVisibility(false, for: model.id)
        playerContainer?.player = nil
        playerContainer?.isHidden = true
        if let muteButton, !muteButton.isHidden { muteButton.isHidden = true }
        accessibilityCustomActions = nil
        activePlayer = nil
        return
      }
      player.pause()
      model.isPlaying = false
      VideoCoordinator.shared.markForCleanup(model.id)
    } else {
      player.pause()
    }
    playerContainer?.player = nil
    playerContainer?.isHidden = true
    if let muteButton, !muteButton.isHidden { muteButton.isHidden = true }
    accessibilityCustomActions = nil
    activePlayer = nil
  }

  // MARK: - Interaction

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    if let muteButton, !muteButton.isHidden, let view = touch.view, view.isDescendant(of: muteButton) {
      return false
    }
    return true
  }

  @objc private func handleTap() {
    _ = activateVideo()
  }

  @objc private func handleMuteToggle() {
    guard let model = videoModel else { return }
    VideoCoordinator.shared.setUnmuted(model.id, unmuted: model.isMuted)
    updateMuteButtonAppearance()
  }

  private func activateVideo() -> Bool {
    guard let video = content else { return false }
    settleTask?.cancel()
    settleTask = nil
    let model = makeVideoModel(from: video)
    if let player = activePlayer, player.currentItem != nil, VideoCoordinator.shared.isRegistered(model.id) {
      if !model.isPlaying && (video.isGif || !autoplayEnabled) {
        VideoCoordinator.shared.forcePlayVideo(model.id)
        if let playOverlayView, !playOverlayView.isHidden {
          playOverlayView.isHidden = true
        }
        return true
      }
      if !video.isGif {
        onOpenFullscreenVideo?(player, model)
        return true
      }
      return true
    }
    Task { @MainActor [weak self] in
      await self?.prepareAndAttachPlayer(for: video, forcePlay: true)
    }
    return true
  }

  override func accessibilityActivate() -> Bool {
    activateVideo()
  }

  // MARK: - Lazy Subviews

  private func ensurePlayerContainer() -> PlayerContainer {
    if let playerContainer { return playerContainer }
    let container = PlayerContainer(frame: bounds)
    container.isUserInteractionEnabled = false
    container.isHidden = true
    insertSubview(container, aboveSubview: posterImageView)
    playerContainer = container
    return container
  }

  private func ensureMuteButton() -> UIButton {
    if let muteButton { return muteButton }
    let button = UIButton(type: .system)
    button.tintColor = currentColors.mediaBadgeForeground
    button.backgroundColor = currentColors.mediaBadgeBackground
    button.isHidden = true
    button.addTarget(self, action: #selector(handleMuteToggle), for: .touchUpInside)
    addSubview(button)
    muteButton = button
    return button
  }

  private func updateMuteButtonAppearance() {
    guard let muteButton, let model = videoModel else { return }
    let symbolName = model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
    let image = NativeRowSymbolCache.image(systemName: symbolName, pointSize: IconSize.sm)
    muteButton.setImage(image, for: .normal)
    muteButton.tintColor = currentColors.mediaBadgeForeground
    muteButton.backgroundColor = currentColors.mediaBadgeBackground
    let muteActionTitle = model.isMuted
      ? String(localized: "Unmute", comment: "Accessibility label for button to unmute video audio")
      : String(localized: "Mute", comment: "Accessibility label for button to mute video audio")
    muteButton.accessibilityLabel = muteActionTitle
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: muteActionTitle) { [weak self] _ in
        self?.handleMuteToggle()
        return true
      }
    ]
  }

  private func ensurePlayOverlay() -> UIView {
    if let playOverlayView { return playOverlayView }
    let container = UIView()
    container.isUserInteractionEnabled = false
    container.isAccessibilityElement = false
    container.isHidden = true

    let glyph = UIImageView(image: NativeRowSymbolCache.image(systemName: "play.fill", pointSize: IconSize.lg))
    glyph.contentMode = .scaleAspectFit
    glyph.isAccessibilityElement = false
    container.addSubview(glyph)
    addSubview(container)

    playOverlayView = container
    playGlyphView = glyph
    return container
  }

  private func ensureGifBadgeLabel() -> UILabel {
    if let gifBadgeLabel { return gifBadgeLabel }
    let label = UILabel()
    label.text = String(localized: "GIF", comment: "Badge label indicating an animated GIF")
    label.textAlignment = .center
    label.clipsToBounds = true
    label.isUserInteractionEnabled = false
    label.isAccessibilityElement = false
    label.isHidden = true
    addSubview(label)
    gifBadgeLabel = label
    return label
  }

  private static func disposeUnusedPlayerOffMain(_ player: AVPlayer) {
    player.pause()
    let box = UnusedVideoPlayerBox(player: player)
    Self.positionObserverQueue.async {
      box.player.replaceCurrentItem(with: nil)
    }
  }

  private static func buildAccessibilityLabel(for video: NativeFeedRowEmbedContent.VideoContent) -> String {
    if let alt = video.alt?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty {
      return video.isGif
        ? String(localized: "GIF: \(alt)", comment: "Accessibility label for an animated GIF with author-provided alt text")
        : String(localized: "Video: \(alt)", comment: "Accessibility label for a video with author-provided alt text")
    }
    return video.isGif
      ? String(localized: "GIF", comment: "Accessibility label for an animated GIF")
      : String(localized: "Video", comment: "Accessibility label for a video")
  }
}

private struct UnusedVideoPlayerBox: @unchecked Sendable {
  let player: AVPlayer
}
#endif
