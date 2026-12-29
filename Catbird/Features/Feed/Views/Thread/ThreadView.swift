import Petrel
import SwiftUI
import OSLog

// Import cross-platform modifiers for iOS-specific modifiers
#if os(macOS)
// Ensure we import the cross-platform extensions
#endif

/// Cross-platform ThreadView that provides:
/// - iOS: Wrapper around UIKitThreadView for optimal performance
/// - macOS: Pure SwiftUI implementation for native experience
struct ThreadView: View {
    @Environment(AppState.self) private var appState: AppState
    @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    let postURI: ATProtocolURI
  @Binding var path: CatbirdNavigationPath
    let visibilityContext: PostVisibilityContext
    @State private var circleUnavailable = false
    @State private var anchorPost: AppBskyFeedDefs.PostView?
    private let logger = Logger(subsystem: "blue.catbird", category: "ThreadView")
    
    init(
    postURI: ATProtocolURI,
    path: Binding<CatbirdNavigationPath>,
    visibilityContext: PostVisibilityContext = .public
  ) {
        self.postURI = postURI
        self._path = path
        self.visibilityContext = visibilityContext
    }
    
    var body: some View {
        Group {
            if circleUnavailable {
                ContentUnavailableView("Circle unavailable", systemImage: "lock.fill")
            } else {
            #if os(iOS)
            UIKitThreadViewWrapper(
                postURI: postURI,
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext,
                onAnchorPostChanged: { loaded in
                    let changed = anchorPost?.uri != loaded?.uri
                        || anchorPost?.cid != loaded?.cid
                        || anchorPost?.replyCount != loaded?.replyCount
                    anchorPost = loaded
                    if supportsInspectorOffer && changed {
                        updateInspectorOffer()
                    }
                }
            )
            #elseif os(macOS)
            SwiftUIThreadView(
                postURI: postURI,
                path: $path,
                visibilityContext: visibilityContext,
                onAnchorPostChanged: { loaded in
                    let changed = anchorPost?.uri != loaded?.uri
                        || anchorPost?.cid != loaded?.cid
                        || anchorPost?.replyCount != loaded?.replyCount
                    anchorPost = loaded
                    if supportsInspectorOffer && changed {
                        updateInspectorOffer()
                    }
                }
            )
            #endif
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .circleDeleted)) { notification in
            guard case .circle(let circle) = visibilityContext,
                  notification.userInfo?["accountDID"] as? String == appState.userDID,
                  notification.userInfo?["spaceURI"] as? String == circle.uri.uriString() else { return }
            circleUnavailable = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .circleAccountInvalidated)) { notification in
            guard case .circle = visibilityContext,
                  notification.userInfo?["accountDID"] as? String == appState.userDID else { return }
            circleUnavailable = true
        }
        .onAppear {
            updateInspectorOffer()
        }
        .onDisappear {
            if sceneContext?.inspectorOfferedContext?.context.matchesHistoryContext(.thread(anchorURI: postURI.uriString())) == true {
                sceneContext?.inspectorOfferedContext = nil
            }
        }
        .onChange(of: circleUnavailable) { _, _ in
            updateInspectorOffer()
        }
        .onChange(of: supportsInspectorOffer) { _, _ in
            updateInspectorOffer()
        }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Picker(selection: sortSelection) {
            Text("Top", comment: "Thread reply sort option: highest-ranked replies first").tag("top")
            Text("Latest", comment: "Thread reply sort option: newest replies first").tag("newest")
            Text("Oldest", comment: "Thread reply sort option: oldest replies first").tag("oldest")
          } label: {
            Text("Default Reply Order", comment: "Changes the default sorting preference for thread replies")
          }
          .pickerStyle(.inline)

          Picker(selection: threadedRepliesSelection) {
            Text("Linear", comment: "Thread layout option: flat chronological list").tag(false)
            Text("Threaded", comment: "Thread layout option: nested tree replies").tag(true)
          } label: {
            Text("Layout", comment: "Menu picker title for thread display layout")
          }
          .pickerStyle(.inline)

          Divider()

          Button {
            dockCurrentThread()
          } label: {
            Label(
              String(
                localized: "Dock Thread",
                comment: "Thread toolbar menu action to minimize the current thread to the docked pill."
              ),
              systemImage: "arrow.down.right.and.arrow.up.left"
            )
          }
        } label: {
          Image(systemName: "line.3.horizontal.decrease").macOSHitTarget()
        }
        .platformToolbarMenu().accessibilityLabel("Thread options")
      }
    }
  }

    private var threadCopilotContext: CopilotContext {
        let evidence = anchorPost.flatMap { post in
            post.uri.uriString() == postURI.uriString()
                ? CopilotPostEvidenceBuilder.build(post)
                : nil
        }
        return .thread(anchorURI: postURI.uriString(), evidence: evidence)
    }

    private var threadCopilotPreview: AskCatbirdContextPreview? {
        guard let post = anchorPost, post.uri.uriString() == postURI.uriString() else { return nil }
        let postText: String = {
            if let feedPost = post.record.decoded(AppBskyFeedPost.self) {
                return feedPost.text
            }
            return ""
        }()
        let permittedAvatar = AskCatbirdThreadDigestPolicy.permittedPreviewAvatarURL(
            authorDID: post.author.did.didString(),
            authorLabels: post.author.labels,
            candidateURL: post.author.finalAvatarURL(),
            policy: appState.moderationPolicy
        )
        return AskCatbirdContextPreview(
            avatarURL: permittedAvatar,
            subtitle: "@\(post.author.handle.description)",
            excerpt: postText.isEmpty ? nil : postText,
            countLabel: post.replyCount.flatMap { $0 > 0 ? "\($0) replies" : nil }
        )
    }

    private var supportsInspectorOffer: Bool {
        #if os(iOS)
        horizontalSizeClass == .regular
        #else
        true
        #endif
    }

    private func updateInspectorOffer() {
        if supportsInspectorOffer {
            if visibilityContext == .public && !circleUnavailable {
                sceneContext?.inspectorOfferedContext = (threadCopilotContext, threadCopilotPreview)
            } else {
                sceneContext?.inspectorOfferedContext = nil
            }
        } else if sceneContext?.inspectorOfferedContext?.context.matchesHistoryContext(.thread(anchorURI: postURI.uriString())) == true {
            sceneContext?.inspectorOfferedContext = nil
        }
    }

    /// Every stored value other than newest/oldest ("hot", "hotness", "most-likes", …) sorts as Top.
    private var sortSelection: Binding<String> {
        Binding(
            get: {
                let sort = appState.appSettings.threadSortOrder
                return ["newest", "oldest"].contains(sort) ? sort : "top"
            },
            set: { updateSort($0) }
        )
    }

    private var threadedRepliesSelection: Binding<Bool> {
        Binding(
            get: { appState.appSettings.threadedReplies },
            set: { appState.appSettings.threadedReplies = $0 }
        )
    }

  private func dockCurrentThread() {
    let handle = anchorPost?.author.handle.description ?? ""
    sceneContext?.dockedThreadState.dock(
      postURI: postURI,
      visibilityContext: visibilityContext,
      authorHandle: handle,
      sourceTabIndex: sceneContext?.navigationManager.currentTabIndex ?? 0,
      threadManager: nil,
      scrollState: .empty,
      isFromCollapsedPinnedPane: false
    )
    if !path.isEmpty {
      path.removeLast()
    }
  }

    private func updateSort(_ sort: String) {
        appState.appSettings.threadSortOrder = sort
        Task {
            do {
                try await appState.preferencesManager.setThreadViewPreferences(
                    sort: sort,
                    prioritizeFollowedUsers: appState.appSettings.prioritizeFollowedUsers
                )
            } catch {
                logger.error("Failed to save reply order: \(error.localizedDescription)")
                appState.toastManager.show(
                    ToastItem(
                        message: String(localized: "Couldn’t save reply order. Try again.", comment: "Error toast when saving thread reply sort preference fails"),
                        icon: "exclamationmark.triangle"
                    )
                )
            }
        }
    }
}

#if os(iOS)
/// iOS wrapper around the high-performance UIKit thread view
private struct UIKitThreadViewWrapper: View {
    let postURI: ATProtocolURI
    @Binding var path: CatbirdNavigationPath
    let appState: AppState
    let visibilityContext: PostVisibilityContext
    let onAnchorPostChanged: ((AppBskyFeedDefs.PostView?) -> Void)?
    
    var body: some View {
        ThreadViewControllerRepresentable(
            postURI: postURI,
            path: $path,
            visibilityContext: visibilityContext,
            onAnchorPostChanged: onAnchorPostChanged
        )
          .ignoresSafeArea()
            .applyAppStateEnvironment(appState)
    }
}
#endif

#if os(macOS)
/// Pure SwiftUI ThreadView implementation optimized for macOS
/// Uses the V2 thread API (flat array of ThreadItem with depth values)
private struct SwiftUIThreadView: View {
    @Environment(AppState.self) private var appState: AppState
    @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let postURI: ATProtocolURI
    @Binding var path: CatbirdNavigationPath
    let visibilityContext: PostVisibilityContext
    let onAnchorPostChanged: ((AppBskyFeedDefs.PostView?) -> Void)?
    @State private var threadManager: ThreadManager?
    @State private var isLoading = true
    @State private var hasInitialized = false
    @State private var isLoadingMoreParents = false
    @State private var hasMoreParents = false
    @State private var contentOpacity: Double = 0
    @State private var scrollPosition = ScrollPosition(idType: String.self)
    @State private var hasScrolledToMainPost = false

    @State private var parentPosts: [ParentPost] = []
    @State private var mainPost: AppBskyFeedDefs.PostView?
    @State private var mainPostIndex: Int?
    @State private var mainPostCount: Int?
    @State private var mainItemIsBlocked = false
    @State private var blockedAnchorItem: AppBskyUnspeccedDefs.ThreadItemBlocked?
    @State private var mainItemIsNotFound = false
    /// The anchor is an encrypted Circle post that cannot be shown.
    @State private var anchorPlaceholder: CircleThreadPlaceholder?
    @State private var rows: [ThreadRow] = []
    @State private var threadItemsByID: [String: AppBskyUnspeccedGetPostThreadV2.ThreadItem] = [:]
    @State private var hasOtherReplies = false
    @State private var hasLoadedHiddenReplies = false
    @State private var isLoadingHiddenReplies = false
    @State private var isAutomatedFunnelRepliesExpanded = false
    @State private var collapsedBranchIDs: Set<String> = []
    @State private var highlightedBranchIDs: Set<String> = []

    private static let mainPostID = "main-post-id"

    private let logger = Logger(subsystem: "blue.catbird", category: "ThreadView")

    var body: some View {
        ZStack {
            if isLoading {
                VStack(spacing: Space.lg) {
                    ProgressView()
                    Text("Loading thread…")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(theme.text(.secondary))
                }
            } else if mainPost != nil || !rows.isEmpty {
                modernThreadView
                    .opacity(contentOpacity)
                    .onAppear {
                        Task { @MainActor in
                            if !hasScrolledToMainPost {
                                try? await Task.sleep(for: .milliseconds(300))
                                jumpToMainPost()
                                hasScrolledToMainPost = true
                            }
                        }

                        Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                            contentOpacity = 1
                        }
                    }
            } else if mainItemIsNotFound {
                ContentUnavailableView {
                    Label("Post Not Found", systemImage: "questionmark.circle")
                } description: {
                    Text("This post may have been deleted.")
                }
            } else if mainItemIsBlocked {
                ContentUnavailableView {
                    Label("Post Blocked", systemImage: "hand.raised")
                } description: {
                    Text("This post is from a blocked account.")
                }
            } else if let anchorPlaceholder {
                let copy = CircleEncryptedStatusRow.copy(for: anchorPlaceholder.state, ownerHandle: anchorPlaceholder.ownerHandle)
                ContentUnavailableView {
                    Label(copy.title, systemImage: CircleEncryptedStatusRow.iconName(for: anchorPlaceholder.state))
                } description: {
                    Text(copy.detail)
                }
            } else {
                ContentUnavailableView {
                    Label("Post Not Available", systemImage: "exclamationmark.circle")
                } description: {
                    Text("This post may have been deleted or is not available.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.surface(.canvas))
        .navigationTitle(Text("Thread", comment: "Navigation bar title for a conversation thread"))
        .modifier(NavigationTitleDisplayModeModifier())
      .modifier(MacOSRefreshAction(refresh: loadInitialThread))
        .task {
            guard !hasInitialized else { return }
            hasInitialized = true
            await loadInitialThread()
        }
        // Linear and tree layouts fetch different reply shapes, so a layout or
        // sort change refetches.
        .onChange(of: appState.appSettings.threadedReplies) { _, _ in
            Task { await loadInitialThread() }
        }
        .onChange(of: appState.appSettings.threadSortOrder) { _, _ in
            Task { await loadInitialThread() }
        }
        .onChange(of: mainPost) { _, newPost in
            onAnchorPostChanged?(newPost)
        }
    }

    private func jumpToMainPost() {
        scrollPosition = ScrollPosition(id: SwiftUIThreadView.mainPostID, anchor: .center)
    }

    private var modernThreadView: some View {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(rows) { row in
            rowView(row)
              .id(row.kind == .anchor ? SwiftUIThreadView.mainPostID : row.id)
          }

          if mainPost == nil && blockedAnchorItem == nil && mainItemIsNotFound {
            CatbirdNotice(
              tone: .warning,
              title: Text("Post not found", comment: "Notice title when a thread anchor post was deleted."),
              message: Text(
                "This post may have been deleted.", comment: "Notice body when a thread anchor post was deleted.")
            )
            .padding(.horizontal, ThreadReplyGeometry.rowInset)
            .id(SwiftUIThreadView.mainPostID)
          }
        }
        .catbirdMeasure(.feed)
      }
      // The reply inset reserves its own space. Extra scrollable rows push short threads under the toolbar.
      .contentMargins(.vertical, Space.sm, for: .scrollContent)
      .scrollPosition($scrollPosition, anchor: .top)
      .safeAreaInset(edge: .bottom) {
        if let post = mainPost {
          ThreadComposePrompt(
            post: post,
            appState: appState,
            visibilityContext: visibilityContext,
            onReplySent: {
              Task { await loadInitialThread() }
            }
          )
        }
      }
    }

    private func makeThreadRowView(
      _ row: ThreadRow,
      threadItem: AppBskyUnspeccedGetPostThreadV2.ThreadItem? = nil,
      parentAuthor: AppBskyActorDefs.ProfileViewBasic? = nil,
      isActionLoading: Bool = false,
      onAction: (() -> Void)? = nil
    ) -> ThreadRowView {
      ThreadRowView(
        row: row,
        threadItem: threadItem,
        parentAuthor: parentAuthor,
        path: $path,
        appState: appState,
        visibilityContext: visibilityContext,
        isActionLoading: isActionLoading,
        highlightedBranchIDs: highlightedBranchIDs,
        onAction: onAction,
        onToggleBranchCollapse: { toggleBranchCollapse($0) },
        onHighlightBranch: { setHighlightedBranch($0) }
      )
    }

    @ViewBuilder
    private func rowView(_ row: ThreadRow) -> some View {
      switch row.kind {
      case .anchor:
        anchorView(row)
      case .readMoreUp:
        makeThreadRowView(row, isActionLoading: isLoadingMoreParents) { loadMoreParents() }
          .onAppear { loadMoreParents() }
      case .showOtherReplies:
        makeThreadRowView(row, isActionLoading: isLoadingHiddenReplies) { loadHiddenReplies() }
      case .automatedFunnelDisclosure:
        makeThreadRowView(row) { toggleAutomatedFunnelReplies() }
      case .collapsedBranch(let parentID, _, _):
        makeThreadRowView(row) { toggleBranchCollapse(parentID) }
      case .ancestor, .reply, .tombstone, .readMore, .collapsedCycle:
        makeThreadRowView(
          row,
          threadItem: threadItemsByID[row.id],
          parentAuthor: row.parentID.flatMap { threadItemsByID[$0]?.post?.author }
        )
      }
    }

    @ViewBuilder
    private func anchorView(_ row: ThreadRow) -> some View {
        if let post = mainPost {
            ThreadAnchorPostView(
                post: post,
                showsLineFromParent: row.lineIn,
          isParentRailHighlighted: row.parentID.map { highlightedBranchIDs.contains($0) }
            ?? false,
          parentRowID: row.parentID,
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext,
          opThreadPostIndex: mainPostIndex,
          opThreadPostCount: mainPostCount,
          onSelectOPPost: { selectOPPost(at: $0) },
          onHighlightBranch: { setHighlightedBranch($0) }
            )
        } else if let blocked = blockedAnchorItem {
            BlockedContentCard(
                relationship: BlockRelationship(threadItemBlocked: blocked),
                authorDid: blocked.author.did.didString(),
                postUri: postURI,
                variant: .anchor,
                path: $path
            )
            .applyAppStateEnvironment(appState)
            .padding(.horizontal, ThreadReplyGeometry.rowInset)
            .padding(.vertical, ThreadReplyGeometry.connectedTopSpacing)
        }
    }

    // MARK: - Data Loading Methods

    private func loadMoreParents() {
        guard !isLoadingMoreParents, let threadManager = threadManager else {
            logger.debug("loadMoreParents: Skipped - already loading or no manager")
            return
        }

        guard !parentPosts.isEmpty, hasMoreParents else {
            logger.debug("loadMoreParents: Skipped - no parent posts or no more parents available")
            return
        }

        // Find the oldest parent's URI
        guard let oldestParent = parentPosts.first else { return }

        isLoadingMoreParents = true

        Task { @MainActor in
            let uri = oldestParent.threadItem.uri
            let success = await threadManager.loadMoreParents(uri: uri)

            if success {
                // Re-process thread data after loading more parents
                processThreadData()
            }

            isLoadingMoreParents = false
        }
    }

    private func loadInitialThread() async {
        logger.debug("loadInitialThread: Starting for URI: \(postURI.uriString())")
      if let restored = sceneContext?.dockedThreadState.consumeRestorePayload(
        for: postURI,
        visibilityContext: visibilityContext
      ), let cachedManager = restored.threadManager, cachedManager.hasReusableThreadData {
        threadManager = cachedManager
        collapsedBranchIDs = restored.scrollState.collapsedBranchIDs
        hasLoadedHiddenReplies = restored.scrollState.hasLoadedHiddenReplies
        isAutomatedFunnelRepliesExpanded = restored.scrollState.isAutomatedFunnelRepliesExpanded
        hasOtherReplies = cachedManager.threadData?.hasOtherReplies ?? false
        processThreadData()
        isLoading = false
        return
      }

        isLoading = true
        contentOpacity = 0

        let manager = ThreadManager(appState: appState)
        await manager.loadThread(uri: postURI, visibilityContext: visibilityContext, circleService: appState.circleService)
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
    private func processThreadData() {
        guard let threadManager = threadManager,
              let threadData = threadManager.threadData else {
            return
        }

        let thread = threadData.thread

        // Find the anchor post (depth == 0)
        guard let anchorItem = thread.first(where: { $0.depth == 0 }) else {
            // No anchor found - clear everything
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
            return
        }

        // Process the anchor/main post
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
        // Extract parent posts (depth < 0), sorted from most negative (oldest) to -1 (closest to anchor)
        let parentItems = thread
            .filter { $0.depth < 0 }
            .sorted { $0.depth < $1.depth }

        // Build ParentPost array with grandparent author tracking
        var parents: [ParentPost] = []
        for (index, item) in parentItems.enumerated() {
            let grandparentAuthor: AppBskyActorDefs.ProfileViewBasic?
            if index > 0 {
                // The grandparent is the item before this one in the parent chain
                if case .appBskyUnspeccedDefsThreadItemPost(let prevPost) = parentItems[index - 1].value {
                    grandparentAuthor = prevPost.post.author
                } else {
                    grandparentAuthor = nil
                }
            } else {
                grandparentAuthor = nil
            }

            parents.append(ParentPost(
                id: item.uri.uriString(),
                threadItem: item,
                grandparentAuthor: grandparentAuthor
            ))
        }
        parentPosts = parents

        // Check if the topmost parent has moreParents flag (never paginate above a collapsed cycle)
        let hasCycle = ThreadRowBuilder.hasCyclicParentChain(in: thread.map(ThreadRowBuilder.Item.init))
        if !hasCycle,
           let topParent = parentItems.first,
           case .appBskyUnspeccedDefsThreadItemPost(let itemPost) = topParent.value {
            hasMoreParents = itemPost.moreParents
        } else {
            hasMoreParents = false
        }

        rebuildRows()
    }

    private func loadHiddenReplies() {
        guard !isLoadingHiddenReplies, !hasLoadedHiddenReplies, let threadManager else { return }
        isLoadingHiddenReplies = true
        Task { @MainActor in
            await threadManager.loadHiddenReplies(uri: postURI)
            hasLoadedHiddenReplies = true
            isLoadingHiddenReplies = false
            rebuildRows()
        }
    }

    private func toggleAutomatedFunnelReplies() {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        isAutomatedFunnelRepliesExpanded.toggle()
        rebuildRows()
      }
    }

    private func toggleBranchCollapse(_ parentID: String) {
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

    private func setHighlightedBranch(_ rowID: String?) {
      highlightedBranchIDs = rowID.map { ThreadRowBuilder.ancestorChainIDs(for: $0, in: rows) } ?? []
    }

    private func selectOPPost(at index: Int) {
      if mainPostIndex == index {
        scrollPosition = ScrollPosition(id: SwiftUIThreadView.mainPostID, anchor: .top)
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

    private func rebuildRows() {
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

struct NavigationTitleDisplayModeModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.navigationBarTitleDisplayMode(.inline)
        #else
        content
        #endif
    }
}

extension ThreadView {
  /// Minimal production Circle thread factory.
  public static func circleThread(
    uri: ATProtocolURI,
    circle: CircleSummary,
    path: Binding<CatbirdNavigationPath>
  ) -> ThreadView {
    ThreadView(
      postURI: uri,
      path: path,
      visibilityContext: .circle(circle)
    )
  }
}

#if DEBUG
#Preview("ThreadView") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    ThreadView(
      postURI: #atURI("at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l2s5xxv6fn2c"),
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif
