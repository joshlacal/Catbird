//
//  FeedRefreshFeedback.swift
//  Catbird
//
//  What a pull to refresh says back to the hand that pulled: a tock when the
//  pull arms, and a chip when new posts land. The feed reports the two moments
//  here and never chooses a sound or a haptic itself.
//
//  The arrival is quieter the longer it took. A refresh that outlasts
//  `slowThreshold` has outlived the gesture that asked for it, so it gets the
//  soft chip (`CatbirdFeedback.Moment.feedRefreshedLate`) instead of the full
//  one. A refresh that brings nothing new says nothing when it lands.
//

import Foundation

@MainActor
enum FeedRefreshFeedback {
  /// A refresh slower than this lands softly.
  nonisolated static let slowThreshold: TimeInterval = 1.5

  /// The moment a finished refresh has earned, if any. `elapsed` counts from
  /// the pull arming.
  nonisolated static func arrival(broughtNewPosts: Bool, elapsed: TimeInterval) -> CatbirdFeedback.Moment? {
    guard broughtNewPosts else { return nil }
    return elapsed > slowThreshold ? .feedRefreshedLate : .feedRefreshed
  }

  /// The pull has gone far enough that the refresh starts.
  static func pullArmed() {
    CatbirdFeedback.play(.refreshArmed)
  }

  /// The refreshed feed is on screen.
  static func refreshFinished(broughtNewPosts: Bool, elapsed: TimeInterval) {
    guard let moment = arrival(broughtNewPosts: broughtNewPosts, elapsed: elapsed) else { return }
    CatbirdFeedback.play(moment)
  }
}
