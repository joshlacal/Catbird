import Foundation
import Testing

@testable import Catbird

@Suite("Feed refresh feedback")
struct FeedRefreshFeedbackTests {

  @Test("a refresh that brings nothing new says nothing, however long it took", arguments: [0.2, 1.5, 9.0])
  func nothingNewIsSilent(elapsed: TimeInterval) {
    #expect(FeedRefreshFeedback.arrival(broughtNewPosts: false, elapsed: elapsed) == nil)
  }

  @Test("a quick refresh with new posts gets the full chip", arguments: [0.0, 0.4, 1.5])
  func quickIsFull(elapsed: TimeInterval) {
    #expect(FeedRefreshFeedback.arrival(broughtNewPosts: true, elapsed: elapsed) == .feedRefreshed)
  }

  @Test("a refresh that outlasts the threshold lands softly", arguments: [1.51, 2.5, 30.0])
  func slowIsSoft(elapsed: TimeInterval) {
    #expect(FeedRefreshFeedback.arrival(broughtNewPosts: true, elapsed: elapsed) == .feedRefreshedLate)
  }

  @Test("the slow threshold is a second and a half")
  func threshold() {
    #expect(FeedRefreshFeedback.slowThreshold == 1.5)
  }
}
