import Foundation
import Testing

@testable import Catbird

@Suite("VoiceWaveformScrubLogic")
struct VoiceWaveformScrubLogicTests {
  @Test("Playback rate cycles 1x -> 1.5x -> 2x -> 1x")
  func playbackRateCycles() {
    #expect(VoicePlaybackRate.one.label == "1x")
    #expect(VoicePlaybackRate.one.rawValue == 1.0)
    #expect(VoicePlaybackRate.one.next == .onePointFive)

    #expect(VoicePlaybackRate.onePointFive.label == "1.5x")
    #expect(VoicePlaybackRate.onePointFive.rawValue == 1.5)
    #expect(VoicePlaybackRate.onePointFive.next == .two)

    #expect(VoicePlaybackRate.two.label == "2x")
    #expect(VoicePlaybackRate.two.rawValue == 2.0)
    #expect(VoicePlaybackRate.two.next == .one)
  }

  @Test("Empty waveform falls back to non-empty scrubbable bars")
  func emptyWaveformFallback() {
    let samples = VoiceWaveformScrubLogic.normalizedSamples(from: [])
    #expect(samples.count == VoiceWaveformScrubLogic.fallbackSampleCount)
    #expect(samples.allSatisfy { $0 > 0 && $0 <= 1 })
  }

  @Test("Normalized samples clamp outliers into visible range")
  func normalizedSamplesClamp() {
    let samples = VoiceWaveformScrubLogic.normalizedSamples(from: [-0.5, 0.0, 0.5, 1.8])
    #expect(samples.count == 4)
    #expect(samples[0] >= 0.08)
    #expect(samples[1] >= 0.08)
    #expect(samples[2] == 0.5)
    #expect(samples[3] == 1.0)
  }

  @Test("Progress clamps cleanly across horizontal bounds")
  func clampedProgressBounds() {
    #expect(VoiceWaveformScrubLogic.clampedProgress(locationX: -20, width: 200) == 0)
    #expect(VoiceWaveformScrubLogic.clampedProgress(locationX: 100, width: 200) == 0.5)
    #expect(VoiceWaveformScrubLogic.clampedProgress(locationX: 250, width: 200) == 1)
    #expect(VoiceWaveformScrubLogic.clampedProgress(locationX: 50, width: 0) == 0)
  }

  @Test("Discrete bar index maps progress across boundaries for selection haptics")
  func barIndexMapping() {
    #expect(VoiceWaveformScrubLogic.barIndex(forProgress: 0.0, barCount: 25) == 0)
    #expect(VoiceWaveformScrubLogic.barIndex(forProgress: 0.5, barCount: 25) == 12)
    #expect(VoiceWaveformScrubLogic.barIndex(forProgress: 1.0, barCount: 25) == 24)
    #expect(VoiceWaveformScrubLogic.barIndex(forProgress: 0.5, barCount: 1) == 0)
  }

  @Test("VoiceOver 5-second step increments and decrements with clamping")
  func voiceOverFiveSecondStep() {
    let forward = VoiceWaveformScrubLogic.steppedProgress(
      currentProgress: 0.0,
      durationSeconds: 40.0,
      deltaSeconds: VoiceWaveformScrubLogic.voiceOverStepSeconds
    )
    #expect(abs(forward - 0.125) < 0.0001)

    let backwardClamped = VoiceWaveformScrubLogic.steppedProgress(
      currentProgress: 0.05,
      durationSeconds: 40.0,
      deltaSeconds: -VoiceWaveformScrubLogic.voiceOverStepSeconds
    )
    #expect(backwardClamped == 0)

    let forwardClamped = VoiceWaveformScrubLogic.steppedProgress(
      currentProgress: 0.95,
      durationSeconds: 40.0,
      deltaSeconds: VoiceWaveformScrubLogic.voiceOverStepSeconds
    )
    #expect(forwardClamped == 1)
  }

  @Test("Time formatting renders tabular M:SS strings")
  func formattedTimeStrings() {
    #expect(VoiceWaveformScrubLogic.formattedTime(seconds: 0) == "0:00")
    #expect(VoiceWaveformScrubLogic.formattedTime(seconds: 7) == "0:07")
    #expect(VoiceWaveformScrubLogic.formattedTime(seconds: 18.9) == "0:18")
    #expect(VoiceWaveformScrubLogic.formattedTime(seconds: 75) == "1:15")
    #expect(VoiceWaveformScrubLogic.formattedTime(seconds: -3) == "0:00")
  }

  @Test("Scrub callout center X stays clamped within track width")
  func calloutCenterXClamping() {
    #expect(
      VoiceWaveformScrubLogic.calloutCenterX(progress: 0.0, width: 200, calloutHalfWidth: 24) == 24
    )
    #expect(
      VoiceWaveformScrubLogic.calloutCenterX(progress: 0.5, width: 200, calloutHalfWidth: 24) == 100
    )
    #expect(
      VoiceWaveformScrubLogic.calloutCenterX(progress: 1.0, width: 200, calloutHalfWidth: 24) == 176
    )
  }
}
