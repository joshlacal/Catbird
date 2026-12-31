//
//  ActionButtonsView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 7/28/24.
//

import Observation
import Petrel
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Observable class to hold interaction state for a post
@Observable class PostInteractionState {
  var isLiked: Bool
  var isReposted: Bool
  var isBookmarked: Bool
  var likeCount: Int
  var repostCount: Int
  var replyCount: Int
  var animateLike: Bool = false

  init(post: AppBskyFeedDefs.PostView) {
    self.isLiked = post.viewer?.like != nil
    self.isReposted = post.viewer?.repost != nil
    self.isBookmarked = post.viewer?.bookmarked ?? false
    self.likeCount = post.likeCount ?? 0
    self.repostCount = post.repostCount ?? 0
    self.replyCount = post.replyCount ?? 0
      
  }

  func update(from post: AppBskyFeedDefs.PostView) {
    let newIsLiked = post.viewer?.like != nil
    let newIsReposted = post.viewer?.repost != nil
    let newIsBookmarked = post.viewer?.bookmarked ?? false
    let newLikeCount = post.likeCount ?? 0
    let newRepostCount = post.repostCount ?? 0
    let newReplyCount = post.replyCount ?? 0

    if self.isLiked != newIsLiked { self.isLiked = newIsLiked }
    if self.isReposted != newIsReposted { self.isReposted = newIsReposted }
    if self.isBookmarked != newIsBookmarked { self.isBookmarked = newIsBookmarked }
    if self.likeCount != newLikeCount { self.likeCount = newLikeCount }
    if self.repostCount != newRepostCount { self.repostCount = newRepostCount }
    if self.replyCount != newReplyCount { self.replyCount = newReplyCount }
  }
}

/// A view displaying interaction buttons for a post (like, reply, repost, share)
struct ActionButtonsView: View {
  // MARK: - Environment & Properties
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.feedInteractionTarget) private var feedInteractionTarget
  @Environment(\.fontManager) private var fontManager
  @Environment(\.legibilityWeight) private var legibilityWeight

  // Post to display actions for. Boxed because an inline `PostView` is about
  // 3 KB, and `.task(id:)`, `.onChange(of:)` and `PostShareMenu` would each
  // store another copy in this view's body type.
  private let postBox: EquatableBox<AppBskyFeedDefs.PostView>
  let postViewModel: PostViewModel
  @State private var isFirstAppear = true

  // View model for handling actions
  @State private var viewModel: ActionButtonViewModel

  // Consolidated interaction state
  @State private var interactionState: PostInteractionState

  // State for managing animations and loading
  @State private var initialLoadComplete: Bool = false

  /// Share sheet chosen from the UIKit row's share menu.
  @State private var shareDestination: PostShareDestination?

  /// Reply composer for a Circle post, which must post back into the same Circle.
  @State private var showingCircleReplyComposer = false

  /// Cross-account "Like / Repost as…" sheet when >=2 accounts are signed in.
  @State private var crossAccountActionRequest: CrossAccountPostActionRequest?

  // Customization option
  let isBig: Bool
  @Binding var path: CatbirdNavigationPath

  // Shared haptic feedback generator

  // Using multiples of 3 for spacing
  private static let baseUnit: CGFloat = 3

  // MARK: - Initialization
  init(
    post: AppBskyFeedDefs.PostView, postViewModel: PostViewModel, path: Binding<CatbirdNavigationPath>,
    isBig: Bool = false
  ) {
    self.init(post: EquatableBox(post), postViewModel: postViewModel, path: path, isBig: isBig)
  }

  /// Takes a post the caller has already boxed, skipping the copy into a new box.
  init(
    post: EquatableBox<AppBskyFeedDefs.PostView>, postViewModel: PostViewModel,
    path: Binding<CatbirdNavigationPath>, isBig: Bool = false
  ) {
    self.postBox = post
    self.postViewModel = postViewModel
    self._path = path
    self.isBig = isBig
    self._viewModel = State(
      wrappedValue: ActionButtonViewModel(
        postId: post.value.uri.uriString(),
        postViewModel: postViewModel,
        appState: postViewModel.appState
      ))

    // Initialize consolidated state
    self._interactionState = State(initialValue: PostInteractionState(post: post.value))

//      if let threadgate = post.threadgate?.record.erasedValue,
//         let threadgate = threadgate as? AppBskyFeedThreadgate {
//          if threadgate.allow
//      }

  }

  // MARK: - Body
  var body: some View {
    actionRow
    .onAppear {
      // Only the SwiftUI row uses `isFirstAppear` (to skip the first symbol transition).
      guard !usesUIKitRow else { return }
      // Set isFirstAppear to false after a tiny delay
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
        isFirstAppear = false
      }
    }
    .task(id: postBox) {
      if viewModel.postId != postBox.value.uri.uriString() {
        viewModel = ActionButtonViewModel(
          postId: postBox.value.uri.uriString(),
          postViewModel: postViewModel,
          appState: postViewModel.appState
        )
      }

      // Initial state setup
      await refreshState()
      guard !Task.isCancelled else { return }

      // Mark initial load complete after brief delay. Only the SwiftUI row reads it, so the
      // UIKit feed row skips the write and the second render it would cause.
      let readsInitialLoad = !usesUIKitRow
      async let markInitialLoad: Void = {
        guard readsInitialLoad else { return }
        try? await Task.sleep(for: .milliseconds(500))
        guard !Task.isCancelled else { return }
        initialLoadComplete = true
      }()

      // Structured task loop for continuous updates with debouncing
      var lastUpdate = Date.distantPast
      let debounceInterval: TimeInterval = 0.1  // 100ms debounce to prevent excessive re-renders

      for await _ in await appState.postShadowManager.shadowUpdates(forUri: postBox.value.uri.uriString()) {
        guard !Task.isCancelled else { break }
        let now = Date()
        if now.timeIntervalSince(lastUpdate) >= debounceInterval {
          lastUpdate = now
          await refreshState()
        }
      }
      _ = await markInitialLoad
    }
    .onChange(of: postBox) { _, newPost in
      let newURI = newPost.value.uri.uriString()
      if viewModel.postId != newURI {
        viewModel = ActionButtonViewModel(
          postId: newURI,
          postViewModel: postViewModel,
          appState: postViewModel.appState
        )
      }
      // Update synchronously from the already-supplied postBox; `.task(id: postBox)` handles shadow merge.
      interactionState.update(from: newPost.value)
    }
      .deferredPresentations(when: showingCircleReplyComposer || crossAccountActionRequest != nil) { anchor in
        anchor
          .sheet(isPresented: $showingCircleReplyComposer) {
            circleReplyComposer
          }
          .sheet(item: $crossAccountActionRequest) { request in
            MultiAccountPostActionSheet(request: request, primaryAppState: appState)
          }
    }
    .id(appState.userDID)
  }

  @ViewBuilder
  private var circleReplyComposer: some View {
    if case .circle(let summary) = postViewModel.visibilityContext {
      PlatformAgeProtectedContent(operation: .generalContent) {
        PostComposerViewUIKit(
          parentPost: postBox.value,
          destination: .circle(summary),
          appState: appState,
          editingSession: sceneContext.composerEditingSession
        )
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .toastContainer(using: appState.toastManager)
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
  }

  /// The compact UIKit row exposes public redistribution controls. Circle posts
  /// use the capability-aware row so only permitted actions are displayed.
  private var usesUIKitRow: Bool {
    #if os(iOS)
    !isBig && postViewModel.visibilityContext == .public
    #else
    false
    #endif
  }

  @ViewBuilder
  private var actionRow: some View {
    #if os(iOS)
    if usesUIKitRow {
      uikitRow
    } else {
      swiftUIRow
    }
    #else
    swiftUIRow
    #endif
  }

  #if os(iOS)
  private var uikitRow: some View {
    FeedActionBar(state: actionBarState, actions: actionBarActions)
      .frame(height: FeedActionBar.height)
      .postShareSheet(destination: $shareDestination, post: postBox, appState: appState)
  }

    private var canUseCrossAccountActions: Bool {
      postViewModel.visibilityContext == .public
        && MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts()
    }

  private var actionBarState: FeedActionBarState {
    let post = postBox.value
    return FeedActionBarState(
      postURI: post.uri.uriString(),
      replyCount: interactionState.replyCount,
      isReplyDisabled: (post.viewer?.replyDisabled ?? false) || !viewModel.capabilities.canReply,
      repostCount: interactionState.repostCount,
      isReposted: interactionState.isReposted,
      isQuoteDisabled: (post.viewer?.embeddingDisabled ?? false) || !viewModel.capabilities.canQuote,
      likeCount: interactionState.likeCount,
      isLiked: interactionState.isLiked,
      isShareEnabled: isValidShareOrigin && viewModel.capabilities.canPublicShare,
      canSendViaChat: appState.isAuthenticated && viewModel.capabilities.canPublicShare,
      canCopyLink: viewModel.capabilities.canPublicShare && ActionButtonViewModel.canShareURL(for: post),
      reduceMotion: appState.appSettings.effectiveReduceMotion,
      fonts: .resolved(
        fontManager: fontManager,
          boldText: legibilityWeight == .bold || appState.appSettings.effectiveBoldText),
        hasMultipleAccounts: canUseCrossAccountActions
    )
  }

    private var actionBarActions: FeedActionBarActions {
      FeedActionBarActions(
        reply: { handleReplyTap() },
        toggleRepost: { handleRepostToggle() },
        quote: { handleQuotePost() },
        toggleLike: { handleLikeTap() },
        likeAsAccount: canUseCrossAccountActions
          ? {
            crossAccountActionRequest = CrossAccountPostActionRequest(
              post: postBox.value, kind: .like)
          }
          : nil,
        repostAsAccount: canUseCrossAccountActions
          ? {
            crossAccountActionRequest = CrossAccountPostActionRequest(
              post: postBox.value, kind: .repost)
          }
          : nil,
        sendViaChat: {
          guard isValidShareOrigin, viewModel.capabilities.canPublicShare else { return }
          shareDestination = PostShareDestination(kind: .chat, sceneContext: sceneContext)
        },
        copyLink: {
          guard isValidShareOrigin, viewModel.capabilities.canPublicShare else { return }
          guard let url = PostSharePolicy.publicLink(for: postBox.value) else { return }
          PostShareDestination.copyLink(url, appState: appState)
        },
        canShareImage: {
          isValidShareOrigin && viewModel.capabilities.canPublicShare
            && PostImagePolicy.canShare(postBox.value, appState: appState)
        },
        shareImage: {
          guard isValidShareOrigin, viewModel.capabilities.canPublicShare else { return }
          shareDestination = PostShareDestination(kind: .image, sceneContext: sceneContext)
        },
        moreSharing: {
          guard isValidShareOrigin, viewModel.capabilities.canPublicShare else { return }
          shareDestination = PostShareDestination(kind: .native, sceneContext: sceneContext)
        }
      )
    }

  private var isValidShareOrigin: Bool {
    !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
  }
  #endif

  private var swiftUIRow: some View {
    HStack {
      // Reply Button
      InteractionButton(
        iconName: "bubble.left",
        count: isBig ? nil : interactionState.replyCount,
        isActive: false,
        isFirstAppear: isFirstAppear,
        color: .secondary,
        isBig: isBig
      ) {
        handleReplyTap()
      }
      .accessibilityIdentifier("replyButton")
        .accessibilityLabel(replyAccessibilityLabel)
      .disabled((postBox.value.viewer?.replyDisabled ?? false) || !viewModel.capabilities.canReply)
      // Subtle glass and mark as the matched transition source for this post
      .padding(.vertical, isBig ? 3 : 2)
      .frame(maxWidth: .infinity, alignment: .leading)

      if viewModel.capabilities.canRepost || viewModel.capabilities.canQuote {
        repostMenu
          .accessibilityIdentifier("repostButton")
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      // Like Button
      InteractionButton(
        iconName: interactionState.isLiked ? "heart.fill" : "heart",
        count: isBig ? nil : interactionState.likeCount,
        isActive: interactionState.isLiked,
        animateActivation: interactionState.animateLike,  // Use state property
        animateScale: initialLoadComplete,
        isFirstAppear: isFirstAppear,
        color: interactionState.isLiked ? .red : .secondary,
        isBig: isBig
      ) {
        handleLikeTap()
      }
      .simultaneousGesture(
        LongPressGesture(minimumDuration: 0.4).onEnded { _ in
          guard postViewModel.visibilityContext == .public,
            MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts()
          else { return }
          PlatformHaptics.selection()
          crossAccountActionRequest = CrossAccountPostActionRequest(
            post: postBox.value, kind: .like)
        }
      )
      .disabled(!viewModel.capabilities.canLike)
      .accessibilityIdentifier("likeButton")
      .accessibilityLabel(likeAccessibilityLabel)
      .frame(maxWidth: .infinity, alignment: .leading)

      if viewModel.capabilities.canPublicShare {
        PostShareMenu(post: postBox, appState: appState, isBig: isBig)
      }

    }
    .appFont(isBig ? AppTextRole.title3 : AppTextRole.callout)
    .frame(height: isBig ? 54 : 45)
    .padding(.leading, ActionButtonsView.baseUnit)
    .padding(.trailing, ActionButtonsView.baseUnit * 4)
  }

  private var repostMenu: some View {
    Menu {
      if viewModel.capabilities.canRepost {
        Button {
          handleRepostToggle()
        } label: {
          Label(repostActionTitle, systemImage: "arrow.2.squarepath")
        }
      }

      if viewModel.capabilities.canQuote {
        Button {
          handleQuotePost()
        } label: {
          Label("Quote Post", systemImage: "quote.bubble")
        }
        .disabled(postBox.value.viewer?.embeddingDisabled ?? false)
      }

      if viewModel.capabilities.canRepost,
        postViewModel.visibilityContext == .public,
        MultiAccountPostActionCoordinator.hasMultipleAuthenticatedAccounts()
      {
        Divider()
        Button {
          crossAccountActionRequest = CrossAccountPostActionRequest(
            post: postBox.value, kind: .repost)
        } label: {
          Label("Repost as…", systemImage: "person.2")
        }
      }
    } label: {
      repostLabel
    }
    .platformBorderlessIconMenu(tone: interactionState.isReposted ? .success : .neutral)
    .disabled(!viewModel.capabilities.canRepost && !viewModel.capabilities.canQuote)
    .id("repost-\(postBox.value.uri.uriString())")
  }

  private var repostLabel: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: "arrow.2.squarepath")
        .appFont(Font.TextStyle.callout)
        .fontWeight(isBig ? .medium : .semibold)
        .imageScale(isBig ? .large : .medium)

      if !isBig, interactionState.repostCount > 0 {
        Text(interactionState.repostCount.formatted)
          .appFont(Font.TextStyle.caption)
          .monospacedDigit()
          .fontWeight(.bold)
          .lineLimit(1)
          .fixedSize()
          .layoutPriority(1)
      }
    }
    .foregroundStyle(interactionState.isReposted ? .green : .secondary)
    .catbirdMinHitTarget(
      minWidth: repostMenuMinWidth,
      minHeight: ControlHeight.minHitTarget,
      alignment: .leading
    )
    .compositingGroup()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(repostAccessibilityLabel)
    .accessibilityAddTraits(.isButton)
  }

  private var repostActionTitle: String {
    interactionState.isReposted
      ? String(localized: "Remove Repost", comment: "Menu action to undo reposting a post")
      : String(localized: "Repost", comment: "Menu action verb to repost a post")
  }

  private var replyAccessibilityLabel: String {
    let count = interactionState.replyCount
    return String(
      localized: "Reply, \(count) replies",
      comment: "Accessibility label for the Reply button — variable is the number of replies"
    )
  }

  private var repostAccessibilityLabel: String {
    let count = interactionState.repostCount
    if interactionState.isReposted {
      return String(
        localized: "Remove Repost, \(count) reposts",
        comment: "Accessibility label for the Repost button when already reposted — variable is the number of reposts"
      )
    }
    return String(
      localized: "Repost or Quote Post, \(count) reposts",
      comment: "Accessibility label for the Repost menu button — variable is the number of reposts"
    )
  }

  private var likeAccessibilityLabel: String {
    let count = interactionState.likeCount
    if interactionState.isLiked {
      return String(
        localized: "Unlike, \(count) likes",
        comment: "Accessibility label for the Like button when already liked — variable is the number of likes"
      )
    }
    return String(
      localized: "Like, \(count) likes",
      comment: "Accessibility label for the Like button — variable is the number of likes"
    )
  }

  private func showFailureToast(for error: Error, action: String) {
    guard let message = UserFacingError.message(for: error, action: action) else { return }
    appState.toastManager.show(
      ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }

  private var repostMenuMinWidth: CGFloat {
    if isBig {
      return 48
    }
    return interactionState.repostCount > 0 ? 46 : ControlHeight.minHitTarget
  }

  // MARK: - Reply Handling
  
  private func handleReplyTap() {
    guard !sceneContext.isInvalidated, sceneContext.accountDID == appState.userDID,
          viewModel.capabilities.canReply else { return }
    if case .circle = postViewModel.visibilityContext {
      showingCircleReplyComposer = true
      return
    }
    appState.feedFeedbackManager.trackReply(postURI: postBox.value.uri, target: feedInteractionTarget)
    sceneContext.presentPostComposer(initialText: nil, parentPost: postBox.value, quotedPost: nil)
  }

  private func handleLikeTap() {
    let wasLiked = interactionState.isLiked
    CatbirdFeedback.play(wasLiked ? .unlike : .like)

    // Set animation flag to true
    interactionState.animateLike = true

    Task {
      do {
        try await viewModel.toggleLike(feedInteractionTarget: feedInteractionTarget)
      } catch {
        logger.error("Error toggling like: \(error)")
        showFailureToast(
          for: error, action: wasLiked ? "remove your like" : "like this post")
      }
      // UI state will be updated via the shadow manager and refreshState
      // Reset animation flag after a short delay if needed
      try? await Task.sleep(for: .milliseconds(500))  // Adjust delay as needed
      await MainActor.run { interactionState.animateLike = false }
    }
  }

  private func handleRepostToggle() {
    guard viewModel.capabilities.canRepost else { return }
    let wasReposted = interactionState.isReposted
    CatbirdFeedback.play(wasReposted ? .unrepost : .repost)

    Task {
      do {
        try await viewModel.toggleRepost(feedInteractionTarget: feedInteractionTarget)
      } catch {
        logger.error("Error toggling repost: \(error)")
        showFailureToast(
          for: error, action: wasReposted ? "remove your repost" : "repost this post")
      }
    }
  }

  private func handleQuotePost() {
    guard !sceneContext.isInvalidated, sceneContext.accountDID == appState.userDID,
          viewModel.capabilities.canQuote else { return }
    appState.feedFeedbackManager.trackQuote(postURI: postBox.value.uri, target: feedInteractionTarget)
    sceneContext.presentPostComposer(initialText: nil, parentPost: nil, quotedPost: postBox.value)
  }

  // MARK: - State Management
  private func refreshState() async {
    let mergedPost = await appState.postShadowManager.mergeShadow(post: postBox.value)
    interactionState.update(from: mergedPost)
  }
}

struct InteractionButtonLabel: View {
  let iconName: String
  let count: Int?
  var animateActivation: Bool = false
  var isFirstAppear: Bool = false
  let color: Color
  let isBig: Bool

  private static let smallWidths: [Bool: CGFloat] = [true: 46, false: ControlHeight.minHitTarget]
  private static let bigWidths: [Bool: CGFloat] = [true: 58, false: 48]

  private var buttonMinWidth: CGFloat {
    let widths = isBig ? InteractionButtonLabel.bigWidths : InteractionButtonLabel.smallWidths
    let hasVisibleCount = count != nil && count! > 0
    return widths[hasVisibleCount]!
  }

  var body: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: iconName)
        .appFont(Font.TextStyle.callout)
        .fontWeight(isBig ? .medium : .semibold)
        .catbirdSymbolReplace(isEnabled: !isFirstAppear)
        .imageScale(isBig ? .large : .medium)
        .catbirdSymbolBounce(options: .speed(1.5), value: animateActivation)

      if let count = count, count > 0 {
        Text(count.formatted)
          .appFont(Font.TextStyle.caption)
          .monospacedDigit()
          .fontWeight(.bold)
          .contentTransition(.numericText(countsDown: false))
          .lineLimit(1)
          .fixedSize()
          .layoutPriority(1)
      }
    }
    .foregroundStyle(color)
    .catbirdMinHitTarget(
      minWidth: buttonMinWidth,
      minHeight: ControlHeight.minHitTarget,
      alignment: .leading
    )
  }
}

struct InteractionButton: View {
  let iconName: String
  let count: Int?
  let isActive: Bool
  var animateActivation: Bool = false
  var animateScale: Bool = true
  var isFirstAppear: Bool = false
  let color: Color
  let isBig: Bool
  let action: () -> Void
  
  @Environment(AppState.self) private var appState
  @Environment(\.fontManager) private var fontManager

  var body: some View {
    Button(action: action) {
      InteractionButtonLabel(
        iconName: iconName,
        count: count,
        animateActivation: animateActivation,
        isFirstAppear: isFirstAppear,
        color: color,
        isBig: isBig
      )
    }
    .buttonStyle(.plain)
    // Apply scale effect animation only when animateScale is true
    .accessibleScaleEffect(isActive ? 1.05 : 1.0, appState: appState)
    // Conditionally apply animation based on animateScale flag
    .accessibleAnimation(animateScale ? .snappy(duration: 0.2) : nil, value: isActive, appState: appState)
  }
}

#if DEBUG
#Preview("ActionButtonsView") {
  AsyncPreviewDataContent { appState in
    await PreviewData.firstPostView(from: appState)
  } content: { appState, postView in
    ActionButtonsView(
      post: postView,
      postViewModel: PostViewModel(post: postView, appState: appState),
        path: .constant(CatbirdNavigationPath())
    )
  }
}
#endif

/// Shared feed, thread and video entry point. Sheets belong to the originating
/// view rather than whichever application window happens to be first.
struct PostShareMenu: View {
  @Environment(SceneNavigationContext.self) private var sceneContext

  // Boxed: this menu sits in every post's action row, where an inline
  // `PostView` would add about 3 KB to each enclosing body type.
  private let postBox: EquatableBox<AppBskyFeedDefs.PostView>
  let appState: AppState
  var isBig = false
  var onChooseChat: (() -> Void)?
  var onCopyLink: ((URL) -> Void)?
  var onChooseMore: (() -> Void)?

  @State private var destination: PostShareDestination?

  init(
    post: AppBskyFeedDefs.PostView,
    appState: AppState,
    isBig: Bool = false,
    onChooseChat: (() -> Void)? = nil,
    onCopyLink: ((URL) -> Void)? = nil,
    onChooseMore: (() -> Void)? = nil
  ) {
    self.init(
      post: EquatableBox(post),
      appState: appState,
      isBig: isBig,
      onChooseChat: onChooseChat,
      onCopyLink: onCopyLink,
      onChooseMore: onChooseMore
    )
  }

  /// Takes a post the caller has already boxed, skipping the copy into a new box.
  init(
    post: EquatableBox<AppBskyFeedDefs.PostView>,
    appState: AppState,
    isBig: Bool = false,
    onChooseChat: (() -> Void)? = nil,
    onCopyLink: ((URL) -> Void)? = nil,
    onChooseMore: (() -> Void)? = nil
  ) {
    self.postBox = post
    self.appState = appState
    self.isBig = isBig
    self.onChooseChat = onChooseChat
    self.onCopyLink = onCopyLink
    self.onChooseMore = onChooseMore
  }

  private var isValidOrigin: Bool {
    !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
  }

  var body: some View {
    menu
      .platformBorderlessIconMenu()
      .tint(Color.secondary)
      .disabled(!isValidOrigin)
      .accessibilityIdentifier("shareButton")
      .accessibilityLabel("Share post")
      .postShareSheet(destination: $destination, post: postBox, appState: appState)
  }

  #if os(iOS)
    /// A tap opens the share sheet. Touch and hold offers the quick actions.
    private var menu: some View {
      Menu {
        copyLinkButton
        if isValidOrigin && PostImagePolicy.canShare(postBox.value, appState: appState) {
          Button("Share as Image", systemImage: "photo") {
            destination = PostShareDestination(kind: .image, sceneContext: sceneContext)
          }
          .accessibilityIdentifier("sharePostImage")
        }
        Button("More…", systemImage: "square.and.arrow.up") {
          openSystemSheet()
        }
        .accessibilityIdentifier("morePostSharing")
      } label: {
        icon
      } primaryAction: {
        guard isValidOrigin else { return }
        if let onChooseChat {
          onChooseChat()
        } else if appState.isAuthenticated {
          destination = PostShareDestination(kind: .chat, sceneContext: sceneContext)
        } else {
          openSystemSheet()
        }
      }
    }

    private func openSystemSheet() {
      guard isValidOrigin else { return }
      if let onChooseMore {
        onChooseMore()
      } else {
        destination = PostShareDestination(kind: .native, sceneContext: sceneContext)
      }
    }
  #else
    private var menu: some View {
      Menu {
        if appState.isAuthenticated || onChooseChat != nil {
          Button {
            guard isValidOrigin else { return }
            if let onChooseChat {
              onChooseChat()
            } else {
              destination = PostShareDestination(kind: .chat, sceneContext: sceneContext)
            }
          } label: {
            Label("Send via Chat", systemImage: "paperplane")
          }
          .accessibilityIdentifier("sendPostViaChat")
        }
        copyLinkButton
        if let url = PostSharePolicy.publicLink(for: postBox.value) {
          ShareLink(item: url) {
            Label("More…", systemImage: "square.and.arrow.up")
          }
          .accessibilityIdentifier("morePostSharing")
        }
      } label: {
        icon
      }
    }
  #endif

  private var copyLinkButton: some View {
    Button {
      guard isValidOrigin, let url = PostSharePolicy.publicLink(for: postBox.value) else { return }
      if let onCopyLink {
        onCopyLink(url)
      } else {
        PostShareDestination.copyLink(url, appState: appState)
      }
    } label: {
      Label("Copy Link", systemImage: "link")
    }
    .accessibilityIdentifier("copyPostLink")
    .disabled(PostSharePolicy.publicLink(for: postBox.value) == nil)
  }

  private var icon: some View {
    Image(systemName: "square.and.arrow.up")
      .appFont(Font.TextStyle.callout)
      .fontWeight(isBig ? .medium : .semibold)
      .imageScale(isBig ? .large : .medium)
      // Concrete `Color.secondary`, not the hierarchical `.secondary` style:
      // inside a Menu label the hierarchical style resolves against the
      // menu's accent tint and renders blue. Matches reply/repost/like.
      .foregroundStyle(Color.secondary)
      .catbirdMinHitTarget(
        minWidth: isBig ? 48 : ControlHeight.minHitTarget,
        minHeight: ControlHeight.minHitTarget,
        alignment: .trailing
      )
  }
}

/// A share target chosen from a post's share menu, presented as a sheet from the
/// scene that chose it.
struct PostShareDestination: Identifiable {
  /// `chat` is the share sheet itself. The other two are what its quiet row opens.
  enum Kind { case chat, image, native }
  let id = UUID()
  let kind: Kind
  let sceneContext: SceneNavigationContext
  /// When the person asked for it, so the sheet can report how long its chats took to show.
  let openedAt = ContinuousClock.now

  @MainActor static func copyLink(_ url: URL, appState: AppState) {
    #if os(iOS)
    UIPasteboard.general.url = url
    #elseif os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([url as NSURL])
    #endif
    PlatformHaptics.light()
    appState.toastManager.show(
      ToastItem(
        message: String(localized: "Link copied", comment: "Toast shown after copying a post link to the clipboard"),
        icon: "link"
      )
    )
  }
}

extension View {
  /// Presents the chat or system share sheet for `destination`, and drops it when
  /// its scene goes away or switches account.
  func postShareSheet(
    destination: Binding<PostShareDestination?>,
    post: EquatableBox<AppBskyFeedDefs.PostView>,
    appState: AppState
  ) -> some View {
    modifier(PostShareSheetModifier(destination: destination, postBox: post, appState: appState))
  }
}

private struct PostShareSheetModifier: ViewModifier {
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Binding var destination: PostShareDestination?
  let postBox: EquatableBox<AppBskyFeedDefs.PostView>
  let appState: AppState

  func body(content: Content) -> some View {
    // The sheet and its invalidation observers only matter while a destination is set.
    content.deferredPresentations(when: destination != nil) { anchor in
      anchor
        .sheet(item: $destination) { destination in
          shareDestination(destination)
        }
        .onChange(of: destination?.sceneContext.isInvalidated) { _, isInvalidated in
          if isInvalidated == true { destination = nil }
        }
        .onChange(of: sceneContext?.accountDID) { _, _ in
          destination = nil
        }
        .onChange(of: sceneContext?.sceneID) { _, _ in
          destination = nil
        }
    }
  }

  @ViewBuilder
  private func shareDestination(_ destination: PostShareDestination) -> some View {
    if !destination.sceneContext.isInvalidated,
      destination.sceneContext.accountDID == appState.userDID
    {
      switch destination.kind {
      case .chat:
        LivePostShareSheet(
          postBox: postBox, appState: appState, sceneContext: destination.sceneContext,
          openedAt: destination.openedAt,
          onChoose: { kind in
            self.destination = PostShareDestination(kind: kind, sceneContext: destination.sceneContext)
          },
          onDone: { self.destination = nil }
        )
        .applyAppStateEnvironment(appState)
        .environment(destination.sceneContext)
      case .image:
        #if os(iOS)
          if PostImagePolicy.canShare(postBox.value, appState: appState) {
            PostImageShareSheet(post: postBox.value)
              .applyAppStateEnvironment(appState)
          }
        #endif
      case .native:
        #if os(iOS)
          NativePostShareSheet(post: postBox.value)
        #else
          if let url = PostSharePolicy.publicLink(for: postBox.value) {
            ShareLink(item: url)
          }
        #endif
      }
    }
  }
}
