//
//  ThreadManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/25/25.
//

import Foundation
import Observation
import Petrel
import os

enum ThreadSortAPIMapper {
  static func apiValue(for setting: String) -> String {
    switch setting {
    case "newest": return "newest"
    case "oldest": return "oldest"
    // "hot", "top", and the official app's "hotness"/"most-likes"/"random"
    // all map to the AppView's engagement ordering.
    default: return "top"
    }
  }
}

/// Manages loading and caching of thread data
@Observable
final class ThreadManager {
  // MARK: - Thread Anchor Prefill Cache (P080)

  private struct PrefillKey: Hashable {
    let userDID: String
    let uri: String
  }

  private struct PrefillEntry {
    let post: AppBskyFeedDefs.PostView
    let timestamp: Date
  }

  private static let prefillLock = NSLock()
  private static var prefillEntries: [PrefillKey: PrefillEntry] = [:]
  private static let prefillTTL: TimeInterval = 10.0

  /// Keeps a tapped post for the thread screen to show as its anchor before the thread
  /// loads. Entries are per account, expire after `prefillTTL` and are pruned on store.
  /// `now` is a test seam.
  public static func storePrefillPost(_ post: AppBskyFeedDefs.PostView, userDID: String?, now: Date = Date()) {
    guard let userDID, !userDID.isEmpty else { return }
    let key = PrefillKey(userDID: userDID, uri: post.uri.uriString())
    prefillLock.withLock {
      if !prefillEntries.isEmpty {
        let keysToRemove = prefillEntries.compactMap { entryKey, entry in
          now.timeIntervalSince(entry.timestamp) >= prefillTTL ? entryKey : nil
        }
        for expiredKey in keysToRemove {
          prefillEntries.removeValue(forKey: expiredKey)
        }
      }
      prefillEntries[key] = PrefillEntry(post: post, timestamp: now)
    }
  }

  /// Takes the stored post for `uri`: a read removes it, and an expired entry returns nil.
  /// `now` is a test seam.
  public static func prefillPost(for uri: ATProtocolURI, userDID: String?, now: Date = Date()) -> AppBskyFeedDefs.PostView? {
    guard let userDID, !userDID.isEmpty else { return nil }
    let key = PrefillKey(userDID: userDID, uri: uri.uriString())
    return prefillLock.withLock {
      guard let entry = prefillEntries.removeValue(forKey: key) else { return nil }
      if now.timeIntervalSince(entry.timestamp) < prefillTTL {
        return entry.post
      }
      return nil
    }
  }

  /// Replaces a cached prefill entry in place if its URI matches and CID differs.
  @discardableResult
  public static func patchPrefillPost(_ updated: AppBskyFeedDefs.PostView, userDID: String?) -> Bool {
    guard let userDID, !userDID.isEmpty,
      updated.author.did.didString() == userDID
    else { return false }
    let key = PrefillKey(userDID: userDID, uri: updated.uri.uriString())
    return prefillLock.withLock {
      guard let entry = prefillEntries[key], entry.post.cid != updated.cid else {
        return false
      }
      prefillEntries[key] = PrefillEntry(post: updated, timestamp: entry.timestamp)
      return true
    }
  }

  public static func clearPrefillCache() {
    prefillLock.withLock {
      prefillEntries.removeAll()
    }
  }
  // MARK: - Published Properties

  /// The thread data once loaded
  var threadData: AppBskyUnspeccedGetPostThreadV2.Output?

  /// The blocked anchor payload when the thread's depth-0 item is a blocked
  /// post. A 200 response with a `threadItemBlocked` at depth 0 is a valid
  /// (not error) state. The AppView returns only that item: no parents, no replies.
  var blockedAnchor: AppBskyUnspeccedDefs.ThreadItemBlocked?

  /// Hidden/other replies loaded via getPostThreadOtherV2
  var hiddenReplies: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem] = []

  /// Loading state indicator
  var isLoading: Bool = false

  /// Loading state for additional parent posts
  var isLoadingMoreParents: Bool = false

  /// Loading state for hidden replies
  var isLoadingHiddenReplies: Bool = false

  /// Any error that occurred during loading
  var error: Error?

  // Logger for debugging thread loading issues
  private let logger = Logger(subsystem: "blue.catbird", category: "ThreadManager")

  // MARK: - Private Properties

  /// Reference to the app state
  private let appState: AppState

  private var currentVisibilityContext: PostVisibilityContext = .public
  private var circleGeneration: UInt64 = 0
  @ObservationIgnored private var circleObservers: [NSObjectProtocol] = []

  /// The ATPROTO client for API calls
  private var client: ATProtoClient? {
    return appState.atProtoClient
  }

  // MARK: - Initialization

  init(appState: AppState) {
    self.appState = appState
    for name in [Notification.Name.circleDeleted, .circleAccountInvalidated] {
      circleObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
        guard let self, case .circle(let circle) = self.currentVisibilityContext,
              notification.userInfo?["accountDID"] as? String == self.appState.userDID else { return }
        if notification.name == .circleDeleted,
           notification.userInfo?["spaceURI"] as? String != circle.uri.uriString() { return }
        self.circleGeneration &+= 1
        self.threadData = nil
        self.blockedAnchor = nil
        self.hiddenReplies = []
        self.error = CircleError.accessRemoved
        self.isLoading = false
      })
    }
  }

  deinit {
    circleObservers.forEach(NotificationCenter.default.removeObserver)
  }

  // MARK: - Post Edit Patching

  /// Patches loaded thread items, hidden replies, and the prefill cache in place
  /// without triggering a network reload.
  @MainActor
  @discardableResult
  func applyPostEdit(_ updated: AppBskyFeedDefs.PostView) -> Bool {
    guard updated.author.did.didString() == appState.userDID else { return false }

    var anyChanged = Self.patchPrefillPost(updated, userDID: appState.userDID)

    if let existing = threadData {
      let patched = PostEditPatcher.patch(existing.thread, with: updated)
      if patched.changed {
        threadData = AppBskyUnspeccedGetPostThreadV2.Output(
          thread: patched.items,
          threadgate: existing.threadgate,
          hasOtherReplies: existing.hasOtherReplies
        )
        anyChanged = true
      }
    }

    let patchedHidden = PostEditPatcher.patch(hiddenReplies, with: updated)
    if patchedHidden.changed {
      hiddenReplies = patchedHidden.items
      anyChanged = true
    }

    return anyChanged
  }

  // MARK: - Thread Loading

  /// Load a thread by its URI
  func loadThread(
    uri: ATProtocolURI,
    visibilityContext: PostVisibilityContext = .public,
    circleService: CircleService? = nil
  ) async {
    guard !Task.isCancelled else { return }
    isLoading = true
    error = nil
    currentVisibilityContext = visibilityContext
    circleGeneration &+= 1
    let requestGeneration = circleGeneration

    logger.debug("Loading thread")

    if case .circle(let circle) = visibilityContext {
      let service = circleService ?? appState.circleService
      do {
        let threadPage = try await service.getPostThread(uri: uri, space: circle.uri)
        guard requestGeneration == circleGeneration, !Task.isCancelled else { return }
        var threadItems = Self.flattenThreadViewPost(threadPage.thread)
        if CircleThreadOpening.shouldOpen(circle: circle, pageCircle: threadPage.circle) {
          let resolveHandle = appState.circleOwnerHandleResolver
          let openingCircle = CircleThreadOpening.openingCircle(circle: circle, pageCircle: threadPage.circle)
          threadItems = await CircleThreadOpening.open(
            threadItems,
            circle: openingCircle,
            opener: await appState.circlePostOpener(),
            ownerHandle: { await resolveHandle(openingCircle.owner) }
          )
          guard requestGeneration == circleGeneration, !Task.isCancelled else { return }
        }
        let output = AppBskyUnspeccedGetPostThreadV2.Output(thread: threadItems, hasOtherReplies: false)
        self.threadData = output
        self.blockedAnchor = nil
        isLoading = false
      } catch {
        guard requestGeneration == circleGeneration, !Task.isCancelled else { return }
        self.threadData = nil
        self.hiddenReplies = []
        self.error = circleError(from: error)
        isLoading = false
      }
      return
    }

    do {
      guard let client = client else {
        self.error = NSError(
          domain: "ThreadManager", code: -1,
          userInfo: [NSLocalizedDescriptionKey: String(localized: "Couldn’t load this thread. Check your connection and try again.", comment: "Error when loading a thread fails because no network client is available")]
        )
        isLoading = false
        return
      }
      
      // Linear threads fetch one deep chain per reply; tree threads fetch a
      // shallower but fully branching tree.
      let layoutMode = ThreadLayoutMode(threadedReplies: appState.appSettings.threadedReplies)
      let params = AppBskyUnspeccedGetPostThreadV2.Parameters(
        anchor: uri,
        above: true,  // Load parent posts
        below: layoutMode.fetchDepth,
        branchingFactor: layoutMode.fetchBranchingFactor,
        sort: ThreadSortAPIMapper.apiValue(for: appState.appSettings.threadSortOrder)
      )
      let (responseCode, output) = try await client.app.bsky.unspecced.getPostThreadV2(input: params)
      try Task.checkCancellation()

      if responseCode == 200, let output = output {
        // Log the number of items in the thread response
        let parentCount = output.thread.filter { $0.depth < 0 }.count
        logger.debug(
          "Initial thread load: Found \(parentCount) parent posts and \(output.thread.count) total items for thread: \(uri.uriString())"
        )

        let hydratedThread = await hydrateThreadSpamLabels(output.thread, client: client)
        try Task.checkCancellation()
        let hydratedOutput = AppBskyUnspeccedGetPostThreadV2.Output(
          thread: hydratedThread,
          threadgate: output.threadgate,
          hasOtherReplies: output.hasOtherReplies
        )

        // Store the thread data directly (no shadow merging needed with v2)
        self.threadData = hydratedOutput

        // Detect a blocked anchor (200 with a blocked depth-0 item). This is a
        // valid state, not an error — the views render the anchor tombstone card.
        // The AppView returns no parents or replies alongside a blocked anchor.
        self.blockedAnchor = Self.detectBlockedAnchor(in: hydratedOutput.thread)

        // Opening a thread is deliberate engagement: make its anchor post
        // findable in Spotlight. Non-public contexts stay out of the index.
        if visibilityContext == .public,
          let anchor = hydratedOutput.thread.first(where: { $0.depth == 0 }),
          case .appBskyUnspeccedDefsThreadItemPost(let anchorItem) = anchor.value
        {
          let anchorPost = anchorItem.post
          Task(priority: .utility) {
            await SpotlightEntityDonator.shared.donate(posts: [anchorPost])
          }
        }
      } else {
        // Handle specific errors
        if responseCode == 404 {
          self.error = NSError(
            domain: "ThreadManager", code: 404,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "This post may have been deleted.", comment: "Error when a thread's post returns HTTP 404")])
        } else if responseCode == 403 {
          // Genuine forbidden fetch (no body). A blocked *anchor* is NOT this
          // case — it arrives as a 200 with a `threadItemBlocked` at depth 0 and
          // is surfaced via `blockedAnchor`, not as an error.
          self.error = NSError(
            domain: "ThreadManager", code: 403,
            userInfo: [NSLocalizedDescriptionKey: String(localized: "This post isn’t available.", comment: "Error when a thread's post returns HTTP 403")])
        } else {
          logger.error("Thread fetch failed with response code \(responseCode)")
          self.error = NSError(
            domain: "ThreadManager", code: responseCode,
            userInfo: [
              NSLocalizedDescriptionKey: String(localized: "Couldn’t load this thread. Please try again.", comment: "Generic error when fetching a thread fails")
            ])
        }
      }
    } catch {
      if !Task.isCancelled, !error.isCancellation {
        self.error = error
        logger.error("Error loading thread: \(error.localizedDescription)")
      }
    }

    isLoading = false
  }

  /// Detect a blocked anchor in a V2 thread: the depth-0 item is a
  /// `threadItemBlocked`. Pure and side-effect free for unit testing.
  /// - Returns: the blocked payload when the anchor is blocked, else `nil`.
  static func detectBlockedAnchor(
    in threadItems: [AppBskyUnspeccedGetPostThreadV2.ThreadItem]
  ) -> AppBskyUnspeccedDefs.ThreadItemBlocked? {
    guard let anchorItem = threadItems.first(where: { $0.depth == 0 }),
      case .appBskyUnspeccedDefsThreadItemBlocked(let blocked) = anchorItem.value
    else {
      return nil
    }
    return blocked
  }

  /// Load hidden replies for a thread using getPostThreadOtherV2
  /// This fetches replies that are hidden by threadgate settings
  /// - Parameter uri: The anchor post URI to load hidden replies for
  /// - Returns: `true` when the hidden replies were fetched successfully
  @MainActor
  @discardableResult
  func loadHiddenReplies(uri: ATProtocolURI) async -> Bool {
    guard case .public = currentVisibilityContext else { return false }
    guard !isLoadingHiddenReplies else {
      logger.debug("Already loading hidden replies, skipping request.")
      return false
    }

    isLoadingHiddenReplies = true
    defer { isLoadingHiddenReplies = false }

    logger.debug("Loading hidden replies for thread: \(uri.uriString())")

    do {
      guard let client = client else {
        logger.error("Network client unavailable for loading hidden replies")
        return false
      }

      let params = AppBskyUnspeccedGetPostThreadOtherV2.Parameters(
        anchor: uri
      )

      let (responseCode, output) = try await client.app.bsky.unspecced.getPostThreadOtherV2(input: params)

      if responseCode == 200, let output = output {
        logger.debug("Loaded \(output.thread.count) hidden replies for thread: \(uri.uriString())")
        self.hiddenReplies = await hydrateOtherThreadSpamLabels(output.thread, client: client)
        return true
      } else {
        logger.warning("Failed to load hidden replies, response code: \(responseCode)")
        self.hiddenReplies = []
        return false
      }
    } catch {
      logger.error("Error loading hidden replies: \(error.localizedDescription)")
      self.hiddenReplies = []
      return false
    }
  }

  /// Load more parent posts for a thread and integrate them into the existing thread structure
  /// - Parameter uri: The post URI to use as a reference point for loading more parents
  /// - Returns: Success flag indicating if more parents were successfully loaded
  @MainActor
  func loadMoreParents(uri: ATProtocolURI) async -> Bool {
    guard case .public = currentVisibilityContext else { return false }
    guard !isLoadingMoreParents else {
      logger.debug("Already loading more parents, skipping request.")
      return false
    }

    isLoadingMoreParents = true
    defer { isLoadingMoreParents = false }
    let requestGeneration = circleGeneration

    logger.debug("Loading more parents for thread: \(uri.uriString())")

    guard let initialData = threadData else {
      logger.warning("No thread data to load more parents for")
      return false
    }

    // Do not request additional parents when the loaded parent chain is already cyclic or self-referential.
    if ThreadRowBuilder.hasCyclicParentChain(in: initialData.thread.map(ThreadRowBuilder.Item.init)) {
      logger.warning("Detected cyclic parent chain; skipping loadMoreParents")
      return false
    }

    // Find the topmost parent in current data
    let parentItems = initialData.thread.filter { $0.depth < 0 }.sorted { $0.depth < $1.depth }
    
    guard let topmostParent = parentItems.first else {
      logger.debug("No parent posts found in current thread")
      return false
    }
    
    // Check if we can load more parents
    guard case .appBskyUnspeccedDefsThreadItemPost(let threadItemPost) = topmostParent.value,
          threadItemPost.moreParents else {
      logger.debug("No more parents available to load")
      return false
    }

    do {
      guard let client = client else {
        logger.error("Network client unavailable")
        return false
      }

      // Load more parents by requesting the topmost parent's URI
      let params = AppBskyUnspeccedGetPostThreadV2.Parameters(
        anchor: topmostParent.uri,
        above: true,  // Load more parent posts
        below: 0,  // Don't load replies
        sort: ThreadSortAPIMapper.apiValue(for: appState.appSettings.threadSortOrder)
      )
      
      let (responseCode, output) = try await client.app.bsky.unspecced.getPostThreadV2(input: params)

      if responseCode == 200, let output = output {
        let parentCandidates = output.thread.filter { $0.depth < 0 }
        let hydratedParents = await hydrateThreadSpamLabels(parentCandidates, client: client)
        logger.debug("Loaded \(hydratedParents.count) parent posts")

        guard !Task.isCancelled, self.circleGeneration == requestGeneration, let latestData = self.threadData else {
          return false
        }
        let merged = Self.mergeLoadedParents(
          hydratedParents,
          into: latestData,
          topmostParentURI: topmostParent.uri,
          fallbackDepthOffset: topmostParent.depth
        )
        self.threadData = merged.output
        return merged.addedCount > 0
      } else {
        logger.error("Failed to load more parents, response code: \(responseCode)")
        return false
      }
    } catch {
      logger.error("Error loading more parents: \(error.localizedDescription)")
      return false
    }
  }

  /// Merges newly loaded parent items into the latest `threadData`, preserving any updates
  /// (such as hydrated labels) that landed on existing items while the parent fetch was in flight.
  static func mergeLoadedParents(
    _ hydratedParents: [AppBskyUnspeccedGetPostThreadV2.ThreadItem],
    into latestData: AppBskyUnspeccedGetPostThreadV2.Output,
    topmostParentURI: ATProtocolURI,
    fallbackDepthOffset: Int
  ) -> (output: AppBskyUnspeccedGetPostThreadV2.Output, addedCount: Int) {
    var mergedThread = latestData.thread
    var seenURIs = Set(mergedThread.map { $0.uri.uriString() })
    var addedCount = 0

    // The new parents' depths are relative to the topmost parent we used as
    // the anchor, so rebase them onto the current thread's depth scale.
    let depthOffset =
      latestData.thread.first(where: { $0.uri == topmostParentURI })?.depth ?? fallbackDepthOffset
    for newItem in hydratedParents where seenURIs.insert(newItem.uri.uriString()).inserted {
      mergedThread.append(
        AppBskyUnspeccedGetPostThreadV2.ThreadItem(
          uri: newItem.uri,
          depth: newItem.depth + depthOffset,
          value: newItem.value
        )
      )
      addedCount += 1
    }

    mergedThread.sort { $0.depth < $1.depth }
    let output = AppBskyUnspeccedGetPostThreadV2.Output(
      thread: mergedThread,
      threadgate: latestData.threadgate,
      hasOtherReplies: latestData.hasOtherReplies
    )
    return (output: output, addedCount: addedCount)
  }

  /// Batch-hydrates Catbird anti-spam labels onto reply and parent post authors in a V2 thread.
  private func hydrateThreadSpamLabels(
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

  /// Batch-hydrates Catbird anti-spam labels onto hidden/other replies loaded via `getPostThreadOtherV2`.
  private func hydrateOtherThreadSpamLabels(
    _ items: [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem],
    client: ATProtoClient
  ) async -> [AppBskyUnspeccedGetPostThreadOtherV2.ThreadItem] {
    let authorDIDs = items.compactMap { item -> String? in
      guard case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = item.value else { return nil }
      return itemPost.post.author.did.didString()
    }
    guard !authorDIDs.isEmpty else { return items }
    let labelsByDID = await CatbirdSpamLabelHydrator.shared.getSpamLabels(dids: authorDIDs, client: client)
    guard !labelsByDID.isEmpty else { return items }
    return CatbirdSpamLabelHydrator.hydrateOtherThreadItems(items, labelsByDID: labelsByDID)
  }

  /// Flattens a hierarchical `AppBskyFeedDefs.ThreadViewPost` into a V2-style `[ThreadItem]`
  /// with explicit depth values (negative for parents, 0 for anchor, positive for replies).
  public static func flattenThreadViewPost(
    _ root: AppBskyFeedDefs.ThreadViewPost
  ) -> [AppBskyUnspeccedGetPostThreadV2.ThreadItem] {
    var items: [AppBskyUnspeccedGetPostThreadV2.ThreadItem] = []
    var visitedURIs: Set<String> = [root.post.uri.uriString()]

    // Parents (traverse parent chain upwards with cycle protection)
    var parents: [AppBskyFeedDefs.PostView] = []
    var currentParent = root.parent
    while let p = currentParent {
      switch p {
      case .appBskyFeedDefsThreadViewPost(let parentThreadPost):
        let parentURI = parentThreadPost.post.uri.uriString()
        guard visitedURIs.insert(parentURI).inserted else {
          currentParent = nil
          break
        }
        parents.append(parentThreadPost.post)
        currentParent = parentThreadPost.parent
      default:
        currentParent = nil
      }
    }

    // Parents are closest-first in loop, so reverse them so most distant ancestor is first (depth -N)
    for (index, parentPost) in parents.reversed().enumerated() {
      let depth = -(parents.count - index)
      let threadItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
        post: parentPost,
        moreParents: false,
        moreReplies: 0,
        opThread: false,
        opThreadPostIndex: nil,
        opThreadPostCount: nil,
        hiddenByThreadgate: false,
        mutedByViewer: false
      )
      items.append(
        AppBskyUnspeccedGetPostThreadV2.ThreadItem(
          uri: parentPost.uri,
          depth: depth,
          value: .appBskyUnspeccedDefsThreadItemPost(threadItemPost)
        )
      )
    }

    // Anchor post (depth 0)
    let anchorItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
      post: root.post,
      moreParents: false,
      moreReplies: root.replies?.count ?? 0,
      opThread: true,
      opThreadPostIndex: nil,
      opThreadPostCount: nil,
      hiddenByThreadgate: false,
      mutedByViewer: false
    )
    items.append(
      AppBskyUnspeccedGetPostThreadV2.ThreadItem(
        uri: root.post.uri,
        depth: 0,
        value: .appBskyUnspeccedDefsThreadItemPost(anchorItemPost)
      )
    )

    // Replies (recursively traverse replies with cycle protection)
    func addReplies(from replies: [AppBskyFeedDefs.ThreadViewPostRepliesUnion]?, currentDepth: Int) {
      guard let replies else { return }
      for replyUnion in replies {
        switch replyUnion {
        case .appBskyFeedDefsThreadViewPost(let replyPost):
          let replyURI = replyPost.post.uri.uriString()
          guard visitedURIs.insert(replyURI).inserted else { continue }
          let replyItemPost = AppBskyUnspeccedDefs.ThreadItemPost(
            post: replyPost.post,
            moreParents: false,
            moreReplies: replyPost.replies?.count ?? 0,
            opThread: false,
            opThreadPostIndex: nil,
            opThreadPostCount: nil,
            hiddenByThreadgate: false,
            mutedByViewer: false
          )
          items.append(
            AppBskyUnspeccedGetPostThreadV2.ThreadItem(
              uri: replyPost.post.uri,
              depth: currentDepth,
              value: .appBskyUnspeccedDefsThreadItemPost(replyItemPost)
            )
          )
          addReplies(from: replyPost.replies, currentDepth: currentDepth + 1)
        default:
          break
        }
      }
    }
    addReplies(from: root.replies, currentDepth: 1)

    return items
  }
  
}

/// Parent post representation for the v2 thread API
public struct ParentPost: Identifiable, Equatable, Hashable, Sendable {
  public let id: String
  public let threadItem: AppBskyUnspeccedGetPostThreadV2.ThreadItem
  public let grandparentAuthor: AppBskyActorDefs.ProfileViewBasic?

  public static func == (lhs: ParentPost, rhs: ParentPost) -> Bool {
    return lhs.id == rhs.id
  }
  
  // Ensure hash value is based only on id to match equality implementation
  public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}
