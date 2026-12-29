import AVFoundation
import SwiftUI

struct StreamplaceVideoCard: View {
  let video: StreamplaceService.VideoRecord
  let thumbnail: CGImage?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  @GestureState private var trackingDrag = false
  @State private var previewPlayer: AVPlayer?
  @State private var isPreviewing = false
  @State private var previewFraction: Double = 0
  @State private var scrubDrag = VideoScrubberDrag.undecided
  @State private var seekThrottle = VideoScrubberSeekThrottle()

  private var durationSeconds: Double {
    let raw = Double(video.video.duration ?? 0) / 1_000_000_000.0
    return VideoPlaybackTimeline.duration(raw)
  }

  private var badgeText: String {
    if isPreviewing, durationSeconds > 0 {
      let current = InlineVideoTransportHelpers.formatTimecode(previewFraction * durationSeconds, locale: locale)
      let total = InlineVideoTransportHelpers.formatTimecode(durationSeconds, locale: locale)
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
              ZStack(alignment: .leading) {
                Rectangle()
                  .fill(CatbirdScrim.scrubberTrack)
                  .frame(width: geometry.size.width, height: Space.xs)
                Rectangle()
                  .fill(CatbirdScrim.scrubberFill)
                  .frame(width: geometry.size.width * previewFraction, height: Space.xs)
              }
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
    .onChange(of: trackingDrag) { _, active in
      if !active && scrubDrag != .undecided {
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

  private func inlinePreviewGesture(width: CGFloat) -> some Gesture {
    let longPress = LongPressGesture(minimumDuration: 0.35)
      .onEnded { _ in
        PlatformHaptics.light()
        startInlinePreview(at: 0)
      }

    let horizontalScrub = DragGesture(minimumDistance: VideoScrubberDrag.threshold)
      .updating($trackingDrag) { _, active, _ in active = true }
      .onChanged { value in
        guard width > 0 else { return }
        if scrubDrag == .undecided {
          guard InlineVideoTransportHelpers.allowsHorizontalScrub(startX: value.startLocation.x) else {
            scrubDrag = .paging
            return
          }
          scrubDrag.begin(translation: value.translation, currentTime: previewFraction)
          guard scrubDrag.isScrubbing else { return }
          PlatformHaptics.prepare(.light)
          seekThrottle.reset()
          let initialFraction = min(1, max(0, value.location.x / width))
          startInlinePreview(at: initialFraction)
        }
        guard scrubDrag.isScrubbing else { return }
        let fraction = min(1, max(0, value.location.x / width))
        previewFraction = fraction
        seekPreview(toFraction: fraction)
      }
      .onEnded { _ in
        endInlinePreview()
      }

    return longPress.simultaneously(with: horizontalScrub)
  }

  private func startInlinePreview(at fraction: Double) {
    previewFraction = min(1, max(0, fraction))
    if previewPlayer == nil {
      let player = AVPlayer(url: video.hlsURL)
      player.isMuted = true
      player.volume = 0
      player.preventsDisplaySleepDuringVideoPlayback = false
      previewPlayer = player
    }
    isPreviewing = true
    seekPreview(toFraction: previewFraction, force: true)
    previewPlayer?.play()
  }

  private func seekPreview(toFraction fraction: Double, force: Bool = false) {
    guard let previewPlayer, durationSeconds > 0 else { return }
    let seconds = VideoPlaybackTimeline.time(fraction * durationSeconds, duration: durationSeconds)
    if force || seekThrottle.shouldEmitSeek(to: seconds, now: ContinuousClock.now) {
      let target = CMTime(seconds: seconds, preferredTimescale: 600)
      previewPlayer.seek(to: target, toleranceBefore: .positiveInfinity, toleranceAfter: .positiveInfinity)
    }
  }

  private func endInlinePreview() {
    _ = scrubDrag.finish(at: nil)
    isPreviewing = false
    previewFraction = 0
    previewPlayer?.pause()
    previewPlayer?.replaceCurrentItem(with: nil)
    previewPlayer = nil
  }
}
