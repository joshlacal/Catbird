import AVFoundation
import NukeUI
import SwiftUI

/// Anchored bottom light-table preview drawer for inspecting, scrubbing, and describing a GIF
/// before confirming attachment.
struct GifLightTableDrawer: View {
  let gif: TenorGif
  @Binding var altText: String
  @Binding var externalScrubFraction: Double?
  let onDismiss: () -> Void
  let onAttach: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  @State private var player: AVPlayer?
  @State private var playbackState = GifLightTablePlaybackState()
  @State private var isScrubbing = false
  @State private var currentTime: Double = 0
  @State private var duration: Double = 0
  @State private var timeObserverToken: Any?
  @State private var timeObserverPlayer: AVPlayer?
  @State private var durationTask: Task<Void, Never>?

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var effectiveDuration: Double {
    duration > 0 ? duration : gif.estimatedLoopDuration
  }

  private var currentFraction: Double {
    guard effectiveDuration > 0 else { return 0 }
    return GifScrubberFormatter.clampedFraction(currentTime / effectiveDuration)
  }

  var body: some View {
    VStack(spacing: Space.md) {
      previewAndScrubberRow
      altTextFieldRow
      attachButton
    }
    .padding(.horizontal, Space.lg)
    .padding(.top, Space.md)
    .padding(.bottom, Space.lg)
    .background(theme.surface(.elevated))
    .overlay(alignment: .top) {
      CatbirdHairline()
    }
    .task(id: gif.id) {
      await loadSelectedGif()
    }
    .onChange(of: externalScrubFraction) { _, fraction in
      guard let fraction else { return }
      applyPlaybackAction(playbackState.applyExternalScrub())
      seekToFraction(fraction)
    }
    .onDisappear {
      cleanupPlayer()
    }
  }

  // MARK: - Subviews

  private var previewAndScrubberRow: some View {
    HStack(spacing: Space.md) {
      previewLoupeButton

      VStack(alignment: .leading, spacing: Space.xs) {
        HStack(spacing: Space.sm) {
          Text("Preview", comment: "Header label for GIF light-table preview drawer")
            .appFont(AppTextRole.footnote.weight(.medium))
            .foregroundStyle(theme.text(.primary))

          Spacer(minLength: 0)

          Text(
            GifScrubberFormatter.format(
              currentSeconds: currentTime,
              totalSeconds: effectiveDuration
            )
          )
          .appFont(AppTextRole.caption2)
          .monospacedDigit()
          .foregroundStyle(theme.text(.secondary))

          Button(action: onDismiss) {
            Image(systemName: "xmark")
              .catbirdSymbol(.compact, weight: .semibold)
              .foregroundStyle(theme.text(.secondary))
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close preview")
        }

        GifFrameScrubberTrack(
          fraction: currentFraction,
          onScrubStart: {
            isScrubbing = true
            applyPlaybackAction(playbackState.beginTrackScrub())
          },
          onScrubChanged: { fraction in
            seekToFraction(fraction)
          },
          onScrubEnd: { fraction in
            seekToFraction(fraction)
            isScrubbing = false
            applyPlaybackAction(playbackState.endTrackScrub(reduceMotion: effectiveReduceMotion))
          }
        )
      }
    }
  }

  private var previewLoupeButton: some View {
    Button(action: togglePlayback) {
      ZStack {
        posterFallback
        if let player {
          PlayerLayerView(
            player: player,
            gravity: .resizeAspectFill,
            shouldLoop: true
          )
        }
      }
      .frame(width: AvatarSize.xl, height: AvatarSize.xl)
      .catbirdClip(.sm)
      .overlay {
        Radius.sm.shape
          .strokeBorder(theme.border(.subtle), lineWidth: 1)
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(playbackState.toggleAccessibilityLabel)
  }

  @ViewBuilder
  private var posterFallback: some View {
    if let posterURL = GifVideoView.posterURL(for: gif, rendition: .full) {
      LazyImage(url: posterURL) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
        } else {
          theme.surface(.card)
        }
      }
    } else {
      theme.surface(.card)
    }
  }

  private var altTextFieldRow: some View {
    HStack(spacing: Space.sm) {
      TextField("Add alt text…", text: $altText)
        .textFieldStyle(.plain)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.primary))
        .accessibilityLabel("GIF alt text")

      if !altText.isEmpty {
        Text(verbatim: "\(altText.count)")
          .appFont(AppTextRole.caption2)
          .monospacedDigit()
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .padding(.horizontal, Space.md)
    .frame(minHeight: ControlHeight.minHitTarget)
    .background(theme.surface(.card), in: Radius.sm.shape)
    .overlay {
      Radius.sm.shape
        .strokeBorder(theme.border(.subtle), lineWidth: 1)
    }
  }

  private var attachButton: some View {
    Button(action: onAttach) {
      Text("Attach GIF", comment: "Primary button to attach the previewed GIF")
        .frame(maxWidth: .infinity)
    }
    .buttonStyle(.catbird(.primary, size: .lg))
    .accessibilityIdentifier("gif-light-table-attach")
  }
}

// MARK: - Playback & Scrubbing

extension GifLightTableDrawer {
  @MainActor
  private func loadSelectedGif() async {
    cleanupPlayer()
    currentTime = 0
    duration = gif.estimatedLoopDuration

    guard let videoURL = GifVideoView.videoURL(for: gif, rendition: .full) else { return }
    let item = AVPlayerItem(url: videoURL)
    let avPlayer = AVPlayer(playerItem: item)
    avPlayer.isMuted = true
    avPlayer.actionAtItemEnd = .none

    let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
    let token = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
      Task { @MainActor in
        guard !isScrubbing else { return }
        let seconds = time.seconds
        if seconds.isFinite, seconds >= 0 {
          currentTime = seconds
        }
      }
    }

    self.player = avPlayer
    self.timeObserverToken = token
    self.timeObserverPlayer = avPlayer

    durationTask = Task {
      if let loaded = try? await item.asset.load(.duration) {
        guard !Task.isCancelled else { return }
        let seconds = loaded.seconds
        if seconds.isFinite, seconds > 0 {
          await MainActor.run {
            self.duration = seconds
            if let pendingFraction = externalScrubFraction {
              applyPlaybackAction(playbackState.applyExternalScrub())
              seekToFraction(pendingFraction)
            }
          }
        }
      }
    }

    let initialAction = playbackState.configureInitialPlayback(
      hasInitialExternalScrub: externalScrubFraction != nil,
      reduceMotion: effectiveReduceMotion
    )
    applyPlaybackAction(initialAction)
    if let initialFraction = externalScrubFraction {
      seekToFraction(initialFraction)
    }
  }

  @MainActor
  private func togglePlayback() {
    guard player != nil else { return }
    let action = playbackState.togglePlayback()
    if action == .play {
      externalScrubFraction = nil
    }
    applyPlaybackAction(action)
  }

  @MainActor
  private func applyPlaybackAction(_ action: GifLightTablePlaybackAction) {
    switch action {
    case .play:
      player?.play()
    case .pause:
      player?.pause()
    }
  }

  @MainActor
  private func seekToFraction(_ fraction: Double) {
    let clamped = GifScrubberFormatter.clampedFraction(fraction)
    let total = effectiveDuration
    guard total > 0 else { return }
    let targetSeconds = clamped * total
    currentTime = targetSeconds
    let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)
    player?.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)
  }

  @MainActor
  private func cleanupPlayer() {
    durationTask?.cancel()
    durationTask = nil
    if let token = timeObserverToken, let observedPlayer = timeObserverPlayer {
      observedPlayer.removeTimeObserver(token)
    }
    timeObserverToken = nil
    timeObserverPlayer = nil
    player?.pause()
    player = nil
    playbackState.reset()
  }
}

// MARK: - Tactile Frame Scrubber Track

private struct GifFrameScrubberTrack: View {
  let fraction: Double
  let onScrubStart: () -> Void
  let onScrubChanged: (Double) -> Void
  let onScrubEnd: (Double) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var isDragging = false

  var body: some View {
    GeometryReader { geometry in
      let width = max(geometry.size.width, 1)
      let clamped = GifScrubberFormatter.clampedFraction(fraction)
      let thumbDiameter = Space.lg
      let travelWidth = max(width - thumbDiameter, 1)
      let thumbOffset = clamped * travelWidth

      ZStack(alignment: .leading) {
        Capsule(style: .continuous)
          .fill(theme.surface(.card))
          .frame(height: Space.xs)

        Capsule(style: .continuous)
          .fill(theme.accentChrome)
          .frame(width: max(Space.xs, thumbOffset + thumbDiameter / 2), height: Space.xs)

        Circle()
          .fill(theme.accentChrome)
          .frame(width: thumbDiameter, height: thumbDiameter)
          .overlay {
            Circle()
              .strokeBorder(theme.surface(.elevated), lineWidth: Space.hairline)
          }
          .offset(x: thumbOffset)
      }
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            if !isDragging {
              isDragging = true
              onScrubStart()
            }
            let next = GifScrubberFormatter.clampedFraction(Double(value.location.x / width))
            onScrubChanged(next)
          }
          .onEnded { value in
            let next = GifScrubberFormatter.clampedFraction(Double(value.location.x / width))
            isDragging = false
            onScrubEnd(next)
          }
      )
    }
    .frame(height: ControlHeight.minHitTarget)
    .accessibilityElement()
    .accessibilityLabel("Frame scrubber")
    .accessibilityValue("\(Int((GifScrubberFormatter.clampedFraction(fraction) * 100).rounded())) percent")
    .accessibilityAdjustableAction { direction in
      let step = 0.1
      let next: Double
      switch direction {
      case .increment:
        next = GifScrubberFormatter.clampedFraction(fraction + step)
      case .decrement:
        next = GifScrubberFormatter.clampedFraction(fraction - step)
      @unknown default:
        next = fraction
      }
      onScrubStart()
      onScrubChanged(next)
      onScrubEnd(next)
    }
  }
}
