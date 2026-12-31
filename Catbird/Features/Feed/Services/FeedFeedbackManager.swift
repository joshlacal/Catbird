//
//  FeedFeedbackManager.swift
//  Catbird
//
//  Feed interaction feedback manager for custom feeds and Discover
//  Based on Bluesky social-app implementation
//

import Foundation
import Petrel
import os

/// Queues and sends feed interaction feedback for one account. Every interaction names
/// the feed it belongs to and the account that recorded it, so nothing depends on which
/// feed loaded last, and nothing queued by one account is sent with another's session.
@MainActor
final class FeedFeedbackManager {

  /// How queued feedback reaches the feed generator; injectable for tests.
  struct Transport {
    /// The DID the client is signed in as right now.
    let authenticatedDID: @MainActor () async throws -> String?
    let send: @MainActor (FeedFeedbackDestination, [FeedFeedbackInteraction]) async throws -> Void
  }

  private enum DeliveryError: Error {
    case unconfirmed(Int)
  }

  private let logger = Logger(subsystem: "blue.catbird", category: "FeedFeedback")

  // MARK: - Properties

  /// The account that owns this manager; feedback is only queued and sent for it.
  let accountDID: String

  private let outbox: FeedFeedbackOutbox

  /// Admission for account work. While suspended (account switch, sign-out) nothing is
  /// queued or sent, and a send in flight holds an operation so a switch waits for it.
  private let accountServiceWork: AccountServiceWork

  private let transport: Transport

  /// Timer for throttled sending
  private var sendTimer: Timer?

  // MARK: - Constants

  /// Interactions allowed for third-party feeds
  private static let allowedThirdPartyInteractions: Set<String> = [
    "app.bsky.feed.defs#requestLess",
    "app.bsky.feed.defs#requestMore",
    "app.bsky.feed.defs#interactionLike",
    "app.bsky.feed.defs#interactionQuote",
    "app.bsky.feed.defs#interactionReply",
    "app.bsky.feed.defs#interactionRepost",
    "app.bsky.feed.defs#interactionSeen"
  ]

  /// Throttle interval for sending interactions (3 seconds)
  private static let sendThrottleInterval: TimeInterval = 3.0

  init(
    accountDID: String,
    accountServiceWork: AccountServiceWork,
    outbox: FeedFeedbackOutbox? = nil,
    transport: Transport
  ) {
    self.accountDID = accountDID
    self.accountServiceWork = accountServiceWork
    self.outbox = outbox ?? FeedFeedbackOutbox()
    self.transport = transport
  }

  /// Sends through the account's client, routing each request alone to its feed generator.
  convenience init(
    accountDID: String,
    accountServiceWork: AccountServiceWork,
    clientProvider: @escaping @MainActor () -> ATProtoClient?
  ) {
    self.init(
      accountDID: accountDID, accountServiceWork: accountServiceWork,
      transport: Transport(
        authenticatedDID: {
          guard let client = clientProvider() else { return nil }
          return try await client.getDid()
        },
        send: { destination, interactions in
          guard let client = clientProvider(), try await client.getDid() == destination.accountDID,
            !accountServiceWork.isSuspended
          else { throw FeedFeedbackOutbox.NotSent() }
          let input = AppBskyFeedSendInteractions.Input(
            feed: try ATProtocolURI(uriString: destination.target.feedURI),
            interactions: try interactions.map { item in
              AppBskyFeedDefs.Interaction(
                item: try ATProtocolURI(uriString: item.itemURI),
                event: item.event,
                feedContext: item.feedContext,
                reqId: item.requestID
              )
            }
          )
          // Route this request alone to the feed generator ({feedGeneratorDID}#bsky_fg).
          // A per-request proxy header overrides the client's default service
          // routing without leaking into concurrent requests.
          let network = await client.networkService
          let request = try await network.createURLRequest(
            endpoint: "app.bsky.feed.sendInteractions",
            method: "POST",
            headers: ["Content-Type": "application/json", "Accept": "application/json"],
            body: try JSONEncoder().encode(input),
            queryItems: nil
          )
          var headers = ["atproto-proxy": "\(destination.target.generatorDID)#bsky_fg"]
          // Bluesky's AppView strips the topics header from getFeed for non-Bluesky generators, so
          // Catbird's own generator receives the account's interests with this proxied call instead.
          if destination.target.generatorDID == BlueskyTopicsHeader.catbirdFeedGeneratorDID,
            let topics = BlueskyTopicsHeader.headerValue(accountDID: destination.accountDID)
          {
            headers[BlueskyTopicsHeader.name] = topics
          }
          guard !accountServiceWork.isSuspended, !Task.isCancelled else { throw FeedFeedbackOutbox.NotSent() }
          let (_, response) = try await network.performRequest(
            request,
            skipTokenRefresh: false,
            additionalHeaders: headers
          )
          guard (200...299).contains(response.statusCode) else {
            throw DeliveryError.unconfirmed(response.statusCode)
          }
        }
      ))
  }

  // MARK: - Account Lifecycle

  /// Drops everything not yet sending. Called when this account's work is suspended
  /// (account switch, sign-out) so its feedback is never sent after the session changes.
  func discardPending() {
    sendTimer?.invalidate()
    sendTimer = nil
    outbox.discardPending()
  }

  // MARK: - Interaction Tracking

  /// Supply the viewer captured with the feed row, including when a menu outlives that row.
  func canSubmitPreference(
    target: FeedInteractionTarget?, feedContext: String?, reqId: String?, viewerDID: String?
  ) -> Bool {
    guard let target, !accountServiceWork.isSuspended, viewerDID == accountDID,
      !accountDID.isEmpty, !target.generatorDID.isEmpty, !target.feedURI.isEmpty
    else { return false }
    return FeedFeedbackInteraction.hasOrigin(feedContext: feedContext, requestID: reqId)
  }

  @discardableResult
  func sendShowMore(
    postURI: ATProtocolURI, target: FeedInteractionTarget?,
    feedContext: String?, reqId: String?, viewerDID: String?
  ) -> FeedFeedbackDisposition {
    sendInteraction(
      event: "app.bsky.feed.defs#requestMore", postURI: postURI, target: target,
      feedContext: feedContext, reqId: reqId, viewerDID: viewerDID)
  }

  @discardableResult
  func sendShowLess(
    postURI: ATProtocolURI, target: FeedInteractionTarget?,
    feedContext: String?, reqId: String?, viewerDID: String?
  ) -> FeedFeedbackDisposition {
    sendInteraction(
      event: "app.bsky.feed.defs#requestLess", postURI: postURI, target: target,
      feedContext: feedContext, reqId: reqId, viewerDID: viewerDID)
  }

  @discardableResult
  private func sendInteraction(
    event: String,
    postURI: ATProtocolURI,
    target: FeedInteractionTarget?,
    feedContext: String? = nil,
    reqId: String? = nil,
    viewerDID: String? = nil
  ) -> FeedFeedbackDisposition {
    guard let target, !accountServiceWork.isSuspended else { return .unavailable }
    guard Self.allowedThirdPartyInteractions.contains(event) else {
      logger.warning("Interaction event not allowed: \(event)")
      return .unavailable
    }
    let interaction = FeedFeedbackInteraction(
      itemURI: postURI.uriString(), event: event, feedContext: feedContext, requestID: reqId)
    if interaction.isPreference {
      guard canSubmitPreference(target: target, feedContext: feedContext, reqId: reqId, viewerDID: viewerDID)
      else { return .unavailable }
    }
    let key = FeedFeedbackKey(
      destination: FeedFeedbackDestination(accountDID: accountDID, target: target), interaction: interaction)
    let result = outbox.enqueue(key)
    if result == .queued { scheduleThrottledSend() }
    return result
  }

  /// Track when a post is seen
  func trackPostSeen(
    postURI: ATProtocolURI, target: FeedInteractionTarget?,
    feedContext: String? = nil, reqId: String? = nil
  ) {
    sendInteraction(
      event: "app.bsky.feed.defs#interactionSeen",
      postURI: postURI,
      target: target,
      feedContext: feedContext,
      reqId: reqId
    )
  }

  /// Track when a post is liked
  func trackLike(postURI: ATProtocolURI, target: FeedInteractionTarget?, feedContext: String? = nil) {
    sendInteraction(
      event: "app.bsky.feed.defs#interactionLike",
      postURI: postURI,
      target: target,
      feedContext: feedContext
    )
  }

  /// Track when a post is reposted
  func trackRepost(postURI: ATProtocolURI, target: FeedInteractionTarget?, feedContext: String? = nil) {
    sendInteraction(
      event: "app.bsky.feed.defs#interactionRepost",
      postURI: postURI,
      target: target,
      feedContext: feedContext
    )
  }

  /// Track when a user replies to a post
  func trackReply(postURI: ATProtocolURI, target: FeedInteractionTarget?, feedContext: String? = nil) {
    sendInteraction(
      event: "app.bsky.feed.defs#interactionReply",
      postURI: postURI,
      target: target,
      feedContext: feedContext
    )
  }

  /// Track when a user quotes a post
  func trackQuote(postURI: ATProtocolURI, target: FeedInteractionTarget?, feedContext: String? = nil) {
    sendInteraction(
      event: "app.bsky.feed.defs#interactionQuote",
      postURI: postURI,
      target: target,
      feedContext: feedContext
    )
  }

  // MARK: - Sending

  /// Schedule a throttled send of interactions. The first queued interaction starts
  /// the timer; later ones join that batch instead of postponing it.
  private func scheduleThrottledSend() {
    guard sendTimer == nil else { return }
    sendTimer = Timer.scheduledTimer(
      withTimeInterval: Self.sendThrottleInterval,
      repeats: false
    ) { [weak self] _ in
      Task { @MainActor in
        await self?.flushInteractions()
      }
    }
  }

  /// Immediately flush queued interactions, one request per account and feed.
  /// When `forFeedURI` is provided, only destinations matching that feed URI are flushed;
  /// otherwise all queued destinations are flushed.
  /// Sends only while this account admits work and its client is still signed in as it.
  func flushInteractions(forFeedURI feedURI: String? = nil) async {
    let destinations: [FeedFeedbackDestination]
    if let feedURI {
      destinations = outbox.queuedDestinations.filter { $0.target.feedURI == feedURI }
      guard !destinations.isEmpty else { return }
    } else {
      sendTimer?.invalidate()
      sendTimer = nil
      destinations = outbox.queuedDestinations
    }

    guard let operation = accountServiceWork.beginOperation() else { return }
    defer { accountServiceWork.endOperation(operation) }

    for destination in destinations {
      guard accountServiceWork.isCurrent(operation) else { break }
      await outbox.flush(destination) { [weak self] destination, interactions in
        guard let self else { throw FeedFeedbackOutbox.NotSent() }
        // The client's credentials may belong to another account by now; never send
        // one account's feedback under another's session.
        guard destination.accountDID == self.accountDID,
          self.accountServiceWork.isCurrent(operation),
          (try? await self.transport.authenticatedDID()) == destination.accountDID,
          self.accountServiceWork.isCurrent(operation)
        else {
          self.logger.warning("Account changed before feedback could be sent to \(destination.target.generatorDID)")
          throw FeedFeedbackOutbox.NotSent()
        }
        do {
          try await self.transport.send(destination, interactions)
          self.logger.info(
            "Sent \(interactions.count) interactions to feed generator \(destination.target.generatorDID)")
        } catch {
          self.logger.error(
            "Error sending interactions to \(destination.target.generatorDID): \(error.localizedDescription)")
          throw error
        }
      }
    }

    // Keep or reschedule the timer when other destinations (or overflow batches) remain queued.
    if outbox.queuedDestinations.isEmpty {
      sendTimer?.invalidate()
      sendTimer = nil
    } else if !accountServiceWork.isSuspended {
      scheduleThrottledSend()
    }
  }
}
