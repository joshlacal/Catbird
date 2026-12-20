//
//  BirdVoice.swift
//  Catbird
//
//  The mascot's voice: Catbird's interface sounds. Every sound is a short,
//  quiet peep, chip or beak tap synthesized by `tools/bird-voice/generate.py`,
//  so the app has one voice rather than a collection of beeps.
//
//  Sounds play as system sounds: they follow the ring/silent switch, mix with
//  whatever else is playing, and never touch the app's audio session, which
//  video and voice messages own. Call sites should not use this type directly;
//  go through `CatbirdFeedback`, which pairs each sound with its haptic.
//

import AudioToolbox
import Foundation
import OSLog

#if os(iOS)
import AVFAudio
import UIKit
#endif

@MainActor
enum BirdVoice {
  enum Sound: String, CaseIterable, Sendable {
    case peep1 = "bird-peep-1"
    case peep2 = "bird-peep-2"
    case peep3 = "bird-peep-3"
    case like = "bird-like"
    case repost = "bird-repost"
    case follow = "bird-follow"
    case publish = "bird-publish"
    case messageSent = "bird-message-sent"
    case messageReceived = "bird-message-received"
    case refreshTock1 = "bird-refresh-tock-1"
    case refreshTock2 = "bird-refresh-tock-2"
    case refreshTock3 = "bird-refresh-tock-3"
    case refresh1 = "bird-refresh-1"
    case refresh2 = "bird-refresh-2"
    case refresh3 = "bird-refresh-3"
    case refreshSoft1 = "bird-refresh-soft-1"
    case refreshSoft2 = "bird-refresh-soft-2"
    case refreshSoft3 = "bird-refresh-soft-3"

    /// The takes the bird chooses between when poked.
    static let peeps: [Sound] = [.peep1, .peep2, .peep3]

    /// Pull-to-refresh is heard more than any other sound, so each of its
    /// sounds is three takes a shade apart in pitch: flat, true and sharp.
    /// The beak tap when the pull arms.
    static let refreshTocks: [Sound] = [.refreshTock1, .refreshTock2, .refreshTock3]
    /// The chip when new posts land.
    static let refreshChips: [Sound] = [.refresh1, .refresh2, .refresh3]
    /// The same chip, quieter and darker, for posts that land late.
    static let refreshSoftChips: [Sound] = [.refreshSoft1, .refreshSoft2, .refreshSoft3]

    /// Shortest gap before the same sound may play again, in seconds. Incoming
    /// messages arrive in bursts; one peep covers the burst.
    var minimumRepeatInterval: TimeInterval {
      self == .messageReceived ? 1.5 : 0.12
    }

    var url: URL? {
      Bundle.main.url(forResource: rawValue, withExtension: "wav")
    }
  }

  /// `UserDefaults` key for the Sounds setting. Device-local, on by default.
  nonisolated static let preferenceKey = "interfaceSoundsEnabled"

  /// Whether interface sounds are on. Absent means on.
  static var isEnabled: Bool {
    get { UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: preferenceKey) }
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "BirdVoice")
  private static var soundIDs: [Sound: SystemSoundID] = [:]
  private static var prepareTask: Task<Void, Never>?
  private static var throttle = BirdVoiceThrottle()
  private static var lastPeep: Sound?
  private static var takeRotation = BirdVoiceTakeRotation()

  /// Plays `sound` if sounds are on and nothing else has a better claim on the speaker.
  static func play(_ sound: Sound) {
    guard isEnabled, canPlayNow else { return }
    guard throttle.admit(sound, at: ProcessInfo.processInfo.systemUptime) else { return }
    guard let soundID = soundID(for: sound) else { return }
    AudioServicesPlaySystemSound(soundID)
  }

  /// Plays one of `takes`, never the take that set played last, so a sound
  /// heard over and over does not harden into a tone. Returns the take chosen,
  /// even when muted or throttled.
  @discardableResult
  static func play(oneOf takes: [Sound]) -> Sound? {
    guard let next = takeRotation.next(from: takes) else { return nil }
    play(next)
    return next
  }

  /// The bird says something: one of his peeps, never the same take twice running.
  /// Always selects and returns the chosen take even when muted or throttled so
  /// direct user taps can still articulate a matching visual beak chirp.
  @discardableResult
  static func peep(preferring preferred: Sound? = nil) -> Sound {
    let next: Sound
    if let preferred, Sound.peeps.contains(preferred), preferred != lastPeep {
      next = preferred
    } else {
      next = Sound.peeps.filter { $0 != lastPeep }.randomElement() ?? .peep1
    }
    lastPeep = next
    play(next)
    return next
  }

  /// Loads every sound ahead of the first play on a background task so the first
  /// peep is not late without blocking the main actor on AudioToolbox file I/O.
  static func prepare() {
    guard isEnabled, prepareTask == nil else { return }
    let entries: [(Sound, URL)] = Sound.allCases.compactMap { sound in
      guard soundIDs[sound] == nil, let url = sound.url else { return nil }
      return (sound, url)
    }
    guard !entries.isEmpty else { return }
    prepareTask = Task.detached(priority: .utility) {
      var loaded: [(Sound, SystemSoundID)] = []
      loaded.reserveCapacity(entries.count)
      for (sound, url) in entries {
        var soundID: SystemSoundID = 0
        let status = AudioServicesCreateSystemSoundID(url as CFURL, &soundID)
        if status == kAudioServicesNoError {
          loaded.append((sound, soundID))
        }
      }
      let results = loaded
      await MainActor.run {
        Self.prepareTask = nil
        for (sound, soundID) in results {
          if Self.soundIDs[sound] == nil {
            Self.soundIDs[sound] = soundID
          } else {
            AudioServicesDisposeSystemSoundID(soundID)
          }
        }
      }
    }
  }

  // MARK: - Internals

  /// The loaded system sound for `sound`, or `nil` if its file is missing or unreadable.
  static func soundID(for sound: Sound) -> SystemSoundID? {
    if let cached = soundIDs[sound] { return cached }
    guard let url = sound.url else {
      logger.error("Missing sound resource \(sound.rawValue, privacy: .public)")
      return nil
    }
    var soundID: SystemSoundID = 0
    let status = AudioServicesCreateSystemSoundID(url as CFURL, &soundID)
    guard status == kAudioServicesNoError else {
      logger.error("Could not load \(sound.rawValue, privacy: .public): \(status)")
      return nil
    }
    soundIDs[sound] = soundID
    return soundID
  }

  /// Stay quiet in the background and while the microphone is live, so a peep
  /// is never recorded into a voice message or heard on a call.
  private static var canPlayNow: Bool {
    #if os(iOS)
    guard UIApplication.shared.applicationState == .active else { return false }
    let category = AVAudioSession.sharedInstance().category
    return category != .record && category != .playAndRecord
    #else
    return true
    #endif
  }
}

/// Chooses which take of a sound plays next: at random, never the one the
/// same set played last. Kept apart from playback so it can be tested.
struct BirdVoiceTakeRotation {
  private var last: [BirdVoice.Sound: BirdVoice.Sound] = [:]

  mutating func next(from takes: [BirdVoice.Sound]) -> BirdVoice.Sound? {
    var generator = SystemRandomNumberGenerator()
    return next(from: takes, using: &generator)
  }

  mutating func next(
    from takes: [BirdVoice.Sound],
    using generator: inout some RandomNumberGenerator
  ) -> BirdVoice.Sound? {
    guard let key = takes.first else { return nil }
    let fresh = takes.filter { $0 != last[key] }
    let choice = fresh.randomElement(using: &generator) ?? key
    last[key] = choice
    return choice
  }
}

/// Decides whether a sound may play given what played recently. Kept apart from
/// playback so it can be tested with a fake clock.
struct BirdVoiceThrottle {
  /// Shortest gap between any two sounds, in seconds: rapid taps must not machine-gun.
  static let minimumGap: TimeInterval = 0.06

  private var lastAny: TimeInterval?
  private var lastPlayed: [BirdVoice.Sound: TimeInterval] = [:]

  /// Returns `true` and records the play when `sound` may play at `time`.
  mutating func admit(_ sound: BirdVoice.Sound, at time: TimeInterval) -> Bool {
    if let lastAny, time - lastAny < Self.minimumGap { return false }
    if let last = lastPlayed[sound], time - last < sound.minimumRepeatInterval { return false }
    lastAny = time
    lastPlayed[sound] = time
    return true
  }
}
