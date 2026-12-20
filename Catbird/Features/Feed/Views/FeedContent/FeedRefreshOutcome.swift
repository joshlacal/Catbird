//
//  FeedRefreshOutcome.swift
//  Catbird
//
//  Tells a pull to refresh that changed what the reader sees from one that
//  came back with the same posts. Only the first earns the bird's chip
//  (`CatbirdFeedback.Moment.feedRefreshed`, through `FeedRefreshFeedback`).
//

import Foundation

enum FeedRefreshOutcome {
  /// How far down the refreshed feed to look for posts that were not there before.
  static let leadingWindow = 20

  /// Whether the refreshed feed opens with at least one post the reader had
  /// not been shown. The same posts in a new order do not count.
  static func broughtNewPosts(before: [String], after: [String]) -> Bool {
    let known = Set(before)
    return after.prefix(leadingWindow).contains { !known.contains($0) }
  }
}
