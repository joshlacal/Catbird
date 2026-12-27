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

    let emitted1 = throttle.shouldEmitSeek(to: 10.0, now: start)
    #expect(emitted1)
    // Within interval -> gated
    let emitted2 = throttle.shouldEmitSeek(to: 12.0, now: start.advanced(by: .milliseconds(30)))
    #expect(!emitted2)
    // Past interval, but delta too small -> gated
    let emitted3 = throttle.shouldEmitSeek(to: 10.05, now: start.advanced(by: .milliseconds(80)))
    #expect(!emitted3)
    // Past interval and delta >= threshold -> emitted
    let emitted4 = throttle.shouldEmitSeek(to: 11.5, now: start.advanced(by: .milliseconds(80)))
    #expect(emitted4)

    throttle.reset()
    let emitted5 = throttle.shouldEmitSeek(to: 11.5, now: start.advanced(by: .milliseconds(85)))
    #expect(emitted5)
  }

  @Test("Detent tracker triggers once at clip boundaries and at regular intervals")
  func detentTrackerBoundariesAndIntervals() {
    var tracker = VideoScrubberDetentTracker()
    tracker.reset(initialFraction: 0.25, initialTime: 15.0, duration: 60.0)

    // Same 5s bucket (15..20) -> no detent
    let detent1 = tracker.shouldTriggerDetent(fraction: 0.30, time: 18.0, duration: 60.0)
    #expect(!detent1)
    // Crosses into 20..25 bucket -> triggers once
    let detent2 = tracker.shouldTriggerDetent(fraction: 0.35, time: 21.0, duration: 60.0)
    #expect(detent2)
    let detent3 = tracker.shouldTriggerDetent(fraction: 0.38, time: 22.8, duration: 60.0)
    #expect(!detent3)

    // Hits clip end boundary -> triggers once, does not repeat while held at end
    let detent4 = tracker.shouldTriggerDetent(fraction: 1.0, time: 60.0, duration: 60.0)
    #expect(detent4)
    let detent5 = tracker.shouldTriggerDetent(fraction: 1.0, time: 60.0, duration: 60.0)
    #expect(!detent5)

    // Hits clip start boundary -> triggers once, does not repeat while held at start
    let detent6 = tracker.shouldTriggerDetent(fraction: 0.0, time: 0.0, duration: 60.0)
    #expect(detent6)
    let detent7 = tracker.shouldTriggerDetent(fraction: 0.0, time: 0.0, duration: 60.0)
    #expect(!detent7)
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
