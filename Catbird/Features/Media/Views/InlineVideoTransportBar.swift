//
//  InlineVideoTransportBar.swift
//  Catbird
//

import AVFoundation
import SwiftUI

/// Pure formatting and gesture-boundary helpers for inline HLS video scrubbing.
enum InlineVideoTransportHelpers {
  /// Minimum leading-edge inset before a horizontal drag can be claimed as a scrub gesture,
  /// ensuring iOS edge swipe-back navigation always wins.
  static let edgeSwipeGuardInset: CGFloat = Space.xxl

  /// Formats a duration in seconds as tabular `m:ss` (or `h:mm:ss` for >= 1 hour).
  static func formatTimecode(_ seconds: Double, locale: Locale = .current) -> String {
    let clamped = Int(min(Double(Int.max / 2), VideoPlaybackTimeline.duration(seconds)))
    if clamped >= 3600 {
      return Duration.seconds(clamped).formatted(
        Duration.TimeFormatStyle(pattern: .hourMinuteSecond).locale(locale)
      )
    }
    return Duration.seconds(clamped).formatted(
      Duration.TimeFormatStyle(pattern: .minuteSecond).locale(locale)
    )
  }

  /// Returns `true` when the drag started far enough from the leading edge to avoid
  /// competing with the system interactive pop gesture.
  static func allowsHorizontalScrub(startX: CGFloat) -> Bool {
    startX > edgeSwipeGuardInset
  }

  /// Extracts the furthest buffered playback end time in seconds for an `AVPlayerItem`.
  static func bufferedSeconds(for item: AVPlayerItem?) -> Double {
    guard let item else { return 0 }
    var maxEnd: Double = 0
    for value in item.loadedTimeRanges {
      let range = value.timeRangeValue
      let end = CMTimeGetSeconds(range.start) + CMTimeGetSeconds(range.duration)
      if end.isFinite && end > maxEnd {
        maxEnd = end
      }
    }
    return maxEnd
  }
}

/// Coordinates inline scrub begin/seek/end and play/pause transitions with `VideoCoordinator`.
@MainActor
struct InlineVideoScrubState {
  private(set) var wasPlayingBeforeScrub = false

  mutating func beginScrub(model: VideoModel, player: AVPlayer) {
    wasPlayingBeforeScrub = model.isPlaying
    if model.isPlaying {
      player.pause()
    }
  }

  func seek(
    to seconds: Double,
    duration: Double,
    model: VideoModel,
    player: AVPlayer,
    coordinator: VideoCoordinator
  ) -> Double {
    let clamped = VideoPlaybackTimeline.time(seconds, duration: duration)
    let target = CMTime(seconds: clamped, preferredTimescale: 600)
    if !coordinator.seekVideo(model.id, to: target) {
      player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    return clamped
  }

  mutating func endScrub(
    at seconds: Double,
    duration: Double,
    model: VideoModel,
    player: AVPlayer,
    coordinator: VideoCoordinator
  ) -> Double {
    let clamped = seek(
      to: seconds,
      duration: duration,
      model: model,
      player: player,
      coordinator: coordinator
    )
    if wasPlayingBeforeScrub {
      coordinator.forcePlayVideo(model.id)
    }
    wasPlayingBeforeScrub = false
    return clamped
  }

  func togglePlayback(model: VideoModel, coordinator: VideoCoordinator) {
    if model.isPlaying {
      coordinator.pauseVideoInline(model.id)
    } else {
      coordinator.forcePlayVideo(model.id)
    }
  }
}

/// Floating frosted dark-glass transport bar and bottom hairline scrub track for inline HLS videos.
struct InlineVideoTransportBar: View {
  let isPlaying: Bool
  let isMuted: Bool
  let currentTime: Double
  let duration: Double
  let bufferedTime: Double
  var isControlsVisible = true
  let onTogglePlayPause: () -> Void
  let onToggleMute: () -> Void
  let onExpandFullscreen: () -> Void
  let onScrubBegin: () -> Void
  let onSeek: (Double) -> Void
  let onScrubEnd: (Double) -> Void

  @Environment(\.locale) private var locale
  @GestureState private var trackingDrag = false
  @State private var drag = VideoScrubberDrag.undecided
  @State private var dragTime: Double = 0
  @State private var detentTracker = VideoScrubberDetentTracker()
  @State private var seekThrottle = VideoScrubberSeekThrottle()

  private var canSeek: Bool {
    VideoPlaybackTimeline.duration(duration) > 0
  }

  private var isScrubbing: Bool { drag.isScrubbing }

  private var isRevealed: Bool { isControlsVisible || isScrubbing }

  private var displayTime: Double {
    VideoPlaybackTimeline.time(isScrubbing ? dragTime : currentTime, duration: duration)
  }

  private var progress: Double {
    VideoPlaybackTimeline.progress(displayTime, duration: duration)
  }

  private var bufferedProgress: Double {
    VideoPlaybackTimeline.progress(bufferedTime, duration: duration)
  }

  private var trackHeight: CGFloat {
    isScrubbing ? Space.xs : Space.hairline
  }

  private var thumbDiameter: CGFloat {
    isScrubbing ? Space.md : Space.sm
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      CatbirdScrim.bottomGradient
        .opacity(isRevealed ? 1 : 0)
        .allowsHitTesting(false)

      VStack(spacing: 0) {
        transportCapsule
          .padding(.horizontal, Space.md)
          .padding(.bottom, Space.sm)
          .opacity(isRevealed ? 1 : 0)
          .allowsHitTesting(isRevealed)
          .accessibilityHidden(!isRevealed)

        scrubHairline
      }
    }
    .catbirdAnimation(isRevealed ? MotionIntent.enter : MotionIntent.exit, value: isRevealed)
    .onChange(of: trackingDrag) { _, active in
      if !active {
        cancelScrub()
      }
    }
    .onDisappear(perform: cancelScrub)
  }

  private var transportCapsule: some View {
    HStack(spacing: Space.xs) {
      Button {
        PlatformHaptics.light()
        onTogglePlayPause()
      } label: {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        isPlaying
          ? Text("Pause", comment: "Accessibility label for inline video pause button")
          : Text("Play", comment: "Accessibility label for inline video play button")
      )

      timecodeLabel

      Spacer(minLength: Space.xs)

      Button {
        PlatformHaptics.light()
        onToggleMute()
      } label: {
        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        isMuted
          ? Text("Unmute", comment: "Accessibility label for button to unmute video audio")
          : Text("Mute", comment: "Accessibility label for button to mute video audio")
      )

      Button {
        PlatformHaptics.light()
        onExpandFullscreen()
      } label: {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(CatbirdScrim.inkPrimary)
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text("Enter Full Screen", comment: "Accessibility label for button to expand inline video to full screen")
      )
    }
    .padding(.horizontal, Space.xs)
    .frame(minHeight: ControlHeight.minHitTarget)
    .catbirdGlass(.regular, in: Radius.capsule)
    .catbirdForcedDarkTheme()
  }

  private var timecodeLabel: some View {
    let elapsed = InlineVideoTransportHelpers.formatTimecode(displayTime, locale: locale)
    let total = InlineVideoTransportHelpers.formatTimecode(duration, locale: locale)
    return Text(verbatim: "\(elapsed) / \(total)")
      .appFont(AppTextRole.caption2.weight(.semibold))
      .monospacedDigit()
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .lineLimit(1)
      .fixedSize()
      .accessibilityLabel(
        Text(
          "\(elapsed) of \(total)",
          comment: "Accessibility readout for inline video elapsed and total timecode"
        )
      )
  }

  private var scrubHairline: some View {
    GeometryReader { geometry in
      let width = max(0, geometry.size.width)
      let thumbRadius = thumbDiameter / 2
      let thumbOffset = min(max(0, width * progress - thumbRadius), max(0, width - thumbDiameter))

      ZStack(alignment: .bottomLeading) {
        Rectangle()
          .fill(CatbirdScrim.scrubberTrack)
          .frame(width: width, height: trackHeight)

        Rectangle()
          .fill(CatbirdScrim.scrubberBuffered)
          .frame(width: width * bufferedProgress, height: trackHeight)
          .opacity(isRevealed ? 1 : 0)

        Rectangle()
          .fill(CatbirdScrim.scrubberFill)
          .frame(width: width * progress, height: trackHeight)

        Circle()
          .fill(CatbirdScrim.scrubberFill)
          .frame(width: thumbDiameter, height: thumbDiameter)
          .offset(x: thumbOffset, y: -(trackHeight / 2) + thumbRadius)
          .opacity(isRevealed ? 1 : 0)
      }
      .frame(width: width, height: ControlHeight.minHitTarget, alignment: .bottomLeading)
      .catbirdAnimation(Motion.gesture, value: isScrubbing)
      .contentShape(Rectangle())
      .simultaneousGesture(
        scrubGesture(width: width),
        isEnabled: isRevealed && canSeek && width > 0
      )
    }
    .frame(height: ControlHeight.minHitTarget)
    .allowsHitTesting(isRevealed)
    .accessibilityHidden(!isRevealed)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Video progress", comment: "Accessibility label for inline video scrub track"))
    .accessibilityValue(
      Text(
        "\(InlineVideoTransportHelpers.formatTimecode(displayTime, locale: locale)) of \(InlineVideoTransportHelpers.formatTimecode(duration, locale: locale))",
        comment: "Accessibility value for inline video scrub track showing elapsed and total duration"
      )
    )
    .accessibilityAdjustableAction { direction in
      guard canSeek else { return }
      let delta: Double
      switch direction {
      case .increment: delta = 5
      case .decrement: delta = -5
      @unknown default: return
      }
      let target = VideoPlaybackTimeline.time(currentTime + delta, duration: duration)
      onScrubEnd(target)
    }
  }

  private func scrubGesture(width: CGFloat) -> some Gesture {
    let totalDuration = VideoPlaybackTimeline.duration(duration)
    func targetTime(at location: CGPoint) -> Double {
      min(1, max(0, location.x / width)) * totalDuration
    }

    let dragGesture = DragGesture(minimumDistance: VideoScrubberDrag.threshold)
      .updating($trackingDrag) { _, active, _ in active = true }
      .onChanged { value in
        guard canSeek, width > 0 else { return }
        if drag == .undecided {
          guard InlineVideoTransportHelpers.allowsHorizontalScrub(startX: value.startLocation.x) else {
            drag = .paging
            return
          }
          drag.begin(translation: value.translation, currentTime: currentTime)
          guard drag.isScrubbing else { return }
          onScrubBegin()
          PlatformHaptics.prepare(.light)
          detentTracker.reset(
            initialFraction: VideoPlaybackTimeline.progress(currentTime, duration: totalDuration),
            initialTime: currentTime,
            duration: totalDuration
          )
          seekThrottle.reset()
        }
        guard drag.isScrubbing else { return }
        let time = targetTime(at: value.location)
        dragTime = time
        if detentTracker.shouldTriggerDetent(fraction: time / totalDuration, time: time, duration: totalDuration) {
          PlatformHaptics.light()
        }
        if seekThrottle.shouldEmitSeek(to: time, now: ContinuousClock.now) {
          onSeek(time)
        }
      }
      .onEnded { value in
        let time = canSeek && width > 0 ? targetTime(at: value.location) : nil
        if let finalTime = drag.finish(at: time) {
          onScrubEnd(finalTime)
        }
      }

    let tapGesture = SpatialTapGesture().onEnded { value in
      guard canSeek, width > 0 else { return }
      let time = targetTime(at: value.location)
      PlatformHaptics.light()
      onScrubEnd(time)
    }

    return dragGesture.exclusively(before: tapGesture)
  }

  private func cancelScrub() {
    if let originalTime = drag.finish(at: nil) {
      onScrubEnd(originalTime)
    }
  }
}
