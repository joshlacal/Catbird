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
    @Binding var path: NavigationPath
    let visibilityContext: PostVisibilityContext
    @State private var circleUnavailable = false
    @State private var anchorPost: AppBskyFeedDefs.PostView?
    private let logger = Logger(subsystem: "blue.catbird", category: "ThreadView")
    
    init(
        postURI: ATProtocolURI,
        path: Binding<NavigationPath>,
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
            if canUseAskCatbird {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        sceneContext?.presentCopilot(
                            context: threadCopilotContext,
                            contextPreview: threadCopilotPreview,
                            imageModerationSource: threadImageModerationSource
                        )
                    } label: {
                        Image(systemName: "sparkles")
                            .accessibilityLabel("Ask Catbird about thread")
                    }
                    .accessibilityIdentifier("thread.toolbar.askCatbird")
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(selection: sortSelection) {
                        Text("Top", comment: "Thread reply sort option: highest-ranked replies first").tag("top")
                        Text("Latest", comment: "Thread reply sort option: newest replies first").tag("newest")
                        Text("Oldest", comment: "Thread reply sort option: oldest replies first").tag("oldest")
                    } label: {
                        Text("Default Reply Order", comment: "Menu picker title clarifying that choosing an order updates the user's default reply sort preference")
                    }
                    .pickerStyle(.inline)

                    Picker(selection: threadedRepliesSelection) {
                        Text("Linear", comment: "Thread layout option: flat chronological list").tag(false)
                        Text("Threaded", comment: "Thread layout option: nested tree replies").tag(true)
                    } label: {
                        Text("Layout", comment: "Menu picker title for thread display layout")
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .accessibilityLabel("Thread options")
                }
            }
        }
    }

    private var canUseAskCatbird: Bool {
        visibilityContext == .public
            && !circleUnavailable
            && CopilotAvailability.isAvailable
            && !appState.userDID.isEmpty
            && appState.ageAccess.allows(.generalContent)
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
            if case .knownType(let record) = post.record,
               let feedPost = record as? AppBskyFeedPost {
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

    @MainActor
    private var threadImageModerationSource: CopilotImageModerationSource? {
        guard let post = anchorPost, post.uri.uriString() == postURI.uriString() else { return nil }
        let capturedAppState = appState
        let ageRevision = capturedAppState.ageAccess.revision
        return CopilotImageModerationSource { context, accountDID in
            let manager = AppStateManager.shared
            guard manager.lifecycle.appState === capturedAppState,
                  !capturedAppState.isTransitioningAccounts,
                  accountDID == capturedAppState.userDID,
                  capturedAppState.ageAccess.revision == ageRevision,
                  capturedAppState.ageAccess.allows(.generalContent) else { return nil }
            return CopilotImageModerationSnapshot.make(
                context: context,
                accountDID: accountDID,
                accountRevision: manager.settingsAccountContextRevision,
                clientID: capturedAppState.atProtoClient.map(ObjectIdentifier.init),
                post: post,
                policy: capturedAppState.moderationPolicy,
                revealedFilter: nil
            )
        }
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
    @Binding var path: NavigationPath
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
    @Binding var path: NavigationPath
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
        .onReceive(NotificationCenter.default.publisher(for: .macOSRefreshActiveContent)) { notification in
            guard MacOSRefreshScope.matches(notification, sceneID: sceneContext?.sceneID) else { return }
            Task { await loadInitialThread() }
        }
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
                        message: Text("This post may have been deleted.", comment: "Notice body when a thread anchor post was deleted.")
                    )
                    .padding(.horizontal, ThreadReplyGeometry.rowInset)
                    .id(SwiftUIThreadView.mainPostID)
                }

                Spacer(minLength: 200)
            }
            .catbirdMeasure(.feed)
        }
        .contentMargins(.top, Space.sm, for: .scrollContent)
        .scrollPosition($scrollPosition, anchor: .top)
        .safeAreaInset(edge: .bottom) {
            if let post = mainPost {
                ThreadComposePrompt(
                    post: post,
                    appState: appState,
                    visibilityContext: visibilityContext
                )
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ThreadRow) -> some View {
        switch row.kind {
        case .anchor:
            anchorView(row)
        case .readMoreUp:
            ThreadRowView(
                row: row,
                threadItem: nil,
                parentAuthor: nil,
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext,
                isActionLoading: isLoadingMoreParents,
                onAction: { loadMoreParents() }
            )
            .onAppear { loadMoreParents() }
        case .showOtherReplies:
            ThreadRowView(
                row: row,
                threadItem: nil,
                parentAuthor: nil,
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext,
                isActionLoading: isLoadingHiddenReplies,
                onAction: { loadHiddenReplies() }
            )
        case .ancestor, .reply, .tombstone, .readMore:
            ThreadRowView(
                row: row,
                threadItem: threadItemsByID[row.id],
                parentAuthor: row.parentID.flatMap { threadItemsByID[$0]?.post?.author },
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext
            )
        }
    }

    @ViewBuilder
    private func anchorView(_ row: ThreadRow) -> some View {
        if let post = mainPost {
            ThreadAnchorPostView(
                post: post,
                showsLineFromParent: row.lineIn,
                path: $path,
                appState: appState,
                visibilityContext: visibilityContext,
                opThreadPostIndex: mainPostIndex,
                opThreadPostCount: mainPostCount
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

        // Check if the topmost parent has moreParents flag
        if let topParent = parentItems.first,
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
        rows = ThreadRowBuilder.build(
            items: serverItems.map(ThreadRowBuilder.Item.init),
            otherItems: hiddenItems.map(ThreadRowBuilder.Item.init),
            mode: ThreadLayoutMode(threadedReplies: appState.appSettings.threadedReplies),
            maxIndentLevels: ThreadReplyGeometry.regularMaxIndentLevels,
            showsOtherRepliesPrompt: hasOtherReplies && !hasLoadedHiddenReplies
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
    path: Binding<NavigationPath>
  ) -> ThreadView {
    ThreadView(
      postURI: uri,
      path: path,
      visibilityContext: .circle(circle)
    )
  }
}

#Preview("ThreadView") {
  @Previewable @State var path = NavigationPath()
  NavigationStack(path: $path) {
    ThreadView(
      postURI: try! ATProtocolURI(uriString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l2s5xxv6fn2c"),
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
