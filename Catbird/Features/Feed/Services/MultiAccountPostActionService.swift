//
//  MultiAccountPostActionService.swift
//  Catbird
//
//  Isolated per-account engagement store and coordinator enforcing strict
//  PostShadowManager isolation for cross-account "Like / Repost as…" actions.
//

import Foundation
import OSLog
import Petrel

// MARK: - Isolated Per-Account Engagement Store

/// Per-account engagement cache completely isolated from @primary's PostShadowManager.
actor IsolatedCrossAccountEngagementStore {
  static let shared = IsolatedCrossAccountEngagementStore()

  private var entriesByAccount: [String: [String: CrossAccountViewerEngagement]] = [:]

  init() {}

  func engagement(for accountDID: String, postURI: String) -> CrossAccountViewerEngagement? {
    let normalizedDID = normalize(accountDID)
    guard !normalizedDID.isEmpty else { return nil }
    return entriesByAccount[normalizedDID]?[postURI]
  }

  func setEngagement(
    _ engagement: CrossAccountViewerEngagement,
    for accountDID: String,
    postURI: String
  ) {
    let normalizedDID = normalize(accountDID)
    guard !normalizedDID.isEmpty else { return }
    entriesByAccount[normalizedDID, default: [:]][postURI] = engagement
  }

  func setRecordURI(
    _ uri: ATProtocolURI?,
    kind: CrossAccountPostActionKind,
    for accountDID: String,
    postURI: String
  ) {
    let normalizedDID = normalize(accountDID)
    guard !normalizedDID.isEmpty else { return }
    var existing = entriesByAccount[normalizedDID]?[postURI] ?? CrossAccountViewerEngagement()
    existing.setRecordURI(uri, for: kind)
    entriesByAccount[normalizedDID, default: [:]][postURI] = existing
  }

  func clear(accountDID: String) {
    let normalizedDID = normalize(accountDID)
    guard !normalizedDID.isEmpty else { return }
    entriesByAccount.removeValue(forKey: normalizedDID)
  }

  func clearAll() {
    entriesByAccount.removeAll()
  }

  private func normalize(_ accountDID: String) -> String {
    accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - Cross-Account Action Coordinator

/// Orchestrates cross-account likes/reposts with strict cache isolation:
/// - Writes for @alt go ONLY to @alt's session client and @alt's isolated store
///   (and @alt's own cached PostShadowManager if a separate one exists), NEVER touching
///   @primary's timeline PostShadowManager.
/// - Writes for @primary update @primary's PostShadowManager explicitly.
@MainActor
final class MultiAccountPostActionCoordinator {
  private let logger = Logger(subsystem: "blue.catbird", category: "MultiAccountPostAction")

  let primaryAccountDID: String
  let primaryShadowManager: PostShadowManager
  let isolatedStore: IsolatedCrossAccountEngagementStore
  let executor: any CrossAccountEngagementExecuting
  private let secondaryShadowLookup: @MainActor (String) -> PostShadowManager?

  init(
    primaryAccountDID: String,
    primaryShadowManager: PostShadowManager,
    isolatedStore: IsolatedCrossAccountEngagementStore = .shared,
    executor: any CrossAccountEngagementExecuting = LiveCrossAccountEngagementExecutor(),
    secondaryShadowLookup: @escaping @MainActor (String) -> PostShadowManager? = { did in
      AppStateManager.shared.getState(for: did)?.postShadowManager
    }
  ) {
    self.primaryAccountDID = primaryAccountDID
    self.primaryShadowManager = primaryShadowManager
    self.isolatedStore = isolatedStore
    self.executor = executor
    self.secondaryShadowLookup = secondaryShadowLookup
  }

  convenience init(primaryAppState: AppState) {
    self.init(
      primaryAccountDID: primaryAppState.userDID,
      primaryShadowManager: primaryAppState.postShadowManager,
      isolatedStore: .shared,
      executor: LiveCrossAccountEngagementExecutor(),
      secondaryShadowLookup: { did in
        AppStateManager.shared.getState(for: did)?.postShadowManager
      }
    )
  }

  static func availableActionAccounts(
    primaryAppState: AppState,
    appStateManager: AppStateManager? = nil
  ) -> [CrossAccountActionAccount] {
    let manager = appStateManager ?? .shared
    let primaryDID = primaryAppState.userDID
    return manager.authentication.availableAccounts.map { info in
      let isPrimary = info.did == primaryDID
      if isPrimary, let profile = primaryAppState.currentUserProfile {
        return CrossAccountActionAccount(
          did: info.did,
          handle: profile.handle.description,
          displayName: profile.displayName,
          avatarURL: profile.finalAvatarURL(),
          isPrimary: true
        )
      }
      return CrossAccountActionAccount(
        did: info.did,
        handle: info.cachedHandle ?? info.handle ?? info.did,
        displayName: info.cachedDisplayName,
        avatarURL: info.cachedAvatarURL,
        isPrimary: isPrimary
      )
    }
  }

  static func hasMultipleAuthenticatedAccounts(
    appStateManager: AppStateManager? = nil
  ) -> Bool {
    let manager = appStateManager ?? .shared
    return manager.authentication.availableAccounts.count >= 2
  }

  func loadEngagements(
    for post: AppBskyFeedDefs.PostView,
    accounts: [CrossAccountActionAccount]
  ) async -> [String: CrossAccountViewerEngagement] {
    let postURIString = post.uri.uriString()
    var results: [String: CrossAccountViewerEngagement] = [:]

    let primaryMerged = primaryShadowManager.mergeShadow(post: post)
    results[primaryAccountDID] = CrossAccountViewerEngagement(
      likeURI: primaryMerged.viewer?.like,
      repostURI: primaryMerged.viewer?.repost
    )

    for account in accounts where account.did != primaryAccountDID {
      if let cached = await isolatedStore.engagement(for: account.did, postURI: postURIString) {
        results[account.did] = cached
      }
      do {
        let remote = try await executor.fetchViewerEngagement(accountDID: account.did, postURI: post.uri)
        await isolatedStore.setEngagement(remote, for: account.did, postURI: postURIString)
        results[account.did] = remote
      } catch {
        logger.debug("Could not hydrate secondary viewer engagement: \(error.localizedDescription, privacy: .public)")
      }
    }

    return results
  }

  /// Toggles like or repost strictly through `account.did`'s session client.
  /// STRICT CACHE ISOLATION: If `account.did != primaryAccountDID`, `primaryShadowManager`
  /// is NEVER modified.
  func toggle(
    _ kind: CrossAccountPostActionKind,
    for post: AppBskyFeedDefs.PostView,
    as account: CrossAccountActionAccount,
    currentEngagement: CrossAccountViewerEngagement? = nil
  ) async throws -> CrossAccountActionOutcome {
    let postURIString = post.uri.uriString()
    let existingRecordURI = await resolveCurrentRecordURI(
      kind: kind,
      for: post,
      accountDID: account.did,
      provided: currentEngagement
    )
    let subject = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)

    if let existingRecordURI {
      try await executor.deleteEngagement(accountDID: account.did, kind: kind, recordURI: existingRecordURI)
      await persistIsolatedRecordURI(nil, kind: kind, for: account.did, postURI: postURIString)
      return CrossAccountActionOutcome(
        account: account, kind: kind, didCreate: false,
        newRecordURI: nil
      )
    }

    let createdURI = try await executor.createEngagement(accountDID: account.did, kind: kind, subject: subject)
    await persistIsolatedRecordURI(createdURI, kind: kind, for: account.did, postURI: postURIString)
    return CrossAccountActionOutcome(
      account: account, kind: kind, didCreate: true,
      newRecordURI: createdURI
    )
  }

  func undo(
    _ outcome: CrossAccountActionOutcome,
    for post: AppBskyFeedDefs.PostView
  ) async throws {
    let postURIString = post.uri.uriString()
    let subject = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)

    if outcome.didCreate {
      guard let createdURI = outcome.newRecordURI else { return }
      try await executor.deleteEngagement(
        accountDID: outcome.account.did, kind: outcome.kind, recordURI: createdURI
      )
      await persistIsolatedRecordURI(nil, kind: outcome.kind, for: outcome.account.did, postURI: postURIString)
    } else {
      let restoredURI = try await executor.createEngagement(
        accountDID: outcome.account.did, kind: outcome.kind, subject: subject
      )
      await persistIsolatedRecordURI(
        restoredURI, kind: outcome.kind, for: outcome.account.did, postURI: postURIString
      )
    }
  }

  private func resolveCurrentRecordURI(
    kind: CrossAccountPostActionKind,
    for post: AppBskyFeedDefs.PostView,
    accountDID: String,
    provided: CrossAccountViewerEngagement?
  ) async -> ATProtocolURI? {
    if let provided { return provided.recordURI(for: kind) }
    if accountDID == primaryAccountDID {
      let merged = primaryShadowManager.mergeShadow(post: post)
      return kind == .like ? merged.viewer?.like : merged.viewer?.repost
    }
    return await isolatedStore.engagement(for: accountDID, postURI: post.uri.uriString())?.recordURI(for: kind)
  }

  private func persistIsolatedRecordURI(
    _ uri: ATProtocolURI?,
    kind: CrossAccountPostActionKind,
    for accountDID: String,
    postURI: String
  ) async {
    await isolatedStore.setRecordURI(uri, kind: kind, for: accountDID, postURI: postURI)

    if accountDID == primaryAccountDID {
      await primaryShadowManager.updateShadow(forUri: postURI) { shadow in
        switch kind {
        case .like: shadow.decideLike(uri)
        case .repost: shadow.decideRepost(uri)
        }
      }
      return
    }

    if let secondaryShadow = secondaryShadowLookup(accountDID),
      secondaryShadow !== primaryShadowManager
    {
      await secondaryShadow.updateShadow(forUri: postURI) { shadow in
        switch kind {
        case .like: shadow.decideLike(uri)
        case .repost: shadow.decideRepost(uri)
        }
      }
    }
  }
}
