//
//  MultiAccountPostActionModels.swift
//  Catbird
//
//  Models and Petrel executor for cross-account "Like / Repost as…" actions.
//

import Foundation
import Petrel

// MARK: - Models

enum CrossAccountPostActionKind: String, Hashable, Sendable {
  case like
  case repost

  var sheetTitle: String {
    switch self {
    case .like:
      String(localized: "Like as…", comment: "Sheet title for liking a post from another signed-in account")
    case .repost:
      String(localized: "Repost as…", comment: "Sheet title for reposting a post from another signed-in account")
    }
  }

  var activeStatusLabel: String {
    switch self {
    case .like:
      String(localized: "Liked", comment: "Badge label when an account has already liked the post")
    case .repost:
      String(localized: "Reposted", comment: "Badge label when an account has already reposted the post")
    }
  }

  var inactiveActionLabel: String {
    switch self {
    case .like:
      String(localized: "Like", comment: "Action label when an account has not liked the post yet")
    case .repost:
      String(localized: "Repost", comment: "Action label when an account has not reposted the post yet")
    }
  }

  var activeSymbol: String {
    switch self {
    case .like: "heart.fill"
    case .repost: "arrow.2.squarepath"
    }
  }

  var inactiveSymbol: String {
    switch self {
    case .like: "heart"
    case .repost: "arrow.2.squarepath"
    }
  }

  var collectionNSID: NSID {
    switch self {
    case .like: AppBskyFeedLike.typeNSID
    case .repost: AppBskyFeedRepost.typeNSID
    }
  }
}

/// Feed rows keep an optional sheet request in SwiftUI state. Store only a reference
/// there, so the full post never occupies space in every row's view value.
final class CrossAccountPostActionRequest: Identifiable, Sendable {
  let id = UUID()
  let post: AppBskyFeedDefs.PostView
  let kind: CrossAccountPostActionKind

  init(post: AppBskyFeedDefs.PostView, kind: CrossAccountPostActionKind) {
    self.post = post
    self.kind = kind
  }
}

struct CrossAccountActionAccount: Identifiable, Equatable, Hashable, Sendable {
  let did: String
  let handle: String
  let displayName: String?
  let avatarURL: URL?
  let isPrimary: Bool

  var id: String { did }
}

struct CrossAccountViewerEngagement: Equatable, Sendable {
  var likeURI: ATProtocolURI?
  var repostURI: ATProtocolURI?

  func recordURI(for kind: CrossAccountPostActionKind) -> ATProtocolURI? {
    switch kind {
    case .like: likeURI
    case .repost: repostURI
    }
  }

  mutating func setRecordURI(_ uri: ATProtocolURI?, for kind: CrossAccountPostActionKind) {
    switch kind {
    case .like: likeURI = uri
    case .repost: repostURI = uri
    }
  }
}

struct CrossAccountActionOutcome: Equatable, Sendable {
  let account: CrossAccountActionAccount
  let kind: CrossAccountPostActionKind
  let didCreate: Bool
  let newRecordURI: ATProtocolURI?

  var toastMessage: String {
    switch (kind, didCreate) {
    case (.like, true):
      String(localized: "Liked as @\(account.handle)", comment: "Toast confirming cross-account like")
    case (.like, false):
      String(localized: "Removed like as @\(account.handle)", comment: "Toast confirming cross-account unlike")
    case (.repost, true):
      String(localized: "Reposted as @\(account.handle)", comment: "Toast confirming cross-account repost")
    case (.repost, false):
      String(localized: "Removed repost as @\(account.handle)", comment: "Toast confirming cross-account unrepost")
    }
  }

  var toastIcon: String {
    switch kind {
    case .like: didCreate ? "heart.fill" : "heart"
    case .repost: "arrow.2.squarepath"
    }
  }

  var feedbackEvent: CatbirdFeedback.Moment {
    switch (kind, didCreate) {
    case (.like, true): .like
    case (.like, false): .unlike
    case (.repost, true): .repost
    case (.repost, false): .unrepost
    }
  }

  var undoFeedbackEvent: CatbirdFeedback.Moment {
    switch (kind, didCreate) {
    case (.like, true): .unlike
    case (.like, false): .like
    case (.repost, true): .unrepost
    case (.repost, false): .repost
    }
  }
}

// MARK: - Executor Protocol & Live Implementation

protocol CrossAccountEngagementExecuting: Sendable {
  func fetchViewerEngagement(
    accountDID: String,
    postURI: ATProtocolURI
  ) async throws -> CrossAccountViewerEngagement

  func createEngagement(
    accountDID: String,
    kind: CrossAccountPostActionKind,
    subject: ComAtprotoRepoStrongRef
  ) async throws -> ATProtocolURI

  func deleteEngagement(
    accountDID: String,
    kind: CrossAccountPostActionKind,
    recordURI: ATProtocolURI
  ) async throws
}

enum CrossAccountEngagementError: LocalizedError, Sendable {
  case requestFailed(statusCode: Int)
  case missingRecordKey

  var errorDescription: String? {
    switch self {
    case .requestFailed:
      String(localized: "Couldn’t complete that action right now. Try again.", comment: "Cross-account failure")
    case .missingRecordKey:
      String(localized: "Couldn’t find the record to undo.", comment: "Missing record key error")
    }
  }
}

struct LiveCrossAccountEngagementExecutor: CrossAccountEngagementExecuting {
  private let clientProvider: MultiAccountSessionClientProvider

  init(clientProvider: MultiAccountSessionClientProvider = .shared) {
    self.clientProvider = clientProvider
  }

  func fetchViewerEngagement(
    accountDID: String,
    postURI: ATProtocolURI
  ) async throws -> CrossAccountViewerEngagement {
    let client = try await clientProvider.client(for: accountDID)
    let (code, response) = try await client.app.bsky.feed.getPosts(input: .init(uris: [postURI]))
    guard (200..<300).contains(code) else {
      throw CrossAccountEngagementError.requestFailed(statusCode: code)
    }
    let post = response?.posts.first(where: { $0.uri == postURI })
    return CrossAccountViewerEngagement(likeURI: post?.viewer?.like, repostURI: post?.viewer?.repost)
  }

  func createEngagement(
    accountDID: String,
    kind: CrossAccountPostActionKind,
    subject: ComAtprotoRepoStrongRef
  ) async throws -> ATProtocolURI {
    let client = try await clientProvider.client(for: accountDID)
    let repo = try ATIdentifier(string: accountDID)
    let now = ATProtocolDate(date: Date())
    let record: ATProtocolUnknown =
      kind == .like
      ? .record(AppBskyFeedLike(subject: subject, createdAt: now, via: nil))
      : .record(AppBskyFeedRepost(subject: subject, createdAt: now, via: nil))
    let input = ComAtprotoRepoCreateRecord.Input(
      repo: repo,
      collection: kind.collectionNSID,
      record: record
    )
    let (code, output) = try await client.com.atproto.repo.createRecord(input: input)
    guard (200..<300).contains(code), let uri = output?.uri else {
      throw CrossAccountEngagementError.requestFailed(statusCode: code)
    }
    return uri
  }

  func deleteEngagement(
    accountDID: String,
    kind: CrossAccountPostActionKind,
    recordURI: ATProtocolURI
  ) async throws {
    guard let rkeyString = recordURI.recordKey, !rkeyString.isEmpty else {
      throw CrossAccountEngagementError.missingRecordKey
    }
    let client = try await clientProvider.client(for: accountDID)
    let input = ComAtprotoRepoDeleteRecord.Input(
      repo: try ATIdentifier(string: accountDID),
      collection: kind.collectionNSID,
      rkey: try RecordKey(keyString: rkeyString)
    )
    let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
    guard (200..<300).contains(code) else {
      throw CrossAccountEngagementError.requestFailed(statusCode: code)
    }
  }
}
