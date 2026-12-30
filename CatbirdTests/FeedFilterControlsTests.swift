import Testing
@testable import Catbird

@Suite("Feed filter tactile controls")
struct FeedFilterControlsTests {
  @Test("ReplyLikeDetents maps nil and non-positive thresholds to index 0")
  func replyLikeDetentsZeroMapping() {
    #expect(ReplyLikeDetents.nearestIndex(for: nil) == 0)
    #expect(ReplyLikeDetents.nearestIndex(for: 0) == 0)
    #expect(ReplyLikeDetents.nearestIndex(for: -5) == 0)
    #expect(ReplyLikeDetents.value(at: 0) == 0)
  }

  @Test("ReplyLikeDetents matches every canonical detent exactly")
  func replyLikeDetentsExactMatches() {
    let expected = [0, 2, 5, 10, 25, 50, 100]
    #expect(ReplyLikeDetents.values == expected)
    for (index, value) in expected.enumerated() {
      #expect(ReplyLikeDetents.nearestIndex(for: value) == index)
      #expect(ReplyLikeDetents.value(at: index) == value)
    }
  }

  @Test("ReplyLikeDetents snaps intermediate and out-of-range thresholds to nearest detent")
  func replyLikeDetentsSnappingAndClamping() {
    #expect(ReplyLikeDetents.nearestIndex(for: 4) == 2)
    #expect(ReplyLikeDetents.nearestIndex(for: 12) == 3)
    #expect(ReplyLikeDetents.nearestIndex(for: 200) == 6)
    #expect(ReplyLikeDetents.value(at: -1) == 0)
    #expect(ReplyLikeDetents.value(at: 99) == 100)
  }

  @Test("PostRevealMotion uses token animation when motion and VoiceOver allow it")
  func postRevealMotionUsesTokenCurve() {
    #expect(PostRevealMotion.layoutAnimation(reduceMotion: false, voiceOverEnabled: false) == Motion.exit)
    #expect(PostRevealMotion.layoutAnimation(reduceMotion: true, voiceOverEnabled: false) == nil)
    #expect(PostRevealMotion.layoutAnimation(reduceMotion: false, voiceOverEnabled: true) == nil)
  }
}
