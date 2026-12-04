//
//  ChatArrivalFeedbackGate.swift
//  Catbird
//

import Foundation

// MARK: - Chat Arrival Feedback Gate

/// Decides when an open chat should give new-message feedback.
///
/// Feedback is for a message that arrives in real time while the chat is open. It is
/// never for messages that land while the chat window loads, syncs or backfills: an
/// uncached chat fills its history in batches after an empty first paint, and a
/// catch-up sync (after a reconnect or returning to the app) delivers messages that
/// were sent while nobody was watching.
struct ChatArrivalFeedbackGate {
  /// How old a message may be and still count as arriving live. Covers delivery
  /// latency and modest clock differences between sender, server and device.
  static let liveArrivalWindow: TimeInterval = 120

  /// True once the chat's initial load and sync have finished.
  private(set) var isLive = false

  /// The chat is (re)opening; everything until `markInitialLoadComplete()` is loading.
  mutating func reset() {
    isLive = false
  }

  /// The initial load and sync finished; later arrivals may be live.
  mutating func markInitialLoadComplete() {
    isLive = true
  }

  /// Whether new incoming messages sent at `sentDates` warrant feedback.
  func shouldSignal<Dates: Sequence<Date>>(incomingSentAt sentDates: Dates, now: Date = Date()) -> Bool {
    guard isLive else { return false }
    return sentDates.contains { now.timeIntervalSince($0) <= Self.liveArrivalWindow }
  }
}
