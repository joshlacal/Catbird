//
//  CatbirdFeedback.swift
//  Catbird
//
//  One named beat per earned moment. A moment fires its haptic and its sound
//  together, so a like feels and sounds the same wherever it happens and no
//  call site chooses an intensity or a file.
//
//  This is for the moments that mean something (the list below). Ordinary
//  taps, selections and drags keep using `PlatformHaptics` directly and stay
//  silent. Adding a moment is a design decision: add the case here, give it a
//  row in `docs/brand/10-delight.md`, and it gets a button in the Kit gallery
//  for free.
//
//  Haptics follow Settings > Accessibility > Disable Haptic Feedback; sounds
//  follow Settings > Accessibility > Interface Sounds and the ring/silent switch.
//

import Foundation

@MainActor
enum CatbirdFeedback {
  enum Moment: String, CaseIterable, Sendable {
    /// Liking a post, and taking the like back.
    case like, unlike
    /// Reposting, and undoing it.
    case repost, unrepost
    /// Following someone.
    case follow
    /// Your post went out.
    case postPublished
    /// A chat message leaves, or arrives while the conversation is open.
    case messageSent, messageReceived
    /// A pull to refresh has gone far enough to start refreshing.
    case refreshArmed
    /// A pull to refresh brought new posts into the timeline.
    case feedRefreshed
    /// The same, but the posts took long enough that the pull is no longer in mind.
    case feedRefreshedLate
    /// Tapping the mascot.
    case birdPoke
    /// Completing a Support Catbird tip jar purchase (reuses the warm `follow` nest hello).
    case supportThanks
  }

  enum Haptic: Sendable {
    case light, soft, medium, success
    /// The control that reports the moment already gives its own haptic.
    case systemProvided
  }

  /// Plays the moment's haptic and sound, returning the chosen `BirdVoice.Sound`
  /// (if any) so visual animations such as the 3D bird's beak can sync to the exact clip.
  @discardableResult
  static func play(
    _ moment: Moment,
    preferring preferredPeep: BirdVoice.Sound? = nil
  ) -> BirdVoice.Sound? {
    switch moment.haptic {
    case .light: PlatformHaptics.light()
    case .soft: PlatformHaptics.soft()
    case .medium: PlatformHaptics.medium()
    case .success: PlatformHaptics.success()
    case .systemProvided: break
    }
    if moment == .birdPoke {
      return BirdVoice.peep(preferring: preferredPeep)
    } else if let takes = moment.takes {
      return BirdVoice.play(oneOf: takes)
    } else if let sound = moment.sound {
      BirdVoice.play(sound)
      return sound
    }
    return nil
  }
}

extension CatbirdFeedback.Moment {
  /// Doing something lands firmly; undoing it, and anything that merely arrives, is lighter.
  var haptic: CatbirdFeedback.Haptic {
    switch self {
    case .like, .repost: return .medium
    case .follow, .postPublished, .supportThanks: return .success
    case .messageSent, .feedRefreshedLate: return .soft
    case .unlike, .unrepost, .messageReceived, .feedRefreshed, .birdPoke: return .light
    // The refresh control taps once when the pull arms; a second tap would double it.
    case .refreshArmed: return .systemProvided
    }
  }

  /// The sound that goes with the moment. Undoing is silent. `birdPoke`
  /// returns its first take; playback picks among `BirdVoice.Sound.peeps`.
  /// The refresh moments return their first take too; playback rotates `takes`.
  /// `supportThanks` intentionally reuses `.follow` (zero extra `.wav` files).
  var sound: BirdVoice.Sound? {
    switch self {
    case .like: return .like
    case .repost: return .repost
    case .follow, .supportThanks: return .follow
    case .postPublished: return .publish
    case .messageSent: return .messageSent
    case .messageReceived: return .messageReceived
    case .refreshArmed: return .refreshTock1
    case .feedRefreshed: return .refresh1
    case .feedRefreshedLate: return .refreshSoft1
    case .birdPoke: return .peep1
    case .unlike, .unrepost: return nil
    }
  }

  /// The takes playback rotates between, for the moments heard often enough to need them.
  var takes: [BirdVoice.Sound]? {
    switch self {
    case .refreshArmed: return BirdVoice.Sound.refreshTocks
    case .feedRefreshed: return BirdVoice.Sound.refreshChips
    case .feedRefreshedLate: return BirdVoice.Sound.refreshSoftChips
    default: return nil
    }
  }
}
