//
//  FeedFeedbackOutbox.swift
//  Catbird
//
//  Delivery state for queued feed interaction feedback. Every event carries the
//  account it was recorded by and the feed it was shown in, so batches never
//  mix accounts or feeds.
//

import Foundation

/// Where a piece of feedback goes: the feed it was shown in, on behalf of the
/// account that was signed in when it was recorded.
struct FeedFeedbackDestination: Hashable, Sendable {
  let accountDID: String
  let target: FeedInteractionTarget
}

/// One interaction, with the generator's opaque fields kept as given.
struct FeedFeedbackInteraction: Hashable, Sendable {
  let itemURI: String
  let event: String
  let feedContext: String?
  let requestID: String?

  var isPreference: Bool {
    event == "app.bsky.feed.defs#requestLess" || event == "app.bsky.feed.defs#requestMore"
  }

  static func hasOrigin(feedContext: String?, requestID: String?) -> Bool {
    feedContext?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
      && requestID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
  }
}

struct FeedFeedbackKey: Hashable, Sendable {
  let destination: FeedFeedbackDestination
  let interaction: FeedFeedbackInteraction
}

/// Synchronous admission result. Only a previous acknowledgment can mean confirmed.
enum FeedFeedbackDisposition: Equatable, Sendable {
  case queued
  case confirmed
  case unconfirmed
  case unavailable
}

enum FeedFeedbackDeliveryState: Equatable, Sendable {
  case queued
  case sending
  case confirmed
  /// The generator may have received the request; no acknowledgment was confirmed.
  case unconfirmed
}

/// In-memory, bounded outbox. An ambiguous vote must not become a second vote,
/// even after a refresh changes the request ID, or after a cancelled account switch.
@MainActor
final class FeedFeedbackOutbox {
  typealias Sender = @MainActor (FeedFeedbackDestination, [FeedFeedbackInteraction]) async throws -> Void

  /// Only a failed account check before entering the transport can discard a vote safely.
  struct NotSent: Error {}

  /// app.bsky.feed.sendInteractions accepts at most this many interactions per request.
  static let batchLimit = 200

  private var states: [FeedFeedbackKey: FeedFeedbackDeliveryState] = [:]
  private var pendingOrder: [FeedFeedbackKey] = []
  private var confirmedOrder: [FeedFeedbackKey] = []
  private var inFlight: Set<FeedFeedbackDestination> = []
  private let pendingLimit: Int
  private let historyLimit: Int

  init(pendingLimit: Int = 2_000, historyLimit: Int = 2_000) {
    self.pendingLimit = max(1, pendingLimit)
    self.historyLimit = max(0, historyLimit)
  }

  func state(for key: FeedFeedbackKey) -> FeedFeedbackDeliveryState? { states[key] }

  var queuedDestinations: [FeedFeedbackDestination] {
    var seen: Set<FeedFeedbackDestination> = []
    return pendingOrder.compactMap { key in
      guard states[key] == .queued, seen.insert(key.destination).inserted else { return nil }
      return key.destination
    }
  }

  @discardableResult
  func enqueue(_ key: FeedFeedbackKey) -> FeedFeedbackDisposition {
    switch state(for: key) {
    case .queued, .sending: return .queued
    case .confirmed: return .confirmed
    case .unconfirmed: return .unconfirmed
    case nil: break
    }
    if key.interaction.isPreference {
      guard
        FeedFeedbackInteraction.hasOrigin(
          feedContext: key.interaction.feedContext, requestID: key.interaction.requestID
        )
      else { return .unavailable }
      if let blocked = preferenceConflict(for: key) { return blocked }
    }
    guard pendingOrder.count < pendingLimit else { return .unavailable }
    states[key] = .queued
    pendingOrder.append(key)
    return .queued
  }

  private func preferenceConflict(for key: FeedFeedbackKey) -> FeedFeedbackDisposition? {
    var unresolved = 0
    for (prior, state) in states where prior.interaction.isPreference {
      if state != .confirmed { unresolved += 1 }
      guard prior.destination.accountDID == key.destination.accountDID,
        prior.interaction.itemURI == key.interaction.itemURI
      else { continue }
      // A feed refresh cannot authorize another copy of an unresolved preference.
      // An existing exposure must never be redirected to a different generator.
      let sameExposure =
        prior.interaction.requestID == key.interaction.requestID
        && prior.interaction.feedContext == key.interaction.feedContext
      if sameExposure && prior.destination.target != key.destination.target { return .unavailable }
      if state != .confirmed && prior.destination.target.feedURI == key.destination.target.feedURI {
        guard prior.destination.target == key.destination.target else { return .unavailable }
        if prior.interaction.event == key.interaction.event {
          return state == .unconfirmed ? .unconfirmed : .queued
        }
      }
    }
    // Keep uncertain votes for this account's lifetime. If the bound is reached,
    // refuse new votes rather than forgetting a possible send or blocking passive events.
    return unresolved >= pendingLimit ? .unavailable : nil
  }

  /// Remove unsent work on suspension. A batch in flight finishes under its
  /// original account. Ambiguous votes remain terminal and are never queued.
  func discardPending() {
    let retained = pendingOrder.filter { states[$0] == .sending }
    for key in pendingOrder where states[key] != .sending {
      states.removeValue(forKey: key)
    }
    pendingOrder = retained
  }

  func flush(_ destination: FeedFeedbackDestination, send: Sender) async {
    guard !inFlight.contains(destination) else { return }
    let batch = Array(
      pendingOrder.filter {
        $0.destination == destination && states[$0] == .queued
      }.prefix(Self.batchLimit))
    guard !batch.isEmpty else { return }
    inFlight.insert(destination)
    defer { inFlight.remove(destination) }
    for key in batch { states[key] = .sending }
    do {
      try await send(destination, batch.map(\.interaction))
      let acknowledged = Set(batch)
      pendingOrder.removeAll { acknowledged.contains($0) }
      for key in batch {
        states[key] = .confirmed
        confirmedOrder.append(key)
      }
      while confirmedOrder.count > historyLimit {
        let evicted = confirmedOrder.removeFirst()
        if states[evicted] == .confirmed { states.removeValue(forKey: evicted) }
      }
    } catch is NotSent {
      let dropped = Set(batch)
      pendingOrder.removeAll { dropped.contains($0) }
      for key in batch { states.removeValue(forKey: key) }
    } catch {
      for key in batch { states[key] = .unconfirmed }
      pendingOrder.removeAll { $0.interaction.isPreference && states[$0] == .unconfirmed }
    }
  }
}
