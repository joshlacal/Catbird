import AVFoundation
import SwiftUI

struct StreamplaceVideoCard: View {
  let video: StreamplaceService.VideoRecord
  let thumbnail: CGImage?
  @Binding var activePreviewVideoID: String?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  @GestureState private var isHoldingPreview = false
  @State private var previewPlayer: AVPlayer?
  @State private var timeObserverToken: Any?
  @State private var isPreviewing = false
  @State private var previewFraction: Double = 0
  @State private var observedDuration: Double = 0
  @State private var scrubDrag = VideoScrubberDrag.undecided
  @State private var seekThrottle = VideoScrubberSeekThrottle()

  private var durationSeconds: Double {
    let raw = Double(video.video.duration ?? 0) / 1_000_000_000.0
    return VideoPlaybackTimeline.duration(raw)
  }

  private var effectiveDurationSeconds: Double {
    StreamplacePreviewLifecycle.effectiveDuration(
      recordDuration: durationSeconds,
      itemDuration: observedDuration
    )
  }

  private var badgeText: String {
    if isPreviewing, effectiveDurationSeconds > 0 {
      let current = InlineVideoTransportHelpers.formatTimecode(
        previewFraction * effectiveDurationSeconds,
        locale: locale
      )
      let total = InlineVideoTransportHelpers.formatTimecode(effectiveDurationSeconds, locale: locale)
      return "\(current) / \(total)"
    }
    return video.formattedDuration(locale: locale)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      // 16:9 Thumbnail with inline muted preview support
      GeometryReader { geometry in
        ZStack {
          if let previewPlayer, isPreviewing {
            PlayerLayerView(
              player: previewPlayer,
              gravity: .resizeAspectFill,
              shouldLoop: true,
              pausesOnDismantle: true,
              onLayerReady: nil
            )
            .background(CatbirdScrim.backdrop)
          } else if let thumbnail {
            Image(decorative: thumbnail, scale: 1.0)
              .resizable()
              .aspectRatio(16.0 / 9.0, contentMode: .fill)
              .clipped()
          } else {
            Rectangle()
              .fill(CatbirdScrim.backdrop)
              .overlay {
                ProgressView()
                  .tint(CatbirdScrim.inkPrimary)
              }
          }

          // Gentle upward dark atmospheric scrim
          CatbirdScrim.bottomGradient
            .allowsHitTesting(false)

          // Frosted circular play glyph when idle
          if !isPreviewing {
            Image(systemName: "play.fill")
              .appFont(AppTextRole.headline)
              .foregroundStyle(CatbirdScrim.inkPrimary)
              .frame(width: ControlHeight.md, height: ControlHeight.md)
              .catbirdGlass(.regular, in: Circle())
              .catbirdForcedDarkTheme()
              .accessibilityHidden(true)
          }

          // Duration badge and active inline preview scrub hairline
          VStack(spacing: 0) {
            Spacer()

            HStack {
              Spacer()
              Text(badgeText)
                .appFont(AppTextRole.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(CatbirdScrim.inkPrimary)
                .padding(.horizontal, Space.sm)
                .padding(.vertical, Space.hairline)
                .background(CatbirdScrim.statusBackdrop)
                .catbirdClipCapsule()
                .padding(Space.sm)
            }

            if isPreviewing {
              scrubHairline(width: geometry.size.width)
            }
          }
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .contentShape(Rectangle())
        .simultaneousGesture(inlinePreviewGesture(width: geometry.size.width))
      }
      .aspectRatio(16.0 / 9.0, contentMode: .fit)
      .catbirdClip(.md)

      // Title
      Text(video.video.title)
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.primary))
        .lineLimit(2)

      // Publish date
      Text(video.video.createdAt.date, style: .date)
        .appFont(AppTextRole.caption)
        .monospacedDigit()
        .foregroundStyle(theme.text(.secondary))
    }
    .padding(.vertical, Space.xs)
    .onChange(of: isHoldingPreview) { wasHolding, isHolding in
      if wasHolding && !isHolding {
        endInlinePreview()
      }
    }
    .onChange(of: activePreviewVideoID) { _, activeID in
      if StreamplacePreviewLifecycle.shouldEndPreview(
        activePreviewVideoID: activeID,
        cardVideoID: video.id,
        isPreviewing: isPreviewing
      ) {
        endInlinePreview()
      }
    }
    .onDisappear {
      endInlinePreview()
    }
    .accessibilityAction(named: Text("Preview", comment: "Accessibility action to toggle muted inline video preview")) {
      if isPreviewing {
        endInlinePreview()
      } else {
        startInlinePreview(at: 0)
      }
    }
  }
}

// MARK: - Inline Preview Controls & Lifecycle

extension StreamplaceVideoCard {
  private func scrubHairline(width: CGFloat) -> some View {
    let clampedFraction = min(1, max(0, previewFraction))
    let trackHeight = Space.xs
    let tickWidth = Space.xs + Space.hairline
    let tickHeight = Space.sm
    let tickOffset = StreamplacePreviewLifecycle.playheadTickOffset(
      fraction: clampedFraction,
      trackWidth: width,
      tickWidth: tickWidth
    )

    return ZStack(alignment: .bottomLeading) {
      Rectangle()
        .fill(CatbirdScrim.scrubberTrack)
        .frame(width: width, height: trackHeight)
      Rectangle()
        .fill(CatbirdScrim.scrubberFill)
        .frame(width: width * clampedFraction, height: trackHeight)
      Radius.capsule
        .fill(CatbirdScrim.scrubberFill)
        .frame(width: tickWidth, height: tickHeight)
        .offset(x: tickOffset)
    }
    .frame(width: width, height: tickHeight, alignment: .bottomLeading)
    .allowsHitTesting(false)
  }

  private func inlinePreviewGesture(width: CGFloat) -> some Gesture {
    LongPressGesture(minimumDuration: 0.35)
      .sequenced(before: DragGesture(minimumDistance: 0))
      .updating($isHoldingPreview) { value, state, _ in
        if case .second(true, _) = value {
          state = true
        }
      }
      .onChanged { value in
        guard case .second(true, let drag) = value else { return }
        if !isPreviewing {
          PlatformHaptics.light()
          startInlinePreview(at: 0)
        }
        guard let drag else { return }
        handlePreviewDrag(drag, width: width)
      }
      .onEnded { value in
        if case .second(true, _) = value {
          endInlinePreview()
        }
      }
  }

  private func handlePreviewDrag(_ value: DragGesture.Value, width: CGFloat) {
    guard width > 0 else { return }
    if scrubDrag == .undecided {
      let horizontal = abs(value.translation.width)
      let vertical = abs(value.translation.height)
      guard max(horizontal, vertical) >= VideoScrubberDrag.threshold else { return }
      guard InlineVideoTransportHelpers.allowsHorizontalScrub(startX: value.startLocation.x) else {
        scrubDrag = .paging
        return
      }
      scrubDrag.begin(translation: value.translation, currentTime: previewFraction)
      guard scrubDrag.isScrubbing else { return }
      PlatformHaptics.prepare(.light)
      seekThrottle.reset()
    }
    guard scrubDrag.isScrubbing else { return }
    let fraction = min(1, max(0, value.location.x / width))
    previewFraction = fraction
    seekPreview(toFraction: fraction)
  }

  private func startInlinePreview(at fraction: Double) {
    activePreviewVideoID = video.id
    previewFraction = min(1, max(0, fraction))
    if previewPlayer == nil {
      let player = AVPlayer(url: video.hlsURL)
      player.isMuted = true
      player.volume = 0
      player.preventsDisplaySleepDuringVideoPlayback = false
      previewPlayer = player
    }
    if let previewPlayer {
      startPreviewTimeObserver(for: previewPlayer)
    }
    isPreviewing = true
    if previewFraction > 0 {
      seekPreview(toFraction: previewFraction, force: true)
    }
    previewPlayer?.play()
  }

  private func startPreviewTimeObserver(for player: AVPlayer) {
    guard timeObserverToken == nil else { return }
    let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
    let fallbackDuration = durationSeconds
    let token = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak player] time in
      let seconds = time.seconds
      let itemDuration = player?.currentItem?.duration.seconds ?? 0
      let effectiveDuration = StreamplacePreviewLifecycle.effectiveDuration(
        recordDuration: fallbackDuration,
        itemDuration: itemDuration
      )
      guard
        let fraction = StreamplacePreviewLifecycle.playbackFraction(
          currentTime: seconds,
          duration: effectiveDuration
        )
      else { return }
      Task { @MainActor in
        guard let player, self.previewPlayer === player else { return }
        if itemDuration.isFinite && itemDuration > 0 && self.observedDuration != itemDuration {
          self.observedDuration = itemDuration
        }
        guard
          StreamplacePreviewLifecycle.shouldApplyObserverUpdate(
            isPreviewing: self.isPreviewing,
            scrubDrag: self.scrubDrag
          )
        else { return }
        self.previewFraction = fraction
      }
    }
    timeObserverToken = token
  }

  private func stopPreviewTimeObserver() {
    if let token = timeObserverToken {
      previewPlayer?.removeTimeObserver(token)
      timeObserverToken = nil
    }
  }

  private func seekPreview(toFraction fraction: Double, force: Bool = false) {
    let totalDuration = effectiveDurationSeconds
    guard let previewPlayer, totalDuration > 0 else { return }
    let seconds = VideoPlaybackTimeline.time(fraction * totalDuration, duration: totalDuration)
    if force || seekThrottle.shouldEmitSeek(to: seconds, now: ContinuousClock.now) {
      let target = CMTime(seconds: seconds, preferredTimescale: 600)
      previewPlayer.seek(to: target, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity)
    }
  }

  private func endInlinePreview() {
    stopPreviewTimeObserver()
    _ = scrubDrag.finish(at: nil)
    isPreviewing = false
    previewFraction = 0
    observedDuration = 0
    previewPlayer?.pause()
    previewPlayer?.replaceCurrentItem(with: nil)
    previewPlayer = nil
    activePreviewVideoID = StreamplacePreviewLifecycle.clearedActivePreviewID(
      current: activePreviewVideoID,
      endingCardID: video.id
    )
  }
}

/// Pure telemetry, scrubbing-gate, and list-coordination helpers for Streamplace inline video previews.
enum StreamplacePreviewLifecycle {
  static func effectiveDuration(recordDuration: Double, itemDuration: Double) -> Double {
    let metadataDuration = VideoPlaybackTimeline.duration(recordDuration)
    if metadataDuration > 0 {
      return metadataDuration
    }
    return VideoPlaybackTimeline.duration(itemDuration)
  }

  static func playbackFraction(currentTime: Double, duration: Double) -> Double? {
    guard currentTime.isFinite, currentTime >= 0 else { return nil }
    let total = VideoPlaybackTimeline.duration(duration)
    guard total > 0 else { return nil }
    return VideoPlaybackTimeline.progress(currentTime, duration: total)
  }

  static func shouldApplyObserverUpdate(isPreviewing: Bool, scrubDrag: VideoScrubberDrag) -> Bool {
    isPreviewing && !scrubDrag.isScrubbing
  }

  static func playheadTickOffset(fraction: Double, trackWidth: CGFloat, tickWidth: CGFloat) -> CGFloat {
    guard trackWidth > 0 else { return 0 }
    let clampedFraction = min(1, max(0, fraction))
    let fillWidth = trackWidth * clampedFraction
    return min(max(0, fillWidth - tickWidth / 2), max(0, trackWidth - tickWidth))
  }

  static func shouldEndPreview(activePreviewVideoID: String?, cardVideoID: String, isPreviewing: Bool) -> Bool {
    isPreviewing && activePreviewVideoID != cardVideoID
  }

  static func clearedActivePreviewID(current: String?, endingCardID: String) -> String? {
    current == endingCardID ? nil : current
  }
}
