//
//  ComposerReplyPreflightService.swift
//  Catbird
//
//  In-place posting account model and block + app.bsky.feed.threadgate reply-permission
//  preflight evaluator used when switching accounts inside the reply composer.
//

import Foundation
import OSLog
import Petrel

// MARK: - Posting Account Model

struct ComposerPostingAccount: Identifiable, Equatable, Hashable, Sendable {
  let did: String
  let handle: String
  let displayName: String?
  let avatarURL: URL?

  var id: String { did }
}

// MARK: - Reply Permission Preflight State

struct ReplyPermissionDenial: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case blockedByAuthor
    case blockingAuthor
    case threadgateRestricted
    case postUnavailable
  }

  let kind: Kind
  let title: String
  let message: String
}

enum ReplyPermissionPreflightState: Equatable, Sendable {
  case notApplicable
  case checking(accountHandle: String)
  case allowed
  case blocked(ReplyPermissionDenial)

  var denial: ReplyPermissionDenial? {
    if case .blocked(let denial) = self { return denial }
    return nil
  }

  var isChecking: Bool {
    if case .checking = self { return true }
    return false
  }
}

// MARK: - Preflight Fetching Protocol

protocol ReplyPermissionPreflightFetching: Sendable {
  func evaluateReplyPermission(
    parentURI: ATProtocolURI,
    as accountDID: String,
    accountHandle: String
  ) async -> ReplyPermissionPreflightState
}

// MARK: - Pure Reply Permission Evaluator

enum ReplyPermissionEvaluator: Sendable {
  static func evaluate(
    parentPost: AppBskyFeedDefs.PostView?,
    rootPost: AppBskyFeedDefs.PostView? = nil,
    threadgate: AppBskyFeedDefs.ThreadgateView? = nil,
    isBlockedThreadNode: Bool = false,
    blockedAuthorViewer: AppBskyActorDefs.ViewerState? = nil,
    isNotFoundThreadNode: Bool = false,
    viewerDID: String,
    viewerHandle: String,
    viewerListURIs: Set<String> = []
  ) -> ReplyPermissionPreflightState {
    if let terminalState = evaluateTerminalNode(
      isNotFound: isNotFoundThreadNode,
      isBlocked: isBlockedThreadNode,
      blockedAuthorViewer: blockedAuthorViewer,
      viewerHandle: viewerHandle
    ) {
      return terminalState
    }

    guard let parentPost else { return .allowed }
    let effectiveRoot = rootPost ?? parentPost

    if let blockState = evaluateAuthorBlocks(
      candidates: [parentPost, effectiveRoot],
      viewerHandle: viewerHandle
    ) {
      return blockState
    }

    let viewer = ReplyViewerContext(did: viewerDID, handle: viewerHandle, listURIs: viewerListURIs)
    return evaluateThreadgate(
      parentPost: parentPost,
      effectiveRoot: effectiveRoot,
      threadgate: threadgate ?? effectiveRoot.threadgate ?? parentPost.threadgate,
      viewer: viewer
    )
  }

  private struct ReplyViewerContext {
    let did: String
    let handle: String
    let listURIs: Set<String>
  }

  private static func evaluateTerminalNode(
    isNotFound: Bool,
    isBlocked: Bool,
    blockedAuthorViewer: AppBskyActorDefs.ViewerState?,
    viewerHandle: String
  ) -> ReplyPermissionPreflightState? {
    if isNotFound {
      return .blocked(
        ReplyPermissionDenial(
          kind: .postUnavailable,
          title: String(localized: "Post unavailable", comment: "Reply target unavailable title"),
          message: String(
            localized: "@\(viewerHandle) can’t view or reply to this post.", comment: "Unavailable detail")
        )
      )
    }
    guard isBlocked else { return nil }
    if blockedAuthorViewer?.blocking != nil || blockedAuthorViewer?.blockingByList != nil {
      return .blocked(
        ReplyPermissionDenial(
          kind: .blockingAuthor,
          title: String(localized: "Account is blocking this author", comment: "Blocking author title"),
          message: String(
            localized: "@\(viewerHandle) is blocking this author. Switch accounts or unblock them to reply.",
            comment: "Blocking author detail"
          )
        )
      )
    }
    return .blocked(
      ReplyPermissionDenial(
        kind: .blockedByAuthor,
        title: String(localized: "Replies blocked", comment: "Blocked by author title"),
        message: String(
          localized: "This author has blocked @\(viewerHandle), so this account can’t reply here.",
          comment: "Blocked by author detail"
        )
      )
    )
  }

  private static func evaluateAuthorBlocks(
    candidates: [AppBskyFeedDefs.PostView],
    viewerHandle: String
  ) -> ReplyPermissionPreflightState? {
    for candidate in candidates {
      let authorHandle = candidate.author.handle.description
      if candidate.author.viewer?.blockedBy == true {
        let title = String(localized: "Blocked by @\(authorHandle)", comment: "Blocked by author title")
        let msg = String(
          localized: "@\(authorHandle) has blocked @\(viewerHandle). Switch accounts to reply.",
          comment: "Blocked detail")
        return .blocked(ReplyPermissionDenial(kind: .blockedByAuthor, title: title, message: msg))
      }
      if candidate.author.viewer?.blocking != nil || candidate.author.viewer?.blockingByList != nil {
        let title = String(localized: "@\(viewerHandle) is blocking @\(authorHandle)", comment: "Blocking title")
        let msg = String(
          localized: "Unblock @\(authorHandle) or switch accounts to reply to this thread.", comment: "Blocking detail")
        return .blocked(ReplyPermissionDenial(kind: .blockingAuthor, title: title, message: msg))
      }
    }
    return nil
  }

  private static func evaluateThreadgate(
    parentPost: AppBskyFeedDefs.PostView,
    effectiveRoot: AppBskyFeedDefs.PostView,
    threadgate: AppBskyFeedDefs.ThreadgateView?,
    viewer: ReplyViewerContext
  ) -> ReplyPermissionPreflightState {
    let record = threadgate?.record?.decoded(AppBskyFeedThreadgate.self)
    let rootAuthorHandle = effectiveRoot.author.handle.description

    if parentPost.viewer?.replyDisabled == true {
      return blockedByThreadgate(record: record, rootAuthorHandle: rootAuthorHandle, viewerHandle: viewer.handle)
    }

    guard let record, let allowRules = record.allow else { return .allowed }
    if viewer.did == effectiveRoot.author.did.didString() { return .allowed }

    let allowed = isViewerAllowedByThreadgate(
      allowRules: allowRules,
      rootPost: effectiveRoot,
      viewerDID: viewer.did,
      viewerListURIs: viewer.listURIs
    )
    return allowed
      ? .allowed
      : blockedByThreadgate(record: record, rootAuthorHandle: rootAuthorHandle, viewerHandle: viewer.handle)
  }

  private static func blockedByThreadgate(
    record: AppBskyFeedThreadgate?,
    rootAuthorHandle: String,
    viewerHandle: String
  ) -> ReplyPermissionPreflightState {
    .blocked(
      ReplyPermissionDenial(
        kind: .threadgateRestricted,
        title: String(localized: "Replies restricted", comment: "Threadgate restriction title"),
        message: threadgateDenialMessage(
          record: record, rootAuthorHandle: rootAuthorHandle, viewerHandle: viewerHandle
        )
      )
    )
  }

  private static func isViewerAllowedByThreadgate(
    allowRules: [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion],
    rootPost: AppBskyFeedDefs.PostView,
    viewerDID: String,
    viewerListURIs: Set<String>
  ) -> Bool {
    guard !allowRules.isEmpty else { return false }
    let mentionedDIDs = mentionedAccountDIDs(in: rootPost)
    return allowRules.contains { rule in
      matchesThreadgateRule(
        rule,
        rootPost: rootPost,
        viewerDID: viewerDID,
        mentionedDIDs: mentionedDIDs,
        viewerListURIs: viewerListURIs
      )
    }
  }

  private static func matchesThreadgateRule(
    _ rule: AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion,
    rootPost: AppBskyFeedDefs.PostView,
    viewerDID: String,
    mentionedDIDs: Set<String>,
    viewerListURIs: Set<String>
  ) -> Bool {
    switch rule {
    case .appBskyFeedThreadgateMentionRule:
      return mentionedDIDs.contains(viewerDID)
    case .appBskyFeedThreadgateFollowingRule:
      return rootPost.author.viewer?.followedBy != nil
    case .appBskyFeedThreadgateFollowerRule:
      return rootPost.author.viewer?.following != nil
    case .appBskyFeedThreadgateListRule(let listRule):
      return viewerListURIs.contains(listRule.list.uriString())
    case .unexpected:
      return false
    }
  }

  private static func mentionedAccountDIDs(in post: AppBskyFeedDefs.PostView) -> Set<String> {
    let facets = post.record.decoded(AppBskyFeedPost.self)?.facets ?? []
    return Set(
      facets.flatMap { facet in
        facet.features.compactMap { feature -> String? in
          if case .appBskyRichtextFacetMention(let mention) = feature {
            return mention.did.didString()
          }
          return nil
        }
      }
    )
  }

  private static func threadgateDenialMessage(
    record: AppBskyFeedThreadgate?,
    rootAuthorHandle: String,
    viewerHandle: String
  ) -> String {
    guard let record, let rules = record.allow else {
      return String(
        localized: "@\(viewerHandle) isn’t permitted to reply to this thread.", comment: "Fallback reply restriction")
    }
    if rules.isEmpty {
      return String(localized: "@\(rootAuthorHandle) disabled replies on this thread.", comment: "Nobody can reply")
    }
    if let summary = LoggedOutPublicPreviewService.summarizeThreadgateRecord(record) {
      return String(
        localized: "\(summary) @\(viewerHandle) doesn’t match these rules.", comment: "Threadgate rule mismatch")
    }
    return String(
      localized: "@\(viewerHandle) isn’t permitted to reply to this thread.", comment: "Fallback reply restriction")
  }
}

// MARK: - Live Preflight Fetcher

struct LiveReplyPermissionPreflightFetcher: ReplyPermissionPreflightFetching {
  private let logger = Logger(subsystem: "blue.catbird", category: "ReplyPreflight")
  private let clientProvider: MultiAccountSessionClientProvider

  init(clientProvider: MultiAccountSessionClientProvider = .shared) {
    self.clientProvider = clientProvider
  }

  func evaluateReplyPermission(
    parentURI: ATProtocolURI,
    as accountDID: String,
    accountHandle: String
  ) async -> ReplyPermissionPreflightState {
    do {
      let client = try await clientProvider.client(for: accountDID)
      let (code, output) = try await client.app.bsky.feed.getPostThread(
        input: .init(uri: parentURI, depth: 0, parentHeight: 10)
      )
      guard !Task.isCancelled, (200..<300).contains(code), let output else { return .allowed }
      return evaluateOutput(output, accountDID: accountDID, accountHandle: accountHandle)
    } catch {
      logger.debug(
        "Reply permission preflight check skipped due to error: \(error.localizedDescription, privacy: .public)")
      return .allowed
    }
  }

  private func evaluateOutput(
    _ output: AppBskyFeedGetPostThread.Output,
    accountDID: String,
    accountHandle: String
  ) -> ReplyPermissionPreflightState {
    switch output.thread {
    case .appBskyFeedDefsNotFoundPost:
      return ReplyPermissionEvaluator.evaluate(
        parentPost: nil, isNotFoundThreadNode: true,
        viewerDID: accountDID, viewerHandle: accountHandle
      )
    case .appBskyFeedDefsBlockedPost(let blocked):
      return ReplyPermissionEvaluator.evaluate(
        parentPost: nil, isBlockedThreadNode: true, blockedAuthorViewer: blocked.author.viewer,
        viewerDID: accountDID, viewerHandle: accountHandle
      )
    case .appBskyFeedDefsThreadViewPost(let threadView):
      let resolved = Self.resolveRoot(from: threadView)
      if let blockedRoot = resolved.blockedNode {
        return ReplyPermissionEvaluator.evaluate(
          parentPost: threadView.post, isBlockedThreadNode: true,
          blockedAuthorViewer: blockedRoot.author.viewer,
          viewerDID: accountDID, viewerHandle: accountHandle
        )
      }
      return ReplyPermissionEvaluator.evaluate(
        parentPost: threadView.post,
        rootPost: resolved.rootPost,
        threadgate: output.threadgate ?? resolved.rootPost?.threadgate ?? threadView.post.threadgate,
        viewerDID: accountDID,
        viewerHandle: accountHandle
      )
    case .unexpected:
      return .allowed
    }
  }

  private static func resolveRoot(
    from threadView: AppBskyFeedDefs.ThreadViewPost
  ) -> (rootPost: AppBskyFeedDefs.PostView?, blockedNode: AppBskyFeedDefs.BlockedPost?) {
    var current = threadView
    var depthGuard = 0
    while let parent = current.parent, depthGuard < 20 {
      depthGuard += 1
      switch parent {
      case .appBskyFeedDefsThreadViewPost(let parentThread):
        current = parentThread
      case .appBskyFeedDefsBlockedPost(let blocked):
        return (current.post, blocked)
      case .appBskyFeedDefsNotFoundPost, .unexpected:
        return (current.post, nil)
      }
    }
    return (current.post, nil)
  }
}
