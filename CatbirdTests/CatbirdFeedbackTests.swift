import Foundation
import Testing

@testable import Catbird

@Suite("Catbird feedback")
@MainActor
struct CatbirdFeedbackTests {

  @Test("every bird-voice sound ships in the app bundle", arguments: BirdVoice.Sound.allCases)
  func soundResourceExists(sound: BirdVoice.Sound) throws {
    let url = try #require(sound.url, "\(sound.rawValue).wav is missing from the bundle")
    let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    #expect(size > 44, "\(sound.rawValue).wav has no audio data")
  }

  @Test("every bird-voice sound loads as a system sound", arguments: BirdVoice.Sound.allCases)
  func soundLoads(sound: BirdVoice.Sound) {
    #expect(BirdVoice.soundID(for: sound) != nil)
  }

  @Test("doing something has a sound, undoing it is silent")
  func soundPolarity() {
    #expect(CatbirdFeedback.Moment.like.sound == .like)
    #expect(CatbirdFeedback.Moment.repost.sound == .repost)
    #expect(CatbirdFeedback.Moment.follow.sound == .follow)
    #expect(CatbirdFeedback.Moment.postPublished.sound == .publish)
    #expect(CatbirdFeedback.Moment.unlike.sound == nil)
    #expect(CatbirdFeedback.Moment.unrepost.sound == nil)
  }

  @Test("a refresh that brings new posts chips, and lands lightly")
  func feedRefreshed() {
    #expect(CatbirdFeedback.Moment.feedRefreshed.sound == .refresh1)
    #expect(CatbirdFeedback.Moment.feedRefreshed.takes == BirdVoice.Sound.refreshChips)
    #expect(CatbirdFeedback.Moment.feedRefreshed.haptic == .light)
  }

  @Test("posts that land late get the soft chip and a soft haptic")
  func feedRefreshedLate() {
    #expect(CatbirdFeedback.Moment.feedRefreshedLate.sound == .refreshSoft1)
    #expect(CatbirdFeedback.Moment.feedRefreshedLate.takes == BirdVoice.Sound.refreshSoftChips)
    #expect(CatbirdFeedback.Moment.feedRefreshedLate.haptic == .soft)
  }

  @Test("the pull arming tocks, and leaves the haptic to the refresh control")
  func refreshArmed() {
    #expect(CatbirdFeedback.Moment.refreshArmed.sound == .refreshTock1)
    #expect(CatbirdFeedback.Moment.refreshArmed.takes == BirdVoice.Sound.refreshTocks)
    #expect(CatbirdFeedback.Moment.refreshArmed.haptic == .systemProvided)
  }

  @Test("only the refresh moments rotate takes, and each has three")
  func refreshTakes() {
    let rotating = CatbirdFeedback.Moment.allCases.filter { $0.takes != nil }
    #expect(Set(rotating) == [.refreshArmed, .feedRefreshed, .feedRefreshedLate])
    for moment in rotating {
      let takes = moment.takes ?? []
      #expect(takes.count == 3)
      #expect(Set(takes).count == 3)
      #expect(takes.first == moment.sound)
    }
  }

  @Test("a rotated sound never plays the same take twice running")
  func takesRotate() {
    var rotation = BirdVoiceTakeRotation()
    var generator = SystemRandomNumberGenerator()
    let tocks = BirdVoice.Sound.refreshTocks
    var previous = rotation.next(from: tocks, using: &generator)
    var heard: Set<BirdVoice.Sound> = []
    for _ in 0..<200 {
      let next = rotation.next(from: tocks, using: &generator)
      #expect(next != previous)
      if let next { heard.insert(next) }
      previous = next
    }
    #expect(heard == Set(tocks))
    #expect(rotation.next(from: []) == nil)
    #expect(rotation.next(from: [.like]) == .like)
    #expect(rotation.next(from: [.like]) == .like)
  }

  @Test("undoing is never heavier than doing")
  func hapticWeight() {
    #expect(CatbirdFeedback.Moment.like.haptic == .medium)
    #expect(CatbirdFeedback.Moment.unlike.haptic == .light)
    #expect(CatbirdFeedback.Moment.repost.haptic == .medium)
    #expect(CatbirdFeedback.Moment.unrepost.haptic == .light)
  }

  @Test("supportThanks reuses follow's nest hello with a success haptic")
  func supportThanks() {
    #expect(CatbirdFeedback.Moment.supportThanks.sound == .follow)
    #expect(CatbirdFeedback.Moment.supportThanks.haptic == .success)
  }

  @Test("no two moments share a sound (except intentional supportThanks -> follow reuse)")
  func soundsAreDistinct() {
    let moments = CatbirdFeedback.Moment.allCases.filter { $0 != .supportThanks }
    let sounds = moments.compactMap(\.sound)
    #expect(Set(sounds).count == sounds.count)
  }

  @Test("the bird never repeats a peep back to back and returns the chosen take")
  func peepsVary() {
    #expect(BirdVoice.Sound.peeps.count >= 2)
    #expect(Set(BirdVoice.Sound.peeps).count == BirdVoice.Sound.peeps.count)
    let first = BirdVoice.peep()
    let second = BirdVoice.peep()
    #expect(BirdVoice.Sound.peeps.contains(first))
    #expect(BirdVoice.Sound.peeps.contains(second))
    #expect(first != second)
  }
}

@Suite("Feed refresh outcome")
struct FeedRefreshOutcomeTests {

  @Test("a post that was not there before counts as new")
  func newPostAtTheTop() {
    #expect(FeedRefreshOutcome.broughtNewPosts(before: ["a", "b", "c"], after: ["n", "a", "b", "c"]))
  }

  @Test("the same posts again are not new")
  func unchanged() {
    #expect(!FeedRefreshOutcome.broughtNewPosts(before: ["a", "b", "c"], after: ["a", "b", "c"]))
  }

  @Test("the same posts in a new order are not new")
  func reordered() {
    #expect(!FeedRefreshOutcome.broughtNewPosts(before: ["a", "b", "c"], after: ["c", "a", "b"]))
  }

  @Test("an empty feed that fills counts as new")
  func emptyFeedFills() {
    #expect(FeedRefreshOutcome.broughtNewPosts(before: [], after: ["a"]))
  }

  @Test("a refresh that comes back empty is not new")
  func comesBackEmpty() {
    #expect(!FeedRefreshOutcome.broughtNewPosts(before: ["a"], after: []))
    #expect(!FeedRefreshOutcome.broughtNewPosts(before: [], after: []))
  }

  @Test("only the top of the refreshed feed is considered")
  func onlyTheTopCounts() {
    let known = (0..<FeedRefreshOutcome.leadingWindow).map { "known-\($0)" }
    #expect(!FeedRefreshOutcome.broughtNewPosts(before: known, after: known + ["older-page"]))
  }
}

@Suite("Bird voice throttle")
struct BirdVoiceThrottleTests {

  /// `#expect` cannot call a mutating method, so admit first and assert on the answer.
  private struct Recorder {
    private var throttle = BirdVoiceThrottle()

    mutating func admit(_ sound: BirdVoice.Sound, at time: TimeInterval) -> Bool {
      throttle.admit(sound, at: time)
    }

    /// Whether each sound in turn was admitted.
    mutating func admitAll(_ plays: [(BirdVoice.Sound, TimeInterval)]) -> [Bool] {
      plays.map { admit($0.0, at: $0.1) }
    }
  }

  @Test("the first sound always plays")
  func firstPlays() {
    var throttle = Recorder()
    let admitted = throttle.admitAll([(.like, 100)])
    #expect(admitted == [true])
  }

  @Test("sounds closer together than the minimum gap are dropped")
  func minimumGap() {
    var throttle = Recorder()
    let admitted = throttle.admitAll([(.like, 100), (.repost, 100 + BirdVoiceThrottle.minimumGap / 2), (.repost, 100 + BirdVoiceThrottle.minimumGap)])
    #expect(admitted == [true, false, true])
  }

  @Test("a burst of incoming messages makes one sound")
  func incomingBurst() {
    var throttle = Recorder()
    let admitted = throttle.admitAll([(.messageReceived, 10), (.messageReceived, 10.4), (.messageReceived, 11.4), (.messageReceived, 11.5)])
    #expect(admitted == [true, false, false, true])
  }

  @Test("a dropped sound does not push the next one back")
  func droppedSoundDoesNotExtendTheWait() {
    var throttle = Recorder()
    let admitted = throttle.admitAll([(.messageReceived, 10), (.messageReceived, 11.4), (.messageReceived, 11.5)])
    #expect(admitted == [true, false, true])
  }

  @Test("a different sound is not held back by another sound's repeat interval")
  func repeatIntervalIsPerSound() {
    var throttle = Recorder()
    let admitted = throttle.admitAll([(.messageReceived, 10), (.messageSent, 10.5)])
    #expect(admitted == [true, true])
  }
}
