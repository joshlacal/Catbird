import Foundation
import Testing
@testable import Catbird

@Suite("Video progress bar scrubbing")
struct VideoProgressBarScrubbingTests {
  @Test("Touch jitter, page swipes and diagonal movement do not seek")
  func pagingDoesNotScrub() {
    var drag = VideoScrubberDrag.undecided
    drag.begin(translation: CGSize(width: 7, height: 2), currentTime: 12)
    #expect(drag == .undecided)
    #expect(drag.finish(at: 42) == nil)

    drag.begin(translation: CGSize(width: 3, height: -10), currentTime: 12)
    drag.begin(translation: CGSize(width: 40, height: -10), currentTime: 13)
    #expect(drag == .paging)
    #expect(drag.finish(at: 42) == nil)

    drag.begin(translation: CGSize(width: 10, height: 9), currentTime: 12)
    #expect(drag.finish(at: 42) == nil)
  }

  @Test("Horizontal scrubbing restores the original playback position only on cancellation")
  func cancelledScrubRollsBackOnce() {
    var drag = VideoScrubberDrag.undecided
    drag.begin(translation: CGSize(width: -8, height: 2), currentTime: 12)
    #expect(drag.isScrubbing)
    drag.begin(translation: CGSize(width: -30, height: 1), currentTime: 16)
    #expect(drag.finish(at: nil) == 12)
    #expect(drag.finish(at: nil) == nil)

    drag.begin(translation: CGSize(width: 8, height: 0), currentTime: 4)
    #expect(drag.finish(at: 38) == 38)
    #expect(drag.finish(at: nil) == nil)
  }

  @Test("Seek throttle allows initial seek, gates rapid updates, and emits after interval")
  func seekThrottleBehavior() {
    var throttle = VideoScrubberSeekThrottle(
      minimumInterval: .milliseconds(66),
      minimumDeltaSeconds: 0.1
    )
    let start = ContinuousClock.now

    #expect(throttle.shouldEmitSeek(to: 10.0, now: start))
    // Within interval -> gated
    #expect(!throttle.shouldEmitSeek(to: 12.0, now: start.advanced(by: .milliseconds(30))))
    // Past interval, but delta too small -> gated
    #expect(!throttle.shouldEmitSeek(to: 10.05, now: start.advanced(by: .milliseconds(80))))
    // Past interval and delta >= threshold -> emitted
    #expect(throttle.shouldEmitSeek(to: 11.5, now: start.advanced(by: .milliseconds(80))))

    throttle.reset()
    #expect(throttle.shouldEmitSeek(to: 11.5, now: start.advanced(by: .milliseconds(85))))
  }

  @Test("Detent tracker triggers once at clip boundaries and at regular intervals")
  func detentTrackerBoundariesAndIntervals() {
    var tracker = VideoScrubberDetentTracker()
    tracker.reset(initialFraction: 0.25, initialTime: 15.0, duration: 60.0)

    // Same 5s bucket (15..20) -> no detent
    #expect(!tracker.shouldTriggerDetent(fraction: 0.30, time: 18.0, duration: 60.0))
    // Crosses into 20..25 bucket -> triggers once
    #expect(tracker.shouldTriggerDetent(fraction: 0.35, time: 21.0, duration: 60.0))
    #expect(!tracker.shouldTriggerDetent(fraction: 0.38, time: 22.8, duration: 60.0))

    // Hits clip end boundary -> triggers once, does not repeat while held at end
    #expect(tracker.shouldTriggerDetent(fraction: 1.0, time: 60.0, duration: 60.0))
    #expect(!tracker.shouldTriggerDetent(fraction: 1.0, time: 60.0, duration: 60.0))

    // Hits clip start boundary -> triggers once, does not repeat while held at start
    #expect(tracker.shouldTriggerDetent(fraction: 0.0, time: 0.0, duration: 60.0))
    #expect(!tracker.shouldTriggerDetent(fraction: 0.0, time: 0.0, duration: 60.0))
  }

  @Test("Radius.nearest snaps arbitrary corner radii to canonical continuous tokens")
  func radiusNearestSnapping() {
    #expect(Radius.nearest(to: 3) == .xs)
    #expect(Radius.nearest(to: 8) == .sm)
    #expect(Radius.nearest(to: 12) == .md)
    #expect(Radius.nearest(to: 15) == .lg)
    #expect(Radius.nearest(to: 28) == .xl)
  }
}
