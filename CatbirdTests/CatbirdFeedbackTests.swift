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

  @Test("undoing is never heavier than doing")
  func hapticWeight() {
    #expect(CatbirdFeedback.Moment.like.haptic == .medium)
    #expect(CatbirdFeedback.Moment.unlike.haptic == .light)
    #expect(CatbirdFeedback.Moment.repost.haptic == .medium)
    #expect(CatbirdFeedback.Moment.unrepost.haptic == .light)
  }

  @Test("no two moments share a sound")
  func soundsAreDistinct() {
    let sounds = CatbirdFeedback.Moment.allCases.compactMap(\.sound)
    #expect(Set(sounds).count == sounds.count)
  }

  @Test("the bird never repeats a peep back to back")
  func peepsVary() {
    #expect(BirdVoice.Sound.peeps.count >= 2)
    #expect(Set(BirdVoice.Sound.peeps).count == BirdVoice.Sound.peeps.count)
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
