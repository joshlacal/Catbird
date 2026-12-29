//
//  LoggedOutPublicPreviewService.swift
//  Catbird
//
//  Isolated unauthenticated preview fetcher hitting https://public.api.bsky.app
//  directly with zero nest session cookies/tokens and a separate ephemeral memory cache.
//

import Foundation
import OSLog
import Petrel

actor LoggedOutPublicPreviewService {
  static let shared = LoggedOutPublicPreviewService()

  static let publicAppViewBaseURL = URL(string: "https://public.api.bsky.app")!
  static let noUnauthenticatedLabelValue = LoggedOutVisibilityClassifier.noUnauthenticatedLabelValue

  private let logger = Logger(subsystem: "blue.catbird", category: "LoggedOutPublicPreview")
  private var publicClient: ATProtoClient?

  /// Separate ephemeral in-memory cache with short TTL — never shared with AppState or PostShadowManager.
  private var postCache: [String: LoggedOutPostPreviewSnapshot] = [:]
  private var profileCache: [String: LoggedOutProfilePreviewSnapshot] = [:]
  private let cacheTTL: TimeInterval = 30
  private let maxCacheEntries = 24

  init() {}

  func clearEphemeralCache() {
    postCache.removeAll()
    profileCache.removeAll()
  }

  /// Creates (or returns) an isolated unauthenticated Petrel ATProtoClient pointing directly
  /// at https://public.api.bsky.app with zero nest session cookies or tokens.
  func isolatedPublicClient() async -> ATProtoClient {
    if let existing = publicClient { return existing }
    let client = await ATProtoClient(
      baseURL: Self.publicAppViewBaseURL,
      userAgent: "Catbird-LoggedOutPreview/1.0"
    )
    publicClient = client
    return client
  }

  // MARK: - Fetch Post Preview

  func fetchPostPreview(
    context: LoggedOutPreviewTarget.PostContext,
    forceRefresh: Bool = false
  ) async -> LoggedOutPostPreviewSnapshot {
    let now = Date()
    if !forceRefresh,
      let cached = postCache[context.uriString],
      now.timeIntervalSince(cached.fetchedAt) < cacheTTL
    {
      return cached
    }

    let fetched = await loadPublicPost(uriString: context.uriString)
    let threadgateSummary =
      Self.summarizeThreadgate(fetched.threadgate ?? fetched.post?.threadgate)
      ?? context.sourceThreadgateSummary

    let (isVisible, explanations) = LoggedOutVisibilityClassifier.classifyPost(
      LoggedOutPostVisibilityInput(
        fetchedPost: fetched.post,
        unavailableReason: fetched.unavailableReason,
        sourceAuthorLabels: context.sourceAuthorLabels,
        sourcePostLabels: context.sourcePostLabels,
        threadgateSummary: threadgateSummary,
        authorHandle: context.authorHandle
      )
    )

    let snapshot = LoggedOutPostPreviewSnapshot(
      post: isVisible ? fetched.post : nil,
      isPubliclyVisible: isVisible,
      explanations: explanations,
      fetchedAt: now
    )
    storePostSnapshot(snapshot, for: context.uriString)
    return snapshot
  }

  // MARK: - Fetch Profile Preview

  func fetchProfilePreview(
    context: LoggedOutPreviewTarget.ProfileContext,
    forceRefresh: Bool = false
  ) async -> LoggedOutProfilePreviewSnapshot {
    let now = Date()
    if !forceRefresh,
      let cached = profileCache[context.did],
      now.timeIntervalSince(cached.fetchedAt) < cacheTTL
    {
      return cached
    }

    let (fetchedProfile, unavailableReason) = await loadPublicProfile(did: context.did)
    let (isVisible, explanations) = LoggedOutVisibilityClassifier.classifyProfile(
      fetchedProfile: fetchedProfile,
      unavailableReason: unavailableReason,
      sourceAccountLabels: context.sourceAccountLabels,
      handle: context.handle
    )
    let recentPosts =
      isVisible && fetchedProfile != nil
      ? await loadPublicRecentPosts(did: context.did)
      : []

    let snapshot = LoggedOutProfilePreviewSnapshot(
      profile: isVisible ? fetchedProfile : nil,
      recentPosts: recentPosts,
      isPubliclyVisible: isVisible,
      explanations: explanations,
      fetchedAt: now
    )
    storeProfileSnapshot(snapshot, for: context.did)
    return snapshot
  }

  // MARK: - Threadgate Summaries

  nonisolated static func summarizeThreadgate(_ threadgate: AppBskyFeedDefs.ThreadgateView?) -> String? {
    guard let record = threadgate?.record?.decoded(AppBskyFeedThreadgate.self) else { return nil }
    return summarizeThreadgateRecord(record)
  }

  nonisolated static func summarizeThreadgateRecord(_ record: AppBskyFeedThreadgate) -> String? {
    guard let rules = record.allow else { return nil }
    if rules.isEmpty {
      return String(
        localized: "Replies are disabled for everyone on this thread.",
        comment: "Summary when a threadgate has an empty allow array (nobody can reply)"
      )
    }
    let groups = rules.map { rule -> String in
      switch rule {
      case .appBskyFeedThreadgateMentionRule:
        String(localized: "mentioned accounts", comment: "Threadgate rule group")
      case .appBskyFeedThreadgateFollowerRule:
        String(localized: "followers", comment: "Threadgate rule group")
      case .appBskyFeedThreadgateFollowingRule:
        String(localized: "followed accounts", comment: "Threadgate rule group")
      case .appBskyFeedThreadgateListRule:
        String(localized: "selected list members", comment: "Threadgate rule group")
      case .unexpected:
        String(localized: "specific accounts", comment: "Fallback threadgate rule group")
      }
    }
    let joined = groups.joined(separator: ", ")
    return String(
      localized: "Replies are restricted by threadgate to \(joined).",
      comment: "Summary of threadgate reply restrictions"
    )
  }

  // MARK: - Private Network Helpers

  private struct PublicPostLoadResult {
    let post: AppBskyFeedDefs.PostView?
    let threadgate: AppBskyFeedDefs.ThreadgateView?
    let unavailableReason: String?
  }

  private func loadPublicPost(uriString: String) async -> PublicPostLoadResult {
    let client = await isolatedPublicClient()
    do {
      let uri = try ATProtocolURI(uriString: uriString)
      let (code, output) = try await client.app.bsky.feed.getPostThread(
        input: .init(uri: uri, depth: 0, parentHeight: 0)
      )
      if (200..<300).contains(code), let output {
        return parseThreadOutput(output)
      }
      let (postsCode, postsOutput) = try await client.app.bsky.feed.getPosts(input: .init(uris: [uri]))
      if (200..<300).contains(postsCode),
        let post = postsOutput?.posts.first(where: { $0.uri.uriString() == uriString })
      {
        return PublicPostLoadResult(post: post, threadgate: post.threadgate, unavailableReason: nil)
      }
      return PublicPostLoadResult(
        post: nil, threadgate: nil,
        unavailableReason: String(
          localized: "The public AppView returned status \(code) for this post.",
          comment: "Logged-out preview explanation for non-200 status"
        )
      )
    } catch {
      logger.debug("Public post preview lookup failed: \(error.localizedDescription, privacy: .public)")
      return PublicPostLoadResult(
        post: nil, threadgate: nil,
        unavailableReason: String(
          localized: "This post could not be retrieved while logged out.",
          comment: "Logged-out preview explanation on network failure"
        )
      )
    }
  }

  private func parseThreadOutput(_ output: AppBskyFeedGetPostThread.Output) -> PublicPostLoadResult {
    switch output.thread {
    case .appBskyFeedDefsThreadViewPost(let threadView):
      return PublicPostLoadResult(post: threadView.post, threadgate: output.threadgate, unavailableReason: nil)
    case .appBskyFeedDefsNotFoundPost:
      return PublicPostLoadResult(
        post: nil, threadgate: output.threadgate,
        unavailableReason: String(
          localized: "This post was not returned by the public AppView.", comment: "NotFoundPost reason")
      )
    case .appBskyFeedDefsBlockedPost:
      return PublicPostLoadResult(
        post: nil, threadgate: output.threadgate,
        unavailableReason: String(
          localized: "This post is restricted on the public AppView.", comment: "BlockedPost reason")
      )
    case .unexpected:
      return PublicPostLoadResult(
        post: nil, threadgate: output.threadgate,
        unavailableReason: String(
          localized: "This post could not be displayed publicly.", comment: "Unexpected thread node reason")
      )
    }
  }

  private func loadPublicProfile(did: String) async -> (AppBskyActorDefs.ProfileViewDetailed?, String?) {
    let client = await isolatedPublicClient()
    do {
      let actor = try ATIdentifier(string: did)
      let (code, output) = try await client.app.bsky.actor.getProfile(input: .init(actor: actor))
      if (200..<300).contains(code), let output {
        return (output, nil)
      }
      return (
        nil,
        String(
          localized: "The public AppView did not return this profile (HTTP \(code)).",
          comment: "Logged-out preview explanation when public profile fails"
        )
      )
    } catch {
      logger.debug("Public profile preview lookup failed: \(error.localizedDescription, privacy: .public)")
      return (
        nil,
        String(
          localized: "This profile could not be retrieved while logged out.",
          comment: "Logged-out preview explanation on profile network failure"
        )
      )
    }
  }

  private func loadPublicRecentPosts(did: String) async -> [AppBskyFeedDefs.FeedViewPost] {
    let client = await isolatedPublicClient()
    do {
      let actor = try ATIdentifier(string: did)
      let (code, output) = try await client.app.bsky.feed.getAuthorFeed(
        input: .init(actor: actor, limit: 5, filter: "posts_no_replies")
      )
      return (200..<300).contains(code) ? (output?.feed ?? []) : []
    } catch {
      logger.debug("Public author feed preview unavailable: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  private func storePostSnapshot(_ snapshot: LoggedOutPostPreviewSnapshot, for key: String) {
    if postCache.count >= maxCacheEntries { postCache.removeAll(keepingCapacity: true) }
    postCache[key] = snapshot
  }

  private func storeProfileSnapshot(_ snapshot: LoggedOutProfilePreviewSnapshot, for key: String) {
    if profileCache.count >= maxCacheEntries { profileCache.removeAll(keepingCapacity: true) }
    profileCache[key] = snapshot
  }
}
