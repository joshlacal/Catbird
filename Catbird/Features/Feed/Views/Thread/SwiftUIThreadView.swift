//
//  SwiftUIThreadView.swift
//  Catbird
//
//  Pure SwiftUI ThreadView implementation optimized for macOS using the V2 thread API.
//

#if os(macOS)
  import OSLog
  import Petrel
  import SwiftUI

  /// Pure SwiftUI ThreadView implementation optimized for macOS.
  /// Uses the V2 thread API (flat array of ThreadItem with depth values).
  struct SwiftUIThreadView: View {
    @Environment(AppState.self) var appState: AppState
    @Environment(SceneNavigationContext.self) var sceneContext: SceneNavigationContext?
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dismissPinnedDetailRoot) var dismissPinnedDetailRoot

    let postURI: ATProtocolURI
    @Binding var path: CatbirdNavigationPath
    let visibilityContext: PostVisibilityContext
    let dockRequestCount: Int
    let onAnchorPostChanged: ((AppBskyFeedDefs.PostView?) -> Void)?

    @State var threadManager: ThreadManager?
    @State var isLoading = true
    @State private var hasInitialized = false
    @State var isLoadingMoreParents = false
    @State var hasMoreParents = false
    @State var hasReachedTopOfThread = false
    @State var contentOpacity: Double = 0
    @State var scrollPosition = ScrollPosition(idType: String.self)
    @State var currentScrollOffsetY: CGFloat = 0
    @State var hasScrolledToMainPost = false
    @State var pendingRestoredScrollState: DockedThreadScrollState?

    @State var parentPosts: [ParentPost] = []
    @State var mainPost: AppBskyFeedDefs.PostView?
    @State var mainPostIndex: Int?
    @State var mainPostCount: Int?
    @State var mainItemIsBlocked = false
    @State var blockedAnchorItem: AppBskyUnspeccedDefs.ThreadItemBlocked?
    @State var mainItemIsNotFound = false
    /// The anchor is an encrypted Circle post that cannot be shown.
    @State var anchorPlaceholder: CircleThreadPlaceholder?
    @State var rows: [ThreadRow] = []
    @State var threadItemsByID: [String: AppBskyUnspeccedGetPostThreadV2.ThreadItem] = [:]
    @State var hasOtherReplies = false
    @State var hasLoadedHiddenReplies = false
    @State var isLoadingHiddenReplies = false
    @State var isAutomatedFunnelRepliesExpanded = false
    @State var collapsedBranchIDs: Set<String> = []
    @State var highlightedBranchIDs: Set<String> = []

    static let mainPostID = "main-post-id"

    let logger = Logger(subsystem: "blue.catbird", category: "ThreadView")

    var body: some View {
      ZStack {
        contentView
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
      .onChange(of: dockRequestCount) { _, _ in
        dockCurrentThread()
      }
    }

    @ViewBuilder
    private var contentView: some View {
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
            handleModernThreadAppear()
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
        let copy = CircleEncryptedStatusRow.copy(
          for: anchorPlaceholder.state,
          ownerHandle: anchorPlaceholder.ownerHandle
        )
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

    private func handleModernThreadAppear() {
      if let restoredScrollState = pendingRestoredScrollState {
        pendingRestoredScrollState = nil
        applyDockedScrollPosition(restoredScrollState)
        Task { @MainActor in
          applyDockedScrollPosition(restoredScrollState)
        }
      } else if !hasScrolledToMainPost {
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(300))
          if !hasScrolledToMainPost {
            jumpToMainPost()
            hasScrolledToMainPost = true
          }
        }
      }

      Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
        contentOpacity = 1
      }
    }

    private var modernThreadView: some View {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(rows) { row in
            rowView(row)
              .id(row.kind == .anchor ? Self.mainPostID : row.id)
          }

          if mainPost == nil && blockedAnchorItem == nil && mainItemIsNotFound {
            CatbirdNotice(
              tone: .warning,
              title: Text("Post not found", comment: "Notice title when a thread anchor post was deleted."),
              message: Text(
                "This post may have been deleted.",
                comment: "Notice body when a thread anchor post was deleted."
              )
            )
            .padding(.horizontal, ThreadReplyGeometry.rowInset)
            .id(Self.mainPostID)
          }
        }
        .scrollTargetLayout()
        .catbirdMeasure(.feed)
      }
      // The reply inset reserves its own space. Extra scrollable rows push short threads under the toolbar.
      .contentMargins(.vertical, Space.sm, for: .scrollContent)
      .scrollPosition($scrollPosition, anchor: .top)
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        geometry.contentOffset.y + geometry.contentInsets.top
      } action: { _, newOffsetY in
        if newOffsetY.isFinite {
          currentScrollOffsetY = max(0, newOffsetY)
        }
      }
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
  }

  extension SwiftUIThreadView {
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
  }
#endif
