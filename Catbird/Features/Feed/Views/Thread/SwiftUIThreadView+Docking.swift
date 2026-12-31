//
//  SwiftUIThreadView+Docking.swift
//  Catbird
//
//  Docking snapshot capture, cached restore, and data-loading helpers for `SwiftUIThreadView`.
//

#if os(macOS)
  import OSLog
  import Petrel
  import SwiftUI

  extension SwiftUIThreadView {
    // MARK: - Docking Snapshot & Restoration

    func dockCurrentThread() {
      let handle =
        mainPost?.author.handle.description
        ?? threadManager?.dockedAnchorAuthorHandle
        ?? ""
      let scrollState = captureCurrentDockedScrollState()
      sceneContext?.dockedThreadState.dock(
        postURI: postURI,
        visibilityContext: visibilityContext,
        authorHandle: handle,
        sourceTabIndex: sceneContext?.navigationManager.currentTabIndex ?? 0,
        threadManager: threadManager,
        scrollState: scrollState,
        isFromCollapsedPinnedPane: false
      )
      if !path.isEmpty {
        path.removeLast()
      } else {
        dismissPinnedDetailRoot?()
      }
    }

    func captureCurrentDockedScrollState() -> DockedThreadScrollState {
      let anchorRowID = scrollPosition.viewID(type: String.self)
      let offsetY = currentScrollOffsetY.isFinite ? max(0, currentScrollOffsetY) : 0
      return DockedThreadScrollState(
        anchorRowID: anchorRowID,
        fallbackContentOffsetY: offsetY,
        collapsedBranchIDs: collapsedBranchIDs,
        hasLoadedHiddenReplies: hasLoadedHiddenReplies,
        isAutomatedFunnelRepliesExpanded: isAutomatedFunnelRepliesExpanded,
        hasReachedTopOfThread: hasReachedTopOfThread || !hasMoreParents
      )
    }

    func restoreFromDockedEntry(_ entry: DockedThreadEntry, manager: ThreadManager) {
      threadManager = manager
      collapsedBranchIDs = entry.scrollState.collapsedBranchIDs
      hasLoadedHiddenReplies = entry.scrollState.hasLoadedHiddenReplies
      isAutomatedFunnelRepliesExpanded = entry.scrollState.isAutomatedFunnelRepliesExpanded
      hasOtherReplies = manager.threadData?.hasOtherReplies ?? false
      processThreadData()
      if entry.scrollState.hasReachedTopOfThread {
        hasReachedTopOfThread = true
        hasMoreParents = false
      }
      hasScrolledToMainPost = true
      pendingRestoredScrollState = entry.scrollState
      applyDockedScrollPosition(entry.scrollState)
      isLoading = false
    }

    func applyDockedScrollPosition(_ scrollState: DockedThreadScrollState) {
      if let anchorRowID = scrollState.anchorRowID, hasScrollTarget(id: anchorRowID) {
        scrollPosition.scrollTo(id: anchorRowID, anchor: .top)
        return
      }
      if scrollState.fallbackContentOffsetY.isFinite && scrollState.fallbackContentOffsetY > 0 {
        scrollPosition.scrollTo(y: scrollState.fallbackContentOffsetY)
      } else {
        scrollPosition.scrollTo(y: 0)
      }
    }

    func hasScrollTarget(id targetID: String) -> Bool {
      if targetID == Self.mainPostID {
        return rows.contains(where: { $0.kind == .anchor })
          || (mainPost == nil && blockedAnchorItem == nil && mainItemIsNotFound)
      }
      return rows.contains(where: { $0.kind != .anchor && $0.id == targetID })
    }

    func jumpToMainPost() {
      scrollPosition = ScrollPosition(id: Self.mainPostID, anchor: .center)
    }

    // MARK: - Data Loading Methods

    func loadMoreParents() {
      guard !isLoadingMoreParents, let threadManager else {
        logger.debug("loadMoreParents: Skipped - already loading or no manager")
        return
      }

      guard !parentPosts.isEmpty, hasMoreParents else {
        logger.debug("loadMoreParents: Skipped - no parent posts or no more parents available")
        return
      }

      guard let oldestParent = parentPosts.first else { return }

      isLoadingMoreParents = true

      Task { @MainActor in
        let uri = oldestParent.threadItem.uri
        let success = await threadManager.loadMoreParents(uri: uri)

        if success {
          processThreadData()
        }

        isLoadingMoreParents = false
      }
    }

    func loadInitialThread() async {
      logger.debug("loadInitialThread: Starting for URI: \(postURI.uriString())")
      if let restored = sceneContext?.dockedThreadState.consumeRestorePayload(
        for: postURI,
        visibilityContext: visibilityContext
      ), let cachedManager = restored.threadManager, cachedManager.hasReusableThreadData {
        restoreFromDockedEntry(restored, manager: cachedManager)
        return
      }

      isLoading = true
      contentOpacity = 0
      pendingRestoredScrollState = nil

      let manager = ThreadManager(appState: appState)
      await manager.loadThread(
        uri: postURI,
        visibilityContext: visibilityContext,
        circleService: appState.circleService
      )
      threadManager = manager

      hasOtherReplies = manager.threadData?.hasOtherReplies ?? false
      hasLoadedHiddenReplies = false
      if appState.appSettings.showHiddenPosts && hasOtherReplies {
        await manager.loadHiddenReplies(uri: postURI)
        hasLoadedHiddenReplies = true
      }

      processThreadData()
      logger.debug("loadInitialThread: Completed. Parents: \(parentPosts.count)")
      isLoading = false
    }

    /// Process the flat V2 thread array into parent posts, main post, and replies.
    /// V2 API returns a flat `[ThreadItem]` where:
    ///   - depth < 0: parent posts (most negative = oldest ancestor)
    ///   - depth == 0: the anchor/main post
    ///   - depth > 0: reply posts
    func processThreadData() {
      guard let threadManager,
        let threadData = threadManager.threadData
      else {
        return
      }

      let thread = threadData.thread

      guard let anchorItem = thread.first(where: { $0.depth == 0 }) else {
        resetThreadState()
        return
      }

      applyAnchorItem(anchorItem)

      let parentItems =
        thread
        .filter { $0.depth < 0 }
        .sorted { $0.depth < $1.depth }
      parentPosts = buildParentPosts(from: parentItems)

      let hasCycle = ThreadRowBuilder.hasCyclicParentChain(in: thread.map(ThreadRowBuilder.Item.init))
      if !hasCycle,
        let topParent = parentItems.first,
        case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = topParent.value
      {
        hasMoreParents = itemPost.moreParents
      } else {
        hasMoreParents = false
      }
      hasReachedTopOfThread = !hasMoreParents

      rebuildRows()
    }

    private func resetThreadState() {
      parentPosts = []
      mainPost = nil
      mainPostIndex = nil
      mainPostCount = nil
      mainItemIsBlocked = false
      blockedAnchorItem = nil
      mainItemIsNotFound = false
      rows = []
      threadItemsByID = [:]
      hasMoreParents = false
      hasReachedTopOfThread = true
    }

    private func applyAnchorItem(_ anchorItem: AppBskyUnspeccedGetPostThreadV2.ThreadItem) {
      switch anchorItem.value {
      case .appBskyUnspeccedDefsThreadItemPost(let itemPost):
        mainPost = itemPost.post
        mainPostIndex = itemPost.opThreadPostIndex
        mainPostCount = itemPost.opThreadPostCount
        mainItemIsBlocked = false
        blockedAnchorItem = nil
        mainItemIsNotFound = false
      case .appBskyUnspeccedDefsThreadItemBlocked(let blocked):
        mainPost = nil
        mainPostIndex = nil
        mainPostCount = nil
        mainItemIsBlocked = true
        blockedAnchorItem = blocked
        mainItemIsNotFound = false
      case .appBskyUnspeccedDefsThreadItemNotFound:
        mainPost = nil
        mainPostIndex = nil
        mainPostCount = nil
        mainItemIsBlocked = false
        blockedAnchorItem = nil
        mainItemIsNotFound = true
      default:
        mainPost = nil
        mainPostIndex = nil
        mainPostCount = nil
        mainItemIsBlocked = false
        blockedAnchorItem = nil
        mainItemIsNotFound = false
      }
      anchorPlaceholder = CircleThreadOpening.placeholder(in: anchorItem.value)
    }

    private func buildParentPosts(
      from parentItems: [AppBskyUnspeccedGetPostThreadV2.ThreadItem]
    ) -> [ParentPost] {
      var parents: [ParentPost] = []
      for (index, item) in parentItems.enumerated() {
        let grandparentAuthor: AppBskyActorDefs.ProfileViewBasic?
        if index > 0,
          case .appBskyUnspeccedDefsThreadItemPost(let prevPost) = parentItems[index - 1].value
        {
          grandparentAuthor = prevPost.post.author
        } else {
          grandparentAuthor = nil
        }

        parents.append(
          ParentPost(
            id: item.uri.uriString(),
            threadItem: item,
            grandparentAuthor: grandparentAuthor
          )
        )
      }
      return parents
    }

    func loadHiddenReplies() {
      guard !isLoadingHiddenReplies, !hasLoadedHiddenReplies, let threadManager else { return }
      isLoadingHiddenReplies = true
      Task { @MainActor in
        await threadManager.loadHiddenReplies(uri: postURI)
        hasLoadedHiddenReplies = true
        isLoadingHiddenReplies = false
        rebuildRows()
      }
    }

    func toggleAutomatedFunnelReplies() {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        isAutomatedFunnelRepliesExpanded.toggle()
        rebuildRows()
      }
    }

    func toggleBranchCollapse(_ parentID: String) {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        if collapsedBranchIDs.contains(parentID) {
          collapsedBranchIDs.remove(parentID)
        } else {
          collapsedBranchIDs.insert(parentID)
        }
        highlightedBranchIDs.removeAll()
        rebuildRows()
      }
    }

    func setHighlightedBranch(_ rowID: String?) {
      highlightedBranchIDs = rowID.map { ThreadRowBuilder.ancestorChainIDs(for: $0, in: rows) } ?? []
    }

    func selectOPPost(at index: Int) {
      if mainPostIndex == index {
        scrollPosition = ScrollPosition(id: Self.mainPostID, anchor: .top)
        return
      }
      if let targetRow = rows.first(where: { row in
        if case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = threadItemsByID[row.id]?.value {
          return itemPost.opThreadPostIndex == index
        }
        return false
      }) {
        scrollPosition = ScrollPosition(id: targetRow.id, anchor: .top)
      }
    }

    func rebuildRows() {
      let serverItems = threadManager?.threadData?.thread ?? []
      let hiddenItems = (threadManager?.hiddenReplies ?? []).map {
        AppBskyUnspeccedGetPostThreadV2.ThreadItem(otherItem: $0)
      }
      var itemsByID: [String: AppBskyUnspeccedGetPostThreadV2.ThreadItem] = [:]
      for item in serverItems + hiddenItems where itemsByID[item.uri.uriString()] == nil {
        itemsByID[item.uri.uriString()] = item
      }
      threadItemsByID = itemsByID
      let moderationPolicy = appState.moderationPolicy
      let viewerDID = appState.userDID
      rows = ThreadRowBuilder.build(
        items: serverItems.map {
          ThreadRowBuilder.Item($0, moderationPolicy: moderationPolicy, viewerDID: viewerDID)
        },
        otherItems: hiddenItems.map {
          ThreadRowBuilder.Item($0, moderationPolicy: moderationPolicy, viewerDID: viewerDID)
        },
        mode: ThreadLayoutMode(threadedReplies: appState.appSettings.threadedReplies),
        maxIndentLevels: ThreadReplyGeometry.regularMaxIndentLevels,
        showsOtherRepliesPrompt: hasOtherReplies && !hasLoadedHiddenReplies,
        isAutomatedFunnelRepliesExpanded: isAutomatedFunnelRepliesExpanded,
        collapsedBranchIDs: collapsedBranchIDs
      )
    }
  }
#endif
