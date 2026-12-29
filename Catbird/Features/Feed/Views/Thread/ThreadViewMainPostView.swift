import Petrel
import SwiftUI

/// The thread's anchor post, with its full date, stats and large actions.
///
/// The post is about 3 KB inline, and Debug builds reserve a stack slot for
/// every view temporary a body builds. So the view keeps the post in an
/// `EquatableBox` and renders each section (header, text, embed, stats and
/// actions) in a small child view that holds the box rather than the post.
struct ThreadViewMainPostView: View, Equatable {
  /// Compares the whole post, so a newer copy of the same post (the thread's copy
  /// replacing the tapped feed post, or fresh counts) re-renders the anchor in place.
  static func == (lhs: ThreadViewMainPostView, rhs: ThreadViewMainPostView) -> Bool {
    lhs.post == rhs.post && lhs.viewModel.isBookmarked == rhs.viewModel.isBookmarked && lhs.opThreadPostIndex == rhs.opThreadPostIndex && lhs.opThreadPostCount == rhs.opThreadPostCount
  }

  let post: EquatableBox<AppBskyFeedDefs.PostView>
  // periphery:ignore - kept so callers share the thread row initializer; the anchor post draws no line.
  let showLine: Bool
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  @Binding var path: CatbirdNavigationPath
  let opThreadPostIndex: Int?
  let opThreadPostCount: Int?
  let onSelectOPPost: ((Int) -> Void)?
  @State private var viewModel: PostViewModel
  @State private var contextMenuViewModel: PostContextMenuViewModel
  @State private var postState: PostState
  fileprivate static let avatarSize = ThreadReplyGeometry.linearAvatarSize
  /// The leading and trailing edge the whole post shares: the avatar starts here, and so do the
  /// text, media, date, counts and buttons below it.
  fileprivate static let edgeInset = ThreadReplyGeometry.postAvatarLeadingInset

  init(
    post: AppBskyFeedDefs.PostView,
    showLine: Bool,
    path: Binding<CatbirdNavigationPath>,
    appState: AppState,
    visibilityContext: PostVisibilityContext = .public,
    opThreadPostIndex: Int? = nil,
    opThreadPostCount: Int? = nil,
    onSelectOPPost: ((Int) -> Void)? = nil
  ) {
    self.init(
      post: EquatableBox(post),
      showLine: showLine,
      path: path,
      appState: appState,
      visibilityContext: visibilityContext,
      opThreadPostIndex: opThreadPostIndex,
      opThreadPostCount: opThreadPostCount,
      onSelectOPPost: onSelectOPPost
    )
  }

  /// Takes a post that is already boxed, so a caller holding the box never
  /// copies the post back out.
  init(
    post: EquatableBox<AppBskyFeedDefs.PostView>,
    showLine: Bool,
    path: Binding<CatbirdNavigationPath>,
    appState: AppState,
    visibilityContext: PostVisibilityContext = .public,
    opThreadPostIndex: Int? = nil,
    opThreadPostCount: Int? = nil,
    onSelectOPPost: ((Int) -> Void)? = nil
  ) {
    self.post = post
    self.showLine = showLine
    self._path = path
    self.appState = appState
    self.visibilityContext = visibilityContext
    self.opThreadPostIndex = opThreadPostIndex
    self.opThreadPostCount = opThreadPostCount
    self.onSelectOPPost = onSelectOPPost
    _viewModel = State(initialValue: PostViewModel(post: post.value, appState: appState, visibilityContext: visibilityContext))
    _postState = State(initialValue: PostState(postBox: post, currentUserDid: appState.userDID))
    let actualRootURI = Self.rootURI(of: post.value)
    _contextMenuViewModel = State(
      initialValue: PostContextMenuViewModel(
        appState: appState,
        post: post.value,
        allowsThreadSummary: visibilityContext == .public,
        visibilityContext: visibilityContext,
        rootPostURI: actualRootURI,
        rootAuthorDID: actualRootURI.authority
      )
    )
  }

  /// The thread's root post: the record's reply root, else the post itself.
  private static func rootURI(of post: AppBskyFeedDefs.PostView) -> ATProtocolURI {
    if let feedPost = post.record.decoded(AppBskyFeedPost.self),
       let root = feedPost.reply?.root.uri {
      return root
    }
    return post.uri
  }

  /// The layout applies the `contentView` moderation: header and actions stay
  /// visible, text and embed sit behind the body gate, media behind the media gate.
  var body: some View {
    let displayed =
      postState.currentPost.uri == post.value.uri && postState.currentPost.editedAt != nil
      ? postState.currentPostBox : post
    ThreadMainPostLayout(
      post: displayed,
      appState: appState,
      visibilityContext: visibilityContext,
      path: $path,
      opThreadPostIndex: opThreadPostIndex,
      opThreadPostCount: opThreadPostCount,
      onSelectOPPost: onSelectOPPost,
      viewModel: viewModel,
      contextMenuViewModel: contextMenuViewModel,
      postState: postState
    )
    .modifier(ThreadMainPostPresentationsModifier(
        post: displayed,
      postState: postState,
      contextMenuViewModel: contextMenuViewModel,
      viewModel: viewModel,
      visibilityContext: visibilityContext,
      rootPostURI: Self.rootURI(of: post.value),
      onDeletePost: { await deletePostAndLeaveThread() }
    ))
    .task(id: post) {
      await setupContextMenu()
    }
  }

  // MARK: - Setup & Helpers

  /// Set up the context menu and its callbacks
  private func setupContextMenu() async {
    guard !Task.isCancelled else { return }
    let currentPost = post.value
    if postState.currentPostBox != post {
      postState.currentPostBox = post
    }
    if postState.currentUserDid != appState.userDID {
      postState.currentUserDid = appState.userDID
    }
    if viewModel.postId != currentPost.uri.uriString() || viewModel.postCid != currentPost.cid {
      viewModel = PostViewModel(post: currentPost, appState: appState, visibilityContext: visibilityContext)
    }
    await viewModel.start(post: currentPost)
    guard !Task.isCancelled else { return }
    // The view owns the menu through @State. Capture only the objects each action uses.
    contextMenuViewModel.onReportPost = { [postState] in
      postState.showingReportView = true
    }

    // Set up add to list callback
    contextMenuViewModel.onAddAuthorToList = { [postState] in
      postState.showingAddToListSheet = true
    }

    // Set up bookmark callback
    contextMenuViewModel.onToggleBookmark = { [viewModel, toastManager = appState.toastManager] in
      let wasBookmarked = viewModel.isBookmarked
      Task {
        do {
          _ = try await viewModel.toggleBookmark()
        } catch {
          if let message = UserFacingError.message(
            for: error,
            action: wasBookmarked ? "remove this bookmark" : "bookmark this post"
          ) {
            toastManager.show(
              ToastItem(message: message, icon: "exclamationmark.triangle.fill")
            )
          }
        }
      }
    }
  }

  /// Deletes the post and, once it's gone, leaves the thread screen so nothing
  /// keeps targeting the deleted post.
  @MainActor
  private func deletePostAndLeaveThread() async {
    await contextMenuViewModel.deletePost(visibilityContext: visibilityContext)
    let isDeleted = appState.postShadowManager.getShadow(forUri: post.value.uri.uriString())?.isDeleted ?? false
    if isDeleted {
      if !path.isEmpty {
        path.removeLast()
      }
    } else {
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "Couldn’t delete post. Try again.", comment: "Error toast when deleting a post fails"),
          icon: "exclamationmark.triangle"
        )
      )
    }
  }
}

// MARK: - Presentations

/// Presents the anchor post's sheets, alerts, `BlockAccountView`, and Ask Catbird Copilot flow.
/// Kept in a dedicated `ViewModifier` so `ThreadViewMainPostView.Body` stays well within stack budgets.
private struct ThreadMainPostPresentationsModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.moderationListFilterExemptDID) private var copilotListFilterExemptDID

  let post: EquatableBox<AppBskyFeedDefs.PostView>
  @Bindable var postState: PostState
  let contextMenuViewModel: PostContextMenuViewModel
  let viewModel: PostViewModel
  let visibilityContext: PostVisibilityContext
  let rootPostURI: ATProtocolURI
  let onDeletePost: @MainActor () async -> Void

  @State private var blockAffectedConvoCount = 0
  @State private var isShowingBlockSheet = false

  func body(content: Content) -> some View {
    // The sheet is built when it opens, and what `body` doesn’t read itself would be out of date there.
    let affectedConvoCount = blockAffectedConvoCount
    content
      .onChange(of: postState.isShowingCopilot) { wasShowing, isShowing in
        if wasShowing && !isShowing, let proposal = postState.pendingDedicatedProposal {
          postState.pendingDedicatedProposal = nil
          handleDedicatedProposal(proposal)
        }
      }
      .task(id: postState.showBlockConfirmation) {
        guard postState.showBlockConfirmation else {
          isShowingBlockSheet = false
          blockAffectedConvoCount = 0
          return
        }
        if let coord = appState.mlsBlockCoordinator {
          blockAffectedConvoCount = await coord.affectedConversations(
            for: post.value.author.did.didString()
          ).count
        } else {
          blockAffectedConvoCount = 0
        }
        guard !Task.isCancelled, postState.showBlockConfirmation else { return }
        isShowingBlockSheet = true
      }
      .modifier(PostRevisionPresenter(state: postState, viewModel: viewModel, menu: contextMenuViewModel))
      .modifier(PostTranslationPresenter(state: postState, post: post.value))
      .sheet(item: $postState.recordInspectorTarget) { target in
        ATProtoRecordInspectorSheet(target: target)
          .toastContainer(using: appState.toastManager)
      }
      .sheet(item: $postState.loggedOutPreviewTarget) { target in
        LoggedOutPreviewSheet(target: target)
      }
      .sheet(isPresented: $postState.showingReportView) {
        if case .circle(let circle) = visibilityContext {
          CircleReportView(post: post.value, circle: circle)
        } else if let client = appState.atProtoClient {
          let reportingService = ReportingService(client: client)
          let subject = contextMenuViewModel.createReportSubject()
          let description = contextMenuViewModel.getReportDescription()
          ReportFormView(
            reportingService: reportingService,
            subject: subject,
            contentDescription: description
          )
        }
      }
      .sheet(isPresented: $postState.showingAddToListSheet) {
        AddToListSheet(
          userDID: post.value.author.did.didString(),
          userHandle: post.value.author.handle.description,
          userDisplayName: post.value.author.displayName
        )
      }
      .sheet(isPresented: $postState.showingInteractionSettings) {
        let isRootAuthor = (rootPostURI.authority ?? post.value.author.did.didString()) == appState.userDID
        PostInteractionSettingsView(
          post: post.value,
          rootPostURI: rootPostURI,
          isRootAuthor: isRootAuthor
        )
      }
      .sheet(isPresented: $postState.showingLabelsOnPost) {
        if let client = appState.atProtoClient {
          let reportingService = ReportingService(client: client)
          let handle = post.value.author.handle.description
          LabelsOnMeView(
            labels: postState.allPostLabels,
            targetDescription: String(
              localized: "Post by @\(handle)",
              comment: "Description of a post when viewing moderation labels — variable is the author's handle."
            ),
            viewerDID: appState.userDID,
            reportingService: reportingService
          )
        }
      }
      .sheet(isPresented: $postState.isShowingCopilot) {
        let activeContext = postState.copilotContextToPresent ?? postState.copilotContext
        CatbirdCopilotSheet(
          context: activeContext,
          imageModerationSource: copilotImageModerationSource,
          onConfirmedAction: { proposal in
            try await handleConfirmedCopilotAction(proposal, context: activeContext)
          },
          onDedicatedAction: { proposal in
            postState.pendingDedicatedProposal = proposal
          }
        )
      }
      .sheet(isPresented: $isShowingBlockSheet, onDismiss: {
        postState.showBlockConfirmation = false
        blockAffectedConvoCount = 0
      }) {
        BlockAccountView(
          profile: post.value.author,
          mlsAffectedConvoCount: affectedConvoCount,
          onConfirmBlock: {
            await performBlock()
          }
        )
      }
      .alert("Delete Post", isPresented: $postState.showDeleteConfirmation) {
        Button("Cancel", role: .cancel) { }
        Button("Delete", role: .destructive) {
          Task { await onDeletePost() }
        }
      } message: {
        Text("Are you sure you want to delete this post? This can’t be undone.")
      }
      .alert("Mute User", isPresented: $postState.showMuteUserConfirmation) {
        Button("Cancel", role: .cancel) { }
        Button("Mute", role: .destructive) {
          let duration = postState.pendingMuteDuration
          Task { await contextMenuViewModel.muteUser(duration: duration) }
        }
      } message: {
        Text(postState.muteUserConfirmationMessage(handle: post.value.author.handle.description))
      }
      .alert("Mute Thread", isPresented: $postState.showMuteThreadConfirmation) {
        Button("Cancel", role: .cancel) { }
        Button("Mute", role: .destructive) {
          let duration = postState.pendingMuteDuration
          Task { await contextMenuViewModel.muteThread(duration: duration) }
        }
      } message: {
        Text(postState.muteThreadConfirmationMessage)
      }
  }

  @MainActor
  private func performBlock() async -> Bool {
    let targetDid = post.value.author.did.didString()
    do {
      if let coordinator = appState.mlsBlockCoordinator {
        try await coordinator.block(did: targetDid)
      } else {
        guard try await appState.graphManager.block(did: targetDid) else {
          appState.toastManager.show(
            ToastItem(
              message: String(localized: "Couldn’t block this account. Try again.", comment: "Error toast when blocking a user fails"),
              icon: "exclamationmark.triangle.fill"
            )
          )
          return false
        }
      }
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "User blocked", comment: "Toast shown after blocking an account"),
          icon: "hand.raised.fill",
          duration: 2.5
        )
      )
      return true
    } catch {
      if let message = UserFacingError.message(for: error, action: "block this account") {
        appState.toastManager.show(
          ToastItem(message: message, icon: "exclamationmark.triangle.fill")
        )
      }
      return false
    }
  }

  @MainActor
  private var copilotImageModerationSource: CopilotImageModerationSource {
    let ageRevision = appState.ageAccess.revision
    return CopilotImageModerationSource { context, accountDID in
      let manager = AppStateManager.shared
      guard manager.lifecycle.appState === appState, !appState.isTransitioningAccounts,
            accountDID == appState.userDID,
            appState.ageAccess.revision == ageRevision,
            appState.ageAccess.allows(.generalContent) else { return nil }
      return CopilotImageModerationSnapshot.make(
        context: context,
        accountDID: accountDID,
        accountRevision: manager.settingsAccountContextRevision,
        clientID: appState.atProtoClient.map(ObjectIdentifier.init),
        post: post.value,
        policy: appState.moderationPolicy,
        revealedFilter: postState.revealedModerationFilter,
        listFilterExemptDID: copilotListFilterExemptDID
      )
    }
  }

  @MainActor
  private func handleConfirmedCopilotAction(_ proposal: CopilotProposal, context: CopilotContext) async throws {
    let currentURI = post.value.uri.uriString()
    let currentCID = post.value.cid.string
    switch proposal {
    case .likePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if !viewModel.isLiked { try await viewModel.toggleLike() }
    case .unlikePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if viewModel.isLiked { try await viewModel.toggleLike() }
    case .repostPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if !viewModel.isReposted { try await viewModel.toggleRepost() }
    case .unrepostPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if viewModel.isReposted { try await viewModel.toggleRepost() }
    case .bookmarkPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if !viewModel.isBookmarked { _ = try await viewModel.toggleBookmark() }
    case .unbookmarkPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if viewModel.isBookmarked { _ = try await viewModel.toggleBookmark() }
    case .hidePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if !contextMenuViewModel.isPostHidden { await contextMenuViewModel.hidePost() }
    case .unhidePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { throw CopilotProposalError.staleTarget }
      if contextMenuViewModel.isPostHidden { await contextMenuViewModel.unhidePost() }
    default:
      try await CopilotProposalCoordinator.executeConfirmed(
        proposal,
        context: context,
        expectedAccountDID: appState.userDID,
        appState: appState
      )
    }
  }

  @MainActor
  private func handleDedicatedProposal(_ proposal: CopilotProposal) {
    let currentURI = post.value.uri.uriString()
    let currentCID = post.value.cid.string
    let authorDID = post.value.author.did.didString()
    switch proposal {
    case .reportPost(let uri, let cid):
      guard uri == currentURI && cid == currentCID else { return }
      postState.showingReportView = true
    case .deletePost(let uri, let cid):
      guard uri == currentURI && cid == currentCID, authorDID == appState.userDID else { return }
      postState.showDeleteConfirmation = true
    case .addActorToList(let actorDID):
      guard actorDID == authorDID else { return }
      postState.showingAddToListSheet = true
    case .prepareReply(let uri, let cid, let text):
      guard uri == currentURI && cid == currentCID else { return }
      let destination: CircleDestination
      if case .circle(let circle) = visibilityContext {
        destination = .circle(circle)
      } else {
        destination = .public
      }
      sceneContext.presentPostComposer(initialText: text, parentPost: post.value, destination: destination)
    case .prepareQuote(let uri, let cid, let text):
      guard uri == currentURI && cid == currentCID else { return }
      sceneContext.presentPostComposer(initialText: text, quotedPost: post.value)
    case .preparePostDraft(let text):
      sceneContext.presentPostComposer(initialText: text)
    default:
      break
    }
  }
}

// MARK: - Sections

/// Everything below the content-label gate. Each section is its own small view,
/// so this body only holds boxes, flags and the date text.
private struct ThreadMainPostLayout: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  @Binding var path: CatbirdNavigationPath
  let opThreadPostIndex: Int?
  let opThreadPostCount: Int?
  let onSelectOPPost: ((Int) -> Void)?
  let viewModel: PostViewModel
  let contextMenuViewModel: PostContextMenuViewModel
  let postState: PostState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.moderationPolicy) private var moderationPolicy

  /// The record fields this layout branches on, or `nil` when the record did
  /// not decode as a post. Read in a plain property so the decoded record
  /// never sits in the body's frame.
  private var recordSummary: RecordSummary? {
    guard let feedPost = post.value.record.decoded(AppBskyFeedPost.self) else { return nil }
    return RecordSummary(
      hasText: !feedPost.text.isEmpty,
      createdAt: feedPost.createdAt.date,
      topic: feedPost.displayTopicValue,
      viaClient: ATProtoPostMetadataExtractor.extractVia(from: feedPost)
    )
  }

  private struct RecordSummary {
    let hasText: Bool
    let createdAt: Date
    let topic: String?
    let viaClient: String?
  }

  private var hasEmbed: Bool {
    post.value.embed != nil
  }

  /// The anchor post's decision on the `contentView` surface.
  private var moderation: PostModerationPresentation {
    PostModerationPresentation.make(post: post.value, policy: moderationPolicy, surface: .contentView)
  }

  var body: some View {
    let moderation = self.moderation
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        if let summary = recordSummary {
          ThreadMainPostHeader(
            post: post,
            appState: appState,
            visibilityContext: visibilityContext,
            path: $path,
            opThreadPostIndex: opThreadPostIndex,
            opThreadPostCount: opThreadPostCount,
            onSelectOPPost: onSelectOPPost,
            viewModel: viewModel,
            contextMenuViewModel: contextMenuViewModel,
            postState: postState,
            concealsAvatar: moderation.concealsAvatar
          )

          if visibilityContext == .public, let topicValue = summary.topic {
            PostTopicBreadcrumb(
              topic: topicValue,
              isInteractive: true,
              accessibilityIdentifier: "threadMainPost.topicBadge"
            ) {
              path.append(NavigationDestination.topic(topicValue))
            }
            .padding(.horizontal, ThreadViewMainPostView.edgeInset)
            .padding(.bottom, Space.xs)
          }

          if case .circle(let circle) = visibilityContext {
            Button {
              path.append(NavigationDestination.circleDetail(circle))
            } label: {
              HStack(spacing: Space.xs) {
                Image(systemName: "person.2.circle.fill")
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(catbirdTheme.accentText)
                Text("Circle · \(circle.name)")
                  .appFont(AppTextRole.subheadline.weight(.medium))
                  .foregroundStyle(catbirdTheme.accentText)
                Image(systemName: "chevron.forward")
                  .appFont(AppTextRole.caption2.weight(.semibold))
                  .foregroundStyle(catbirdTheme.accentText)
              }
              .padding(.horizontal, ThreadViewMainPostView.edgeInset)
              .padding(.vertical, Space.xs)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Circle: \(circle.name)")
            .accessibilityHint(Text("Opens Circle details", comment: "Accessibility hint for a tappable Circle badge"))
            .accessibilityIdentifier("threadMainPost.circleBadge")
          }

          ModerationContentGate(ui: moderation.body) {
            ContentLabelView(causes: moderation.chips)
              .padding(.horizontal, ThreadViewMainPostView.edgeInset)

            if summary.hasText {
              ThreadMainPostText(post: post, path: $path)
            }

            if hasEmbed {
              ThreadMainPostEmbed(
                post: post, mediaModeration: moderation.media, visibilityContext: visibilityContext, path: $path)
            }
          }
          // The anchor cell drops its hosted view on reuse; the body and media
          // gates restore a reveal for this post from `ModerationRevealStore`.
          .environment(\.moderationRevealSubject, post.value.uri.uriString())
          #if os(iOS)
            if post.value.editedAt != nil && visibilityContext == .public {
              Button("Edited · View History", systemImage: "clock.arrow.circlepath") {
                postState.revisionSheet = .history
              }
              .appFont(AppTextRole.subheadline)
              .frame(minHeight: ControlHeight.minHitTarget)
              .padding(.horizontal, ThreadViewMainPostView.edgeInset)
            }
          #endif
          HStack(alignment: .center, spacing: Space.xs) {
            Text(summary.createdAt, format: .dateTime.weekday(.wide).month().day().year().hour().minute())
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .transaction { $0.animation = nil }
              .contentTransition(.identity)

            if appState.appSettings.atprotoDeveloperMode, let viaClient = summary.viaClient {
              PostViaBadgeView(clientName: viaClient) {
                postState.recordInspectorTarget = .record(
                  uri: post.value.uri,
                  liveCID: post.value.cid.string
                )
              }
            }
          }
          .padding(.horizontal, ThreadViewMainPostView.edgeInset)
          .padding(.top, Space.xs)
          .padding(.bottom, Space.md)
        } else {
          // Record failed typed decoding — show the tombstone
          // instead of silently rendering an empty main post.
          ThreadMainPostNotFound(post: post, path: $path)
        }

        ThreadMainPostStats(post: post, path: $path)

        ThreadMainPostActions(post: post, viewModel: viewModel, path: $path)
      }
    }
  }
}

/// Avatar, name and handle, OP-thread position and the options menu.
private struct ThreadMainPostHeader: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  @Binding var path: CatbirdNavigationPath
  let opThreadPostIndex: Int?
  let opThreadPostCount: Int?
  let onSelectOPPost: ((Int) -> Void)?
  let viewModel: PostViewModel
  let contextMenuViewModel: PostContextMenuViewModel
  let postState: PostState
  /// The author's `avatar` decision blurs: placeholder only, no image request.
  let concealsAvatar: Bool

  /// The author's display name, falling back to the handle when it is missing or blank.
  private var authorDisplayName: String {
    let name = post.value.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? post.value.author.handle.description : name
  }

  private var isSelfDeclaredAutomated: Bool {
    AutomationBadge.isSelfDeclared(labels: post.value.author.labels, authorDID: post.value.author.did)
  }

  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      authorAvatarColumn

      #if os(macOS)
        Button(action: openProfile) { authorNameAndHandle.catbirdMinHitTarget() }
          .buttonStyle(.plain)
      #else
        authorNameAndHandle.onTapGesture(perform: openProfile)
      #endif
      Spacer()

      if let opThreadPostIndex, let opThreadPostCount {
        ThreadPostNumberView(
          index: opThreadPostIndex,
          count: opThreadPostCount,
          onSelectIndex: onSelectOPPost
        )
        .padding(.trailing, Space.sm)
      }

      ThreadMainPostOptionsMenu(
        post: post,
        appState: appState,
        visibilityContext: visibilityContext,
        viewModel: viewModel,
        contextMenuViewModel: contextMenuViewModel,
        postState: postState
      )
    }
    .frame(minHeight: ThreadViewMainPostView.avatarSize, alignment: .center)
    .padding(.trailing, ThreadReplyGeometry.postHeaderInset)
    .padding(.bottom, Space.xs)
  }

  private func openProfile() {
    path.append(NavigationDestination.profile(post.value.author.did.didString()))
  }

  private var authorAvatarColumn: some View {
    VStack(alignment: .leading, spacing: 0) {
      Group {
        if concealsAvatar {
          ModeratedAvatarPlaceholder(size: ThreadViewMainPostView.avatarSize)
            .contentShape(Circle())
        } else {
          CatbirdAvatar(
            url: post.value.author.finalAvatarURL(),
            displayName: post.value.author.displayName,
            handle: post.value.author.handle.description,
            size: ThreadViewMainPostView.avatarSize,
            did: post.value.author.did.didString()
          )
          .contentShape(Circle())
        }
      }
      .onTapGesture(perform: openProfile)
      // The name and handle beside it already open the profile for VoiceOver.
      .accessibilityHidden(true)
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .padding(.leading, ThreadViewMainPostView.edgeInset)
    // Keep this subtree free of ProfileEntity context. The enclosing
    // thread post is annotated as PostEntity, and iOS 27 can flatten a
    // nested profile DID into that post annotation during collection.
  }

  private var authorNameAndHandle: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Pronouns sit on the name's baseline; the badges stay centered on the name.
      HStack(alignment: .nameBaseline, spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Text(authorDisplayName)
            .lineLimit(1, reservesSpace: true)
            .truncationMode(.tail)
            .appHeadline()
            .themedText(appState.themeManager, style: .primary, appSettings: appState.appSettings)
            .allowsTightening(true)
            .transaction { $0.animation = nil }
            .contentTransition(.identity)
            .nameBaselineAnchor()

          if let badgeKind = VerificationBadge.kind(for: post.value.author.verification, did: post.value.author.did) {
            VerificationBadgeView(kind: badgeKind)
              .appFont(AppTextRole.caption)
          }
          if isSelfDeclaredAutomated {
            AutomationBadgeView()
              .layoutPriority(1)
          }
        }

        if let pronouns = post.value.author.pronouns, !pronouns.isEmpty {
          Text(pronouns)
            .appSubheadline()
            .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
            .lineLimit(1)
            .textScale(.secondary)
            .nameBaselineAnchor()
        }
      }

      Text(verbatim: "@\(post.value.author.handle)")
        .appSubheadline()
        .themedText(appState.themeManager, style: .secondary, appSettings: appState.appSettings)
        .lineLimit(1)
        .truncationMode(.tail)
        .allowsTightening(true)
        .transaction { $0.animation = nil }
        .contentTransition(.identity)
    }
    .padding(.leading, ThreadReplyGeometry.postNameSpacing)
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      isSelfDeclaredAutomated
        ? Text("\(authorDisplayName), @\(post.value.author.handle.description), \(AutomationBadge.accessibilityLabel)", comment: "VoiceOver label for automated post author header — first variable is display name, second is handle, third is automated account badge.")
        : Text(verbatim: "\(authorDisplayName), @\(post.value.author.handle.description)")
    )
    .accessibilityAddTraits(.isButton)
    .accessibilityHint("Opens profile")
  }
}

/// The post's options menu (three dots), sharing `PostOptionsMenuBuilder` on iOS
/// and the matching Copilot-enabled menu on macOS.
private struct ThreadMainPostOptionsMenu: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  let appState: AppState
  let visibilityContext: PostVisibilityContext
  let viewModel: PostViewModel
  let contextMenuViewModel: PostContextMenuViewModel
  let postState: PostState
  // periphery:ignore - read by the macOS build of this menu.
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    #if os(iOS)
    optionsGlyph
      .accessibilityHidden(true)
      .overlay {
        PostOptionsMenuButton(
          accessibilityLabel: String(localized: "Post Options", comment: "Accessibility label for the post options menu button"),
          accessibilityIdentifier: "threadMainPost.options"
        ) {
          PostOptionsMenuBuilder.elements(post: post.value, context: optionsMenuContext)
        }
      }
    #else
    macOSOptionsMenu
    #endif
  }

  private var optionsGlyph: some View {
    Image(systemName: "ellipsis")
      .foregroundStyle(Color.adaptiveText(appState: appState, themeManager: appState.themeManager, style: .secondary, currentScheme: colorScheme))
      .padding(ThreadReplyGeometry.postOptionsGlyphPadding)
      .contentShape(Rectangle())
  }

  #if os(iOS)
    private var optionsMenuContext: PostOptionsMenuContext {
      PostOptionsMenuContext(
        postState: postState,
        contextMenuViewModel: contextMenuViewModel,
        viewModel: viewModel,
        appState: appState,
        feedInteractionTarget: nil,
        visibilityContext: visibilityContext,
        sceneContext: sceneContext
      )
    }
  #else
  private var macOSOptionsMenu: some View {
    Menu {
        PinDetailPaneMenuButton(post: post.value, visibilityContext: visibilityContext)

      if visibilityContext == .public,
         CopilotAvailability.isAvailable,
         !appState.userDID.isEmpty,
         appState.ageAccess.allows(.generalContent) {
        Button {
          let postText: String = {
            if let feedPost = post.value.record.decoded(AppBskyFeedPost.self) {
              return feedPost.text
            }
            return ""
          }()
          let permittedAvatar = AskCatbirdThreadDigestPolicy.permittedPreviewAvatarURL(
            authorDID: post.value.author.did.didString(),
            authorLabels: post.value.author.labels,
            candidateURL: post.value.author.finalAvatarURL(),
            policy: appState.moderationPolicy
          )
          let preview = AskCatbirdContextPreview(
            avatarURL: permittedAvatar,
            subtitle: "@\(post.value.author.handle.description)",
            excerpt: postText.isEmpty ? nil : postText,
            countLabel: post.value.replyCount.flatMap { $0 > 0 ? "\($0) replies" : nil }
          )
          let capturedAppState = appState
          let capturedPost = post.value
          let ageRevision = capturedAppState.ageAccess.revision
          let moderationSource = CopilotImageModerationSource { context, accountDID in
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
              post: capturedPost,
              policy: capturedAppState.moderationPolicy,
              revealedFilter: nil
            )
          }
          sceneContext?.presentCopilot(
            context: .thread(
              anchorURI: post.value.uri.uriString(),
              evidence: CopilotPostEvidenceBuilder.build(post.value)
            ),
            contextPreview: preview,
            imageModerationSource: moderationSource
          )
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }

        Divider()
      }

      if visibilityContext == .public, !postState.isOwnPost {
        Button {
          contextMenuViewModel.addAuthorToList()
        } label: {
          Label("Add Author to List", systemImage: "list.bullet.rectangle")
        }

        Divider()
      }

      #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *),
         visibilityContext == .public,
         contextMenuViewModel.allowsThreadSummary,
         CopilotAvailability.isAvailable,
         !appState.userDID.isEmpty,
         appState.ageAccess.allows(.generalContent),
         let feedPost = post.value.record.decoded(AppBskyFeedPost.self),
         let replyRootUri = feedPost.reply?.root.uri.uriString(),
         replyRootUri != post.value.uri.uriString() {
        Button {
          sceneContext?.presentCopilot(context: .thread(anchorURI: replyRootUri))
        } label: {
          Label("Ask Catbird About Full Thread", systemImage: "sparkles")
        }

        Divider()
      }
      #endif

      if visibilityContext == .public {
        Button {
          contextMenuViewModel.toggleBookmark()
        } label: {
          Label(
            viewModel.isBookmarked ? "Remove Bookmark" : "Bookmark",
            systemImage: viewModel.isBookmarked ? "bookmark.fill" : "bookmark"
          )
        }

          Button {
            postState.loggedOutPreviewTarget = .post(.init(post: post.value))
          } label: {
            Label("Preview as Logged Out", systemImage: "eye")
          }

        Divider()
      }

        PostTranslationMenuButton(post: post.value, postState: postState, appState: appState)

      if !postState.isOwnPost {
        Menu {
          ForEach(TimedMuteDuration.allCases) { duration in
            Button {
              postState.requestMuteUser(
                duration,
                confirm: DestructiveActionConfirmation.shouldConfirm(
                  isEnabled: appState.appSettings.confirmBeforeActions
                ),
                using: contextMenuViewModel
              )
            } label: {
              Label(duration.menuTitle, systemImage: duration.systemImage)
            }
          }
        } label: {
          Label("Mute User", systemImage: "speaker.slash")
        }

        Button(role: .destructive) {
          postState.showBlockConfirmation = true
        } label: {
          Label("Block User", systemImage: "exclamationmark.octagon")
        }
      }

      if case .public = visibilityContext {
        if contextMenuViewModel.isThreadMuted {
          Button {
            Task { await contextMenuViewModel.unmuteThread() }
          } label: {
            Label("Unmute Thread", systemImage: "bell")
            if let remaining = contextMenuViewModel.threadMuteRemainingDescription {
              Text(remaining)
            }
          }
        } else {
          Menu {
            ForEach(TimedMuteDuration.allCases) { duration in
              Button {
                postState.requestMuteThread(
                  duration,
                  confirm: DestructiveActionConfirmation.shouldConfirm(
                    isEnabled: appState.appSettings.confirmBeforeActions
                  ),
                  using: contextMenuViewModel
                )
              } label: {
                Label(duration.menuTitle, systemImage: duration.systemImage)
              }
            }
          } label: {
            Label("Mute Thread", systemImage: "bubble.left.and.bubble.right.fill")
          }
        }
      }

      if !postState.isOwnPost {
        if visibilityContext == .public {
          Button {
            Task {
              if contextMenuViewModel.isPostHidden {
                await contextMenuViewModel.unhidePost()
              } else {
                await contextMenuViewModel.hidePost()
              }
            }
          } label: {
            Label(
              contextMenuViewModel.isPostHidden ? "Unhide Post" : "Hide Post",
              systemImage: contextMenuViewModel.isPostHidden ? "eye" : "eye.slash"
            )
          }
        }

        Button {
          postState.showingReportView = true
        } label: {
          Label("Report Post", systemImage: "flag")
        }

        if visibilityContext == .public {
          if contextMenuViewModel.isRootAuthor {
            Button {
              Task {
                if contextMenuViewModel.isReplyHiddenByThreadgate {
                  await contextMenuViewModel.unhideReplyForEveryone()
                } else {
                  await contextMenuViewModel.hideReplyForEveryone()
                }
              }
            } label: {
              Label(
                contextMenuViewModel.isReplyHiddenByThreadgate ? "Show Reply for Everyone" : "Hide Reply for Everyone",
                systemImage: contextMenuViewModel.isReplyHiddenByThreadgate ? "eye" : "eye.slash"
              )
            }
          }

          if contextMenuViewModel.quotedPostURI != nil {
            Button {
              Task {
                if contextMenuViewModel.isQuoteDetached {
                  await contextMenuViewModel.reattachQuote()
                } else {
                  await contextMenuViewModel.detachQuote()
                }
              }
            } label: {
              Label(
                contextMenuViewModel.isQuoteDetached ? "Re-attach Quote" : "Detach Quote",
                systemImage: contextMenuViewModel.isQuoteDetached ? "link" : "arrow.branch"
              )
            }
          }
        }
      }

      if postState.isOwnPost {
        if visibilityContext == .public {
          Button {
            Task { await contextMenuViewModel.togglePin() }
          } label: {
            Label(
              contextMenuViewModel.isPinned ? "Unpin from Profile" : "Pin to Profile",
              systemImage: contextMenuViewModel.isPinned ? "pin.slash" : "pin"
            )
          }

          Button {
            postState.showingInteractionSettings = true
          } label: {
            Label("Edit Interaction Settings", systemImage: "slider.horizontal.3")
          }

          Button {
            postState.showingLabelsOnPost = true
          } label: {
            Label("View Labels", systemImage: "tag")
          }
        }

        Button(role: .destructive) {
          postState.showDeleteConfirmation = true
        } label: {
          Label("Delete Post", systemImage: "trash")
        }
      }

        ATProtoDeveloperMenuSection(
          uri: post.value.uri,
          liveCID: post.value.cid.string,
          authorDID: post.value.author.did.didString()
        ) { target in
          postState.recordInspectorTarget = target
        }
    } label: {
        optionsGlyph
          .postOptionsMenuLabel()
          .accessibilityIdentifier("threadMainPost.options")
    }
    .platformBorderlessIconMenu()
  }
  #endif
}

/// The post text, large and selectable.
private struct ThreadMainPostText: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  @Binding var path: CatbirdNavigationPath

  var body: some View {
    if let feedPost = post.value.record.decoded(AppBskyFeedPost.self) {
      // Reuse Post component to unify selectable text + translation
      Post(
        post: feedPost,
        isSelectable: true,
        path: $path,
        textSize: 23,
        textStyle: .title3,
        textDesign: .default,
        textWeight: .regular,
        fontWidth: 100,
        lineSpacing: 1.2,
        letterSpacing: 0.2,
        useUIKitSelectableText: true
      )
      .lineLimit(nil)
      .fixedSize(horizontal: false, vertical: true)
      // `Post` insets its text on every side.
      .padding(.horizontal, ThreadViewMainPostView.edgeInset - Post.bodyTextInset)
      .padding(.top, Space.xs)
      .transaction { txn in txn.animation = nil }
      .contentTransition(.identity)
    }
  }
}

/// The post's embed: images, video, link card or quoted record.
private struct ThreadMainPostEmbed: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  /// The post's `ui(.contentMedia)`.
  let mediaModeration: ModerationUI
  let visibilityContext: PostVisibilityContext
  @Binding var path: CatbirdNavigationPath

  var body: some View {
    if let embed = post.value.embed {
      PostEmbed(
        embed: embed,
        mediaModeration: mediaModeration,
        path: $path,
        visibilityContext: visibilityContext,
        authorDID: post.value.author.did,
        parentRecord: post.value.record
      )
      .padding(.horizontal, ThreadViewMainPostView.edgeInset)
      .padding(.vertical, Space.sm)
    }
  }
}

/// The tombstone shown when the record failed typed decoding.
private struct ThreadMainPostNotFound: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  @Binding var path: CatbirdNavigationPath

  var body: some View {
    PostNotFoundView(uri: post.value.uri, reason: .parseError, path: $path)
  }
}

/// Reply, repost, like and quote counts and known likers.
private struct ThreadMainPostStats: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  @Binding var path: CatbirdNavigationPath

  var body: some View {
    PostStatsView(post: post.value, path: $path)
      .padding(.horizontal, ThreadViewMainPostView.edgeInset)
  }
}

/// The large reply, repost, like and share buttons. They run from the post's leading edge to its
/// options button, as they do in a feed row.
private struct ThreadMainPostActions: View {
  let post: EquatableBox<AppBskyFeedDefs.PostView>
  let viewModel: PostViewModel
  @Binding var path: CatbirdNavigationPath

  var body: some View {
    ActionButtonsView(
      post: post,
      postViewModel: viewModel,
      path: $path,
      isBig: true
    )
  }
}

#if DEBUG
#Preview("ThreadViewMainPostView") {
  AsyncPreviewDataContent { appState in
    await PreviewData.firstPostView(from: appState)
  } content: { appState, postView in
    ScrollView {
      ThreadViewMainPostView(
        post: postView,
        showLine: false,
          path: .constant(CatbirdNavigationPath()),
        appState: appState
      )
    }
  }
}
#endif
