//
//  ThreadManager+Prefetch.swift
//  Catbird
//

import Foundation
import Petrel

extension ThreadManager {
  /// Shared bounded cache (8 entries, 20s monotonic TTL) of speculative touch-down thread prefetches.
  static let prefetchCache = ThreadPrefetchCache()

  /// Builds the account- and layout-scoped prefetch key for a public thread load.
  @MainActor
  static func prefetchKey(for uri: ATProtocolURI, appState: AppState) -> ThreadPrefetchKey? {
    let userDID = appState.userDID
    guard !userDID.isEmpty else { return nil }
    let layoutMode = ThreadLayoutMode(threadedReplies: appState.appSettings.threadedReplies)
    let sort = ThreadSortAPIMapper.apiValue(for: appState.appSettings.threadSortOrder)
    return ThreadPrefetchKey(
      userDID: userDID,
      uri: uri,
      fetchDepth: layoutMode.fetchDepth,
      fetchBranchingFactor: layoutMode.fetchBranchingFactor,
      sort: sort
    )
  }

  /// Fires a deduplicated speculative thread fetch into `prefetchCache` so a subsequent tap-up
  /// opening `UIKitThreadView` consumes the in-flight or resolved `Task` without a duplicate XRPC.
  @MainActor
  @discardableResult
  static func prefetchThread(
    uri: ATProtocolURI,
    appState: AppState
  ) -> Task<ThreadPrefetchResult, Never>? {
    guard !appState.isTransitioningAccounts,
      let client = appState.atProtoClient,
      let key = prefetchKey(for: uri, appState: appState)
    else {
      return nil
    }
    return prefetchCache.prefetch(for: key) {
      await Self.fetchAndHydratePublicThread(
        uri: uri,
        fetchDepth: key.fetchDepth,
        fetchBranchingFactor: key.fetchBranchingFactor,
        sort: key.sort,
        client: client
      )
    }
  }

  static func fetchAndHydratePublicThread(
    uri: ATProtocolURI,
    fetchDepth: Int,
    fetchBranchingFactor: Int?,
    sort: String,
    client: ATProtoClient
  ) async -> ThreadPrefetchResult {
    guard !Task.isCancelled else { return .cancelled }
    let params = AppBskyUnspeccedGetPostThreadV2.Parameters(
      anchor: uri,
      above: true,
      below: fetchDepth,
      branchingFactor: fetchBranchingFactor,
      sort: sort
    )
    do {
      let (responseCode, output) = try await client.app.bsky.unspecced.getPostThreadV2(input: params)
      try Task.checkCancellation()
      guard responseCode == 200, let output else {
        return .httpStatus(responseCode)
      }
      let hydratedThread = await Self.hydrateThreadSpamLabelsStatic(output.thread, client: client)
      try Task.checkCancellation()
      let hydratedOutput = AppBskyUnspeccedGetPostThreadV2.Output(
        thread: hydratedThread,
        threadgate: output.threadgate,
        hasOtherReplies: output.hasOtherReplies
      )
      return .loaded(hydratedOutput)
    } catch {
      if Task.isCancelled || error.isCancellation {
        return .cancelled
      }
      return .failed(error)
    }
  }

  static func hydrateThreadSpamLabelsStatic(
    _ items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem],
    client: ATProtoClient
  ) async -> [AppBskyUnspeccedGetPostThreadV2.ThreadItem] {
    let authorDIDs = items.compactMap { item -> String? in
      guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else { return nil }
      return itemPost.post.author.did.didString()
    }
    guard !authorDIDs.isEmpty else { return items }
    let labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(dids: authorDIDs, client: client)
    guard !labelsByDID.isEmpty else { return items }
    return CatbirdSpamLabelHydrator.hydrateThreadItems(items, labelsByDID: labelsByDID)
  }

  /// Resolves a public thread load by consuming an in-flight or resolved speculative prefetch task
  /// when available, falling back seamlessly to a direct XRPC request otherwise.
  func resolvePublicThreadFetch(
    uri: ATProtocolURI,
    key: ThreadPrefetchKey,
    client: ATProtoClient?
  ) async throws -> ThreadPrefetchResult? {
    if !key.userDID.isEmpty, let prefetchedTask = Self.prefetchCache.consume(for: key) {
      let prefetchedOutcome = await prefetchedTask.value
      try Task.checkCancellation()
      switch prefetchedOutcome {
      case .loaded, .httpStatus(404), .httpStatus(403):
        return prefetchedOutcome
      case .httpStatus, .failed, .cancelled:
        break
      }
    }
    guard let client else { return nil }
    let liveOutcome = await Self.fetchAndHydratePublicThread(
      uri: uri,
      fetchDepth: key.fetchDepth,
      fetchBranchingFactor: key.fetchBranchingFactor,
      sort: key.sort,
      client: client
    )
    try Task.checkCancellation()
    return liveOutcome
  }

  /// Applies a resolved public thread fetch outcome to `ThreadManager` state.
  func applyPublicThreadOutcome(
    _ result: ThreadPrefetchResult,
    uri: ATProtocolURI,
    visibilityContext: PostVisibilityContext
  ) throws {
    switch result {
    case .loaded(let hydratedOutput):
      self.threadData = hydratedOutput
      self.blockedAnchor = Self.detectBlockedAnchor(in: hydratedOutput.thread)
      if visibilityContext == .public,
        let anchor = hydratedOutput.thread.first(where: { $0.depth == 0 }),
        case .appBskyUnspeccedDefsThreadItemPost(let anchorItem) = anchor.value
      {
        let anchorPost = anchorItem.post
        Task(priority: .utility) {
          await SpotlightEntityDonator.shared.donate(posts: [anchorPost])
        }
      }
    case .httpStatus(let responseCode):
      self.error = Self.httpStatusError(for: responseCode)
    case .failed(let fetchError):
      throw fetchError
    case .cancelled:
      throw CancellationError()
    }
  }

  private static func httpStatusError(for responseCode: Int) -> NSError {
    let message: String
    switch responseCode {
    case 404:
      message = String(
        localized: "This post may have been deleted.",
        comment: "Error when a thread's post returns HTTP 404"
      )
    case 403:
      message = String(
        localized: "This post isn’t available.",
        comment: "Error when a thread's post returns HTTP 403"
      )
    default:
      message = String(
        localized: "Couldn’t load this thread. Please try again.",
        comment: "Generic error when fetching a thread fails"
      )
    }
    return NSError(
      domain: "ThreadManager",
      code: responseCode,
      userInfo: [NSLocalizedDescriptionKey: message]
    )
  }
}
