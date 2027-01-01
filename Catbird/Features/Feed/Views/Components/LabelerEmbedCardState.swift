import Foundation
import Observation
import Petrel

struct LabelerEmbedCardIdentity: Equatable, Hashable, Sendable {
  let accountDID: String
  // periphery:ignore - read only through the synthesized Equatable/Hashable conformance.
  let labelerURI: String

  init(accountDID: String, labelerURI: ATProtocolURI) {
    self.accountDID = accountDID
    self.labelerURI = labelerURI.uriString()
  }

  // periphery:ignore - LabelerEmbedCardStateTests constructs identities with String URIs.
  init(accountDID: String, labelerURI: String) {
    self.accountDID = accountDID
    self.labelerURI = labelerURI
  }
}

struct LabelerEmbedCardSnapshot: Equatable, Sendable {
  let identity: LabelerEmbedCardIdentity
  let likeRecordURI: ATProtocolURI?
  let likeCount: Int
}

enum LabelerEmbedLikeOutcome: Equatable, Sendable {
  case liked(ATProtocolURI)
  case unliked
  case failed(message: String?)
  case stale
}

@MainActor
@Observable
final class LabelerEmbedCardState {
  private(set) var identity: LabelerEmbedCardIdentity?
  private(set) var likeRecordURI: ATProtocolURI?
  private(set) var likeCount: Int
  private(set) var isLikeBusy = false
  private(set) var isSubscriptionBusy = false
  private var generation: UInt64 = 0

  init(likeRecordURI: ATProtocolURI? = nil, likeCount: Int = 0) {
    self.likeRecordURI = likeRecordURI
    self.likeCount = likeCount
  }

  func isLiked(for snapshot: LabelerEmbedCardSnapshot) -> Bool {
    if identity == snapshot.identity {
      return likeRecordURI != nil
    }
    return snapshot.likeRecordURI != nil
  }

  func displayedLikeCount(for snapshot: LabelerEmbedCardSnapshot) -> Int {
    if identity == snapshot.identity {
      return likeCount
    }
    return snapshot.likeCount
  }

  func isLikeBusy(for target: LabelerEmbedCardIdentity) -> Bool {
    identity == target && isLikeBusy
  }

  func isSubscriptionBusy(for target: LabelerEmbedCardIdentity) -> Bool {
    identity == target && isSubscriptionBusy
  }

  func sync(to snapshot: LabelerEmbedCardSnapshot) {
    guard identity != snapshot.identity else { return }
    identity = snapshot.identity
    generation &+= 1
    likeRecordURI = snapshot.likeRecordURI
    likeCount = snapshot.likeCount
    isLikeBusy = false
    isSubscriptionBusy = false
  }

  @discardableResult
  func toggleLike(
    shouldLike: Bool,
    snapshot: LabelerEmbedCardSnapshot,
    onFailure: @escaping @MainActor (String) -> Void,
    operation: @escaping @MainActor (_ previousLikeURI: ATProtocolURI?) async throws -> LabelerEmbedLikeOutcome
  ) -> Task<Void, Never>? {
    sync(to: snapshot)
    guard !isLikeBusy else { return nil }
    let previousLikeURI = likeRecordURI
    let previousCount = likeCount
    guard shouldLike ? previousLikeURI == nil : previousLikeURI != nil else { return nil }

    let capturedIdentity = snapshot.identity
    let capturedGeneration = generation
    likeCount = shouldLike ? previousCount + 1 : max(0, previousCount - 1)
    isLikeBusy = true

    return Task { @MainActor in
      defer {
        if self.isCurrent(identity: capturedIdentity, generation: capturedGeneration) {
          self.isLikeBusy = false
        }
      }
      do {
        let outcome = try await operation(previousLikeURI)
        guard self.isCurrent(identity: capturedIdentity, generation: capturedGeneration) else { return }
        self.applyLikeOutcome(
          outcome,
          previousLikeURI: previousLikeURI,
          previousCount: previousCount,
          onFailure: onFailure
        )
      } catch {
        guard self.isCurrent(identity: capturedIdentity, generation: capturedGeneration) else { return }
        self.rollbackLike(
          uri: previousLikeURI,
          count: previousCount,
          message: String(
            localized: "Couldn’t update your like. Try again.",
            comment: "Error toast when updating a moderation labeler like fails."
          ),
          onFailure: onFailure
        )
      }
    }
  }

  @discardableResult
  func toggleSubscription(
    canSubscribe: Bool,
    snapshot: LabelerEmbedCardSnapshot,
    onFailure: @escaping @MainActor (String) -> Void,
    operation: @escaping @MainActor () async throws -> Void
  ) -> Task<Void, Never>? {
    sync(to: snapshot)
    guard canSubscribe, !isSubscriptionBusy else { return nil }

    let capturedIdentity = snapshot.identity
    let capturedGeneration = generation
    isSubscriptionBusy = true

    return Task { @MainActor in
      defer {
        if self.isCurrent(identity: capturedIdentity, generation: capturedGeneration) {
          self.isSubscriptionBusy = false
        }
      }
      do {
        try await operation()
      } catch {
        guard self.isCurrent(identity: capturedIdentity, generation: capturedGeneration) else { return }
        onFailure(
          String(
            localized: "Couldn’t update your subscription. Try again.",
            comment: "Error toast when subscribing or unsubscribing from a moderation labeler fails."
          )
        )
      }
    }
  }

  private func isCurrent(identity target: LabelerEmbedCardIdentity, generation targetGeneration: UInt64) -> Bool {
    identity == target && generation == targetGeneration
  }

  private func applyLikeOutcome(
    _ outcome: LabelerEmbedLikeOutcome,
    previousLikeURI: ATProtocolURI?,
    previousCount: Int,
    onFailure: @MainActor (String) -> Void
  ) {
    switch outcome {
    case .liked(let uri):
      likeRecordURI = uri
    case .unliked:
      likeRecordURI = nil
    case .failed(let message):
      rollbackLike(uri: previousLikeURI, count: previousCount, message: message, onFailure: onFailure)
    case .stale:
      break
    }
  }

  private func rollbackLike(
    uri: ATProtocolURI?,
    count: Int,
    message: String?,
    onFailure: @MainActor (String) -> Void
  ) {
    likeRecordURI = uri
    likeCount = count
    if let message {
      onFailure(message)
    }
  }
}
