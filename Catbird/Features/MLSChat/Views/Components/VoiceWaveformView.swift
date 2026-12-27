import SwiftUI

#if os(iOS)
  import UIKit
#endif

// MARK: - Playback Rate

enum VoicePlaybackRate: Float, CaseIterable, Equatable, Sendable {
  case one = 1.0
  case onePointFive = 1.5
  case two = 2.0

  var label: String {
    switch self {
    case .one:
      return "1x"
    case .onePointFive:
      return "1.5x"
    case .two:
      return "2x"
    }
  }

  var next: VoicePlaybackRate {
    switch self {
    case .one:
      return .onePointFive
    case .onePointFive:
      return .two
    case .two:
      return .one
    }
  }
}

// MARK: - Scrubbing Math

enum VoiceWaveformScrubLogic {
  static let voiceOverStepSeconds: Double = 5.0
  static let fallbackSampleCount: Int = 24
  static let fallbackAmplitude: Float = 0.28

  static func normalizedSamples(from waveform: [Float]) -> [Float] {
    guard !waveform.isEmpty else {
      return Array(repeating: fallbackAmplitude, count: fallbackSampleCount)
    }
    return waveform.map { min(max($0, 0.08), 1.0) }
  }

  static func downsample(_ samples: [Float], to targetCount: Int) -> [Float] {
    guard samples.count > targetCount, targetCount > 0 else { return samples }
    let chunkSize = Double(samples.count) / Double(targetCount)
    return (0..<targetCount).map { index in
      let start = Int(Double(index) * chunkSize)
      let end = min(Int(Double(index + 1) * chunkSize), samples.count)
      guard start < end else { return 0 }
      return samples[start..<end].max() ?? 0
    }
  }

  static func clampedProgress(locationX: CGFloat, width: CGFloat) -> Double {
    guard width > 0 else { return 0 }
    let raw = Double(locationX / width)
    return min(max(raw, 0), 1)
  }

  static func barIndex(forProgress progress: Double, barCount: Int) -> Int {
    guard barCount > 1 else { return 0 }
    let clamped = min(max(progress, 0), 1)
    return Int((clamped * Double(barCount - 1)).rounded())
  }

  static func steppedProgress(
    currentProgress: Double,
    durationSeconds: Double,
    deltaSeconds: Double
  ) -> Double {
    guard durationSeconds > 0 else { return 0 }
    let currentTime = min(max(currentProgress, 0), 1) * durationSeconds
    let nextTime = min(max(currentTime + deltaSeconds, 0), durationSeconds)
    return nextTime / durationSeconds
  }

  static func formattedTime(seconds: Double) -> String {
    let clampedSeconds = max(0, Int(seconds.rounded(.down)))
    let minutes = clampedSeconds / 60
    let remainingSeconds = clampedSeconds % 60
    return "\(minutes):\(remainingSeconds < 10 ? "0" : "")\(remainingSeconds)"
  }

  static func calloutCenterX(
    progress: Double,
    width: CGFloat,
    calloutHalfWidth: CGFloat
  ) -> CGFloat {
    guard width > 0 else { return 0 }
    let rawX = CGFloat(min(max(progress, 0), 1)) * width
    let minX = min(calloutHalfWidth, width / 2)
    let maxX = max(width - calloutHalfWidth, width / 2)
    return min(max(rawX, minX), maxX)
  }
}

// MARK: - Swipe-to-Reply Exclusion Marker

private struct ChatSwipeExclusionRegion: View {
  var body: some View {
    #if os(iOS)
      ChatSwipeExclusionRepresentable()
    #else
      Color.clear
    #endif
  }
}

#if os(iOS)
  private struct ChatSwipeExclusionRepresentable: UIViewRepresentable {
    func makeUIView(context _: Context) -> ChatSwipeExclusionUIView {
      ChatSwipeExclusionUIView()
    }

    func updateUIView(_: ChatSwipeExclusionUIView, context _: Context) {}
  }
#endif

// MARK: - Selection Haptic Helper

private final class WaveformScrubHaptics {
  #if os(iOS)
    private let generator = UISelectionFeedbackGenerator()
  #endif

  func prepare() {
    #if os(iOS)
      generator.prepare()
    #endif
  }

  func selectionChanged() {
    #if os(iOS)
      generator.selectionChanged()
      generator.prepare()
    #endif
  }
}

// MARK: - Voice Waveform View

struct VoiceWaveformView: View {
  let waveform: [Float]
  let progress: Double
  let durationSeconds: Double
  let isPlaying: Bool
  let isOwnMessage: Bool
  let accentColor: Color
  let trackColor: Color
  var onScrubBegan: (() -> Void)?
  var onScrubChanged: ((Double) -> Void)?
  var onScrubEnded: ((Double) -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @State private var isScrubbing = false
  @State private var scrubProgress: Double = 0
  @State private var lastHapticBarIndex: Int?
  @State private var haptics = WaveformScrubHaptics()

  private let barSpacing: CGFloat = Space.hairline
  private let minBarWidth: CGFloat = 3
  private let waveformBarHeight: CGFloat = 28
  private let playheadWidth: CGFloat = 2
  private let calloutHalfWidth: CGFloat = 24

  private var displayedProgress: Double {
    isScrubbing ? scrubProgress : progress
  }

  private var displayedTimeSeconds: Double {
    displayedProgress * max(durationSeconds, 0)
  }

  var body: some View {
    GeometryReader { geometry in
      let samples = VoiceWaveformScrubLogic.normalizedSamples(from: waveform)
      let maxBars = max(1, Int(geometry.size.width / (minBarWidth + barSpacing)))
      let displaySamples = VoiceWaveformScrubLogic.downsample(
        samples,
        to: min(samples.count, maxBars)
      )

      ZStack(alignment: .leading) {
        waveformBars(samples: displaySamples, availableWidth: geometry.size.width)

        if isScrubbing || (isPlaying && displayedProgress > 0) {
          playheadNeedle(width: geometry.size.width)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .overlay(alignment: .topLeading) {
        if isScrubbing {
          scrubCalloutPill(width: geometry.size.width)
        }
      }
      .background(ChatSwipeExclusionRegion())
      .contentShape(Rectangle())
      .highPriorityGesture(
        scrubGesture(width: geometry.size.width, barCount: displaySamples.count)
      )
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(
        "Voice message timeline",
        comment: "Accessibility label for the scrubbable voice message waveform"
      )
    )
    .accessibilityValue(
      Text(
        "\(VoiceWaveformScrubLogic.formattedTime(seconds: displayedTimeSeconds)) of \(VoiceWaveformScrubLogic.formattedTime(seconds: durationSeconds))",
        comment: "Accessibility value announcing current position and total duration of a voice message"
      )
    )
    .accessibilityHint(
      Text(
        "Swipe up or down to scrub by 5 seconds",
        comment: "Accessibility hint explaining how to scrub a voice message with VoiceOver"
      )
    )
    .accessibilityAdjustableAction { direction in
      let delta: Double =
        direction == .increment
        ? VoiceWaveformScrubLogic.voiceOverStepSeconds
        : -VoiceWaveformScrubLogic.voiceOverStepSeconds
      let updated = VoiceWaveformScrubLogic.steppedProgress(
        currentProgress: progress,
        durationSeconds: durationSeconds,
        deltaSeconds: delta
      )
      haptics.selectionChanged()
      onScrubEnded?(updated)
    }
  }

  @ViewBuilder
  private func waveformBars(samples: [Float], availableWidth: CGFloat) -> some View {
    let count = max(samples.count, 1)
    let barWidth = max(
      minBarWidth,
      (availableWidth - CGFloat(count - 1) * barSpacing) / CGFloat(count)
    )

    HStack(spacing: barSpacing) {
      ForEach(Array(samples.enumerated()), id: \.offset) { index, sample in
        let barProgress = Double(index) / Double(max(count - 1, 1))
        let isActive = displayedProgress > 0 && barProgress <= displayedProgress

        Capsule(style: .continuous)
          .fill(isActive ? accentColor : trackColor)
          .frame(
            width: barWidth,
            height: max(Space.xs, CGFloat(sample) * waveformBarHeight)
          )
      }
    }
    .frame(height: waveformBarHeight, alignment: .center)
  }

  private func playheadNeedle(width: CGFloat) -> some View {
    let needleX = min(max(CGFloat(displayedProgress) * width, 0), max(width - playheadWidth, 0))
    return Capsule(style: .continuous)
      .fill(isOwnMessage ? theme.onAccent : theme.accentText)
      .frame(width: playheadWidth, height: waveformBarHeight + Space.xs)
      .offset(x: needleX)
      .allowsHitTesting(false)
  }

  private func scrubCalloutPill(width: CGFloat) -> some View {
    let centerX = VoiceWaveformScrubLogic.calloutCenterX(
      progress: displayedProgress,
      width: width,
      calloutHalfWidth: calloutHalfWidth
    )
    return Text(VoiceWaveformScrubLogic.formattedTime(seconds: displayedTimeSeconds))
      .appFont(AppTextRole.caption2)
      .monospacedDigit()
      .foregroundStyle(theme.text(.primary))
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.hairline)
      .background(Radius.capsule.fill(theme.surface(.elevated)))
      .catbirdElevation(.raised)
      .fixedSize()
      .position(x: centerX, y: -Space.xs)
      .allowsHitTesting(false)
      .catbirdTransition(.opacity)
  }

  private func scrubGesture(width: CGFloat, barCount: Int) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        let nextProgress = VoiceWaveformScrubLogic.clampedProgress(
          locationX: value.location.x,
          width: width
        )
        if !isScrubbing {
          isScrubbing = true
          haptics.prepare()
          lastHapticBarIndex = VoiceWaveformScrubLogic.barIndex(
            forProgress: nextProgress,
            barCount: barCount
          )
          onScrubBegan?()
        } else {
          let currentBar = VoiceWaveformScrubLogic.barIndex(
            forProgress: nextProgress,
            barCount: barCount
          )
          if currentBar != lastHapticBarIndex {
            lastHapticBarIndex = currentBar
            haptics.selectionChanged()
          }
        }
        scrubProgress = nextProgress
        onScrubChanged?(nextProgress)
      }
      .onEnded { value in
        let finalProgress = VoiceWaveformScrubLogic.clampedProgress(
          locationX: value.location.x,
          width: width
        )
        if abs(value.translation.width) < Space.xs {
          haptics.selectionChanged()
        }
        scrubProgress = finalProgress
        isScrubbing = false
        lastHapticBarIndex = nil
        onScrubEnded?(finalProgress)
      }
  }
}
