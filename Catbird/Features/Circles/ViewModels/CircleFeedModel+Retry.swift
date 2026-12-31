//
//  CircleFeedModel+Retry.swift
//  Catbird
//

import Foundation
import Petrel
import PetrelCatbird

extension CircleFeedModel {
  /// Retries opening a single encrypted post in place without replacing `items`
  /// or `cursor`. Bypasses the opener's `failedOpens` memo for this post only,
  /// refreshes keys for its Circle, and drops the result if the model was
  /// invalidated or the account or Circle changed while in flight.
  func retryPost(
    _ item: BlueCatbirdCircleDefs.FeedItem,
    activeAccountCheck: (@MainActor () -> String?)? = nil
  ) async {
    guard !isInvalidated else { return }
    guard let activeDID = resolveActiveDID(override: activeAccountCheck), activeDID == accountDID else { return }
    guard let uri = item.post.postURI else { return }
    if let space, item.circle.uri != space { return }
    guard items.contains(where: { $0.post.postURI == uri && $0.circle.uri == item.circle.uri }) else { return }

    let requestGeneration = currentGeneration
    let requestAccountDID = accountDID
    let requestSpace = space
    let requestCircleURI = item.circle.uri

    clearRetryError(for: uri)

    guard let opener = openerProvider?() else {
      setRetryError(Self.retryFailureMessage(for: nil, refreshError: nil), for: uri)
      return
    }

    let result = await opener.retryOpen(item)

    guard !isInvalidated,
      requestGeneration == currentGeneration,
      let postActiveDID = resolveActiveDID(override: activeAccountCheck),
      postActiveDID == requestAccountDID,
      requestSpace == space,
      items.contains(where: { $0.post.postURI == uri && $0.circle.uri == requestCircleURI })
    else {
      return
    }

    let failureMessage: String?
    if case .post = result.item {
      failureMessage = nil
    } else {
      failureMessage = Self.retryFailureMessage(for: result.item, refreshError: result.refreshError)
    }
    applyRetryOutcome(result.item, failureMessage: failureMessage, for: uri)

    if result.item.isPendingKey {
      await resolveOwnerHandles(for: [item])
    }
  }

  private static func retryFailureMessage(
    for outcome: CircleOpenedItem?,
    refreshError: (any Error)?
  ) -> String {
    if refreshError != nil {
      return String(
        localized: "Couldn’t refresh Circle keys. Try again.",
        comment: "Short error message shown when retrying an encrypted Circle post fails to refresh keys."
      )
    }
    switch outcome {
    case .unverifiable?:
      return String(
        localized: "Retry failed. Couldn’t verify this post.",
        comment: "Short error message shown when retrying an encrypted Circle post still fails verification."
      )
    case .pendingKey?:
      return String(
        localized: "Still waiting for updated Circle keys.",
        comment: "Short error message shown when retrying an encrypted Circle post still lacks the required key."
      )
    case .unavailable?:
      return String(
        localized: "Retry failed. Keys are unavailable on this device.",
        comment: "Short error message shown when retrying an encrypted Circle post cannot read the device key store."
      )
    case .retryLater?:
      return String(
        localized: "Retry failed. Check your connection and try again.",
        comment: "Short error message shown when retrying an encrypted Circle post hits a temporary error."
      )
    case .postedBeforeJoined?:
      return String(
        localized: "This post was shared before you joined.",
        comment: "Short error message shown when retrying an encrypted Circle post sealed before membership began."
      )
    case .post?, nil:
      return String(
        localized: "Couldn’t retry this post right now.",
        comment: "Short error message shown when retrying an encrypted Circle post cannot run yet."
      )
    }
  }
}
