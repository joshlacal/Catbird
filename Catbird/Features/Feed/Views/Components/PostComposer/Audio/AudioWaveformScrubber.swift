//
//  AudioWaveformScrubber.swift
//  Catbird
//
//  Direct-manipulation acoustic waveform scrubber with tactile playhead needle.
//

import SwiftUI

struct AudioWaveformScrubber: View {
  @Environment(\.catbirdTheme) private var theme

  let waveformPoints: [WaveformPoint]
  let currentTime: TimeInterval
  let duration: TimeInterval
  let onSeek: (TimeInterval) -> Void
  var onScrubStateChange: ((Bool) -> Void)?

  @State private var isScrubbing = false

  private static let barCount = 36
  private static let fallbackEnvelope: [CGFloat] = [
    0.28, 0.45, 0.62, 0.38, 0.75, 0.90, 0.52, 0.68, 0.84, 0.42,
    0.58, 0.95, 0.72, 0.48, 0.65, 0.88, 0.54, 0.36, 0.78, 0.92,
    0.60, 0.44, 0.70, 0.86, 0.50, 0.34, 0.64, 0.80, 0.46, 0.74,
    0.56, 0.38, 0.68, 0.82, 0.48, 0.30
  ]

  private var trackHeight: CGFloat {
    Space.x5l + Space.sm
  }

  private var thumbDiameter: CGFloat {
    Space.md
  }

  private var normalizedProgress: Double {
    guard duration.isFinite, duration > 0, currentTime.isFinite else { return 0 }
    return min(max(currentTime / duration, 0), 1)
  }

  var body: some View {
    GeometryReader { geometry in
      let width = max(geometry.size.width, 1)
      let playheadX = CGFloat(normalizedProgress) * width
      let clampedPlayheadX = min(max(playheadX, thumbDiameter / 2), width - thumbDiameter / 2)

      ZStack(alignment: .leading) {
        waveformBarsCanvas
          .frame(width: width, height: trackHeight)

        playheadNeedle
          .position(x: clampedPlayheadX, y: trackHeight / 2)
          .catbirdAnimation(
            Motion.instant,
            reducedFallback: nil,
            value: isScrubbing ? nil : normalizedProgress
          )
      }
      .frame(width: width, height: trackHeight)
      .contentShape(Rectangle())
      .highPriorityGesture(
        DragGesture(minimumDistance: 0)
          .onChanged { value in
            if !isScrubbing {
              isScrubbing = true
              onScrubStateChange?(true)
            }
            let ratio = min(max(Double(value.location.x / width), 0), 1)
            onSeek(ratio * max(duration, 0))
          }
          .onEnded { value in
            let ratio = min(max(Double(value.location.x / width), 0), 1)
            onSeek(ratio * max(duration, 0))
            isScrubbing = false
            onScrubStateChange?(false)
          }
      )
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .frame(height: trackHeight)
    .accessibilityElement()
    .accessibilityLabel("Audio playback position")
    .accessibilityValue(accessibilityTimeValue)
    .accessibilityAdjustableAction { direction in
      let step: TimeInterval = 5
      switch direction {
      case .increment:
        onSeek(min(max(duration, 0), currentTime + step))
      case .decrement:
        onSeek(max(0, currentTime - step))
      @unknown default:
        break
      }
    }
  }

  private var waveformBarsCanvas: some View {
    let activeColor = theme.accentChrome
    let inactiveColor = theme.border(.prominent)
    let amplitudes = sampledAmplitudes()
    let progress = normalizedProgress

    return Canvas { context, size in
      let count = amplitudes.count
      guard count > 0 else { return }

      let slotWidth = size.width / CGFloat(count)
      let barWidth = max(Space.hairline, min(Space.xs, slotWidth * 0.45))
      let verticalInset = thumbDiameter * 0.5
      let maxBarHeight = max(Space.md, size.height - verticalInset * 2)
      let minBarHeight = Space.sm
      let centerY = size.height / 2

      for index in 0..<count {
        let barCenterX = (CGFloat(index) + 0.5) * slotWidth
        let barProgress = Double(index) / Double(count)
        let isPlayed = barProgress < progress
        let amplitude = amplitudes[index]
        let height = minBarHeight + amplitude * (maxBarHeight - minBarHeight)
        let rect = CGRect(
          x: barCenterX - barWidth / 2,
          y: centerY - height / 2,
          width: barWidth,
          height: height
        )
        let path = Path(roundedRect: rect, cornerRadius: barWidth / 2, style: .continuous)
        context.fill(path, with: .color(isPlayed ? activeColor : inactiveColor))
      }
    }
    .allowsHitTesting(false)
  }

  private var playheadNeedle: some View {
    VStack(spacing: 0) {
      Circle()
        .fill(theme.accentChrome)
        .frame(width: thumbDiameter, height: thumbDiameter)
        .overlay {
          Circle()
            .strokeBorder(theme.surface(.canvas), lineWidth: Space.hairline)
        }
        .catbirdElevation(.raised)

      Capsule(style: .continuous)
        .fill(theme.accentChrome)
        .frame(width: Space.hairline)
        .frame(maxHeight: .infinity)
    }
    .frame(height: trackHeight)
    .allowsHitTesting(false)
  }

  private func sampledAmplitudes() -> [CGFloat] {
    guard !waveformPoints.isEmpty else {
      return Self.fallbackEnvelope
    }
    let count = Self.barCount
    return (0..<count).map { index in
      let position = Double(index) / Double(max(count - 1, 1))
      let pointIndex = min(Int(position * Double(waveformPoints.count - 1)), waveformPoints.count - 1)
      let raw = waveformPoints[pointIndex].amplitude
      let normalized = raw.isFinite ? min(max(CGFloat(raw), 0), 1) : 0
      return max(0.18, normalized)
    }
  }

  private var accessibilityTimeValue: String {
    let elapsed = Duration.seconds(Int(max(0, currentTime.isFinite ? currentTime : 0)))
      .formatted(.time(pattern: .minuteSecond))
    let total = Duration.seconds(Int(max(0, duration.isFinite ? duration : 0)))
      .formatted(.time(pattern: .minuteSecond))
    return "\(elapsed) of \(total)"
  }
}

#if DEBUG
  #Preview("AudioWaveformScrubber") {
    AudioWaveformScrubber(
      waveformPoints: [],
      currentTime: 14,
      duration: 42,
      onSeek: { _ in }
    )
    .padding(Space.screenMargin)
  }
#endif
