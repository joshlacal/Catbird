//
//  VideoProgressBar.swift
//  Catbird
//

import SwiftUI

struct VideoProgressBar: View {
  let currentTime: Double
  let duration: Double
  let bufferedTime: Double
  var isEnabled = true
  let onSeek: (Double) -> Void

  @Environment(\.isEnabled) private var environmentIsEnabled
  @Environment(\.locale) private var locale
  @GestureState private var trackingDrag = false
  @State private var drag = VideoScrubberDrag.undecided
  @State private var dragTime: Double = 0
  @State private var detentTracker = VideoScrubberDetentTracker()
  @State private var seekThrottle = VideoScrubberSeekThrottle()

  private var canSeek: Bool {
    isEnabled && environmentIsEnabled && VideoPlaybackTimeline.duration(duration) > 0
  }

  private var isDragging: Bool { drag.isScrubbing }

  var displayTime: Double {
    VideoPlaybackTimeline.time(isDragging ? dragTime : currentTime, duration: duration)
  }

  var progress: Double {
    VideoPlaybackTimeline.progress(displayTime, duration: duration)
  }

  var bufferedProgress: Double {
    VideoPlaybackTimeline.progress(bufferedTime, duration: duration)
  }

  private var trackHeight: CGFloat {
    isDragging ? Space.sm : Space.xs
  }

  private var thumbDiameter: CGFloat {
    isDragging ? Space.lg : Space.md
  }

  var body: some View {
    GeometryReader { geometry in
      // Reserve half of the expanded thumb at each end so it never draws outside the control.
      let maxThumbRadius = Space.lg / 2
      let inset = min(maxThumbRadius, max(0, geometry.size.width / 2))
      let trackWidth = max(0, geometry.size.width - inset * 2)
      let thumbX = inset + trackWidth * progress
      let pillMargin = min(Space.x5l, max(0, geometry.size.width / 2))
      let pillX = min(max(thumbX, pillMargin), max(pillMargin, geometry.size.width - pillMargin))

      ZStack(alignment: .leading) {
        Radius.capsule
          .fill(CatbirdScrim.scrubberTrack)
          .frame(width: trackWidth, height: trackHeight)
        Radius.capsule
          .fill(CatbirdScrim.scrubberBuffered)
          .frame(width: trackWidth * bufferedProgress, height: trackHeight)
        Radius.capsule
          .fill(CatbirdScrim.scrubberFill)
          .frame(width: trackWidth * progress, height: trackHeight)
        Circle()
          .fill(CatbirdScrim.scrubberFill)
          .frame(width: thumbDiameter, height: thumbDiameter)
          .catbirdElevation(.raised)
          .offset(x: trackWidth * progress - thumbDiameter / 2)
      }
      .offset(x: inset)
      .frame(width: geometry.size.width, height: ControlHeight.minHitTarget, alignment: .leading)
      .catbirdAnimation(Motion.gesture, value: isDragging)
      .overlay(alignment: .topLeading) {
        if isDragging && canSeek {
          timecodePill
            .position(x: pillX, y: -Space.md)
            .allowsHitTesting(false)
            .catbirdTransition(.opacity)
        }
      }
      .catbirdAnimation(Motion.gesture, value: isDragging)
      .contentShape(Rectangle())
      .simultaneousGesture(
        seekGesture(inset: inset, width: trackWidth),
        isEnabled: canSeek && trackWidth > 0
      )
    }
    .frame(height: ControlHeight.minHitTarget)
    .opacity(canSeek ? 1 : 0.5)
    .onChange(of: trackingDrag) { _, active in
      // SwiftUI resets GestureState without calling onEnded when the pager wins.
      if !active { cancelDrag() }
    }
    .onDisappear(perform: cancelDrag)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Video progress")
    .accessibilityValue(
      Text(
        "\(timeDescription(displayTime)) of \(timeDescription(duration))",
        comment: "Accessibility value for video progress bar showing elapsed time and total duration"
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
      onSeek(VideoPlaybackTimeline.time(currentTime + delta, duration: duration))
    }
  }

  private func seekGesture(inset: CGFloat, width: CGFloat) -> some Gesture {
    let totalDuration = VideoPlaybackTimeline.duration(duration)
    func target(at location: CGPoint) -> Double {
      min(1, max(0, (location.x - inset) / width)) * totalDuration
    }

    let scrub = DragGesture(minimumDistance: VideoScrubberDrag.threshold)
      .updating($trackingDrag) { _, active, _ in active = true }
      .onChanged { value in
        guard canSeek, width > 0 else { return }
        if drag == .undecided {
          drag.begin(translation: value.translation, currentTime: displayTime)
          guard drag.isScrubbing else { return }
          PlatformHaptics.prepare(.light)
          detentTracker.reset(
            initialFraction: VideoPlaybackTimeline.progress(currentTime, duration: totalDuration),
            initialTime: currentTime,
            duration: totalDuration
          )
          seekThrottle.reset()
        }
        guard drag.isScrubbing else { return }
        let time = target(at: value.location)
        dragTime = time
        if detentTracker.shouldTriggerDetent(fraction: time / totalDuration, time: time, duration: totalDuration) {
          PlatformHaptics.light()
        }
        if seekThrottle.shouldEmitSeek(to: time, now: ContinuousClock.now) {
          onSeek(time)
        }
      }
      .onEnded { value in
        let time = canSeek && width > 0 ? target(at: value.location) : nil
        if let seek = drag.finish(at: time) { onSeek(seek) }
      }

    let tap = SpatialTapGesture().onEnded { value in
      guard canSeek, width > 0 else { return }
      onSeek(target(at: value.location))
    }
    return scrub.exclusively(before: tap)
  }

  private func cancelDrag() {
    if let originalTime = drag.finish(at: nil) { onSeek(originalTime) }
  }

  private var timecodePill: some View {
    Text(verbatim: "\(timeDescription(displayTime)) / \(timeDescription(duration))")
      .appFont(AppTextRole.caption2.weight(.semibold))
      .monospacedDigit()
      .foregroundStyle(CatbirdScrim.inkPrimary)
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .catbirdGlass(.regular, in: Radius.capsule)
      .catbirdForcedDarkTheme()
      .catbirdElevation(.raised)
      .fixedSize()
  }

  private func timeDescription(_ value: Double) -> String {
    let totalSeconds = Int(min(Double(Int.max / 2), VideoPlaybackTimeline.duration(value)))
    return Duration.seconds(totalSeconds).formatted(
      Duration.TimeFormatStyle(pattern: .minuteSecond).locale(locale)
    )
  }
}

/// Lock the initial direction so a vertical page swipe can never turn into a seek.
enum VideoScrubberDrag: Equatable, Sendable {
  static let threshold: CGFloat = 8

  case undecided
  case paging
  case scrubbing(originalTime: Double)

  var isScrubbing: Bool {
    if case .scrubbing = self { return true }
    return false
  }

  mutating func begin(translation: CGSize, currentTime: Double) {
    guard self == .undecided else { return }
    let horizontal = abs(translation.width)
    let vertical = abs(translation.height)
    guard max(horizontal, vertical) >= Self.threshold else { return }
    self = horizontal > vertical * 1.2 ? .scrubbing(originalTime: currentTime) : .paging
  }

  /// A cancelled live preview rolls back once. A completed seek must survive gesture reset.
  mutating func finish(at time: Double?) -> Double? {
    defer { self = .undecided }
    guard case .scrubbing(let originalTime) = self else { return nil }
    return time ?? originalTime
  }
}

/// Throttles live scrubbing seek calls so continuous drags update video frames smoothly without
/// flooding `AVPlayer` or hitching the main thread.
struct VideoScrubberSeekThrottle: Sendable {
  let minimumInterval: Duration
  let minimumDeltaSeconds: Double
  private var lastSeekInstant: ContinuousClock.Instant?
  private var lastSeekTime: Double?

  init(
    minimumInterval: Duration = .milliseconds(66),
    minimumDeltaSeconds: Double = 0.08
  ) {
    self.minimumInterval = minimumInterval
    self.minimumDeltaSeconds = minimumDeltaSeconds
  }

  mutating func reset() {
    lastSeekInstant = nil
    lastSeekTime = nil
  }

  mutating func shouldEmitSeek(to seconds: Double, now: ContinuousClock.Instant) -> Bool {
    if let lastInstant = lastSeekInstant, lastInstant.duration(to: now) < minimumInterval {
      return false
    }
    if let lastTime = lastSeekTime, abs(seconds - lastTime) < minimumDeltaSeconds {
      return false
    }
    lastSeekInstant = now
    lastSeekTime = seconds
    return true
  }
}

/// Tracks clip start, clip end, and regular interval crossings for tactile scrubbing detents.
struct VideoScrubberDetentTracker: Sendable {
  private enum Boundary: Equatable, Sendable {
    case start, middle, end
  }

  private static let boundaryThreshold = 0.005
  private static let stepIntervalSeconds = 5.0
  private static let shortClipStepCount = 10.0

  private var boundary: Boundary = .middle
  private var lastStepIndex: Int?

  mutating func reset(initialFraction: Double, initialTime: Double, duration: Double) {
    boundary = Self.boundary(for: initialFraction)
    lastStepIndex = Self.stepIndex(for: initialTime, duration: duration)
  }

  mutating func shouldTriggerDetent(fraction: Double, time: Double, duration: Double) -> Bool {
    guard duration > 0 else { return false }
    let nextBoundary = Self.boundary(for: fraction)
    let nextStep = Self.stepIndex(for: time, duration: duration)

    if nextBoundary != boundary, nextBoundary == .start || nextBoundary == .end {
      boundary = nextBoundary
      lastStepIndex = nextStep
      return true
    }

    boundary = nextBoundary
    if let nextStep, nextStep != lastStepIndex {
      lastStepIndex = nextStep
      return true
    }

    return false
  }

  private static func boundary(for fraction: Double) -> Boundary {
    if fraction <= boundaryThreshold { return .start }
    if fraction >= 1 - boundaryThreshold { return .end }
    return .middle
  }

  private static func stepIndex(for time: Double, duration: Double) -> Int? {
    guard duration > 0 else { return nil }
    let step = duration >= stepIntervalSeconds * 4 ? stepIntervalSeconds : duration / shortClipStepCount
    guard step > 0 else { return nil }
    return Int((time / step).rounded(.down))
  }
}
