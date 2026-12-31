import Foundation
import Testing
@testable import Catbird

@Suite("Streamplace preview lifecycle")
struct StreamplacePreviewLifecycleTests {
  @Test("Playback fraction advances smoothly, loops back to zero, and rejects non-finite values")
  func playbackFractionTelemetry() {
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: 0, duration: 102) == 0)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: 14, duration: 100) == 0.14)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: 120, duration: 100) == 1)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: 0.25, duration: 100) == 0.0025)

    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: .nan, duration: 100) == nil)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: .infinity, duration: 100) == nil)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: -1, duration: 100) == nil)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: 10, duration: 0) == nil)
    #expect(StreamplacePreviewLifecycle.playbackFraction(currentTime: 10, duration: .nan) == nil)
  }

  @Test("Effective duration prefers finite record metadata and falls back to HLS item duration")
  func effectiveDurationFallback() {
    #expect(StreamplacePreviewLifecycle.effectiveDuration(recordDuration: 102, itemDuration: 101.5) == 102)
    #expect(StreamplacePreviewLifecycle.effectiveDuration(recordDuration: 0, itemDuration: 45.2) == 45.2)
    #expect(StreamplacePreviewLifecycle.effectiveDuration(recordDuration: 0, itemDuration: .nan) == 0)
    #expect(StreamplacePreviewLifecycle.effectiveDuration(recordDuration: -5, itemDuration: 30) == 30)
  }

  @Test("Periodic observer updates apply during stationary hold and VoiceOver preview, pause while scrubbing")
  func observerGatingDuringScrub() {
    #expect(StreamplacePreviewLifecycle.shouldApplyObserverUpdate(isPreviewing: true, scrubDrag: .undecided))
    #expect(StreamplacePreviewLifecycle.shouldApplyObserverUpdate(isPreviewing: true, scrubDrag: .paging))
    #expect(
      !StreamplacePreviewLifecycle.shouldApplyObserverUpdate(
        isPreviewing: true,
        scrubDrag: .scrubbing(originalTime: 0.2)
      )
    )
    #expect(!StreamplacePreviewLifecycle.shouldApplyObserverUpdate(isPreviewing: false, scrubDrag: .undecided))
  }

  @Test("Playhead tick offset stays clamped within the card hairline bounds")
  func playheadTickClamping() {
    #expect(StreamplacePreviewLifecycle.playheadTickOffset(fraction: 0, trackWidth: 320, tickWidth: 6) == 0)
    #expect(StreamplacePreviewLifecycle.playheadTickOffset(fraction: 0.5, trackWidth: 320, tickWidth: 6) == 157)
    #expect(StreamplacePreviewLifecycle.playheadTickOffset(fraction: 1, trackWidth: 320, tickWidth: 6) == 314)
    #expect(StreamplacePreviewLifecycle.playheadTickOffset(fraction: 1.5, trackWidth: 320, tickWidth: 6) == 314)
    #expect(StreamplacePreviewLifecycle.playheadTickOffset(fraction: 0.5, trackWidth: 0, tickWidth: 6) == 0)
  }

  @Test("List coordinator tears down prior card on switch or modal open without clobbering a new active card")
  func singleActivePreviewCoordination() {
    #expect(
      StreamplacePreviewLifecycle.shouldEndPreview(
        activePreviewVideoID: "video-b",
        cardVideoID: "video-a",
        isPreviewing: true
      )
    )
    #expect(
      StreamplacePreviewLifecycle.shouldEndPreview(
        activePreviewVideoID: nil,
        cardVideoID: "video-a",
        isPreviewing: true
      )
    )
    #expect(
      !StreamplacePreviewLifecycle.shouldEndPreview(
        activePreviewVideoID: "video-a",
        cardVideoID: "video-a",
        isPreviewing: true
      )
    )
    #expect(
      !StreamplacePreviewLifecycle.shouldEndPreview(
        activePreviewVideoID: nil,
        cardVideoID: "video-a",
        isPreviewing: false
      )
    )

    #expect(StreamplacePreviewLifecycle.clearedActivePreviewID(current: "video-a", endingCardID: "video-a") == nil)
    #expect(
      StreamplacePreviewLifecycle.clearedActivePreviewID(current: "video-b", endingCardID: "video-a") == "video-b"
    )
    #expect(StreamplacePreviewLifecycle.clearedActivePreviewID(current: nil, endingCardID: "video-a") == nil)
  }
}
