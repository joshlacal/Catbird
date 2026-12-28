import AVFoundation
import AVKit
import NukeUI
import SwiftUI

// MARK: - Category Card View

struct CategoryCardView: View {
  let category: TenorCategory
  let onTap: () -> Void
  @Environment(\.catbirdTheme) private var theme
  @State private var featuredGif: TenorGif?
  @State private var isLoadingFeaturedGif = false

  var body: some View {
    Button(action: onTap) {
      VStack(spacing: Space.sm) {
        Group {
          if let featuredGif {
            AnimatedCategoryGifView(gif: featuredGif)
          } else if isLoadingFeaturedGif {
            loadingView
          } else {
            staticImageView
          }
        }
        .frame(height: 100)
        .catbirdClip(.md)
        .clipped()

        Text(category.name)
          .appFont(AppTextRole.caption.weight(.medium))
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .foregroundStyle(theme.text(.primary))
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(PlainButtonStyle())
    .task {
      await loadFeaturedGif()
    }
  }

  @ViewBuilder
  private var staticImageView: some View {
    LazyImage(url: URL(string: category.image)) { state in
      if let image = state.image {
        image
          .resizable()
          .scaledToFill()
          .frame(height: 100)
          .clipped()
      } else if state.isLoading {
        loadingView
      } else {
        placeholderView
      }
    }
    .pipeline(ImageLoadingManager.shared.pipeline)
    .priority(.normal)
  }

  @ViewBuilder
  private var loadingView: some View {
    Radius.md.shape
      .fill(theme.surface(.elevated))
      .frame(height: 100)
      .overlay(
        ProgressView()
          .controlSize(.regular)
      )
  }

  @ViewBuilder
  private var placeholderView: some View {
    Radius.md.shape
      .fill(theme.surface(.card))
      .frame(height: 100)
      .overlay(
        VStack(spacing: Space.xs) {
          Image(systemName: "photo")
            .appFont(size: 24)
            .foregroundStyle(theme.text(.secondary))
          Text("GIF", comment: "Placeholder label for a GIF category tile")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
        }
      )
  }

  private func loadFeaturedGif() async {
    isLoadingFeaturedGif = true

    do {
      let encodedQuery = category.searchterm.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
      guard let url = URL(string: "https://catbird.blue/klipy/v2/search?q=\(encodedQuery)&limit=1") else {
        isLoadingFeaturedGif = false
        return
      }
      let (data, _) = try await URLSession.shared.data(from: url)
      let response = try JSONDecoder().decode(TenorSearchResponse.self, from: data)

      await MainActor.run {
        if let firstGif = response.results.first {
          self.featuredGif = firstGif
        }
        self.isLoadingFeaturedGif = false
      }
    } catch {
      await MainActor.run {
        self.isLoadingFeaturedGif = false
      }
    }
  }
}

// MARK: - Animated Category GIF View

struct AnimatedCategoryGifView: View {
  let gif: TenorGif

  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.catbirdTheme) private var theme

  @State private var player: AVPlayer?
  @State private var hasError = false
  @State private var isVisibleOnScreen = false
  @State private var failureObserver: (any NSObjectProtocol)?

  private let visibilityThreshold: Double = 0.5

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var shouldAutoplay: Bool {
    GifPlaybackPolicy.shouldAutoplay(
      isVisible: isVisibleOnScreen,
      isSceneActive: scenePhase == .active,
      reduceMotion: effectiveReduceMotion
    )
  }

  var body: some View {
    Group {
      if hasError {
        SimpleGifView(gif: gif, onTap: {})
          .allowsHitTesting(false)
      } else if let player, !effectiveReduceMotion {
        PlayerLayerView(
          player: player,
          gravity: .resizeAspectFill,
          shouldLoop: true
        )
        .aspectRatio(2.0, contentMode: .fill)
        .background { posterView }
        .clipped()
      } else {
        posterView
      }
    }
    .onScrollVisibilityChange(threshold: visibilityThreshold) { isVisible in
      isVisibleOnScreen = isVisible
      syncPlaybackState()
    }
    .onChange(of: scenePhase) { _, _ in
      syncPlaybackState()
    }
    .onChange(of: effectiveReduceMotion) { _, reduced in
      if reduced {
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
  private var posterView: some View {
    if let posterURL = GifVideoView.posterURL(for: gif, rendition: .tile(pixelWidth: 200)) {
      LazyImage(url: posterURL) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          Radius.md.shape
            .fill(theme.surface(.elevated))
        }
      }
      .pipeline(ImageLoadingManager.shared.pipeline)
    } else {
      Radius.md.shape
        .fill(theme.surface(.elevated))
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
    } else if effectiveReduceMotion {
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

    avPlayer.isMuted = true
    avPlayer.actionAtItemEnd = .none

    failureObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime,
      object: playerItem,
      queue: .main
    ) { _ in
      self.hasError = true
    }

    self.player = avPlayer
    avPlayer.play()
  }

  private func cleanupPlayer() {
    if let failureObserver {
      NotificationCenter.default.removeObserver(failureObserver)
      self.failureObserver = nil
    }
    player?.pause()
    player = nil
  }

  private var bestVideoURL: URL? {
    if let nanoMP4 = gif.media_formats.nanomp4 {
      return URL(string: nanoMP4.url)
    } else if let tinyMP4 = gif.media_formats.tinymp4 {
      return URL(string: tinyMP4.url)
    } else if let loopedMP4 = gif.media_formats.loopedmp4 {
      return URL(string: loopedMP4.url)
    } else if let mp4 = gif.media_formats.mp4 {
      return URL(string: mp4.url)
    }
    return nil
  }
}

// MARK: - GIF Grid Item View

struct GifGridItemView: View {
  let gif: TenorGif
  let onTap: () -> Void

  var body: some View {
    GifVideoView(gif: gif, onTap: onTap)
  }
}
