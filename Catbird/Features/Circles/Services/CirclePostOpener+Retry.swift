//
//  CirclePostOpener+Retry.swift
//  Catbird
//

import Foundation
import OSLog
import Petrel
import PetrelCatbird

extension CirclePostOpener {
  /// Outcome of a user-initiated single-post retry, pairing the opening result
  /// with any error thrown while refreshing the Circle's keys.
  struct RetryResult: Sendable {
    let item: CircleOpenedItem
    let refreshError: (any Error)?
  }

  /// Retries opening a single feed item: refreshes keys for its Circle
  /// (bypassing the batch refresh interval), skips the `failedOpens` memo for
  /// this post only, and runs every verification step again.
  func retryOpen(_ item: BlueCatbirdCircleDefs.FeedItem) async -> RetryResult {
    switch item.post {
    case .appBskyFeedDefsFeedViewPost(let post):
      let opened: CircleOpenedItem =
        item.circle.isEncrypted ? .unverifiable(uri: post.post.uri) : .post(post, media: [])
      return RetryResult(item: opened, refreshError: nil)
    case .blueCatbirdCircleDefsEncryptedPostView(let view):
      let envelope = Envelope(
        uri: view.uri, cid: view.cid, author: view.author, record: view.record, indexedAt: view.indexedAt,
        likeCount: view.likeCount, replyCount: view.replyCount, repostCount: nil, viewer: view.viewer, labels: nil
      )
      guard envelope.record.circleId.description == item.circle.circleId.description,
        envelope.record.keyVersion > 0,
        Self.isCanonical(uri: envelope.uri, authorDID: envelope.author.did)
      else {
        return RetryResult(item: .unverifiable(uri: envelope.uri), refreshError: nil)
      }
      let refreshError = await refreshKeysForRetry(circle: item.circle)
      let opened = await open(envelope: envelope, circle: item.circle, bypassFailureMemo: true)
      return RetryResult(item: opened, refreshError: refreshError)
    case .unexpected:
      return RetryResult(item: .unverifiable(uri: Self.unknownURI), refreshError: nil)
    }
  }

  func refreshKeysForRetry(circle: CircleSummary) async -> (any Error)? {
    lastKeyRefresh[circle.uri.uriString()] = now()
    do {
      _ = try await keys.refreshKeys(circle: circle)
      return nil
    } catch {
      logger.error("Circles: retry key refresh failed (\(String(describing: type(of: error)), privacy: .public))")
      return error
    }
  }

  func isBlockedByFailureMemo(_ failureKey: String, bypass: Bool) -> Bool {
    if bypass {
      failedOpens[failureKey] = nil
      return false
    }
    guard let failedAt = failedOpens[failureKey] else { return false }
    if now().timeIntervalSince(failedAt) < Self.failedOpenTTL { return true }
    failedOpens[failureKey] = nil
    return false
  }
}
