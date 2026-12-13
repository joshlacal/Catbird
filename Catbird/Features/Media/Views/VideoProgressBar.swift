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
  @GestureState private var isDragging = false
  @State private var dragTime: Double = 0

  private var canSeek: Bool {
    isEnabled && environmentIsEnabled && VideoPlaybackTimeline.duration(duration) > 0
  }

  var displayTime: Double {
    VideoPlaybackTimeline.time(isDragging ? dragTime : currentTime, duration: duration)
  }

  var progress: Double {
    VideoPlaybackTimeline.progress(displayTime, duration: duration)
  }

  var bufferedProgress: Double {
    VideoPlaybackTimeline.progress(bufferedTime, duration: duration)
  }

  var body: some View {
    GeometryReader { geometry in
      // Reserve half a thumb at each end so it never draws outside the control.
      let inset = min(6, max(0, geometry.size.width / 2))
      let trackWidth = max(0, geometry.size.width - inset * 2)
      ZStack(alignment: .leading) {
        Capsule()
          .fill(.quaternary)
          .frame(width: trackWidth, height: 4)
        Capsule()
          .fill(.secondary)
          .frame(width: trackWidth * bufferedProgress, height: 4)
        Capsule()
          .fill(.primary)
          .frame(width: trackWidth * progress, height: 4)
        Circle()
          .fill(.primary)
          .frame(width: 12, height: 12)
          .offset(x: trackWidth * progress - 6)
      }
      .offset(x: inset)
      .frame(width: geometry.size.width, height: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .updating($isDragging) { _, dragging, _ in
            dragging = canSeek && trackWidth > 0
          }
          .onChanged { value in
            guard canSeek, trackWidth > 0 else { return }
            let fraction = min(1, max(0, (value.location.x - inset) / trackWidth))
            dragTime = fraction * VideoPlaybackTimeline.duration(duration)
          }
          .onEnded { value in
            guard canSeek, trackWidth > 0 else { return }
            let fraction = min(1, max(0, (value.location.x - inset) / trackWidth))
            onSeek(fraction * VideoPlaybackTimeline.duration(duration))
          }
      )
    }
    .frame(height: ControlHeight.minHitTarget)
    .opacity(canSeek ? 1 : 0.5)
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

  private func timeDescription(_ value: Double) -> String {
    let totalSeconds = Int(min(Double(Int.max / 2), VideoPlaybackTimeline.duration(value)))
    return Duration.seconds(totalSeconds).formatted(
      Duration.TimeFormatStyle(pattern: .minuteSecond).locale(locale)
    )
  }
}
