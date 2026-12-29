import AVFoundation
import AVKit
import NukeUI
import SwiftUI

/// Pure policy determining whether a GIF tile or preview should autoplay looping video.
enum GifPlaybackPolicy {
  static func shouldAutoplay(
    isVisible: Bool,
    isSceneActive: Bool,
    reduceMotion: Bool,
    allowsPlaybackUnderReduceMotion: Bool = false
  ) -> Bool {
    guard isVisible, isSceneActive else { return false }
    if reduceMotion && !allowsPlaybackUnderReduceMotion {
      return false
    }
    return true
  }
}

/// A view that displays Tenor GIFs as looping MP4 videos for proper animation
struct GifVideoView: View {
  /// Which MP4 rendition to stream.
  enum Rendition: Equatable {
    /// The full-size rendition, for a GIF shown at composer width.
    case full
    /// The smallest rendition that still looks sharp at this pixel width, with a still
    /// poster until the first frame. Grids show many of these at once.
    case tile(pixelWidth: CGFloat)
  }

  let gif: TenorGif
  let onTap: () -> Void
  var rendition: Rendition = .full
  /// Explicit override for the minimal corner GIF indicator. Defaults to `false` for picker tiles
  /// and `true` for full composer attachment previews.
  var showsBadge: Bool?
  var allowsPlaybackUnderReduceMotion = false

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.catbirdTheme) private var theme

  @State private var player: AVPlayer?
  @State private var hasError = false
  @State private var isVisibleOnScreen = false
  /// Grid tiles start playing when about half visible, not at the first sliver (P179).
  private let visibilityThreshold: Double = 0.5
  @State private var observerToken: (any NSObjectProtocol)?

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var shouldShowBadge: Bool {
    showsBadge ?? !isTile
  }

  private var shouldAutoplay: Bool {
    GifPlaybackPolicy.shouldAutoplay(
      isVisible: isVisibleOnScreen,
      isSceneActive: scenePhase == .active,
      reduceMotion: effectiveReduceMotion,
      allowsPlaybackUnderReduceMotion: allowsPlaybackUnderReduceMotion
    )
  }

  var body: some View {
    Button(action: onTap) {
      Group {
        if hasError {
          // Fallback to static image if video fails
          fallbackImageView
        } else if let player, !effectiveReduceMotion || allowsPlaybackUnderReduceMotion {
          // Use existing PlayerLayerView for proper video rendering. It stays
          // transparent until its first frame, so the poster shows through.
          PlayerLayerView(
            player: player,
            gravity: .resizeAspectFill,
            shouldLoop: true
          )
          .aspectRatio(aspectRatio, contentMode: .fit)
          .background { posterView }
          .clipped()
        } else if isTile || effectiveReduceMotion {
          posterView
        } else {
          // Loading state
          loadingView
        }
      }
      .aspectRatio(aspectRatio, contentMode: .fit)
      .catbirdClip(.sm)
      .overlay(alignment: .bottomTrailing) {
        if shouldShowBadge {
          Text("GIF", comment: "Badge overlay indicating animated GIF media")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(CatbirdScrim.inkPrimary)
            .padding(.horizontal, Space.xs)
            .padding(.vertical, Space.hairline)
            .background(CatbirdScrim.statusBackdrop, in: Radius.xs.shape)
            .padding(Space.xs)
        }
      }
    }
    .buttonStyle(PlainButtonStyle())
    .accessibilityLabel(
      gif.content_description.isEmpty
        ? Text("GIF", comment: "Accessibility label for GIF without description")
        : Text(gif.content_description)
    )
    .onScrollVisibilityChange(threshold: visibilityThreshold) { isVisible in
      handleVisibilityChange(isVisible)
    }
    .onChange(of: scenePhase) { _, _ in
      syncPlaybackState()
    }
    .onChange(of: effectiveReduceMotion) { _, reduced in
      if reduced && !allowsPlaybackUnderReduceMotion {
        cleanupPlayer()
      } else {
        syncPlaybackState()
      }
    }
    .onDisappear {
      cleanupPlayer()
      isVisibleOnScreen = false
    }
  }

  @ViewBuilder
  private var fallbackImageView: some View {
    LazyImage(url: fallbackImageURL) { state in
      if let image = state.image {
        image
          .resizable()
          .aspectRatio(aspectRatio, contentMode: .fit)
          .clipped()
      } else if state.isLoading {
        loadingView
      } else {
        placeholderView
      }
    }
    .aspectRatio(aspectRatio, contentMode: .fit)
    .catbirdClip(.sm)
  }

  /// A still frame under the player until its first frame: a small one for tiles, the
  /// full-size preview for a full view such as the selected GIF in the composer. Before a
  /// full view has a player it keeps its spinner.
  @ViewBuilder
  private var posterView: some View {
    if let posterURL {
      LazyImage(url: posterURL) { state in
        if let image = state.image {
          image
            .resizable()
            .aspectRatio(aspectRatio, contentMode: .fill)
        } else {
          theme.surface(.elevated)
        }
      }
    } else {
      theme.surface(.elevated)
    }
  }

  @ViewBuilder
  private var loadingView: some View {
    Radius.sm.shape
      .fill(theme.surface(.elevated))
      .aspectRatio(aspectRatio, contentMode: .fit)
      .overlay(
        ProgressView()
      )
  }

  @ViewBuilder
  private var placeholderView: some View {
    Radius.sm.shape
      .fill(theme.surface(.card))
      .aspectRatio(aspectRatio, contentMode: .fit)
      .overlay(
        Image(systemName: "photo")
          .foregroundStyle(theme.text(.secondary))
      )
  }

  private func handleVisibilityChange(_ visible: Bool) {
    Task { @MainActor in
      guard visible != isVisibleOnScreen else { return }
      isVisibleOnScreen = visible
      syncPlaybackState()
    }
  }

  @MainActor
  private func syncPlaybackState() {
    guard !hasError else { return }
    if shouldAutoplay {
      if player == nil {
        setupVideoPlayer()
      } else {
        player?.play()
      }
    } else if effectiveReduceMotion && !allowsPlaybackUnderReduceMotion {
      cleanupPlayer()
    } else {
      player?.pause()
    }
  }

  @MainActor
  private func setupVideoPlayer() {
    guard shouldAutoplay else { return }
    guard player == nil else {
      player?.play()
      return
    }

    guard let videoURL = bestVideoURL else {
      hasError = true
      return
    }

    let playerItem = AVPlayerItem(url: videoURL)
    let avPlayer = AVPlayer(playerItem: playerItem)

    // Configure for GIF-like behavior (PlayerLayerView manages playback looping)
    avPlayer.isMuted = true  // GIFs are silent
    avPlayer.actionAtItemEnd = .none

    // Monitor for player errors
    observerToken = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime,
      object: playerItem,
      queue: .main
    ) { _ in
      self.hasError = true
    }

    self.player = avPlayer

    // Start playing immediately
    avPlayer.play()
  }

  @MainActor
  private func cleanupPlayer() {
    if let observerToken {
      NotificationCenter.default.removeObserver(observerToken)
      self.observerToken = nil
    }
    player?.pause()
    player = nil
  }
}

extension GifVideoView {
  var isTile: Bool {
    if case .tile = rendition { return true }
    return false
  }

  var bestVideoURL: URL? {
    Self.videoURL(for: gif, rendition: rendition)
  }

  static func videoURL(for gif: TenorGif, rendition: Rendition) -> URL? {
    switch rendition {
    case .full:
      return fullVideoURL(for: gif)
    case .tile(let pixelWidth):
      return tileVideoURL(for: gif, pixelWidth: pixelWidth) ?? fullVideoURL(for: gif)
    }
  }

  /// The smallest MP4 at least three quarters as wide as the tile, falling back to the
  /// regular MP4. Tiles never stream `loopedmp4`, which repeats the clip to lengthen it;
  /// the player loops by itself.
  private static func tileVideoURL(for gif: TenorGif, pixelWidth: CGFloat) -> URL? {
    let formats = gif.media_formats
    let ascending = [formats.nanomp4, formats.tinymp4, formats.mp4].compactMap { $0 }
    let minimumWidth = pixelWidth * 0.75
    let chosen =
      ascending.first { format in
        guard let width = format.dims.first else { return false }
        return CGFloat(width) >= minimumWidth
      } ?? formats.mp4 ?? ascending.last
    return chosen.flatMap { URL(string: $0.url) }
  }

  var posterURL: URL? {
    Self.posterURL(for: gif, rendition: rendition)
  }

  static func posterURL(for gif: TenorGif, rendition: Rendition) -> URL? {
    let formats = gif.media_formats
    let poster: TenorMediaItem?
    switch rendition {
    case .tile:
      poster = formats.tinygifpreview ?? formats.nanogifpreview ?? formats.gifpreview
    case .full:
      poster = formats.gifpreview ?? formats.tinygifpreview ?? formats.nanogifpreview
    }
    return poster.flatMap { URL(string: $0.url) }
  }

  /// Get the best video URL for animation from Tenor's media formats
  private static func fullVideoURL(for gif: TenorGif) -> URL? {
    // Priority: loopedmp4 > mp4 > tinymp4 > nanomp4
    if let loopedMP4 = gif.media_formats.loopedmp4 {
      return URL(string: loopedMP4.url)
    } else if let mp4 = gif.media_formats.mp4 {
      return URL(string: mp4.url)
    } else if let tinyMP4 = gif.media_formats.tinymp4 {
      return URL(string: tinyMP4.url)
    } else if let nanoMP4 = gif.media_formats.nanomp4 {
      return URL(string: nanoMP4.url)
    }
    return nil
  }

  /// Fallback image URL if video fails to load
  var fallbackImageURL: URL? {
    // Use preview images as fallback
    if let gifPreview = gif.media_formats.gifpreview {
      return URL(string: gifPreview.url)
    } else if let tinyGifPreview = gif.media_formats.tinygifpreview {
      return URL(string: tinyGifPreview.url)
    } else if let nanoGifPreview = gif.media_formats.nanogifpreview {
      return URL(string: nanoGifPreview.url)
    }
    return nil
  }

  /// Calculate aspect ratio from Tenor's media format dimensions
  var aspectRatio: CGFloat {
    func safeRatio(_ dims: [Int]) -> CGFloat? {
      guard dims.count >= 2 else { return nil }
      let width = CGFloat(dims[0])
      let height = CGFloat(dims[1])
      guard width > 0, height > 0 else { return nil }
      let ratio = width / height
      return (ratio.isFinite && ratio > 0) ? ratio : nil
    }

    // Try to get dimensions from the best available video format
    if let mp4 = gif.media_formats.mp4, let ratio = safeRatio(mp4.dims) {
      return ratio
    } else if let loopedMP4 = gif.media_formats.loopedmp4, let ratio = safeRatio(loopedMP4.dims) {
      return ratio
    } else if let tinyMP4 = gif.media_formats.tinymp4, let ratio = safeRatio(tinyMP4.dims) {
      return ratio
    }

    // Default to square aspect ratio if no/invalid dimensions available
    return 1.0
  }
}
